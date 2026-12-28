import PutioSDK
import Synchronization
import XCTest

@testable import PutioDomain

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

private final class SessionMockURLProtocol: URLProtocol, @unchecked Sendable {
  static let registry = TestURLProtocolRegistry<Fixtures>()

  final class Fixtures: @unchecked Sendable {
    fileprivate let lock = NSLock()
    private var storedFixtures: [String: (Int, String)] = [:]
    private var storedSequences: [String: [(Int, String)]] = [:]
    private var storedNetworkFailureRoutes: Set<String> = []
    private var storedRequests: [URLRequest] = []
    fileprivate var gatedRoutes: Set<String> = []
    fileprivate var responses: [String: @Sendable () -> Void] = [:]
    fileprivate var requestObservers: [String: @Sendable () -> Void] = [:]

    var fixtures: [String: (Int, String)] {
      get { lock.withLock { storedFixtures } }
      _modify {
        lock.lock()
        defer { lock.unlock() }
        yield &storedFixtures
      }
    }
    var sequences: [String: [(Int, String)]] {
      get { lock.withLock { storedSequences } }
      _modify {
        lock.lock()
        defer { lock.unlock() }
        yield &storedSequences
      }
    }
    var networkFailureRoutes: Set<String> {
      get { lock.withLock { storedNetworkFailureRoutes } }
      _modify {
        lock.lock()
        defer { lock.unlock() }
        yield &storedNetworkFailureRoutes
      }
    }
    var requests: [URLRequest] { lock.withLock { storedRequests } }

    func requestCount(route: String) -> Int {
      requests.filter { "\($0.httpMethod ?? "GET") \($0.url?.path ?? "")" == route }.count
    }

    func gate(_ route: String) { lock.withLock { _ = gatedRoutes.insert(route) } }

    /// Runs `observer` for each request on `route`, after a gated response is held.
    func onRequest(_ route: String, _ observer: @escaping @Sendable () -> Void) {
      lock.withLock { requestObservers[route] = observer }
    }

    func release(_ route: String) {
      let deliver = lock.withLock {
        gatedRoutes.remove(route)
        return responses.removeValue(forKey: route)
      }
      deliver?()
    }

    fileprivate func response(for request: URLRequest) -> (Int, String, Bool) {
      lock.withLock {
        storedRequests.append(request)
        let route = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
        if storedNetworkFailureRoutes.contains(route) { return (0, "", true) }
        if var queued = storedSequences[route], !queued.isEmpty {
          let next = queued.removeFirst()
          storedSequences[route] = queued
          return (next.0, next.1, false)
        }
        let fixture =
          storedFixtures[route]
          ?? (404, #"{"status":"ERROR","status_code":404,"error_type":"FIXTURE_NOT_FOUND"}"#)
        return (fixture.0, fixture.1, false)
      }
    }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  private let cancelled = Mutex(false)

  override func startLoading() {
    guard let url = request.url, let fixtures = Self.registry.fixture(for: request) else {
      client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
      return
    }
    let route = "\(request.httpMethod ?? "GET") \(url.path)"
    let (statusCode, body, fails) = fixtures.response(for: request)
    let deliver: @Sendable () -> Void = { [self] in
      guard !cancelled.withLock({ $0 }), task.map({ $0.state == .running }) ?? true else { return }
      if fails {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        return
      }
      guard
        let response = HTTPURLResponse(
          url: url, statusCode: statusCode, httpVersion: nil,
          headerFields: ["Content-Type": "application/json"]
        )
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
    let (gated, observer) = fixtures.lock.withLock {
      let observer = fixtures.requestObservers[route]
      guard fixtures.gatedRoutes.contains(route) else { return (false, observer) }
      fixtures.responses[route] = deliver
      return (true, observer)
    }
    observer?()
    if !gated { deliver() }
  }

  override func stopLoading() { cancelled.withLock { $0 = true } }
}

/// Signals once the SDK has produced a request failure, before the caller resumes.
private final class SDKFailureSignal: PutioSDKDelegate, @unchecked Sendable {
  private let failed = DispatchSemaphore(value: 0)

  func onPutioSDKError(error: PutioSDKError) { failed.signal() }

  func wait(seconds: TimeInterval) -> Bool {
    failed.wait(timeout: .now() + seconds) == .success
  }
}

private final class FailingClearTokenStore: PutioTokenStore {
  private let storage = PutioInMemoryTokenStore(token: "stored-token")
  private let clearFails = Mutex(true)

  func allowClear() {
    clearFails.withLock { $0 = false }
  }

  func read() throws -> String? { try storage.read() }
  func readSignOutPending() throws -> Bool { try storage.readSignOutPending() }
  func write(_ token: String) throws { try storage.write(token) }
  func removalAccountID() throws -> Int? { try storage.removalAccountID() }

  func markRemoval(accountID: Int, token: String) throws {
    try storage.markRemoval(accountID: accountID, token: token)
  }

  func markSignOutPending() throws { try storage.markSignOutPending() }
  func clear() throws {
    try clearFails.withLock { clearFails in
      if clearFails { throw URLError(.cannotWriteToFile) }
      try storage.clear()
    }
  }
}

/// Fails reads or writes the way a locked or unavailable keychain does.
private let interactionNotAllowed: Int32 = -25308

private final class KeychainFailureTokenStore: PutioTokenStore {
  private struct Failures {
    var read = false
    var write = false
    var clear = false
  }

  private let storage: PutioInMemoryTokenStore
  private let failures: Mutex<Failures>

  init(
    token: String?, failingReads: Bool = false, failingWrites: Bool = false,
    failingClears: Bool = false
  ) {
    storage = PutioInMemoryTokenStore(token: token)
    failures = Mutex(Failures(read: failingReads, write: failingWrites, clear: failingClears))
  }

  func allowReads() { failures.withLock { $0.read = false } }

  func storedToken() -> String? { try? storage.read() }

  func read() throws -> String? {
    if failures.withLock({ $0.read }) {
      throw PutioTokenStoreError.keychainFailure(interactionNotAllowed)
    }
    return try storage.read()
  }

  func readSignOutPending() throws -> Bool {
    if failures.withLock({ $0.read }) {
      throw PutioTokenStoreError.keychainFailure(interactionNotAllowed)
    }
    return try storage.readSignOutPending()
  }

  func write(_ token: String) throws {
    if failures.withLock({ $0.write }) {
      throw PutioTokenStoreError.keychainFailure(interactionNotAllowed)
    }
    try storage.write(token)
  }

  func removalAccountID() throws -> Int? { try storage.removalAccountID() }

  func markRemoval(accountID: Int, token: String) throws {
    if failures.withLock({ $0.write }) {
      throw PutioTokenStoreError.keychainFailure(interactionNotAllowed)
    }
    try storage.markRemoval(accountID: accountID, token: token)
  }

  func markSignOutPending() throws {
    if failures.withLock({ $0.write }) {
      throw PutioTokenStoreError.keychainFailure(interactionNotAllowed)
    }
    try storage.markSignOutPending()
  }

  func clear() throws {
    if failures.withLock({ $0.clear }) {
      throw PutioTokenStoreError.keychainFailure(interactionNotAllowed)
    }
    try storage.clear()
  }
}

@MainActor
final class PutioSessionStoreTests: XCTestCase {
  private static let validValidation =
    #"{"result": true, "token_id": 1, "token_scope": "default", "user_id": 1001}"#
  private static let rejectedValidation = #"{"result": false}"#
  private static func accountInfo(
    rememberVideoTime: Bool,
    suggestNextVideo: Bool = true,
    historyEnabled: Bool = true,
    trashEnabled: Bool = true,
    avatarURL: String = "",
    trashSize: Int64 = 0,
    accountStatus: String? = nil,
    accountActive: Bool = true,
    isSubAccount: Bool = false,
    filesWillBeDeletedAt: String = ""
  ) -> String {
    let status = accountStatus.map { #""account_status": "\#($0)","# } ?? ""
    return """
      {
        "info": {
          "user_id": 1001,
          "username": "moviebuff",
          "mail": "tests@example.com",
          "avatar_url": "\(avatarURL)",
          "user_hash": "hash",
          "features": {},
          "download_token": "token",
          "trash_size": \(trashSize),
          \(status)
          "account_active": \(accountActive),
          "is_sub_account": \(isSubAccount),
          "files_will_be_deleted_at": "\(filesWillBeDeletedAt)",
          "password_last_changed_at": "",
          "disk": { "avail": 10, "size": 30, "used": 20 },
          "settings": {
            "tunnel_route_name": "default",
            "next_episode": \(suggestNextVideo),
            "start_from": \(rememberVideoTime),
            "history_enabled": \(historyEnabled),
            "trash_enabled": \(trashEnabled),
            "sort_by": "NAME_ASC",
            "show_optimistic_usage": false,
            "two_factor_enabled": false,
            "hide_subtitles": false,
            "dont_autoselect_subtitles": false
          }
        }
      }
      """
  }

  private let fixtures = SessionMockURLProtocol.Fixtures()

  private func makeStore(token: String?) -> (PutioSessionStore, PutioInMemoryTokenStore) {
    let tokenStore = PutioInMemoryTokenStore(token: token)
    return (makeStore(tokenStore: tokenStore).0, tokenStore)
  }

  private func makeStore(
    tokenStore: PutioTokenStore,
    signOutIntentStore: PutioSignOutIntentStore = PutioInMemorySignOutIntentStore(),
    accountSnapshotStore: PutioAccountSnapshotStore? = nil,
    supportIdentityPlatform: String? = nil,
    deviceCodePollInterval: Duration = .seconds(3),
    deviceCodeRequestLimit: Int = 5,
    deviceCodeRequestWindow: Duration = .seconds(15 * 60),
    deviceCodeBudgetStore: PutioDeviceCodeBudgetStore = PutioInMemoryDeviceCodeBudgetStore(),
    clock: any PutioSessionClock = PutioSystemSessionClock()
  ) -> (PutioSessionStore, PutioSDK) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SessionMockURLProtocol.self]
    SessionMockURLProtocol.registry.configure(configuration, fixture: fixtures)
    let sdk = PutioSDK(
      config: PutioSDKConfig(clientID: "3001", clientName: "tests"),
      urlSession: URLSession(configuration: configuration)
    )
    return (
      PutioSessionStore(
        sdk: sdk, tokenStore: tokenStore, signOutIntentStore: signOutIntentStore,
        accountSnapshotStore: accountSnapshotStore,
        deviceCodePollInterval: deviceCodePollInterval,
        deviceCodeRequestLimit: deviceCodeRequestLimit,
        deviceCodeRequestWindow: deviceCodeRequestWindow,
        deviceCodeBudgetStore: deviceCodeBudgetStore,
        supportIdentityPlatform: supportIdentityPlatform,
        clock: clock),
      sdk
    )
  }

  private func stubSignedInRoutes() {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200,
      Self.accountInfo(rememberVideoTime: true)
    )
    fixtures.fixtures["POST /v2/oauth/grants/logout"] = (200, #"{"status":"OK"}"#)
  }

  func testDisabledHistoryIsPreservedInAccountSnapshot() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200, Self.accountInfo(rememberVideoTime: true, historyEnabled: false)
    )
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()
    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected a restored account")
    }
    XCTAssertFalse(account.historyEnabled)
  }

  func testAccountStatusSubAccountAndDeletionDateMapIntoTheSnapshot() async {
    let account = await restoredAccount(
      Self.accountInfo(
        rememberVideoTime: true, accountStatus: "inactive", accountActive: false,
        isSubAccount: true, filesWillBeDeletedAt: "2026-10-15T08:00:00"))
    XCTAssertEqual(account?.status, .inactive)
    XCTAssertEqual(account?.isSubAccount, true)
    XCTAssertEqual(
      account?.filesDeletionDate, ISO8601DateFormatter().date(from: "2026-10-15T08:00:00Z"))
  }

  func testAccountStatusWinsOverTheActiveFlag() async {
    let inactive = await restoredAccount(
      Self.accountInfo(rememberVideoTime: true, accountStatus: "inactive", accountActive: true))
    XCTAssertEqual(inactive?.status, .inactive)
    let stranger = await restoredAccount(
      Self.accountInfo(rememberVideoTime: true, accountStatus: "stranger", accountActive: false))
    XCTAssertEqual(stranger?.status, .stranger)
  }

  func testMissingAccountStatusFallsBackToTheActiveFlag() async {
    let inactive = await restoredAccount(
      Self.accountInfo(rememberVideoTime: true, accountActive: false))
    XCTAssertEqual(inactive?.status, .inactive)
    let active = await restoredAccount(
      Self.accountInfo(rememberVideoTime: true, accountActive: true))
    XCTAssertEqual(active?.status, .active)
  }

  func testUnusableDeletionDateMapsToNoDate() async {
    let account = await restoredAccount(
      Self.accountInfo(
        rememberVideoTime: true, accountStatus: "inactive", filesWillBeDeletedAt: "soon"))
    XCTAssertEqual(account?.status, .inactive)
    XCTAssertNil(account?.filesDeletionDate)
  }

  func testRenewalClearsTheInactiveStatusOnTheNextRefresh() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200,
      Self.accountInfo(
        rememberVideoTime: true, accountStatus: "inactive", accountActive: false,
        filesWillBeDeletedAt: "2026-10-15T08:00:00")
    )
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()
    guard case .signedIn(let inactive) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertNotNil(PutioInactiveAccountNotice(account: inactive))

    fixtures.fixtures["GET /v2/account/info"] = (
      200, Self.accountInfo(rememberVideoTime: true, accountStatus: "active")
    )
    let refreshed = await store.refreshAccount()

    XCTAssertTrue(refreshed)
    guard case .signedIn(let renewed) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(renewed.status, .active)
    XCTAssertNil(PutioInactiveAccountNotice(account: renewed))
  }

  func testAccountStatusSurvivesPreferenceAcknowledgement() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200,
      Self.accountInfo(
        rememberVideoTime: true, accountStatus: "inactive", isSubAccount: true,
        filesWillBeDeletedAt: "2026-10-15T08:00:00Z")
    )
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()
    store.applyAcknowledgedPreferences(hideSubtitles: true)

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(account.status, .inactive)
    XCTAssertTrue(account.isSubAccount)
    XCTAssertNotNil(account.filesDeletionDate)
  }

  private func restoredAccount(_ info: String) async -> PutioAccountSnapshot? {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (200, info)
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()
    guard case .signedIn(let account) = store.state else {
      XCTFail("expected signedIn, got \(store.state)")
      return nil
    }
    return account
  }

  func testRestoreWithoutTokenLandsSignedOut() async {
    let (store, _) = makeStore(token: nil)
    await store.restore()
    XCTAssertEqual(store.state, .signedOut(nil))
  }

  func testRestoreWithValidTokenSignsIn() async {
    stubSignedInRoutes()
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()
    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertTrue(account.suggestNextVideo)
    XCTAssertEqual(
      account,
      PutioAccountSnapshot(
        id: 1001,
        username: "moviebuff",
        email: "tests@example.com",
        suggestNextVideo: true,
        rememberVideoTime: true,
        defaultSort: .nameAscending,
        historyEnabled: true,
        trashEnabled: true,
        storage: PutioAccountSnapshot.Storage(
          availableBytes: 10,
          totalBytes: 30,
          usedBytes: 20
        )
      )
    )
  }

  func testAvatarAndTrashSizeSurvivePreferenceAcknowledgement() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200,
      Self.accountInfo(
        rememberVideoTime: true, avatarURL: "https://static.put.io/avatar.png",
        trashSize: 4096)
    )
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()
    store.applyAcknowledgedPreferences(hideSubtitles: true)

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertTrue(account.hideSubtitles)
    XCTAssertEqual(account.avatarURL, URL(string: "https://static.put.io/avatar.png"))
    XCTAssertEqual(account.trashSizeBytes, 4096)
  }

  func testTheTrashSizeReplacesOnlyTheAccountsTrashTotal() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200,
      Self.accountInfo(
        rememberVideoTime: true, avatarURL: "https://static.put.io/avatar.png",
        trashSize: 4096)
    )
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()
    guard case .signedIn(let before) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }

    store.applyTrashSize(1024)

    guard case .signedIn(let after) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(after.trashSizeBytes, 1024)
    XCTAssertEqual(
      PutioAccountSnapshot(
        id: after.id, username: after.username, email: after.email,
        suggestNextVideo: after.suggestNextVideo, rememberVideoTime: after.rememberVideoTime,
        defaultSort: after.defaultSort, historyEnabled: after.historyEnabled,
        trashEnabled: after.trashEnabled, storage: after.storage, routeName: after.routeName,
        hideSubtitles: after.hideSubtitles,
        dontAutoSelectSubtitles: after.dontAutoSelectSubtitles,
        twoFactorEnabled: after.twoFactorEnabled,
        diagnosticsEnabled: after.diagnosticsEnabled,
        productAnalyticsEnabled: after.productAnalyticsEnabled, avatarURL: after.avatarURL,
        trashSizeBytes: before.trashSizeBytes, status: after.status,
        isSubAccount: after.isSubAccount, filesDeletionDate: after.filesDeletionDate),
      before)
  }

  func testATrashSizeIsIgnoredWhileTrashIsOff() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200, Self.accountInfo(rememberVideoTime: true, trashSize: 4096)
    )
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()
    store.applyAcknowledgedPreferences(trashEnabled: false)

    store.applyTrashSize(0)

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(account.trashSizeBytes, 4096)
  }

  func testATrashSizeIsIgnoredWhileSignedOut() async {
    let (store, _) = makeStore(token: nil)
    let before = store.state

    store.applyTrashSize(1024)

    XCTAssertEqual(store.state, before)
  }

  func testNonHTTPSAvatarIsDropped() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200, Self.accountInfo(rememberVideoTime: true, avatarURL: "http://example.com/a.png")
    )
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertNil(account.avatarURL)
  }

  func testRestoreMapsDisabledRememberVideoTimeSetting() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200,
      Self.accountInfo(rememberVideoTime: false)
    )
    let (store, _) = makeStore(token: "stored-token")

    await store.restore()

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertFalse(account.rememberVideoTime)
  }

  func testRestoreMapsDisabledTrashSetting() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200,
      Self.accountInfo(rememberVideoTime: true, trashEnabled: false)
    )
    let (store, _) = makeStore(token: "stored-token")

    await store.restore()

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertFalse(account.trashEnabled)
  }

  func testRestoreMapsDisabledNextVideoSetting() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.validValidation)
    fixtures.fixtures["GET /v2/account/info"] = (
      200,
      Self.accountInfo(rememberVideoTime: true, suggestNextVideo: false)
    )
    let (store, _) = makeStore(token: "stored-token")

    await store.restore()

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertFalse(account.suggestNextVideo)
  }

  func testRestoreWithRejectedTokenClearsAndExpires() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.rejectedValidation)
    let (store, tokenStore) = makeStore(token: "revoked-token")
    await store.restore()
    XCTAssertEqual(store.state, .signedOut(.sessionExpired))
    XCTAssertNil(try tokenStore.read())
  }

  func testRestoreWithUnauthorizedResponseClearsAndExpires() async {
    fixtures.fixtures["GET /v2/oauth2/validate"] = (
      401, #"{"status":"ERROR","status_code":401,"error_type":"invalid_grant"}"#
    )
    let (store, tokenStore) = makeStore(token: "revoked-token")
    await store.restore()
    XCTAssertEqual(store.state, .signedOut(.sessionExpired))
    XCTAssertNil(try tokenStore.read())
  }

  func testOfflineRestoreFailsTheSessionCheckAndRetriesWithTheSavedToken() async throws {
    stubSignedInRoutes()
    fixtures.networkFailureRoutes.insert("GET /v2/oauth2/validate")
    let (store, tokenStore) = makeStore(token: "stored-token")
    await store.restore()
    XCTAssertEqual(store.state, Self.sessionCheckFailed)
    XCTAssertEqual(try tokenStore.read(), "stored-token")
    XCTAssertThrowsError(try store.beginSignIn())

    fixtures.networkFailureRoutes = []
    await store.restore()
    guard case .signedIn = store.state else {
      return XCTFail("the saved token must restore once the fault clears, got \(store.state)")
    }
    let validation = try XCTUnwrap(fixtures.requests.last { $0.url?.path == "/v2/oauth2/validate" })
    XCTAssertEqual(
      validation.value(forHTTPHeaderField: "Authorization")?.lowercased(), "token stored-token")
  }

  func testAuthenticationRejectionDuringTheAccountCheckStillExpires() async {
    stubSignedInRoutes()
    fixtures.fixtures["GET /v2/account/info"] = (
      401, #"{"status":"ERROR","status_code":401,"error_type":"invalid_grant"}"#
    )
    let (store, tokenStore) = makeStore(token: "stored-token")
    await store.restore()
    XCTAssertEqual(store.state, .signedOut(.sessionExpired))
    XCTAssertNil(try tokenStore.read())
  }

  private static let invalidGrant =
    #"{"status":"ERROR","status_code":401,"error_type":"invalid_grant"}"#

  private func relaunchUnconfirmed(
    failing route: String = "GET /v2/oauth2/validate",
    signOutIntentStore: PutioSignOutIntentStore = PutioInMemorySignOutIntentStore()
  ) async -> (
    store: PutioSessionStore, sdk: PutioSDK, tokens: PutioInMemoryTokenStore,
    accounts: PutioInMemoryAccountSnapshotStore
  ) {
    stubSignedInRoutes()
    let tokens = PutioInMemoryTokenStore(token: "stored-token")
    let accounts = PutioInMemoryAccountSnapshotStore()
    let (online, _) = makeStore(tokenStore: tokens, accountSnapshotStore: accounts)
    await online.restore()
    fixtures.networkFailureRoutes = [route]
    let (store, sdk) = makeStore(
      tokenStore: tokens, signOutIntentStore: signOutIntentStore, accountSnapshotStore: accounts)
    await store.restore()
    return (store, sdk, tokens, accounts)
  }

  func testOfflineRestoreWithASavedAccountOpensItUnconfirmedAndKeepsTheCredential() async throws {
    let launch = await relaunchUnconfirmed()
    let saved = try XCTUnwrap(launch.accounts.read())
    XCTAssertEqual(saved.id, 1001)
    XCTAssertEqual(launch.store.state, .signedInUnconfirmed(saved))
    XCTAssertEqual(try launch.tokens.read(), "stored-token")
    XCTAssertEqual(launch.sdk.config.token, "stored-token")
    XCTAssertThrowsError(try launch.store.beginSignIn())
  }

  func testAnAccountCheckThatCannotReachPutioAtRestoreOpensTheSavedAccountUnconfirmed() async {
    let launch = await relaunchUnconfirmed(failing: "GET /v2/account/info")
    guard case .signedInUnconfirmed = launch.store.state else {
      return XCTFail("expected the saved account unconfirmed, got \(launch.store.state)")
    }
  }

  func testServerFailureBlocksCachedAccountOnRestoreAndRevalidationUntilRetry() async throws {
    for route in ["GET /v2/oauth2/validate", "GET /v2/account/info"] {
      let launch = await relaunchUnconfirmed()
      fixtures.networkFailureRoutes = []
      fixtures.fixtures[route] = (
        500, #"{"status":"ERROR","status_code":500,"error_type":"SERVER"}"#
      )
      await launch.store.revalidate()
      let (restored, sdk) = makeStore(
        tokenStore: launch.tokens, accountSnapshotStore: launch.accounts)
      await restored.restore()

      for (store, client) in [(launch.store, launch.sdk), (restored, sdk)] {
        guard case .signedOut(.restoreFailed(.sessionCheck, _)) = store.state else {
          return XCTFail("expected recovery after \(route)")
        }
        XCTAssertTrue(client.config.token.isEmpty)
        XCTAssertThrowsError(try store.beginSignIn())
      }
      XCTAssertEqual(try launch.tokens.read(), "stored-token")
      stubSignedInRoutes()
      await restored.restore()
      guard case .signedIn = restored.state else { return XCTFail("expected retry to sign in") }
    }
  }

  func testOfflineRestoreWithNoSavedAccountStillFailsTheSessionCheck() async {
    stubSignedInRoutes()
    fixtures.networkFailureRoutes = ["GET /v2/oauth2/validate"]
    let (store, _) = makeStore(
      tokenStore: PutioInMemoryTokenStore(token: "stored-token"),
      accountSnapshotStore: PutioInMemoryAccountSnapshotStore())
    await store.restore()
    XCTAssertEqual(store.state, Self.sessionCheckFailed)
  }

  func testRestoreWithNoSavedTokenRemovesTheSavedAccount() async {
    let launch = await relaunchUnconfirmed()
    XCTAssertNotNil(launch.accounts.read())

    let (store, _) = makeStore(
      tokenStore: PutioInMemoryTokenStore(), accountSnapshotStore: launch.accounts)
    await store.restore()

    XCTAssertEqual(store.state, .signedOut(nil))
    XCTAssertNil(launch.accounts.read(), "the saved account outlived its credential")
  }

  func testRevalidationConfirmsOncePutioAnswersAndStaysUnconfirmedUntilThen() async throws {
    let launch = await relaunchUnconfirmed()
    await launch.store.revalidate()
    guard case .signedInUnconfirmed = launch.store.state else {
      return XCTFail("an unreachable put.io must keep the shell, got \(launch.store.state)")
    }
    XCTAssertEqual(try launch.tokens.read(), "stored-token")

    fixtures.networkFailureRoutes = []
    fixtures.fixtures["GET /v2/account/info"] = (200, Self.accountInfo(rememberVideoTime: false))
    await launch.store.revalidate()
    guard case .signedIn(let account) = launch.store.state else {
      return XCTFail("expected signedIn, got \(launch.store.state)")
    }
    XCTAssertFalse(account.rememberVideoTime)
    XCTAssertEqual(launch.accounts.read(), account)
  }

  func testAccountRefreshRevalidatesAnUnconfirmedSession() async {
    let launch = await relaunchUnconfirmed()
    let stillOffline = await launch.store.refreshAccount()
    XCTAssertFalse(stillOffline)

    fixtures.networkFailureRoutes = []
    let refreshed = await launch.store.refreshAccount()
    XCTAssertTrue(refreshed)
    guard case .signedIn = launch.store.state else {
      return XCTFail("expected signedIn, got \(launch.store.state)")
    }
  }

  func testAStorageRefreshThatJoinsRevalidationStillLoadsTheAccountAfterTheMutation() async {
    let launch = await relaunchUnconfirmed()
    fixtures.networkFailureRoutes = []
    let route = "GET /v2/account/info"
    fixtures.gate(route)
    let requested = expectRequest(route)
    let revalidation = Task { await launch.store.revalidate() }
    await fulfillment(of: [requested], timeout: 5)

    let refresh = Task { await launch.store.refreshAccountAfterStorageMutation() }
    await Task.yield()
    fixtures.fixtures[route] = (200, Self.accountInfo(rememberVideoTime: true, trashSize: 7))
    let refetched = expectRequest(route)
    fixtures.release(route)
    await revalidation.value
    await fulfillment(of: [refetched], timeout: 5)
    fixtures.release(route)

    let refreshed = await refresh.value
    XCTAssertTrue(refreshed)
    XCTAssertFalse(launch.store.isAccountStorageStale)
    XCTAssertEqual(launch.store.state.account?.trashSizeBytes, 7)
  }

  func testARejectionDuringRevalidationExpiresTheSessionAndForgetsTheAccount() async {
    for rejection in [(200, Self.rejectedValidation), (401, Self.invalidGrant)] {
      let launch = await relaunchUnconfirmed()
      fixtures.networkFailureRoutes = []
      fixtures.fixtures["GET /v2/oauth2/validate"] = rejection
      await launch.store.revalidate()
      XCTAssertEqual(launch.store.state, .signedOut(.sessionExpired))
      XCTAssertNil(try launch.tokens.read())
      XCTAssertNil(launch.accounts.read())
    }
  }

  func testARejectedAccountCheckDuringRevalidationExpiresTheSession() async {
    let launch = await relaunchUnconfirmed()
    fixtures.networkFailureRoutes = []
    fixtures.fixtures["GET /v2/account/info"] = (401, Self.invalidGrant)
    await launch.store.revalidate()
    XCTAssertEqual(launch.store.state, .signedOut(.sessionExpired))
    XCTAssertNil(try launch.tokens.read())
  }

  func testSignOutFromAnUnconfirmedSessionNeverRestoresTheAccount() async throws {
    let intent = PutioInMemorySignOutIntentStore()
    let launch = await relaunchUnconfirmed(signOutIntentStore: intent)
    fixtures.networkFailureRoutes.insert("POST /v2/oauth/grants/logout")
    await launch.store.signOut()
    XCTAssertEqual(launch.store.state, .signedOut(.userSignedOut))
    XCTAssertTrue(intent.isPending)
    XCTAssertNil(launch.accounts.read())
    XCTAssertEqual(try launch.tokens.read(), "stored-token")

    let (relaunched, _) = makeStore(
      tokenStore: launch.tokens, signOutIntentStore: intent,
      accountSnapshotStore: launch.accounts)
    await relaunched.restore()
    XCTAssertEqual(relaunched.state, .signedOut(.userSignedOut))
  }

  func testANewSignInNeverOpensThePreviousAccountUnconfirmed() async throws {
    stubSignedInRoutes()
    let accounts = PutioInMemoryAccountSnapshotStore()
    let (previous, _) = makeStore(
      tokenStore: PutioInMemoryTokenStore(token: "stored-token"), accountSnapshotStore: accounts)
    await previous.restore()
    XCTAssertNotNil(accounts.read())

    fixtures.networkFailureRoutes = ["GET /v2/account/info"]
    let tokens = PutioInMemoryTokenStore(token: nil)
    let (store, _) = makeStore(tokenStore: tokens, accountSnapshotStore: accounts)
    let request = try store.beginSignIn()
    let oauthState = try XCTUnwrap(oauthState(from: request.url))
    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=fresh-token&state=\(oauthState)"))
    await store.completeSignIn(callbackURL: callback)

    XCTAssertEqual(store.state, Self.sessionCheckFailed)
    XCTAssertNil(accounts.read())
    XCTAssertEqual(try tokens.read(), "fresh-token")
  }

  func testDiscardingACredentialForgetsTheSavedAccount() async throws {
    stubSignedInRoutes()
    let accounts = PutioInMemoryAccountSnapshotStore()
    let failing = KeychainFailureTokenStore(token: "stored-token", failingReads: false)
    let (online, _) = makeStore(tokenStore: failing, accountSnapshotStore: accounts)
    await online.restore()
    XCTAssertNotNil(accounts.read())

    let unreadable = KeychainFailureTokenStore(token: "stored-token", failingReads: true)
    let (store, _) = makeStore(tokenStore: unreadable, accountSnapshotStore: accounts)
    await store.restore()
    XCTAssertEqual(store.state, Self.secureStorageFailed)
    store.discardUnrestoredCredential()
    XCTAssertEqual(store.state, .signedOut(nil))
    XCTAssertNil(accounts.read())
  }

  func testTheSavedAccountSurvivesItsStoreRoundTrip() throws {
    let suite = "putio.tests.account-snapshot.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = PutioUserDefaultsAccountSnapshotStore(defaults: defaults)
    XCTAssertNil(store.read())
    let account = PutioAccountSnapshot(
      id: 1001, username: "moviebuff", email: "tests@example.com", suggestNextVideo: false,
      rememberVideoTime: true, defaultSort: .dateAddedDescending, historyEnabled: false,
      trashEnabled: true,
      storage: PutioAccountSnapshot.Storage(availableBytes: 10, totalBytes: 30, usedBytes: 20),
      routeName: "nl", hideSubtitles: true, diagnosticsEnabled: false,
      avatarURL: URL(string: "https://example.com/a.png"), trashSizeBytes: 5, status: .inactive,
      isSubAccount: true, filesDeletionDate: Date(timeIntervalSince1970: 1_800_000_000))
    store.write(account)
    XCTAssertEqual(PutioUserDefaultsAccountSnapshotStore(defaults: defaults).read(), account)
    store.clear()
    XCTAssertNil(store.read())
  }

  func testAccountSnapshotSavedBeforeThePlayedThresholdStillRestores() throws {
    let suite = "putio.tests.account-snapshot.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let account = PutioAccountSnapshot(
      id: 1001, username: "moviebuff", email: "tests@example.com", suggestNextVideo: false,
      rememberVideoTime: true, defaultSort: nil, historyEnabled: false, trashEnabled: true,
      storage: PutioAccountSnapshot.Storage(availableBytes: 10, totalBytes: 30, usedBytes: 20),
      playedThresholdPercent: 80)
    var json = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any])
    XCTAssertNotNil(json.removeValue(forKey: "storedPlayedThresholdPercent"))
    defaults.set(
      try JSONSerialization.data(withJSONObject: json),
      forKey: PutioUserDefaultsAccountSnapshotStore.defaultKey)
    let restored = try XCTUnwrap(PutioUserDefaultsAccountSnapshotStore(defaults: defaults).read())
    XCTAssertEqual(restored.id, 1001)
    XCTAssertEqual(restored.playedThresholdPercent, PutioPlayedRule.defaultThresholdPercent)
  }

  private static let keychainUnavailable =
    PutioSignedOutReason.authenticationFailed("This device’s keychain is unavailable. Try again.")
  private static let secureStorageFailed = PutioSessionState.signedOut(
    .restoreFailed(.secureStorage, message: "This device’s keychain is unavailable. Try again."))
  private static let sessionCheckFailed = PutioSessionState.signedOut(
    .restoreFailed(
      .sessionCheck, message: "put.io is unreachable. Check your connection and try again."))

  func testUnreadableStoredTokenFailsRestoreAndKeepsItForRetry() async {
    stubSignedInRoutes()
    let tokenStore = KeychainFailureTokenStore(token: "stored-token", failingReads: true)
    let (store, sdk) = makeStore(tokenStore: tokenStore)

    await store.restore()

    XCTAssertEqual(store.state, Self.secureStorageFailed)
    XCTAssertEqual(tokenStore.storedToken(), "stored-token")
    XCTAssertTrue(sdk.config.token.isEmpty)
    XCTAssertTrue(fixtures.requests.isEmpty)

    tokenStore.allowReads()
    await store.restore()
    guard case .signedIn = store.state else {
      return XCTFail("a readable token must restore on retry, got \(store.state)")
    }
  }

  func testAnUnreadableKeychainRestoresWithoutATapOnceReadable() async {
    stubSignedInRoutes()
    let tokenStore = KeychainFailureTokenStore(token: "stored-token", failingReads: true)
    let (store, _) = makeStore(tokenStore: tokenStore)
    await store.restore()

    await store.retryUnreadableRestore()
    XCTAssertEqual(store.state, Self.secureStorageFailed)
    XCTAssertTrue(fixtures.requests.isEmpty)

    tokenStore.allowReads()
    await store.retryUnreadableRestore()
    guard case .signedIn = store.state else {
      return XCTFail("a readable keychain must restore on activation, got \(store.state)")
    }

    let requests = fixtures.requests.count
    await store.retryUnreadableRestore()
    XCTAssertEqual(fixtures.requests.count, requests)
  }

  func testAnUnreadableKeychainReportsItsStatusOnce() async {
    stubSignedInRoutes()
    let tokenStore = KeychainFailureTokenStore(token: "stored-token", failingReads: true)
    let (store, _) = makeStore(tokenStore: tokenStore)
    var sent: [PutioDiagnosticReport] = []
    store.reportFailure = { sent.append($0) }

    await store.restore()
    await store.retryUnreadableRestore()

    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(sent.first?.tags["telemetry_event"], "session_failure")
    XCTAssertEqual(sent.first?.tags["phase"], "restore")
    XCTAssertEqual(sent.first?.tags["cause"], "secure_storage")
    XCTAssertEqual(sent.first?.tags["keychain_status"], String(interactionNotAllowed))
  }

  func testAnUnlockThatActivatesTheSceneRestoresOnce() async {
    stubSignedInRoutes()
    let route = "GET /v2/oauth2/validate"
    let tokenStore = KeychainFailureTokenStore(token: "stored-token", failingReads: true)
    let (store, _) = makeStore(tokenStore: tokenStore)
    await store.restore()
    tokenStore.allowReads()
    fixtures.gate(route)
    let requested = expectRequest(route)
    requested.assertForOverFulfill = false

    let activation = Task { await store.retryUnreadableRestore() }
    await fulfillment(of: [requested], timeout: 5)
    let protectedData = Task { await store.retryUnreadableRestore() }
    try? await Task.sleep(for: .milliseconds(100))
    fixtures.release(route)
    await activation.value
    await protectedData.value

    guard case .signedIn = store.state else {
      return XCTFail("the unlock did not restore, got \(store.state)")
    }
    XCTAssertEqual(fixtures.requestCount(route: route), 1, "the unlock restored twice")
  }

  func testRestoreFailureBlocksFreshSignInUntilRetrySucceeds() async {
    stubSignedInRoutes()
    let tokenStore = KeychainFailureTokenStore(token: "stored-token", failingReads: true)
    let (store, sdk) = makeStore(tokenStore: tokenStore)
    await store.restore()
    let recoveryState = store.state

    do {
      _ = try store.beginSignIn()
      XCTFail("restore recovery must block a fresh OAuth flow")
    } catch {
      XCTAssertEqual(error as? PutioSessionOperationError, .signInUnavailable)
      store.failSignIn(error)
    }
    XCTAssertEqual(store.state, recoveryState)

    await store.signInWithDeviceCode()
    XCTAssertEqual(store.state, recoveryState)
    XCTAssertNil(store.deviceCodeSignIn)
    XCTAssertTrue(fixtures.requests.isEmpty)
    XCTAssertTrue(sdk.config.token.isEmpty)
    XCTAssertEqual(tokenStore.storedToken(), "stored-token")

    tokenStore.allowReads()
    await store.restore()
    guard case .signedIn = store.state else {
      return XCTFail("the retained credential must restore on retry, got \(store.state)")
    }
    XCTAssertEqual(sdk.config.token, "stored-token")
  }

  func testDiscardingACredentialTheSessionCheckFailedRemovesItWithoutRevoking() async throws {
    stubSignedInRoutes()
    fixtures.networkFailureRoutes = ["GET /v2/oauth2/validate"]
    let (store, tokenStore) = makeStore(token: "stored-token")
    await store.restore()
    XCTAssertEqual(store.state, Self.sessionCheckFailed)

    store.discardUnrestoredCredential()

    XCTAssertEqual(store.state, .signedOut(nil))
    XCTAssertNil(try tokenStore.read())
    XCTAssertEqual(fixtures.requestCount(route: "POST /v2/oauth/grants/logout"), 0)
  }

  func testChoosingToDiscardAnUnrestoredCredentialReturnsToSignIn() async throws {
    stubSignedInRoutes()
    let tokenStore = KeychainFailureTokenStore(token: "stored-token", failingReads: true)
    let (store, sdk) = makeStore(tokenStore: tokenStore)
    await store.restore()
    guard case .signedOut(.restoreFailed) = store.state else {
      return XCTFail("expected restoreFailed, got \(store.state)")
    }

    store.discardUnrestoredCredential()

    XCTAssertEqual(store.state, .signedOut(nil))
    XCTAssertNil(tokenStore.storedToken(), "the unreadable credential was kept")
    XCTAssertTrue(sdk.config.token.isEmpty)
    XCTAssertTrue(fixtures.requests.isEmpty)
    _ = try store.beginSignIn()
    XCTAssertEqual(store.state, .authenticating)
  }

  func testDiscardingAnUnrestoredCredentialThatCannotBeRemovedKeepsRestoreRecovery() async {
    stubSignedInRoutes()
    let tokenStore = KeychainFailureTokenStore(
      token: "stored-token", failingReads: true, failingClears: true)
    let (store, _) = makeStore(tokenStore: tokenStore)
    await store.restore()

    store.discardUnrestoredCredential()

    XCTAssertEqual(store.state, Self.secureStorageFailed)
    XCTAssertEqual(tokenStore.storedToken(), "stored-token")
    XCTAssertThrowsError(try store.beginSignIn())
  }

  func testDiscardingACredentialOutsideRestoreRecoveryDoesNothing() async {
    stubSignedInRoutes()
    let (store, tokenStore) = makeStore(token: "stored-token")
    await store.restore()
    guard case .signedIn = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }

    store.discardUnrestoredCredential()

    guard case .signedIn = store.state else {
      return XCTFail("a signed-in session was discarded, got \(store.state)")
    }
    XCTAssertEqual(try tokenStore.read(), "stored-token")
    store.expireSession()
    try? tokenStore.write("stored-token")
    store.discardUnrestoredCredential()
    XCTAssertEqual(store.state, .signedOut(.sessionExpired))
    XCTAssertEqual(try tokenStore.read(), "stored-token")
  }

  func testWebSignInRevokesTheGrantWhenTheTokenCannotBeSaved() async throws {
    stubSignedInRoutes()
    let tokenStore = KeychainFailureTokenStore(token: nil, failingWrites: true)
    let (store, sdk) = makeStore(tokenStore: tokenStore)

    let request = try store.beginSignIn()
    let oauthState = try XCTUnwrap(oauthState(from: request.url))
    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=fresh-token&state=\(oauthState)"))
    await store.completeSignIn(callbackURL: callback)

    XCTAssertEqual(store.state, .signedOut(Self.keychainUnavailable))
    XCTAssertTrue(sdk.config.token.isEmpty)
    XCTAssertNil(tokenStore.storedToken())
    assertOnlyRevocationSent(token: "fresh-token")
  }

  func testDeviceCodeSignInRevokesTheGrantWhenTheTokenCannotBeSaved() async throws {
    stubSignedInRoutes()
    stubDeviceCodeIssue(["SAVE1"])
    fixtures.fixtures["GET /v2/oauth2/oob/code/SAVE1"] = (200, Self.approvedCode)
    let tokenStore = KeychainFailureTokenStore(token: nil, failingWrites: true)
    let (store, sdk) = makeStore(tokenStore: tokenStore)

    await store.signInWithDeviceCode()

    XCTAssertEqual(store.state, .signedOut(Self.keychainUnavailable))
    XCTAssertNil(store.deviceCodeSignIn)
    XCTAssertTrue(sdk.config.token.isEmpty)
    assertOnlyRevocationSent(token: "device-token")
  }

  private func assertOnlyRevocationSent(
    token: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let authorized = fixtures.requests.filter {
      $0.value(forHTTPHeaderField: "Authorization") == "token \(token)"
    }
    XCTAssertEqual(
      authorized.map { "\($0.httpMethod ?? "GET") \($0.url?.path ?? "")" },
      ["POST /v2/oauth/grants/logout"], file: file, line: line)
  }

  func testExpiredCredentialThatCouldNotBeRemovedIsRemovedByTheNextRestore() async {
    stubSignedInRoutes()
    let tokenStore = FailingClearTokenStore()
    let (store, _) = makeStore(tokenStore: tokenStore)
    await store.restore()

    store.expireSession()
    XCTAssertEqual(store.state, .signedOut(.sessionExpired))
    XCTAssertEqual(try tokenStore.read(), "stored-token")

    tokenStore.allowClear()
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.rejectedValidation)
    let (relaunched, _) = makeStore(tokenStore: tokenStore)
    await relaunched.restore()
    XCTAssertEqual(relaunched.state, .signedOut(.sessionExpired))
    XCTAssertNil(try tokenStore.read())
  }

  func testSignInFlowStoresTokenAndBootstrapsAccount() async throws {
    stubSignedInRoutes()
    let (store, tokenStore) = makeStore(token: nil)

    let request = try store.beginSignIn()
    XCTAssertEqual(store.state, .authenticating)
    let oauthState = try XCTUnwrap(oauthState(from: request.url))

    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=fresh-token&state=\(oauthState)")
    )
    await store.completeSignIn(callbackURL: callback)

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(account.username, "moviebuff")
    XCTAssertEqual(account.email, "tests@example.com")
    XCTAssertEqual(try tokenStore.read(), "fresh-token")
  }

  func testRestoreDoesNotSupersedeSignInStartedBeforeRestore() async throws {
    stubSignedInRoutes()
    let (store, tokenStore) = makeStore(token: nil)

    let request = try store.beginSignIn()
    await store.restore()
    XCTAssertEqual(store.state, .authenticating)

    let oauthState = try XCTUnwrap(oauthState(from: request.url))
    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=fresh-token&state=\(oauthState)")
    )
    await store.completeSignIn(callbackURL: callback)

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(account.username, "moviebuff")
    XCTAssertEqual(try tokenStore.read(), "fresh-token")
  }

  func testSignInBootstrapFailureKeepsTheSavedGrantForRestore() async throws {
    stubSignedInRoutes()
    fixtures.networkFailureRoutes = ["GET /v2/account/info"]
    let (store, tokenStore) = makeStore(token: nil)

    let request = try store.beginSignIn()
    let oauthState = try XCTUnwrap(oauthState(from: request.url))
    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=fresh-token&state=\(oauthState)")
    )
    await store.completeSignIn(callbackURL: callback)

    // A fresh sign-in would overwrite the saved grant and leave it live on put.io.
    XCTAssertEqual(store.state, Self.sessionCheckFailed)
    XCTAssertEqual(try tokenStore.read(), "fresh-token")
    XCTAssertThrowsError(try store.beginSignIn()) { error in
      XCTAssertEqual(error as? PutioSessionOperationError, .signInUnavailable)
    }

    fixtures.networkFailureRoutes = []
    await store.restore()
    guard case .signedIn = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(try tokenStore.read(), "fresh-token")
  }

  func testDuplicateSignInFailureKeepsFirstFlowActive() async throws {
    stubSignedInRoutes()
    let (store, tokenStore) = makeStore(token: nil)

    let firstRequest = try store.beginSignIn()
    do {
      _ = try store.beginSignIn()
      XCTFail("expected the overlapping sign-in to be rejected")
    } catch {
      XCTAssertEqual(error as? PutioSessionOperationError, .signInUnavailable)
      store.failSignIn(error)
    }
    XCTAssertEqual(store.state, .authenticating)

    let oauthState = try XCTUnwrap(oauthState(from: firstRequest.url))
    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=fresh-token&state=\(oauthState)")
    )
    await store.completeSignIn(callbackURL: callback)

    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(account.username, "moviebuff")
    XCTAssertEqual(try tokenStore.read(), "fresh-token")
  }

  func testSignInRejectsMismatchedState() async throws {
    stubSignedInRoutes()
    let (store, tokenStore) = makeStore(token: nil)

    _ = try store.beginSignIn()
    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=fresh-token&state=forged-state")
    )
    await store.completeSignIn(callbackURL: callback)

    guard case .signedOut(.authenticationFailed) = store.state else {
      return XCTFail("expected authenticationFailed, got \(store.state)")
    }
    XCTAssertNil(try tokenStore.read())
  }

  func testSupportIdentityComesFromThePlatformHashAndEndsWithTheSession() async throws {
    stubSignedInRoutes()
    let (unasked, _) = makeStore(
      tokenStore: PutioInMemoryTokenStore(token: "stored-token"))
    await unasked.restore()
    XCTAssertNil(unasked.supportIdentity, "a runtime that did not ask must not log anyone in")
    let unaskedQuery = fixtures.requests.last?.url?.query ?? ""
    XCTAssertFalse(unaskedQuery.contains("intercom"), unaskedQuery)
    XCTAssertFalse(unaskedQuery.contains("download_token"), unaskedQuery)

    let (store, _) = makeStore(
      tokenStore: PutioInMemoryTokenStore(token: "stored-token"), supportIdentityPlatform: "ios")
    await store.restore()
    let query = try XCTUnwrap(fixtures.requests.last?.url?.query)
    XCTAssertTrue(query.contains("intercom=1") && query.contains("platform=ios"), query)
    XCTAssertFalse(query.contains("download_token"), query)
    XCTAssertEqual(store.supportIdentity, PutioSupportIdentity(userID: "1001", userHash: "hash"))
    XCTAssertFalse(String(reflecting: store.supportIdentity).contains("\"hash\""))

    await store.signOut()
    XCTAssertNil(store.supportIdentity)
  }

  func testRemovalSurvivesInterruptionAndOfflineRetryWithoutTouchingTheNextGrant() async throws {
    stubSignedInRoutes()
    let tokens = PutioInMemoryTokenStore(token: "first")
    let intent = PutioInMemorySignOutIntentStore()
    let (first, _) = makeStore(tokenStore: tokens, signOutIntentStore: intent)
    await first.restore()
    var owners: [Int] = []
    first.removeDownloads = { id in
      XCTAssertEqual(try tokens.removalAccountID(), id)
      owners.append(id)
      throw CancellationError()
    }
    try await first.signOutRemovingDownloads(
      accountID: 1001, generation: first.authenticationGeneration
    ) {
      XCTAssertEqual(try? tokens.removalAccountID(), 1001)
    }
    XCTAssertEqual(first.state, .signedOut(.userSignedOut))
    XCTAssertThrowsError(try first.beginSignIn())
    XCTAssertEqual(fixtures.requestCount(route: "POST /v2/oauth/grants/logout"), 0)
    fixtures.networkFailureRoutes = ["POST /v2/oauth/grants/logout", "GET /v2/oauth2/validate"]

    let (offline, _) = makeStore(tokenStore: tokens, signOutIntentStore: intent)
    offline.removeDownloads = { owners.append($0) }
    await offline.restore()
    XCTAssertEqual(offline.state, .signedOut(.userSignedOut))
    XCTAssertEqual(owners, [1001, 1001])
    XCTAssertNil(try tokens.removalAccountID())
    XCTAssertTrue(try tokens.readSignOutPending())

    let (retry, _) = makeStore(tokenStore: tokens, signOutIntentStore: intent)
    retry.removeDownloads = { _ in XCTFail("finished removal replayed") }
    await retry.restore()
    XCTAssertEqual(retry.state, .signedOut(.userSignedOut))
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/validate"), 1)

    fixtures.networkFailureRoutes = []
    fixtures.fixtures["GET /v2/account/info"] = (
      200, Self.accountInfo(rememberVideoTime: true).replacingOccurrences(of: "1001", with: "2002")
    )
    let request = try retry.beginSignIn()
    let state = try XCTUnwrap(oauthState(from: request.url))
    let callback = try XCTUnwrap(URL(string: "putio://auth#access_token=next&state=\(state)"))
    await retry.completeSignIn(callbackURL: callback)
    XCTAssertEqual(retry.state.account?.id, 2002)
    XCTAssertEqual(try tokens.read(), "next")
    XCTAssertFalse(intent.isPending)
    XCTAssertFalse(try tokens.readSignOutPending())
  }

  func testFailedRemovalMarkAndStaleConfirmationLeaveDownloadsAndSessionAlone() async throws {
    stubSignedInRoutes()
    let tokens = KeychainFailureTokenStore(token: "first", failingWrites: true)
    let (store, _) = makeStore(tokenStore: tokens)
    await store.restore()
    store.removeDownloads = { _ in XCTFail("unrecorded deletion") }
    let generation = store.authenticationGeneration
    for (id, expected) in [(1001, generation), (2002, generation), (1001, generation + 1)] {
      do {
        try await store.signOutRemovingDownloads(accountID: id, generation: expected) {
          XCTFail("stopped the queue before recording")
        }
        XCTFail("accepted an invalid or unsaved removal")
      } catch {
        XCTAssertEqual(store.state.account?.id, 1001)
        XCTAssertEqual(store.authenticationGeneration, generation)
        XCTAssertFalse(try tokens.readSignOutPending())
      }
    }
    XCTAssertEqual(fixtures.requestCount(route: "POST /v2/oauth/grants/logout"), 0)
  }

  func testOnlyTheMarkedGrantCanResumeRemovalEvenWithoutDefaults() async throws {
    stubSignedInRoutes()
    let tokens = PutioInMemoryTokenStore(token: "first")
    try tokens.markRemoval(accountID: 1001, token: "first")
    let intent = PutioInMemorySignOutIntentStore()
    let (recovered, _) = makeStore(tokenStore: tokens, signOutIntentStore: intent)
    recovered.removeDownloads = { id in
      XCTAssertEqual(id, 1001)
      throw CocoaError(.fileWriteNoPermission)
    }
    await recovered.restore()
    XCTAssertEqual(recovered.state, .signedOut(.userSignedOut))
    XCTAssertEqual(try tokens.removalAccountID(), 1001)
    XCTAssertTrue(fixtures.requests.isEmpty)
    XCTAssertTrue(recovered.needsRemovalRetry)
    recovered.removeDownloads = { id in XCTAssertEqual(id, 1001) }
    await recovered.restore()
    XCTAssertFalse(recovered.needsRemovalRetry)
    XCTAssertNil(try tokens.removalAccountID())
    try tokens.write("first")
    try tokens.markRemoval(accountID: 1001, token: "first")
    try tokens.write("replacement")
    let (next, _) = makeStore(tokenStore: tokens, signOutIntentStore: intent)
    next.removeDownloads = { _ in XCTFail("deleted the replacement's downloads") }
    await next.restore()
    XCTAssertTrue(next.state.isConfirmed)
    XCTAssertEqual(try tokens.read(), "replacement")
  }

  func testSignOutClearsSessionState() async {
    stubSignedInRoutes()
    let (store, tokenStore) = makeStore(token: "stored-token")
    await store.restore()

    await store.signOut()

    XCTAssertEqual(store.state, .signedOut(.userSignedOut))
    XCTAssertNil(try tokenStore.read())
  }

  func testSignOutPersistsItsIntentBeforeCleanupStarts() async {
    stubSignedInRoutes()
    let intent = PutioInMemorySignOutIntentStore()
    let (store, _) = makeStore(
      tokenStore: PutioInMemoryTokenStore(token: "stored-token"), signOutIntentStore: intent)
    await store.restore()
    let route = "POST /v2/oauth/grants/logout"
    fixtures.gate(route)
    let requested = expectRequest(route)

    let signOut = Task { await store.signOut() }
    await fulfillment(of: [requested], timeout: 5)
    XCTAssertTrue(intent.isPending)
    XCTAssertEqual(store.state, .signingOut)

    fixtures.release(route)
    await signOut.value
    XCTAssertFalse(intent.isPending)
    XCTAssertFalse(store.isSignOutCleanupPending)
  }

  func testFailedRevocationLandsSignedOutAndKeepsTheCredentialForTheNextLaunch() async throws {
    stubSignedInRoutes()
    let tokenStore = PutioInMemoryTokenStore(token: "stored-token")
    let intent = PutioInMemorySignOutIntentStore()
    let (store, sdk) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    await store.restore()
    fixtures.networkFailureRoutes = ["POST /v2/oauth/grants/logout"]

    await store.signOut()

    XCTAssertEqual(store.state, .signedOut(.userSignedOut))
    XCTAssertTrue(store.isSignOutCleanupPending)
    XCTAssertTrue(intent.isPending)
    XCTAssertEqual(try tokenStore.read(), "stored-token")
    XCTAssertTrue(sdk.config.token.isEmpty)

    fixtures.networkFailureRoutes = []
    let (relaunched, relaunchedSDK) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    XCTAssertTrue(relaunched.isSignOutCleanupPending)
    await relaunched.restore()

    XCTAssertEqual(relaunched.state, .signedOut(.userSignedOut))
    XCTAssertFalse(relaunched.isSignOutCleanupPending)
    XCTAssertFalse(intent.isPending)
    XCTAssertNil(try tokenStore.read())
    XCTAssertTrue(relaunchedSDK.config.token.isEmpty)
    XCTAssertEqual(
      fixtures.requests.last?.value(forHTTPHeaderField: "Authorization"), "token stored-token")
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/validate"), 1)
  }

  func testSignOutCountsOnlyATokenRejectionAsRevoked() async throws {
    let cases: [(String, Bool)] = [
      (#""error_type":"invalid_grant","#, true), (#""error_type":"invalid_token","#, true),
      (#""error_type":"FORBIDDEN","#, false), ("", false),
    ]
    for (errorType, revoked) in cases {
      stubSignedInRoutes()
      let tokenStore = PutioInMemoryTokenStore(token: "stored-token")
      let intent = PutioInMemorySignOutIntentStore()
      let (store, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
      await store.restore()
      fixtures.fixtures["POST /v2/oauth/grants/logout"] = (
        403, #"{"status":"ERROR",\#(errorType)"status_code":403}"#
      )

      await store.signOut()

      XCTAssertEqual(store.state, .signedOut(.userSignedOut))
      XCTAssertEqual(intent.isPending, !revoked, errorType)
      XCTAssertEqual(try tokenStore.read(), revoked ? nil : "stored-token", errorType)
    }
  }

  func testAnOfflineSignOutReportsItsRevocationOnceAcrossRelaunches() async throws {
    stubSignedInRoutes()
    let tokenStore = PutioInMemoryTokenStore(token: "stored-token")
    let intent = PutioInMemorySignOutIntentStore()
    let (store, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    var sent: [PutioDiagnosticReport] = []
    store.reportFailure = { sent.append($0) }
    await store.restore()
    fixtures.networkFailureRoutes = ["POST /v2/oauth/grants/logout"]

    await store.signOut()
    for _ in 0..<2 {
      let (relaunched, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
      relaunched.reportFailure = { sent.append($0) }
      await relaunched.restore()
      XCTAssertTrue(intent.isPending)
    }

    XCTAssertEqual(fixtures.requestCount(route: "POST /v2/oauth/grants/logout"), 3)
    XCTAssertEqual(sent.map { $0.tags["phase"] }, ["sign_out"], "each launch reported again")
    XCTAssertEqual(sent.first?.tags["cause"], "network")
  }

  func testAPendingSignOutReportsAnUnreadableCredential() async {
    let tokenStore = KeychainFailureTokenStore(token: "stored-token", failingReads: true)
    let intent = PutioInMemorySignOutIntentStore(pending: true)
    let (store, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    var sent: [PutioDiagnosticReport] = []
    store.reportFailure = { sent.append($0) }

    await store.restore()

    XCTAssertEqual(store.state, .signedOut(.userSignedOut))
    XCTAssertTrue(intent.isPending)
    XCTAssertEqual(sent.map { $0.tags["phase"] }, ["sign_out"])
    XCTAssertEqual(sent.first?.tags["cause"], "secure_storage")
  }

  func testFailedRemovalAndRevocationNeverRestoreTheSessionOnRelaunch() async throws {
    stubSignedInRoutes()
    let tokenStore = FailingClearTokenStore()
    let intent = PutioInMemorySignOutIntentStore()
    let (store, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    await store.restore()
    fixtures.networkFailureRoutes = ["POST /v2/oauth/grants/logout"]
    await store.signOut()
    XCTAssertEqual(store.state, .signedOut(.userSignedOut))

    let (relaunched, relaunchedSDK) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    await relaunched.restore()

    XCTAssertEqual(relaunched.state, .signedOut(.userSignedOut))
    XCTAssertTrue(relaunched.isSignOutCleanupPending)
    XCTAssertTrue(relaunchedSDK.config.token.isEmpty)
    XCTAssertEqual(try tokenStore.read(), "stored-token")
    XCTAssertEqual(
      fixtures.requestCount(route: "GET /v2/oauth2/validate"), 1,
      "a pending sign-out must not validate the saved credential")
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/account/info"), 1)

    fixtures.networkFailureRoutes = []
    let (stillFailing, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    await stillFailing.restore()
    XCTAssertEqual(stillFailing.state, .signedOut(.userSignedOut))
    XCTAssertTrue(intent.isPending, "the credential is still saved, so cleanup is not done")

    tokenStore.allowClear()
    let (cleaned, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    await cleaned.restore()
    XCTAssertEqual(cleaned.state, .signedOut(.userSignedOut))
    XCTAssertFalse(intent.isPending)
    XCTAssertNil(try tokenStore.read())

    let (afterCleanup, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    await afterCleanup.restore()
    XCTAssertEqual(afterCleanup.state, .signedOut(nil))
  }

  func testFailedRemovalAfterRevocationRetriesAtTheNextLaunch() async throws {
    stubSignedInRoutes()
    let tokenStore = FailingClearTokenStore()
    let intent = PutioInMemorySignOutIntentStore()
    let (store, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    await store.restore()

    await store.signOut()

    XCTAssertEqual(store.state, .signedOut(.userSignedOut))
    XCTAssertTrue(intent.isPending)
    XCTAssertEqual(try tokenStore.read(), "stored-token")

    tokenStore.allowClear()
    fixtures.fixtures["POST /v2/oauth/grants/logout"] =
      (401, #"{"status":"ERROR","error_type":"invalid_grant"}"#)
    let (relaunched, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    await relaunched.restore()
    XCTAssertEqual(relaunched.state, .signedOut(.userSignedOut))
    XCTAssertFalse(intent.isPending)
    XCTAssertNil(try tokenStore.read())
  }

  func testReinstallAfterAFailedSignOutRemovesTheSurvivingCredentialInsteadOfRestoringIt()
    async throws
  {
    stubSignedInRoutes()
    let tokenStore = PutioInMemoryTokenStore(token: "stored-token")
    let (store, _) = makeStore(
      tokenStore: tokenStore, signOutIntentStore: PutioInMemorySignOutIntentStore())
    await store.restore()
    fixtures.networkFailureRoutes = ["POST /v2/oauth/grants/logout"]
    await store.signOut()
    XCTAssertEqual(try tokenStore.read(), "stored-token")

    fixtures.networkFailureRoutes = []
    let wipedDefaults = PutioInMemorySignOutIntentStore()
    let (reinstalled, reinstalledSDK) = makeStore(
      tokenStore: tokenStore, signOutIntentStore: wipedDefaults)
    await reinstalled.restore()

    XCTAssertEqual(reinstalled.state, .signedOut(.userSignedOut))
    XCTAssertFalse(reinstalled.isSignOutCleanupPending)
    XCTAssertNil(try tokenStore.read())
    XCTAssertTrue(reinstalledSDK.config.token.isEmpty)
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/validate"), 1)
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/account/info"), 1)
  }

  func testReinstallWithASavedCredentialAndNoPendingSignOutRestoresTheSession() async throws {
    stubSignedInRoutes()
    let tokenStore = PutioInMemoryTokenStore(token: "stored-token")
    let (store, _) = makeStore(
      tokenStore: tokenStore, signOutIntentStore: PutioInMemorySignOutIntentStore())
    await store.restore()
    guard case .signedIn = store.state else { return XCTFail("expected a restored account") }

    let (reinstalled, _) = makeStore(
      tokenStore: tokenStore, signOutIntentStore: PutioInMemorySignOutIntentStore())
    await reinstalled.restore()

    guard case .signedIn = reinstalled.state else {
      return XCTFail("expected the saved credential to restore")
    }
    XCTAssertEqual(try tokenStore.read(), "stored-token")
  }

  func testUnreadableCredentialKeepsAPendingSignOutQuiet() async {
    let tokenStore = KeychainFailureTokenStore(token: "stored-token", failingReads: true)
    let intent = PutioInMemorySignOutIntentStore(pending: true)
    let (store, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)

    await store.restore()

    XCTAssertEqual(store.state, .signedOut(.userSignedOut))
    XCTAssertTrue(intent.isPending)
    XCTAssertEqual(tokenStore.storedToken(), "stored-token")
    XCTAssertTrue(fixtures.requests.isEmpty)
  }

  func testSignInWhileASignOutIsPendingReplacesTheCredentialAndEndsTheCleanup() async throws {
    stubSignedInRoutes()
    let tokenStore = PutioInMemoryTokenStore(token: "stored-token")
    let intent = PutioInMemorySignOutIntentStore()
    let (store, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)
    await store.restore()
    fixtures.networkFailureRoutes = ["POST /v2/oauth/grants/logout"]
    await store.signOut()
    XCTAssertTrue(intent.isPending)

    let request = try store.beginSignIn()
    let oauthState = try XCTUnwrap(oauthState(from: request.url))
    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=fresh-token&state=\(oauthState)"))
    await store.completeSignIn(callbackURL: callback)

    guard case .signedIn = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertFalse(intent.isPending)
    XCTAssertFalse(store.isSignOutCleanupPending)
    XCTAssertEqual(try tokenStore.read(), "fresh-token")
  }

  func testUnsavedSignInKeepsTheSignOutPending() async throws {
    stubSignedInRoutes()
    let tokenStore = KeychainFailureTokenStore(token: "stored-token", failingWrites: true)
    let intent = PutioInMemorySignOutIntentStore(pending: true)
    let (store, _) = makeStore(tokenStore: tokenStore, signOutIntentStore: intent)

    let request = try store.beginSignIn()
    let oauthState = try XCTUnwrap(oauthState(from: request.url))
    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=fresh-token&state=\(oauthState)"))
    await store.completeSignIn(callbackURL: callback)

    XCTAssertEqual(store.state, .signedOut(Self.keychainUnavailable))
    XCTAssertTrue(intent.isPending)
    XCTAssertEqual(tokenStore.storedToken(), "stored-token")
  }

  func testAccountRefreshRejectionSeenByACancelledTaskStillExpiresTheSession() async {
    stubSignedInRoutes()
    let tokenStore = PutioInMemoryTokenStore(token: "stored-token")
    let (store, sdk) = makeStore(tokenStore: tokenStore)
    await store.restore()
    let route = "GET /v2/account/info"
    fixtures.fixtures[route] = (401, #"{"status":"ERROR","error_type":"invalid_grant"}"#)
    fixtures.gate(route)
    let requested = expectRequest(route)
    let rejected = SDKFailureSignal()
    sdk.delegate = rejected
    let refresh = Task { await store.refreshAccount() }
    await fulfillment(of: [requested], timeout: 5)

    // Holding the main actor until the SDK has the 401 makes the store
    // resume with both the rejection and the cancellation.
    fixtures.release(route)
    let sawRejection = rejected.wait(seconds: 5)
    refresh.cancel()
    XCTAssertTrue(sawRejection, "the SDK never reported the 401")

    let refreshed = await refresh.value
    XCTAssertFalse(refreshed)
    XCTAssertEqual(store.state, .signedOut(.sessionExpired))
    XCTAssertNil(try tokenStore.read())
  }

  func testStrayCallbackWhileSignedInIsIgnored() async throws {
    stubSignedInRoutes()
    let (store, tokenStore) = makeStore(token: "stored-token")
    await store.restore()
    guard case .signedIn = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }

    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=stray-token&state=stray-state")
    )
    await store.completeSignIn(callbackURL: callback)

    guard case .signedIn = store.state else {
      return XCTFail("stray callback must not disturb a signed-in session")
    }
    XCTAssertEqual(try tokenStore.read(), "stored-token")
  }

  func testStrayCallbackAfterCancelIsIgnored() async throws {
    let (store, _) = makeStore(token: nil)
    _ = try store.beginSignIn()
    store.cancelSignIn()
    XCTAssertEqual(store.state, .signedOut(nil))

    let callback = try XCTUnwrap(
      URL(string: "putio://auth#access_token=stray-token&state=stray-state")
    )
    await store.completeSignIn(callbackURL: callback)

    XCTAssertEqual(store.state, .signedOut(nil))
  }

  // MARK: - Device code

  private static let pendingCode = #"{"oauth_token": null}"#
  private static let expiredCode =
    #"{"status":"ERROR","status_code":404,"error_type":"code_not_found"}"#
  private static let approvedCode = #"{"oauth_token": "device-token"}"#

  private func stubDeviceCodeIssue(_ codes: [String]) {
    fixtures.sequences["GET /v2/oauth2/oob/code"] = codes.map {
      (200, #"{"code": "\#($0)", "qr_code_url": null}"#)
    }
  }

  private static let rateLimited =
    #"{"status":"ERROR","status_code":429,"error_type":"RATE_LIMITED"}"#

  private func expectRequest(_ route: String) -> XCTestExpectation {
    let requested = expectation(description: "\(route) requested")
    fixtures.onRequest(route) { requested.fulfill() }
    return requested
  }

  private func waitForDeviceCodeRequest(
    _ requested: XCTestExpectation,
    store: PutioSessionStore,
    task: Task<Void, Never>,
    route: String,
    timeout: TimeInterval = 5
  ) async -> XCTWaiter.Result {
    let result = await XCTWaiter.fulfillment(of: [requested], timeout: timeout)
    if result != .completed {
      store.cancelSignIn()
      task.cancel()
      fixtures.release(route)
      await task.value
    }
    return result
  }

  func testDeviceCodeRequestTimeoutCancelsSignInBeforePollingStarts() async {
    stubDeviceCodeIssue(["STALL"])
    let issue = "GET /v2/oauth2/oob/code"
    fixtures.gate(issue)
    defer { fixtures.release(issue) }
    let issued = expectRequest(issue)
    let poll = "GET /v2/oauth2/oob/code/STALL"
    fixtures.gate(poll)
    let polled = expectRequest(poll)
    let (store, tokenStore) = makeStore(token: nil)
    let signIn = Task { await store.signInWithDeviceCode() }
    await fulfillment(of: [issued], timeout: 5)

    let result = await waitForDeviceCodeRequest(
      polled, store: store, task: signIn, route: poll, timeout: 0.01)

    XCTAssertEqual(result, .timedOut)
    XCTAssertTrue(signIn.isCancelled)
    XCTAssertEqual(store.state, .signedOut(nil))
    XCTAssertNil(store.deviceCodeSignIn)
    XCTAssertNil(try tokenStore.read())
    XCTAssertEqual(fixtures.requestCount(route: poll), 0)
  }

  func testDeviceCodeSignInShowsTheCodeThenSignsInAfterApproval() async throws {
    stubSignedInRoutes()
    stubDeviceCodeIssue(["ABCD1"])
    // The held poll stands in for pending ones; the SDK owns re-polling and its
    // minimum one-second interval.
    let poll = "GET /v2/oauth2/oob/code/ABCD1"
    fixtures.fixtures[poll] = (200, Self.approvedCode)
    fixtures.gate(poll)
    let polled = expectRequest(poll)
    let (store, tokenStore) = makeStore(token: nil)
    let signIn = Task { await store.signInWithDeviceCode() }
    let result = await waitForDeviceCodeRequest(
      polled, store: store, task: signIn, route: poll)
    XCTAssertEqual(result, .completed)
    guard result == .completed else { return }
    XCTAssertEqual(store.deviceCodeSignIn, .awaitingApproval(PutioDeviceCode(code: "ABCD1")))
    XCTAssertEqual(store.state, .authenticating)
    fixtures.release(poll)
    await signIn.value
    guard case .signedIn(let account) = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(account.username, "moviebuff")
    XCTAssertNil(store.deviceCodeSignIn)
    XCTAssertEqual(try tokenStore.read(), "device-token")
    XCTAssertEqual(fixtures.requestCount(route: poll), 1)
    let accountRequest = try XCTUnwrap(
      fixtures.requests.last { $0.url?.path == "/v2/account/info" })
    XCTAssertEqual(accountRequest.value(forHTTPHeaderField: "Authorization"), "token device-token")
  }

  func testRejectedDeviceGrantNeverLoadsTheAccount() async throws {
    stubSignedInRoutes()
    stubDeviceCodeIssue(["DENY1"])
    fixtures.fixtures["GET /v2/oauth2/oob/code/DENY1"] = (200, Self.approvedCode)
    fixtures.fixtures["GET /v2/oauth2/validate"] = (200, Self.rejectedValidation)
    let (store, tokens) = makeStore(token: nil)

    await store.signInWithDeviceCode()

    XCTAssertEqual(store.state, .signedOut(.sessionExpired))
    XCTAssertNil(store.deviceCodeSignIn)
    XCTAssertNil(try tokens.read())
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/account/info"), 0)
  }

  func testOfflineDeviceValidationRetriesTheSavedGrantWithoutAnotherCode() async throws {
    stubSignedInRoutes()
    stubDeviceCodeIssue(["KEEP1"])
    fixtures.fixtures["GET /v2/oauth2/oob/code/KEEP1"] = (200, Self.approvedCode)
    fixtures.networkFailureRoutes = ["GET /v2/oauth2/validate"]
    let (store, tokens) = makeStore(token: nil)

    await store.signInWithDeviceCode()

    XCTAssertEqual(store.state, Self.sessionCheckFailed)
    XCTAssertNil(store.deviceCodeSignIn)
    XCTAssertEqual(try tokens.read(), "device-token")
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/account/info"), 0)
    fixtures.networkFailureRoutes = []
    await store.restore()
    guard case .signedIn = store.state else { return XCTFail("expected saved grant to work") }
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/oob/code"), 1)
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/validate"), 2)
  }

  func testAnApprovedCodeStaysOnScreenWhileTheAccountLoads() async throws {
    stubSignedInRoutes()
    stubDeviceCodeIssue(["SIGN1"])
    fixtures.fixtures["GET /v2/oauth2/oob/code/SIGN1"] = (200, Self.approvedCode)
    let account = "GET /v2/account/info"
    fixtures.gate(account)
    defer { fixtures.release(account) }
    let (store, tokens) = makeStore(token: nil)
    let signIn = Task { await store.signInWithDeviceCode() }

    try await waitUntil { self.fixtures.requestCount(route: account) == 1 }
    XCTAssertEqual(try tokens.read(), "device-token")
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/validate"), 1)
    XCTAssertEqual(store.state, .authenticating)
    XCTAssertEqual(store.deviceCodeSignIn, .signingIn(PutioDeviceCode(code: "SIGN1")))
    await store.signInWithDeviceCode()
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/oob/code"), 1)

    fixtures.release(account)
    await signIn.value
    guard case .signedIn = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertNil(store.deviceCodeSignIn)
  }

  func testAnUnreachablePollKeepsTheCodeOfflineAndSignsInOncePutioAnswers() async throws {
    stubSignedInRoutes()
    stubDeviceCodeIssue(["NET01"])
    let poll = "GET /v2/oauth2/oob/code/NET01"
    fixtures.fixtures[poll] = (200, Self.approvedCode)
    fixtures.networkFailureRoutes = [poll]
    let tokenStore = PutioInMemoryTokenStore(token: nil)
    let clock = ManualSessionClock()
    let store = makeStore(
      tokenStore: tokenStore, deviceCodePollInterval: .seconds(1), clock: clock
    ).0
    let signIn = Task { await store.signInWithDeviceCode() }
    defer { signIn.cancel() }

    try await waitUntil {
      store.deviceCodeSignIn?.deviceCode?.isOffline == true && clock.sleeperCount == 1
    }
    clock.advance(by: .seconds(1))
    try await waitUntil {
      self.fixtures.requestCount(route: poll) >= 2 && clock.sleeperCount == 1
    }
    XCTAssertEqual(store.state, .authenticating)
    XCTAssertEqual(store.deviceCodeSignIn?.deviceCode?.code, "NET01")

    fixtures.networkFailureRoutes = []
    clock.advance(by: .seconds(1))
    await signIn.value
    guard case .signedIn = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(try tokenStore.read(), "device-token")
  }

  func testAPendingPollAfterAnOutageClearsOfflineAndExpiryStillEndsTheCode() async throws {
    stubDeviceCodeIssue(["NET02"])
    let poll = "GET /v2/oauth2/oob/code/NET02"
    fixtures.fixtures[poll] = (200, Self.pendingCode)
    fixtures.networkFailureRoutes = [poll]
    let clock = ManualSessionClock()
    let store = makeStore(
      tokenStore: PutioInMemoryTokenStore(token: nil), deviceCodePollInterval: .seconds(1),
      clock: clock
    ).0
    let signIn = Task { await store.signInWithDeviceCode() }
    defer { signIn.cancel() }

    try await waitUntil {
      store.deviceCodeSignIn?.deviceCode?.isOffline == true && clock.sleeperCount == 1
    }
    fixtures.networkFailureRoutes = []
    clock.advance(by: .seconds(1))
    try await waitUntil { store.deviceCodeSignIn?.deviceCode?.isOffline == false }
    XCTAssertEqual(store.deviceCodeSignIn, .awaitingApproval(PutioDeviceCode(code: "NET02")))

    fixtures.fixtures[poll] = (404, Self.expiredCode)
    await signIn.value
    XCTAssertEqual(store.deviceCodeSignIn, .expired(PutioDeviceCode(code: "NET02")))
    XCTAssertEqual(store.state, .authenticating)
  }

  func testExpiredDeviceCodeStaysAuthenticatingUntilANewCodeIsRequested() async throws {
    stubSignedInRoutes()
    stubDeviceCodeIssue(["OLD01", "NEW02"])
    fixtures.fixtures["GET /v2/oauth2/oob/code/OLD01"] = (404, Self.expiredCode)
    let renewedPoll = "GET /v2/oauth2/oob/code/NEW02"
    fixtures.fixtures[renewedPoll] = (200, Self.approvedCode)
    let (store, _) = makeStore(token: nil)
    await store.signInWithDeviceCode()
    XCTAssertEqual(store.state, .authenticating)
    XCTAssertEqual(store.deviceCodeSignIn, .expired(PutioDeviceCode(code: "OLD01")))
    XCTAssertThrowsError(try store.beginSignIn())

    fixtures.gate(renewedPoll)
    let polled = expectRequest(renewedPoll)
    let renewal = Task { await store.signInWithDeviceCode() }
    let result = await waitForDeviceCodeRequest(
      polled, store: store, task: renewal, route: renewedPoll)
    XCTAssertEqual(result, .completed)
    guard result == .completed else { return }
    XCTAssertEqual(store.deviceCodeSignIn, .awaitingApproval(PutioDeviceCode(code: "NEW02")))
    fixtures.release(renewedPoll)
    await renewal.value
    guard case .signedIn = store.state else {
      return XCTFail("expected signedIn after the renewed code, got \(store.state)")
    }
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/oob/code"), 2)
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/oob/code/OLD01"), 1)
  }

  func testARateLimitedCodeRequestWaitsWithoutRetryingThenAsksOnce() async throws {
    let issue = "GET /v2/oauth2/oob/code"
    fixtures.sequences[issue] = [
      (429, Self.rateLimited), (200, #"{"code": "LATE1", "qr_code_url": null}"#),
    ]
    fixtures.fixtures["GET /v2/oauth2/oob/code/LATE1"] = (200, Self.pendingCode)
    let clock = ManualSessionClock()
    let start = clock.now
    let (store, _) = makeStore(tokenStore: PutioInMemoryTokenStore(token: nil), clock: clock)
    let signIn = Task { await store.signInWithDeviceCode() }

    try await waitUntil { store.deviceCodeSignIn?.rateLimitedUntil != nil }
    let until = try XCTUnwrap(store.deviceCodeSignIn?.rateLimitedUntil)
    XCTAssertEqual(until, start.addingTimeInterval(15 * 60))
    XCTAssertEqual(store.state, .authenticating)
    try await waitUntil { clock.sleeperCount == 1 }
    await store.signInWithDeviceCode()
    clock.advance(to: until.addingTimeInterval(-0.001))
    XCTAssertEqual(clock.sleeperCount, 1, "the wait ended before its deadline")
    XCTAssertEqual(store.deviceCodeSignIn?.rateLimitedUntil, until)
    XCTAssertEqual(fixtures.requestCount(route: issue), 1, "nothing retries during the wait")

    clock.advance(to: until)
    try await waitUntil {
      store.deviceCodeSignIn == .awaitingApproval(PutioDeviceCode(code: "LATE1"))
    }
    XCTAssertEqual(fixtures.requestCount(route: issue), 2)
    store.cancelSignIn()
    await signIn.value
  }

  func testNewCodesPastTheBudgetWaitWithoutAskingPutio() async throws {
    let issue = "GET /v2/oauth2/oob/code"
    stubDeviceCodeIssue(["BUD01", "BUD02", "BUD03"])
    for code in ["BUD01", "BUD02", "BUD03"] {
      fixtures.fixtures["GET /v2/oauth2/oob/code/\(code)"] = (404, Self.expiredCode)
    }
    let clock = ManualSessionClock()
    let (store, _) = makeStore(
      tokenStore: PutioInMemoryTokenStore(token: nil), deviceCodeRequestLimit: 2, clock: clock)
    await store.signInWithDeviceCode()
    await store.signInWithDeviceCode()
    XCTAssertEqual(store.deviceCodeSignIn, .expired(PutioDeviceCode(code: "BUD02")))

    let third = Task { await store.signInWithDeviceCode() }
    try await waitUntil {
      store.deviceCodeSignIn?.rateLimitedUntil != nil && clock.sleeperCount == 1
    }
    XCTAssertEqual(fixtures.requestCount(route: issue), 2)
    clock.advance(by: .seconds(15 * 60))
    try await waitUntil {
      store.deviceCodeSignIn == .expired(PutioDeviceCode(code: "BUD03"))
    }
    await third.value
    XCTAssertEqual(store.deviceCodeSignIn, .expired(PutioDeviceCode(code: "BUD03")))
    XCTAssertEqual(fixtures.requestCount(route: issue), 3)
  }

  func testARelaunchKeepsTheRateLimitWaitAndTheUsedBudget() async throws {
    let issue = "GET /v2/oauth2/oob/code"
    let suite = "PutioSessionStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let budget = PutioUserDefaultsDeviceCodeBudgetStore(defaults: defaults)
    fixtures.fixtures[issue] = (429, Self.rateLimited)
    let clock = ManualSessionClock()
    let (limited, _) = makeStore(
      tokenStore: PutioInMemoryTokenStore(token: nil), deviceCodeBudgetStore: budget,
      clock: clock)
    let first = Task { await limited.signInWithDeviceCode() }
    try await waitUntil { limited.deviceCodeSignIn?.rateLimitedUntil != nil }
    limited.cancelSignIn()
    await first.value

    stubDeviceCodeIssue(["SPENT"])
    for (label, persisted) in [
      ("a 429 wait", budget.read()),
      ("a used budget", PutioDeviceCodeBudget(requests: Array(repeating: clock.now, count: 5))),
    ] {
      budget.write(persisted)
      let (relaunched, _) = makeStore(
        tokenStore: PutioInMemoryTokenStore(token: nil),
        deviceCodeBudgetStore: PutioUserDefaultsDeviceCodeBudgetStore(defaults: defaults),
        clock: clock)
      let signIn = Task { await relaunched.signInWithDeviceCode() }
      try await waitUntil { relaunched.deviceCodeSignIn?.rateLimitedUntil != nil }
      let until = try XCTUnwrap(
        persisted.blockedUntil ?? persisted.requests.first?.addingTimeInterval(15 * 60))
      XCTAssertEqual(
        try XCTUnwrap(relaunched.deviceCodeSignIn?.rateLimitedUntil).timeIntervalSince(until), 0,
        accuracy: 0.001, "the wait shown after \(label) is not the persisted one")
      try await waitUntil { clock.sleeperCount == 1 }
      XCTAssertEqual(
        fixtures.requestCount(route: issue), 1, "a relaunch asked put.io again after \(label)")
      relaunched.cancelSignIn()
      await signIn.value
    }
  }

  func testCancellingDuringARateLimitWaitSendsNothingMore() async throws {
    let issue = "GET /v2/oauth2/oob/code"
    fixtures.fixtures[issue] = (429, Self.rateLimited)
    let clock = ManualSessionClock()
    let (store, _) = makeStore(tokenStore: PutioInMemoryTokenStore(token: nil), clock: clock)
    let signIn = Task { await store.signInWithDeviceCode() }
    try await waitUntil {
      store.deviceCodeSignIn?.rateLimitedUntil != nil && clock.sleeperCount == 1
    }
    store.cancelSignIn()
    await signIn.value
    XCTAssertEqual(clock.sleeperCount, 0)
    clock.advance(by: .seconds(15 * 60))
    XCTAssertEqual(store.state, .signedOut(nil))
    XCTAssertNil(store.deviceCodeSignIn)
    XCTAssertEqual(fixtures.requestCount(route: issue), 1)
  }

  func testCancellingDeviceCodeSignInStopsPollingAndReturnsSignedOut() async throws {
    stubDeviceCodeIssue(["WAIT1"])
    fixtures.fixtures["GET /v2/oauth2/oob/code/WAIT1"] = (200, Self.pendingCode)
    let polled = expectRequest("GET /v2/oauth2/oob/code/WAIT1")
    let (store, tokenStore) = makeStore(token: nil)
    let signIn = Task { await store.signInWithDeviceCode() }
    let result = await waitForDeviceCodeRequest(
      polled, store: store, task: signIn, route: "GET /v2/oauth2/oob/code/WAIT1")
    XCTAssertEqual(result, .completed)
    guard result == .completed else { return }
    XCTAssertEqual(store.deviceCodeSignIn, .awaitingApproval(PutioDeviceCode(code: "WAIT1")))
    let pollsAtCancel = fixtures.requestCount(route: "GET /v2/oauth2/oob/code/WAIT1")
    store.cancelSignIn()
    XCTAssertEqual(store.state, .signedOut(nil))
    XCTAssertNil(store.deviceCodeSignIn)
    await signIn.value
    XCTAssertEqual(store.state, .signedOut(nil))
    XCTAssertEqual(
      fixtures.requestCount(route: "GET /v2/oauth2/oob/code/WAIT1"), pollsAtCancel,
      "polling must stop with the cancelled sign-in")
    XCTAssertNil(try tokenStore.read())
  }

  func testLateApprovalAfterCancellationDoesNotSignIn() async throws {
    stubSignedInRoutes()
    stubDeviceCodeIssue(["LATE1"])
    let route = "GET /v2/oauth2/oob/code/LATE1"
    fixtures.gate(route)
    defer { fixtures.release(route) }
    fixtures.fixtures["GET /v2/oauth2/oob/code/LATE1"] = (200, Self.approvedCode)
    let polled = expectRequest(route)
    let (store, tokenStore) = makeStore(token: nil)
    let signIn = Task { await store.signInWithDeviceCode() }
    let result = await waitForDeviceCodeRequest(
      polled, store: store, task: signIn, route: route)
    XCTAssertEqual(result, .completed)
    guard result == .completed else { return }
    store.cancelSignIn()
    fixtures.release(route)
    await signIn.value
    XCTAssertEqual(store.state, .signedOut(nil))
    XCTAssertNil(try tokenStore.read())
  }

  func testDeviceCodeFetchFailureLandsSignedOutWithAMessage() async {
    fixtures.networkFailureRoutes = ["GET /v2/oauth2/oob/code"]
    let (store, _) = makeStore(token: nil)
    await store.signInWithDeviceCode()
    XCTAssertEqual(
      store.state,
      .signedOut(
        .authenticationFailed("put.io is unreachable. Check your connection and try again.")))
    XCTAssertNil(store.deviceCodeSignIn)
  }

  func testDeviceCodePollFailureLandsSignedOutWithAMessage() async {
    stubDeviceCodeIssue(["FAIL1"])
    fixtures.fixtures["GET /v2/oauth2/oob/code/FAIL1"] =
      (500, #"{"status":"ERROR","status_code":500,"error_type":"SERVER"}"#)
    let (store, _) = makeStore(token: nil)
    await store.signInWithDeviceCode()
    XCTAssertEqual(
      store.state,
      .signedOut(.authenticationFailed("put.io couldn’t complete the request. Try again.")))
    XCTAssertNil(store.deviceCodeSignIn)
  }

  func testDeviceCodeSignInIsIgnoredWhileSignedIn() async {
    stubSignedInRoutes()
    let (store, _) = makeStore(token: "stored-token")
    await store.restore()
    await store.signInWithDeviceCode()
    guard case .signedIn = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    XCTAssertEqual(fixtures.requestCount(route: "GET /v2/oauth2/oob/code"), 0)
  }

  func testSignOutAfterDeviceCodeSignInReturnsToSignedOutAndClearsTheToken() async throws {
    stubSignedInRoutes()
    stubDeviceCodeIssue(["DONE1"])
    fixtures.fixtures["GET /v2/oauth2/oob/code/DONE1"] = (200, Self.approvedCode)
    let (store, tokenStore) = makeStore(token: nil)
    await store.signInWithDeviceCode()
    guard case .signedIn = store.state else {
      return XCTFail("expected signedIn, got \(store.state)")
    }
    await store.signOut()
    XCTAssertEqual(store.state, .signedOut(.userSignedOut))
    XCTAssertNil(try tokenStore.read())
  }

  private func oauthState(from url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?
      .first(where: { $0.name == "state" })?
      .value
  }
}

extension PutioSessionStoreTests {
  fileprivate func waitUntil(
    timeout: Duration = .seconds(5), _ condition: @MainActor () async -> Bool
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while await !condition() {
      guard ContinuousClock.now < deadline else {
        XCTFail("condition never held")
        throw CancellationError()
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}
