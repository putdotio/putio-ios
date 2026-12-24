import Foundation
import PutioSDK

@MainActor
public final class PutioRuntime {
  public let session: PutioSessionStore

  let sdk: PutioSDK
  private var watchedObservers: [UUID: AsyncStream<PutioWatchedChange>.Continuation] = [:]
  nonisolated let urlSession: URLSession

  public init(
    clientID: String,
    clientName: String,
    callbackScheme: String = "putio",
    tokenStore: PutioTokenStore,
    signOutIntentStore: PutioSignOutIntentStore = PutioUserDefaultsSignOutIntentStore(),
    accountSnapshotStore: PutioAccountSnapshotStore? = nil,
    urlSession: URLSession = .shared,
    deviceCodePollInterval: Duration = .seconds(3),
    deviceCodeBudgetStore: PutioDeviceCodeBudgetStore = PutioInMemoryDeviceCodeBudgetStore(),
    supportIdentityPlatform: String? = nil,
    apiURL: String? = nil
  ) {
    let sdk = PutioSDK(
      config: apiURL.map {
        PutioSDKConfig(baseURL: $0, clientID: clientID, clientName: clientName)
      } ?? PutioSDKConfig(clientID: clientID, clientName: clientName),
      urlSession: urlSession
    )
    self.sdk = sdk
    self.urlSession = urlSession
    self.session = PutioSessionStore(
      sdk: sdk,
      tokenStore: tokenStore,
      signOutIntentStore: signOutIntentStore,
      accountSnapshotStore: accountSnapshotStore,
      callbackScheme: callbackScheme,
      deviceCodePollInterval: deviceCodePollInterval,
      deviceCodeBudgetStore: deviceCodeBudgetStore,
      supportIdentityPlatform: supportIdentityPlatform
    )
  }

  /// Every watch status put.io stored after this call: a Mark as watched or
  /// unwatched, and each saved resume position.
  public func watchedChanges() -> AsyncStream<PutioWatchedChange> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: PutioWatchedChange.self, bufferingPolicy: .unbounded)
    let id = UUID()
    watchedObservers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor in self?.watchedObservers[id] = nil }
    }
    return stream
  }

  func publishWatched(fileID: PutioFileID, isWatched: Bool, isMark: Bool = false) {
    let change = PutioWatchedChange(fileID: fileID, isWatched: isWatched, isMark: isMark)
    for continuation in watchedObservers.values { continuation.yield(change) }
  }

  /// Reloads the account snapshot, for example to retry the refresh that
  /// follows a committed storage or preferences mutation. See
  /// `PutioSessionStore.isAccountStorageStale` and
  /// `PutioSessionStore.isAccountPreferencesStale`.
  public func refreshAccount() async -> Bool {
    await session.refreshAccount()
  }

  /// A committing operation keeps a decoded success even if the task was
  /// cancelled while the response was in flight: the server already applied
  /// it, and callers must reconcile rather than treat it as never sent.
  func performAuthenticatedOperation<Value>(
    commits: Bool = false,
    loadsFolder: Bool = false,
    _ operation: () async throws -> Value
  ) async throws -> Value {
    let authenticationGeneration = try await requireConfirmedSession(loadsFolder: loadsFolder)

    do {
      try Task.checkCancellation()
      let result = try await operation()
      if !commits { try Task.checkCancellation() }

      guard
        authenticationGeneration == session.authenticationGeneration,
        case .signedIn = session.state
      else {
        throw currentSessionError
      }
      return result
    } catch {
      let sdkError = error as? PutioSDKError
      // put.io rejected the credential even if the caller no longer wants the
      // result; the session still has to end.
      if sdkError?.rejectsToken == true,
        authenticationGeneration == session.authenticationGeneration,
        case .signedIn = session.state
      {
        session.expireSession(after: error)
        throw PutioRuntimeError.sessionExpired
      }

      if Task.isCancelled || isCancellation(error) {
        throw CancellationError()
      }

      guard
        authenticationGeneration == session.authenticationGeneration,
        case .signedIn = session.state
      else {
        throw currentSessionError
      }

      if let rejection = error as? PutioAccountSecurityError { throw rejection }
      if let refusal = error as? PutioPlaybackRouteUnavailable { throw refusal }
      if let refusal = error as? PutioPublicLinkRefusal { throw refusal }
      if let failure = error as? PutioFolderLoadError { throw failure }
      guard let sdkError else {
        throw PutioRuntimeError.unknown
      }
      if sdkError.isNotFound {
        throw PutioRuntimeError.notFound
      }
      if sdkError.isRateLimited {
        throw PutioRuntimeError.rateLimited
      }
      if sdkError.isRetryable {
        throw PutioRuntimeError.transient
      }
      if sdkError.isDecodingFailure {
        throw PutioRuntimeError.invalidResponse
      }
      throw PutioRuntimeError.unknown
    }
  }

  /// Media URLs reach AVFoundation, AirPlay, Cast receivers, and other apps,
  /// so they carry the account's download token, which put.io accepts only
  /// for media and downloads, never the session token. A signed-in account
  /// without one is an invalid response, not a reason to fall back.
  func requireDownloadToken(_ token: String?) throws -> String {
    guard let token, !token.isEmpty, token != sdk.config.token else {
      throw PutioRuntimeError.invalidResponse
    }
    return token
  }

  func fetchDownloadToken() async throws -> String? {
    let account = try await sdk.getAccountInfo(query: PutioAccountInfoQuery(downloadToken: true))
    return try? requireDownloadToken(account.downloadToken)
  }

  @discardableResult
  func requireConfirmedSession(loadsFolder: Bool = false) async throws -> UInt64 {
    let generation = session.authenticationGeneration
    let failure = await session.revalidate()
    guard generation == session.authenticationGeneration else { throw currentSessionError }
    if loadsFolder, let failure = failure as? PutioSDKError,
      Self.folderLoadError(failure) == .offline
    {
      throw PutioFolderLoadError.offline
    }
    guard case .signedIn = session.state else { throw currentSessionError }
    return generation
  }

  var currentSessionError: PutioRuntimeError {
    switch session.state {
    case .signedOut(.sessionExpired): .sessionExpired
    case .signedInUnconfirmed: .transient
    case .unknown, .signedOut, .authenticating, .signedIn, .signingOut: .authenticationRequired
    }
  }

  func snapshot(_ file: PutioFile) -> PutioFileItem {
    PutioFileItem(
      id: PutioFileID(rawValue: file.id),
      parentID: PutioFileID(rawValue: file.parentID),
      name: file.name,
      kind: kind(for: file.type),
      sizeBytes: file.size,
      createdAt: file.createdAt,
      updatedAt: file.updatedAt,
      resumePositionSeconds: file.startFrom,
      isShared: file.isShared || file.isSharedRoot,
      isSharedRoot: file.isSharedRoot,
      durationSeconds: file.metaData.map { Int($0.duration.rounded()) }.flatMap {
        $0 > 0 ? $0 : nil
      },
      playedRule: playedRule
    )
  }

  /// The signed-in account's played rule.
  public var playedRule: PutioPlayedRule {
    guard case .signedIn(let account) = session.state else { return .default }
    return PutioPlayedRule(thresholdPercent: account.playedThresholdPercent)
  }

  func kind(for type: PutioFileType) -> PutioFileKind {
    switch type {
    case .folder:
      .folder
    case .video:
      .video
    case .audio:
      .audio
    case .image:
      .image
    case .pdf:
      .pdf
    case PutioFileType(rawValue: "TEXT"):
      .text
    default:
      .other(type.rawValue)
    }
  }

  private func isCancellation(_ error: Error) -> Bool {
    if error is CancellationError {
      return true
    }
    if let urlError = error as? URLError, urlError.code == .cancelled {
      return true
    }
    if let sdkError = error as? PutioSDKError {
      return isCancellation(sdkError.underlyingError)
    }
    return false
  }
}
