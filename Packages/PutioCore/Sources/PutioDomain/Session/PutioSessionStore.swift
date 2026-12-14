import Foundation
import Observation
import PutioSDK

public enum PutioSignedOutReason: Equatable, Sendable {
  case sessionExpired
  case authenticationFailed(String)
  case restoreFailed(PutioRestoreFailureCause, message: String)
  case userSignedOut
}

public enum PutioRestoreFailureCause: Equatable, Sendable {
  case secureStorage
  case sessionCheck
}

// Closed session lifecycle: signedOut -> authenticating -> signedIn ->
// signingOut -> signedOut. `unknown` exists only until the first restore()
// resolves on launch.
public enum PutioSessionState: Equatable, Sendable {
  case unknown
  case signedOut(PutioSignedOutReason?)
  case authenticating
  case signedIn(PutioAccountSnapshot)
  /// Restore kept the saved credential without put.io confirming it, and
  /// opened the account as this device last saw it. `revalidate()` leaves
  /// this state: to `signedIn` once put.io answers, or to expiry on a rejection.
  case signedInUnconfirmed(PutioAccountSnapshot)
  case signingOut

  /// The account behind the signed-in shell, confirmed or not.
  public var account: PutioAccountSnapshot? {
    switch self {
    case .signedIn(let account), .signedInUnconfirmed(let account): account
    case .unknown, .signedOut, .authenticating, .signingOut: nil
    }
  }

  /// Whether put.io confirmed the session, so requests are sent.
  public var isConfirmed: Bool {
    if case .signedIn = self { true } else { false }
  }
}

public enum PutioSessionOperationError: Error, Equatable, Sendable {
  case signInUnavailable
}

public struct PutioSignInRequest: Sendable {
  public let url: URL
  public let callbackScheme: String
}

/// Progress of a device-code sign-in while the session is `.authenticating`.
/// The SDK owns polling; the store only records which phase the TV shows.
public enum PutioDeviceCodeSignInState: Equatable, Sendable {
  case fetchingCode
  case awaitingApproval(PutioDeviceCode)
  /// The code is no longer valid; the TV keeps showing it dimmed until
  /// `signInWithDeviceCode()` requests another.
  case expired(PutioDeviceCode)
  case rateLimited(until: Date)
  case signingIn(PutioDeviceCode)

  public var deviceCode: PutioDeviceCode? {
    switch self {
    case .fetchingCode, .rateLimited: nil
    case .awaitingApproval(let code), .expired(let code), .signingIn(let code): code
    }
  }

  public var rateLimitedUntil: Date? {
    if case .rateLimited(let until) = self { return until }
    return nil
  }
}

public struct PutioDeviceCode: Equatable, Sendable {
  public let code: String
  /// The last check for approval could not reach put.io; checks continue.
  public internal(set) var isOffline: Bool

  public init(code: String, isOffline: Bool = false) {
    self.code = code
    self.isOffline = isOffline
  }

  public var link: URL { PutioWebLinks.deviceLink(code: code) }
}

@MainActor
@Observable
public final class PutioSessionStore {
  public private(set) var state: PutioSessionState = .unknown
  /// Non-nil only while a device-code sign-in owns the `.authenticating` state.
  public private(set) var deviceCodeSignIn: PutioDeviceCodeSignInState?
  /// True while a committed storage mutation has not been reflected in the
  /// signed-in snapshot. Owned here so it survives leaving the screen that
  /// caused it; any later successful refresh clears it.
  public private(set) var isAccountStorageStale = false
  /// A preference write has completed, but its account snapshot remains unconfirmed.
  public private(set) var isAccountPreferencesStale = false
  public private(set) var isUpdatingAccountPreferences = false
  public private(set) var folderSortsRevision: UInt64 = 0
  private(set) var accountSnapshotRevision: UInt64 = 0
  @ObservationIgnored private var supportUserHash: String?
  private var lastPreferencesMutationSequence: UInt64 = 0
  /// Advances at every session boundary (restore, sign-in, sign-out,
  /// expiry), so work bound to one signed-in shell can tell it has ended.
  public private(set) var authenticationGeneration: UInt64 = 0
  // Orders overlapping account refreshes inside one session so a slow older
  // response cannot overwrite a newer snapshot.
  private var accountRefreshSequence: UInt64 = 0
  private var lastAppliedAccountRefresh: UInt64 = 0
  // Sequence value at the most recent committed storage mutation. Only a
  // refresh that started after it observed the mutation's effect.
  private var lastStorageMutationSequence: UInt64 = 0

  private let sdk: PutioSDK
  private let tokenStore: PutioTokenStore
  private let callbackScheme: String
  private let callbackHost = "auth"
  private let deviceCodePollInterval: Duration
  private let deviceCodeRequestLimit: Int
  private let deviceCodeRequestWindow: Duration
  private let deviceCodeBudgetStore: PutioDeviceCodeBudgetStore
  private let accountQuery: PutioAccountInfoQuery
  private let signOutIntentStore: PutioSignOutIntentStore
  @ObservationIgnored public var removeDownloads: (@MainActor (Int) async throws -> Void)?
  private let accountSnapshotStore: PutioAccountSnapshotStore?
  private let clock: any PutioSessionClock
  private var revalidation: Task<(any Error)?, Never>?
  private var restoration: Task<Void, Never>?
  private var pendingOAuthState: String?
  private var pendingOAuthGeneration: UInt64?
  private var deviceCodeTask: Task<Void, Never>?
  public private(set) var needsRemovalRetry = false
  public private(set) var isSignOutCleanupPending = false
  @ObservationIgnored public var reportFailure: (PutioDiagnosticReport) -> Void = { _ in }

  init(
    sdk: PutioSDK,
    tokenStore: PutioTokenStore,
    signOutIntentStore: PutioSignOutIntentStore = PutioInMemorySignOutIntentStore(),
    accountSnapshotStore: PutioAccountSnapshotStore? = nil,
    callbackScheme: String = "putio",
    deviceCodePollInterval: Duration = .seconds(3),
    deviceCodeRequestLimit: Int = 5,
    deviceCodeRequestWindow: Duration = .seconds(15 * 60),
    deviceCodeBudgetStore: PutioDeviceCodeBudgetStore = PutioInMemoryDeviceCodeBudgetStore(),
    supportIdentityPlatform: String? = nil,
    clock: any PutioSessionClock = PutioSystemSessionClock()
  ) {
    self.sdk = sdk
    self.clock = clock
    self.deviceCodeBudgetStore = deviceCodeBudgetStore
    self.deviceCodeRequestLimit = deviceCodeRequestLimit
    self.deviceCodeRequestWindow = deviceCodeRequestWindow
    self.tokenStore = tokenStore
    self.signOutIntentStore = signOutIntentStore
    self.accountSnapshotStore = accountSnapshotStore
    isSignOutCleanupPending = signOutIntentStore.isPending
    self.callbackScheme = callbackScheme
    self.deviceCodePollInterval = deviceCodePollInterval
    accountQuery = PutioAccountInfoQuery(
      intercom: supportIdentityPlatform != nil, platform: supportIdentityPlatform)
  }

  /// The signed-in account's support-messenger identity, when the runtime asked
  /// put.io for one and it answered with a hash for this platform.
  public var supportIdentity: PutioSupportIdentity? {
    guard case .signedIn(let account) = state, let supportUserHash else { return nil }
    return PutioSupportIdentity(userID: String(account.id), userHash: supportUserHash)
  }

  // MARK: - Launch restore

  public func restore() async {
    if let restoration { return await restoration.value }
    switch state {
    case .unknown, .signedOut:
      break
    case .authenticating, .signedIn, .signedInUnconfirmed, .signingOut:
      return
    }
    let task = Task { await runRestore() }
    restoration = task
    await task.value
    if restoration == task { restoration = nil }
  }

  private func runRestore() async {
    abandonPendingSignIn()
    needsRemovalRetry = false
    let generation = advanceAuthenticationGeneration()
    if signOutIntentStore.isPending {
      do {
        let token = try tokenStore.read()
        await resumeSignOut(token: token, generation: generation)
      } catch {
        sdk.clearToken()
        state = .signedOut(.userSignedOut)
        reportFailure(.session(.signOut, error))
      }
      return
    }
    let storedToken: String?
    let signOutPending: Bool
    do {
      storedToken = try tokenStore.read()
      signOutPending = try tokenStore.readSignOutPending()
    } catch {
      // An unreadable credential is not a missing one: keep it for a retry
      // instead of offering a fresh sign-in over a possibly valid session.
      sdk.clearToken()
      failRestore(.secureStorage, after: error)
      return
    }
    if signOutPending {
      await resumeSignOut(token: storedToken, generation: generation)
      return
    }
    guard let token = storedToken, !token.isEmpty else {
      sdk.clearToken()
      accountSnapshotStore?.clear()
      state = .signedOut(nil)
      return
    }
    sdk.setToken(token: token)
    await checkSavedSession(token: token, generation: generation)
  }

  public func retryUnreadableRestore() async {
    guard case .signedOut(.restoreFailed(.secureStorage, _)) = state else { return }
    await restore()
  }

  /// Asks put.io again about a session restore could not confirm. The shell
  /// calls it when the scene activates or the network returns, and every
  /// request calls it first. Overlapping calls share one check.
  /// Returns the failure that kept the session unconfirmed, if one did.
  @discardableResult
  public func revalidate() async -> (any Error)? {
    guard case .signedInUnconfirmed = state else { return nil }
    if let revalidation {
      return await revalidation.value
    }
    let generation = authenticationGeneration
    let token = sdk.config.token
    let task = Task { await checkSavedSession(token: token, generation: generation) }
    revalidation = task
    let failure = await task.value
    if revalidation == task { revalidation = nil }
    return failure
  }

  private func checkSavedSession(token: String, generation: UInt64) async -> (any Error)? {
    do {
      let validation = try await sdk.validateToken(token: token)
      guard generation == authenticationGeneration else { return nil }
      guard validation.result else {
        expireSession()
        return nil
      }
      return await bootstrap(generation: generation)
    } catch {
      guard generation == authenticationGeneration else { return nil }
      return endOrHold(after: error)
    }
  }

  private func endOrHold(after error: any Error) -> (any Error)? {
    if isAuthRejection(error) {
      expireSession(after: error)
      return nil
    }
    holdUnconfirmedSession(after: error)
    return error
  }

  private func holdUnconfirmedSession(after error: Error) {
    if case .signedInUnconfirmed = state { return }
    if let account = accountSnapshotStore?.read() {
      state = .signedInUnconfirmed(account)
      return
    }
    sdk.clearToken()
    failRestore(.sessionCheck, after: error)
  }

  /// Removes a saved credential that could not be restored so a fresh sign-in
  /// can start. Restore never calls this: a credential is only abandoned when
  /// the user chooses to, because the failure may be transient. If removal
  /// fails, restore recovery stays in place with the removal error.
  public func discardUnrestoredCredential() {
    guard case .signedOut(.restoreFailed) = state else { return }
    abandonPendingSignIn()
    _ = advanceAuthenticationGeneration()
    sdk.clearToken()
    do {
      guard try tokenStore.removalAccountID() == nil else {
        throw PutioSessionOperationError.signInUnavailable
      }
      try tokenStore.clear()
      accountSnapshotStore?.clear()
      state = .signedOut(nil)
    } catch {
      failRestore(.secureStorage, after: error)
    }
  }

  // MARK: - Sign in

  public func beginSignIn() throws -> PutioSignInRequest {
    guard !needsRemovalRetry else { throw PutioSessionOperationError.signInUnavailable }
    if case .signedOut(.restoreFailed) = state {
      throw PutioSessionOperationError.signInUnavailable
    }
    switch state {
    case .unknown, .signedOut:
      break
    case .authenticating, .signedIn, .signedInUnconfirmed, .signingOut:
      throw PutioSessionOperationError.signInUnavailable
    }
    let oauthState = try PutioSDK.generateOAuthState()
    let generation = advanceAuthenticationGeneration()
    pendingOAuthState = oauthState
    pendingOAuthGeneration = generation
    state = .authenticating
    let url = sdk.getAuthURL(
      redirectURI: "\(callbackScheme)://\(callbackHost)",
      state: oauthState
    )
    return PutioSignInRequest(url: url, callbackScheme: callbackScheme)
  }

  public func completeSignIn(callbackURL: URL) async {
    guard
      let expectedState = pendingOAuthState,
      let generation = pendingOAuthGeneration,
      generation == authenticationGeneration
    else {
      // A callback without a live transaction may only fail an active
      // sign-in; outside `.authenticating` it must not disturb a signed-in
      // session or a sign-out that still owns credential cleanup.
      guard case .authenticating = state, deviceCodeSignIn == nil else { return }
      abandonPendingSignIn()
      _ = advanceAuthenticationGeneration()
      state = .signedOut(
        .authenticationFailed(String(localized: "No sign-in is in progress.", bundle: .module)))
      return
    }
    pendingOAuthState = nil
    pendingOAuthGeneration = nil
    let token: String
    do {
      token = try sdk.accessToken(
        fromOAuthCallback: callbackURL,
        expectedScheme: callbackScheme,
        expectedHost: callbackHost,
        expectedState: expectedState
      )
    } catch {
      guard generation == authenticationGeneration else { return }
      sdk.clearToken()
      state = .signedOut(.authenticationFailed(message(for: error)))
      reportFailure(.session(.signIn, error))
      return
    }
    guard generation == authenticationGeneration else { return }
    guard await storeSignInToken(token, generation: generation) else { return }
    await bootstrap(generation: generation)
  }

  /// Saves a freshly granted token. When it cannot be saved, the grant is
  /// revoked on a best-effort basis so no unreachable session stays live on
  /// the server, and sign-in fails. Returns `false` when sign-in must stop.
  private func storeSignInToken(_ token: String, generation: UInt64) async -> Bool {
    sdk.setToken(token: token)
    accountSnapshotStore?.clear()
    do {
      guard try tokenStore.removalAccountID() == nil else {
        throw PutioSessionOperationError.signInUnavailable
      }
      try tokenStore.write(token)
      setSignOutCleanupPending(false)
      return true
    } catch {
      _ = try? await sdk.logout()
      // A newer flow may have installed its own token during revocation.
      if sdk.config.token == token { sdk.clearToken() }
      guard generation == authenticationGeneration else { return false }
      state = .signedOut(.authenticationFailed(message(for: error)))
      reportFailure(.session(.signIn, error))
      return false
    }
  }

  public func cancelSignIn() {
    if case .signingOut = state { return }
    abandonPendingSignIn()
    _ = advanceAuthenticationGeneration()
    state = .signedOut(nil)
  }

  // MARK: - Device-code sign in

  /// Fetches an activation code and waits for approval through the SDK's
  /// device-code flow. Returns once the flow reaches a terminal state: signed
  /// in, expired (`deviceCodeSignIn == .expired`, restart with another call),
  /// failed (`.signedOut(.authenticationFailed)`), or cancelled.
  public func signInWithDeviceCode() async {
    guard !needsRemovalRetry else { return }
    if case .signedOut(.restoreFailed) = state { return }
    switch state {
    case .unknown, .signedOut:
      break
    case .authenticating:
      switch deviceCodeSignIn {
      case .awaitingApproval, .expired: break
      case .fetchingCode, .rateLimited, .signingIn, nil: return
      }
    case .signedIn, .signedInUnconfirmed, .signingOut:
      return
    }
    abandonPendingSignIn()
    let generation = advanceAuthenticationGeneration()
    state = .authenticating
    deviceCodeSignIn = .fetchingCode
    let task = Task { await runDeviceCodeSignIn(generation: generation) }
    deviceCodeTask = task
    await task.value
    if deviceCodeTask == task { deviceCodeTask = nil }
  }

  private func runDeviceCodeSignIn(generation: UInt64) async {
    do {
      let code = try await issueDeviceCode(generation: generation)
      deviceCodeSignIn = .awaitingApproval(PutioDeviceCode(code: code))
      let authorization = try await awaitDeviceCodeAuthorization(code, generation: generation)
      guard generation == authenticationGeneration else { return }
      switch authorization {
      case .expired:
        var expired = currentDeviceCode(code) ?? PutioDeviceCode(code: code)
        expired.isOffline = false
        deviceCodeSignIn = .expired(expired)
      case .authorized(let token):
        var approved = currentDeviceCode(code) ?? PutioDeviceCode(code: code)
        approved.isOffline = false
        deviceCodeSignIn = .signingIn(approved)
        if await storeSignInToken(token, generation: generation) {
          _ = await bootstrap(generation: generation)
        }
        if generation == authenticationGeneration { deviceCodeSignIn = nil }
      }
    } catch {
      // Cancellation already moved the state on and advanced the generation.
      guard generation == authenticationGeneration else { return }
      deviceCodeSignIn = nil
      sdk.clearToken()
      state = .signedOut(.authenticationFailed(message(for: error)))
      reportFailure(.session(.signIn, error))
    }
  }

  private func issueDeviceCode(generation: UInt64) async throws -> String {
    while true {
      if let until = deviceCodeRequestWait() {
        try await waitOutRateLimit(until: until, generation: generation)
        continue
      }
      var budget = deviceCodeBudgetStore.read()
      budget.requests.append(clock.now)
      deviceCodeBudgetStore.write(budget)
      do {
        let issued = try await sdk.getAuthCode()
        guard generation == authenticationGeneration else { throw CancellationError() }
        guard !issued.code.isEmpty else { throw PutioDeviceCodeError.emptyCode }
        return issued.code
      } catch let error as PutioSDKError where error.isRateLimited {
        guard generation == authenticationGeneration else { throw CancellationError() }
        var budget = deviceCodeBudgetStore.read()
        budget.blockedUntil = clock.now.addingTimeInterval(deviceCodeRequestWindowSeconds)
        deviceCodeBudgetStore.write(budget)
      }
    }
  }

  private var deviceCodeRequestWindowSeconds: TimeInterval {
    let (seconds, attoseconds) = deviceCodeRequestWindow.components
    return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
  }

  private func deviceCodeRequestWait() -> Date? {
    let now = clock.now
    let window = deviceCodeRequestWindowSeconds
    let stored = deviceCodeBudgetStore.read()
    let budget = PutioDeviceCodeBudget(
      requests: stored.requests.map { min($0, now) }.filter { now.timeIntervalSince($0) < window },
      blockedUntil: stored.blockedUntil.map { min($0, now.addingTimeInterval(window)) }
        .flatMap { $0 > now ? $0 : nil })
    if budget != stored { deviceCodeBudgetStore.write(budget) }
    var until = budget.blockedUntil
    let requests = budget.requests.sorted()
    if requests.count >= deviceCodeRequestLimit {
      let freed = requests[requests.count - deviceCodeRequestLimit].addingTimeInterval(window)
      until = max(until ?? freed, freed)
    }
    return until
  }

  private func waitOutRateLimit(until: Date, generation: UInt64) async throws {
    deviceCodeSignIn = .rateLimited(until: until)
    try await clock.sleep(until: until)
    guard generation == authenticationGeneration else { throw CancellationError() }
    deviceCodeSignIn = .fetchingCode
  }

  /// Waits for approval through the SDK while put.io is reachable. A network
  /// failure marks the code offline and checks it once per interval until a
  /// check answers, then hands back to the SDK.
  private func awaitDeviceCodeAuthorization(_ code: String, generation: UInt64) async throws
    -> PutioDeviceCodeAuthorization
  {
    while true {
      do {
        return try await sdk.awaitDeviceCodeAuthorization(
          code: code, pollInterval: deviceCodePollInterval)
      } catch let error as PutioSDKError where error.isNetworkFailure {
        guard generation == authenticationGeneration else { throw CancellationError() }
        updateDeviceCode(code) { $0.isOffline = true }
        if let authorization = try await pollWhileOffline(code, generation: generation) {
          return authorization
        }
      }
    }
  }

  private func pollWhileOffline(_ code: String, generation: UInt64) async throws
    -> PutioDeviceCodeAuthorization?
  {
    while true {
      try await clock.sleep(for: deviceCodePollInterval)
      guard generation == authenticationGeneration else { throw CancellationError() }
      do {
        let token = try await sdk.checkAuthCodeMatch(code: code)
        guard generation == authenticationGeneration else { throw CancellationError() }
        updateDeviceCode(code) { $0.isOffline = false }
        return token.map { .authorized(token: $0) }
      } catch let error as PutioSDKError where error.isNotFound {
        return .expired
      } catch let error as PutioSDKError where error.isNetworkFailure {
        continue
      }
    }
  }

  private func updateDeviceCode(_ code: String, _ change: (inout PutioDeviceCode) -> Void) {
    switch deviceCodeSignIn {
    case .awaitingApproval(var current) where current.code == code:
      change(&current)
      deviceCodeSignIn = .awaitingApproval(current)
    case .expired(var current) where current.code == code:
      change(&current)
      deviceCodeSignIn = .expired(current)
    default:
      return
    }
  }

  private func currentDeviceCode(_ code: String) -> PutioDeviceCode? {
    guard case .awaitingApproval(let current) = deviceCodeSignIn, current.code == code else {
      return nil
    }
    return current
  }

  private func abandonPendingSignIn() {
    pendingOAuthState = nil
    pendingOAuthGeneration = nil
    deviceCodeTask?.cancel()
    deviceCodeTask = nil
    deviceCodeSignIn = nil
    revalidation = nil
  }

  public func failSignIn(_ error: Error) {
    if error as? PutioSessionOperationError == .signInUnavailable {
      return
    }
    if case .signingOut = state { return }
    abandonPendingSignIn()
    _ = advanceAuthenticationGeneration()
    sdk.clearToken()
    state = .signedOut(.authenticationFailed(message(for: error)))
    reportFailure(.session(.signIn, error))
  }

  // MARK: - Sign out

  public func signOutRemovingDownloads(
    accountID: Int, generation: UInt64, stopDownloads: () -> Void
  ) async throws {
    guard state.account?.id == accountID, generation == authenticationGeneration,
      !sdk.config.token.isEmpty, removeDownloads != nil
    else { throw PutioSessionOperationError.signInUnavailable }
    let token = sdk.config.token
    do {
      try tokenStore.markRemoval(accountID: accountID, token: token)
    } catch {
      reportFailure(.session(.signOut, error))
      throw error
    }
    abandonPendingSignIn()
    let exitGeneration = advanceAuthenticationGeneration()
    state = .signingOut
    stopDownloads()
    await resumeSignOut(token: token, generation: exitGeneration, reportsRevokeFailure: true)
  }

  private func resumeSignOut(
    token: String?, generation: UInt64, reportsRevokeFailure: Bool = false
  ) async {
    isSignOutCleanupPending = true
    accountSnapshotStore?.clear()
    do {
      if let accountID = try tokenStore.removalAccountID() {
        guard let removeDownloads else { throw PutioSessionOperationError.signInUnavailable }
        state = .signingOut
        try await removeDownloads(accountID)
        guard generation == authenticationGeneration else { return }
        guard try tokenStore.read() == token else { throw PutioTokenStoreError.credentialChanged }
        try tokenStore.markSignOutPending()
      } else {
        setSignOutCleanupPending(true)
      }
    } catch {
      guard generation == authenticationGeneration else { return }
      sdk.clearToken()
      needsRemovalRetry = true
      state = .signedOut(.userSignedOut)
      reportFailure(.session(.signOut, error))
      return
    }
    needsRemovalRetry = false
    await finishSignOut(
      token: token, generation: generation, reportsRevokeFailure: reportsRevokeFailure)
  }

  public func signOut() async {
    guard state.account != nil else { return }
    let token = sdk.config.token.isEmpty ? nil : sdk.config.token
    setSignOutCleanupPending(true)
    accountSnapshotStore?.clear()
    abandonPendingSignIn()
    let generation = advanceAuthenticationGeneration()
    state = .signingOut
    await finishSignOut(token: token, generation: generation, reportsRevokeFailure: true)
  }

  private func finishSignOut(token: String?, generation: UInt64, reportsRevokeFailure: Bool) async {
    var revoked = true
    if let token, !token.isEmpty {
      sdk.setToken(token: token)
      do {
        _ = try await sdk.logout()
      } catch {
        // An already rejected token no longer needs revocation.
        revoked = isAuthRejection(error)
        if !revoked, reportsRevokeFailure { reportFailure(.session(.signOut, error)) }
      }
      guard generation == authenticationGeneration else { return }
    }
    sdk.clearToken()
    if revoked {
      do {
        try tokenStore.clear()
        setSignOutCleanupPending(false)
      } catch {
        reportFailure(.session(.signOut, error))
      }
    }
    state = .signedOut(.userSignedOut)
  }

  private func setSignOutCleanupPending(_ pending: Bool) {
    if pending { try? tokenStore.markSignOutPending() }
    signOutIntentStore.setPending(pending)
    isSignOutCleanupPending = pending
  }

  // Removal is best effort: a session only ends here once put.io rejected its
  // credential, so a copy left behind fails validation on the next restore,
  // which removes it again.
  func expireSession(after error: (any Error)? = nil) {
    reportFailure(.session(.expiry, error))
    abandonPendingSignIn()
    _ = advanceAuthenticationGeneration()
    sdk.clearToken()
    try? tokenStore.clear()
    accountSnapshotStore?.clear()
    state = .signedOut(.sessionExpired)
  }

  // MARK: - Account bootstrap

  /// Reloads the account after a committed mutation changed storage. The
  /// mutation itself is already durable; this only tracks whether the
  /// snapshot followed. Returns `false` when the snapshot is still stale.
  @discardableResult
  func refreshAccountAfterStorageMutation() async -> Bool {
    isAccountStorageStale = true
    lastStorageMutationSequence = accountRefreshSequence
    return await refreshAccount()
  }

  func invalidateFolderSorts(generation: UInt64) {
    guard generation == authenticationGeneration, case .signedIn = state else { return }
    // A reset may commit even when its response is lost. Mounted folders must
    // reload independently of the preferences screen that started the write.
    folderSortsRevision &+= 1
  }

  func beginAccountPreferencesUpdate() {
    isUpdatingAccountPreferences = true
  }

  func endAccountPreferencesUpdate(generation: UInt64) {
    guard authenticationGeneration == generation else { return }
    isUpdatingAccountPreferences = false
  }

  func applyAcknowledgedPreferences(
    defaultSort: PutioFolderSort? = nil, trashEnabled: Bool? = nil, historyEnabled: Bool? = nil,
    routeName: String? = nil, rememberVideoTime: Bool? = nil, hideSubtitles: Bool? = nil,
    dontAutoSelectSubtitles: Bool? = nil,
    diagnosticsEnabled: Bool? = nil, productAnalyticsEnabled: Bool? = nil,
    playedThresholdPercent: Int? = nil
  ) {
    guard case .signedIn(let account) = state else { return }
    confirm(
      PutioAccountSnapshot(
        id: account.id, username: account.username, email: account.email,
        suggestNextVideo: account.suggestNextVideo,
        rememberVideoTime: rememberVideoTime ?? account.rememberVideoTime,
        defaultSort: defaultSort ?? account.defaultSort,
        historyEnabled: historyEnabled ?? account.historyEnabled,
        trashEnabled: trashEnabled ?? account.trashEnabled, storage: account.storage,
        routeName: routeName ?? account.routeName,
        hideSubtitles: hideSubtitles ?? account.hideSubtitles,
        dontAutoSelectSubtitles: dontAutoSelectSubtitles ?? account.dontAutoSelectSubtitles,
        twoFactorEnabled: account.twoFactorEnabled,
        diagnosticsEnabled: diagnosticsEnabled ?? account.diagnosticsEnabled,
        productAnalyticsEnabled: productAnalyticsEnabled ?? account.productAnalyticsEnabled,
        avatarURL: account.avatarURL, trashSizeBytes: account.trashSizeBytes,
        status: account.status, isSubAccount: account.isSubAccount,
        filesDeletionDate: account.filesDeletionDate,
        playedThresholdPercent: playedThresholdPercent ?? account.playedThresholdPercent))
  }

  func applyTrashSize(_ bytes: Int64) {
    guard case .signedIn(let account) = state, account.trashEnabled,
      account.trashSizeBytes != bytes
    else { return }
    confirm(
      PutioAccountSnapshot(
        id: account.id, username: account.username, email: account.email,
        suggestNextVideo: account.suggestNextVideo, rememberVideoTime: account.rememberVideoTime,
        defaultSort: account.defaultSort, historyEnabled: account.historyEnabled,
        trashEnabled: account.trashEnabled, storage: account.storage,
        routeName: account.routeName, hideSubtitles: account.hideSubtitles,
        dontAutoSelectSubtitles: account.dontAutoSelectSubtitles,
        twoFactorEnabled: account.twoFactorEnabled,
        diagnosticsEnabled: account.diagnosticsEnabled,
        productAnalyticsEnabled: account.productAnalyticsEnabled,
        avatarURL: account.avatarURL, trashSizeBytes: bytes,
        status: account.status, isSubAccount: account.isSubAccount,
        filesDeletionDate: account.filesDeletionDate,
        playedThresholdPercent: account.playedThresholdPercent))
  }

  @discardableResult
  func refreshAccountAfterPreferencesMutation(storageChanged: Bool) async -> Bool {
    isAccountPreferencesStale = true
    lastPreferencesMutationSequence = accountRefreshSequence
    if storageChanged {
      isAccountStorageStale = true
      lastStorageMutationSequence = accountRefreshSequence
    }
    return await refreshAccount()
  }

  /// Reloads the signed-in account snapshot. Returns `false` when the snapshot
  /// could not be updated so callers retain stale storage or preference warnings;
  /// an authentication rejection expires the session instead.
  @discardableResult
  func refreshAccount() async -> Bool {
    await revalidate()
    guard case .signedIn = state else { return false }
    let generation = authenticationGeneration
    accountRefreshSequence &+= 1
    let sequence = accountRefreshSequence
    do {
      let account = try await sdk.getAccountInfo(query: accountQuery)
      guard generation == authenticationGeneration, !Task.isCancelled,
        case .signedIn = state
      else { return false }
      // A newer response already applied a fresher snapshot: report its
      // success. A newer request that failed leaves ours as the latest
      // truth, so apply it.
      if lastAppliedAccountRefresh > sequence {
        return !isAccountStorageStale && !isAccountPreferencesStale
      }
      guard sequence > lastStorageMutationSequence,
        sequence > lastPreferencesMutationSequence
      else { return false }
      lastAppliedAccountRefresh = sequence
      apply(account)
      isAccountStorageStale = false
      isAccountPreferencesStale = false
      return true
    } catch {
      // A rejected credential ends the session even if the caller was cancelled.
      guard generation == authenticationGeneration, case .signedIn = state else { return false }
      if isAuthRejection(error) { expireSession(after: error) }
      return false
    }
  }

  // Every caller has a saved token. A transient failure keeps it: a fresh
  // sign-in would overwrite a grant put.io still accepts, leaving a session
  // the app can no longer revoke.
  @discardableResult
  private func bootstrap(generation: UInt64) async -> (any Error)? {
    do {
      let account = try await sdk.getAccountInfo(query: accountQuery)
      guard generation == authenticationGeneration else { return nil }
      apply(account)
      return nil
    } catch {
      guard generation == authenticationGeneration else { return nil }
      return endOrHold(after: error)
    }
  }

  private func apply(_ account: PutioAccount) {
    supportUserHash = accountQuery.intercom && !account.hash.isEmpty ? account.hash : nil
    confirm(snapshot(account))
    accountSnapshotRevision &+= 1
  }

  private func confirm(_ account: PutioAccountSnapshot) {
    state = .signedIn(account)
    accountSnapshotStore?.write(account)
  }

  private func failRestore(_ cause: PutioRestoreFailureCause, after error: any Error) {
    let repeated: Bool
    if case .signedOut(.restoreFailed(cause, _)) = state {
      repeated = true
    } else {
      repeated = false
    }
    state = .signedOut(.restoreFailed(cause, message: message(for: error)))
    if !repeated { reportFailure(.session(.restore, error)) }
  }

  // MARK: - Failure classification

  @discardableResult
  private func advanceAuthenticationGeneration() -> UInt64 {
    authenticationGeneration += 1
    supportUserHash = nil
    // A new session boundary starts from a fresh bootstrap snapshot.
    isAccountStorageStale = false
    isAccountPreferencesStale = false
    isUpdatingAccountPreferences = false
    lastPreferencesMutationSequence = 0
    lastAppliedAccountRefresh = 0
    accountRefreshSequence = 0
    lastStorageMutationSequence = 0
    return authenticationGeneration
  }

  private func isAuthRejection(_ error: Error) -> Bool {
    (error as? PutioSDKError)?.rejectsToken == true
  }

  private func snapshot(_ account: PutioAccount) -> PutioAccountSnapshot {
    PutioAccountSnapshot(
      id: account.id,
      username: account.username,
      email: account.mail,
      suggestNextVideo: account.settings.suggestNextVideo,
      rememberVideoTime: account.settings.rememberVideoTime,
      defaultSort: PutioFolderSort(rawValue: account.settings.sortBy),
      historyEnabled: account.settings.historyEnabled,
      trashEnabled: account.settings.trashEnabled,
      storage: PutioAccountSnapshot.Storage(
        availableBytes: account.disk.available,
        totalBytes: account.disk.size,
        usedBytes: account.disk.used
      ),
      routeName: account.settings.routeName,
      hideSubtitles: account.settings.hideSubtitles,
      dontAutoSelectSubtitles: account.settings.dontAutoSelectSubtitles,
      twoFactorEnabled: account.settings.twoFactorEnabled,
      diagnosticsEnabled: account.settings.diagnosticsEnabled,
      productAnalyticsEnabled: account.settings.productAnalyticsEnabled,
      avatarURL: URL(string: account.avatarURL).flatMap { $0.scheme == "https" ? $0 : nil },
      trashSizeBytes: max(0, account.trashSize),
      status: PutioAccountSnapshot.Status(
        accountStatus: account.accountStatus, accountActive: account.accountActive),
      isSubAccount: account.isSubAccount,
      filesDeletionDate: PutioAccountSnapshot.timestamp(account.filesWillBeDeletedAt),
      playedThresholdPercent: account.settings.playedThresholdPercent
    )
  }

  private func message(for error: Error) -> String {
    if error is PutioDeviceCodeError {
      return String(
        localized: "put.io didn’t return an activation code. Try again.", bundle: .module)
    }
    if error is PutioTokenStoreError {
      return String(localized: "This device’s keychain is unavailable. Try again.", bundle: .module)
    }
    if let sdkError = error as? PutioSDKError {
      switch sdkError.type {
      case .networkError:
        return String(
          localized: "put.io is unreachable. Check your connection and try again.", bundle: .module)
      case .httpError, .decodingError, .unknownError:
        return String(
          localized: "put.io couldn’t complete the request. Try again.", bundle: .module)
      }
    }
    return (error as? LocalizedError)?.errorDescription
      ?? String(localized: "Sign-in didn’t complete. Try again.", bundle: .module)
  }
}

private enum PutioDeviceCodeError: Error {
  case emptyCode
}

extension PutioSDKError {
  fileprivate var isNetworkFailure: Bool {
    if case .networkError = type { return true }
    return false
  }
}
