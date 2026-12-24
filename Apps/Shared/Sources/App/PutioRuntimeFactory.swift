import Foundation
import PutioCore
import Synchronization

#if canImport(UIKit)
  import UIKit
#endif
#if canImport(WatchKit)
  import WatchKit
#endif

enum PutioRuntimeFactory {
  @MainActor
  static func make(scenario: HarnessScenario) -> PutioRuntime {
    let runtime = makeRuntime(scenario: scenario)
    #if os(iOS)
      #if DEBUG
        var failCleanup =
          scenario == .filesBrowser
          && HarnessLaunch.arguments.contains("--putio-harness-fail-cleanup-once")
      #endif
      runtime.session.removeDownloads = { accountID in
        #if DEBUG
          if failCleanup {
            failCleanup = false
            throw CocoaError(.fileWriteNoPermission)
          }
        #endif
        try await PutioOfflineStore.removeForSignOut(accountID: accountID, scenario: scenario)
      }
    #endif
    return runtime
  }

  @MainActor
  private static func makeRuntime(scenario: HarnessScenario) -> PutioRuntime {
    #if DEBUG
      if let server = LocalServer.current { return makeRuntime(server: server) }
      if scenario == .live {
        // Live runs sign in to the devs-auto test account against put.io,
        // under the harness keychain item rather than the real login's.
        return PutioRuntime(
          clientID: clientID,
          clientName: clientName,
          tokenStore: liveTokenStore,
          signOutIntentStore: harnessSignOutIntentStore,
          accountSnapshotStore: harnessAccountSnapshotStore,
          urlSession: HarnessLiveNetworkCut.session(),
          deviceCodeBudgetStore: PutioUserDefaultsDeviceCodeBudgetStore(),
          supportIdentityPlatform: supportIdentityPlatform
        )
      }
      if scenario == .signedOut, harnessHoldsSignedOutLaunch {
        // tvOS shows a device code when signed out; put.io allows few code
        // requests per IP, so harness launches show a seeded code instead.
        HarnessSeededAPI.holdsDeviceCodes = true
        HarnessSeededAPI.isEnabled = true
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HarnessSeededAPI.self]
        return PutioRuntime(
          clientID: clientID,
          clientName: clientName,
          tokenStore: PutioInMemoryTokenStore(),
          signOutIntentStore: PutioInMemorySignOutIntentStore(),
          urlSession: URLSession(configuration: configuration),
          supportIdentityPlatform: supportIdentityPlatform
        )
      }
      if scenario == .signedIn || scenario == .filesBrowser || scenario == .deviceSignIn {
        HarnessSeededAPI.trashEnabled = !ProcessInfo.processInfo.arguments.contains(
          "--putio-harness-trash-disabled"
        )
        HarnessSeededAPI.isEnabled = true
        HarnessSeededAPI.observeBackgroundChanges()
        HarnessSeededAPI.observeSessionCutRestore()
        HarnessSeededAPI.observeAccountSettingsRelease()
        let failSignOut = usesSignOutFailureFixture(scenario: scenario)
        HarnessSeededAPI.configureSignOutFailure(failSignOut)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HarnessSeededAPI.self]
        let timeout: TimeInterval = HarnessSeededAPI.holdsAccountSettingsLoads ? 300 : 10
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let tokenStore: PutioTokenStore
        let signOutIntentStore: PutioSignOutIntentStore
        var accountSnapshotStore: PutioAccountSnapshotStore?
        if scenario == .filesBrowser || scenario == .deviceSignIn {
          let keychain = seededKeychain
          let arguments = ProcessInfo.processInfo.arguments
          accountSnapshotStore = harnessAccountSnapshotStore
          let failsCredentialRead = arguments.contains(credentialReadFailsOnceArgument)
          let failsRemovalMark = arguments.contains("--putio-harness-fail-removal-mark-once")
          tokenStore =
            failSignOut || failsCredentialRead || failsRemovalMark
            ? HarnessFaultyTokenStore(
              storage: keychain, failsFirstRead: failsCredentialRead, failsClear: failSignOut,
              failsRemovalMark: failsRemovalMark)
            : keychain
          signOutIntentStore = harnessSignOutIntentStore
        } else {
          tokenStore = PutioInMemoryTokenStore(token: HarnessSeededAPI.token)
          signOutIntentStore = PutioInMemorySignOutIntentStore()
        }
        return PutioRuntime(
          clientID: clientID,
          clientName: clientName,
          tokenStore: tokenStore,
          signOutIntentStore: signOutIntentStore,
          accountSnapshotStore: accountSnapshotStore,
          urlSession: URLSession(configuration: configuration),
          // The SDK clamps polling to one second; the seeded flow answers
          // pending, expired, and approved in consecutive polls.
          deviceCodePollInterval: .seconds(1),
          supportIdentityPlatform: supportIdentityPlatform
        )
      }
    #endif
    return PutioRuntime(
      clientID: clientID,
      clientName: clientName,
      tokenStore: PutioKeychainTokenStore(),
      accountSnapshotStore: accountSnapshotStore(
        key: PutioUserDefaultsAccountSnapshotStore.defaultKey),
      deviceCodeBudgetStore: PutioUserDefaultsDeviceCodeBudgetStore(),
      supportIdentityPlatform: supportIdentityPlatform
    )
  }

  private static func accountSnapshotStore(key: String) -> PutioAccountSnapshotStore? {
    #if os(iOS)
      PutioUserDefaultsAccountSnapshotStore(key: key)
    #else
      nil
    #endif
  }

  /// put.io signs the support-messenger identity per platform; only the iOS
  /// app runs the messenger.
  private static var supportIdentityPlatform: String? {
    #if os(iOS)
      "ios"
    #else
      nil
    #endif
  }

  static func usesSignOutFailureFixture(scenario: HarnessScenario) -> Bool {
    #if DEBUG
      scenario == .filesBrowser
        && ProcessInfo.processInfo.arguments.contains("--putio-harness-sign-out-failure")
    #else
      false
    #endif
  }

  #if DEBUG
    /// Every store lives in memory, so a local server never meets the token
    /// of the real sign-in.
    @MainActor
    static func makeRuntime(server: LocalServer) -> PutioRuntime {
      PutioRuntime(
        clientID: clientID,
        clientName: clientName,
        tokenStore: PutioInMemoryTokenStore(token: server.token),
        signOutIntentStore: PutioInMemorySignOutIntentStore(),
        urlSession: URLSession(configuration: .ephemeral),
        supportIdentityPlatform: supportIdentityPlatform,
        apiURL: server.apiURL
      )
    }

    /// A signed-out launch the harness asked for by name; a launch with no
    /// scenario, as from Xcode or on a paired device, stays on put.io.
    static var harnessHoldsSignedOutLaunch: Bool {
      #if os(tvOS)
        ProcessInfo.processInfo.arguments.contains(HarnessScenario.launchArgument)
      #else
        false
      #endif
    }

    static let signedOutAtLaunchArgument = "--putio-harness-signed-out-at-launch"
    static let savedCredentialAtLaunchArgument = "--putio-harness-saved-credential-at-launch"
    static let credentialReadFailsOnceArgument = "--putio-harness-credential-read-fails-once"

    @MainActor
    private static let seededKeychain: PutioKeychainTokenStore = {
      let keychain = PutioKeychainTokenStore(service: harnessKeychainService)
      if HarnessLaunch.arguments.contains(signedOutAtLaunchArgument) {
        try? keychain.clear()
      }
      if HarnessLaunch.arguments.contains(savedCredentialAtLaunchArgument) {
        try? keychain.write(HarnessSeededAPI.token)
        harnessSignOutIntentStore.setPending(false)
        harnessAccountSnapshotStore?.clear()
      }
      return keychain
    }()

    // Harness sign-in still round-trips the keychain for cold restore, but
    // never under the real login's item, which a proof run would overwrite
    // and a harness sign-out would delete.
    static var harnessKeychainService: String {
      (Bundle.main.bundleIdentifier ?? "io.put.dev") + ".harness"
    }

    static let liveTokenStore = HarnessLiveTokenStore(service: harnessKeychainService)

    static let harnessSignOutIntentStore = PutioUserDefaultsSignOutIntentStore(
      key: PutioUserDefaultsSignOutIntentStore.defaultKey + ".harness")

    static var harnessAccountSnapshotStore: PutioAccountSnapshotStore? {
      accountSnapshotStore(key: PutioUserDefaultsAccountSnapshotStore.defaultKey + ".harness")
    }

    static func runtimeProofCallback(for request: PutioSignInRequest) throws -> URL {
      guard
        let state = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?
          .queryItems?
          .first(where: { $0.name == "state" })?
          .value,
        !state.isEmpty
      else {
        throw HarnessRuntimeError.missingOAuthState
      }
      var callback = URLComponents()
      callback.scheme = request.callbackScheme
      callback.host = "auth"
      callback.fragment = "access_token=\(HarnessSeededAPI.token)&state=\(state)"
      guard let url = callback.url else {
        throw HarnessRuntimeError.invalidOAuthCallback
      }
      return url
    }
  #endif

  // The checked-in default is the public open-source client; signed builds
  // set their own through Info.plist.
  private static var clientID: String {
    let configured = Bundle.main.object(forInfoDictionaryKey: "PUTIO_OAUTH_CLIENT_ID") as? String
    let trimmed = configured?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? "3001" : trimmed
  }

  private static var clientName: String {
    #if os(watchOS)
      WKInterfaceDevice.current().name
    #elseif canImport(UIKit)
      UIDevice.current.name
    #else
      ProcessInfo.processInfo.hostName
    #endif
  }
}

#if DEBUG
  private final class HarnessFaultyTokenStore: PutioTokenStore {
    private let storage: PutioTokenStore
    private let readFailurePending: Mutex<Bool>
    private let failsClear: Bool
    private let removalFailurePending: Mutex<Bool>

    init(storage: PutioTokenStore, failsFirstRead: Bool, failsClear: Bool, failsRemovalMark: Bool) {
      self.storage = storage
      readFailurePending = Mutex(failsFirstRead)
      self.failsClear = failsClear
      removalFailurePending = Mutex(failsRemovalMark)
    }

    func read() throws -> String? {
      let fails = readFailurePending.withLock { pending in
        defer { pending = false }
        return pending
      }
      if fails { throw HarnessRuntimeError.credentialReadFixture }
      return try storage.read()
    }

    func readSignOutPending() throws -> Bool { try storage.readSignOutPending() }

    func write(_ token: String) throws { try storage.write(token) }

    func removalAccountID() throws -> Int? { try storage.removalAccountID() }

    func markRemoval(accountID: Int, token: String) throws {
      let fails = removalFailurePending.withLock { pending in
        defer { pending = false }
        return pending
      }
      if fails { throw HarnessRuntimeError.credentialRemovalFixture }
      try storage.markRemoval(accountID: accountID, token: token)
    }

    func markSignOutPending() throws { try storage.markSignOutPending() }

    func clear() throws {
      if failsClear { throw HarnessRuntimeError.credentialRemovalFixture }
      try storage.clear()
    }
  }

  private enum HarnessRuntimeError: Error {
    case invalidOAuthCallback
    case missingOAuthState
    case credentialReadFixture
    case credentialRemovalFixture
  }
#endif
