import Foundation
import PutioSDK

extension PutioRuntime {
  public func setDefaultFolderSort(_ sort: PutioFolderSort) async throws
    -> PutioAccountPreferencesMutationResult
  {
    try await savePreferences(.init(sortBy: sort.rawValue), defaultSort: sort)
  }

  public func setTrashEnabled(_ enabled: Bool) async throws
    -> PutioAccountPreferencesMutationResult
  {
    try await savePreferences(.init(trashEnabled: enabled), storageChanged: !enabled)
  }

  public func setHistoryEnabled(_ enabled: Bool) async throws
    -> PutioAccountPreferencesMutationResult
  {
    try await savePreferences(.init(historyEnabled: enabled))
  }

  public func listPlaybackRoutes() async throws -> [PutioPlaybackRoute] {
    let routes = try await performAuthenticatedOperation { try await sdk.getRoutes() }
    var names = Set<String>()
    return try routes.map { route in
      guard !route.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        names.insert(route.name).inserted
      else { throw PutioRuntimeError.invalidResponse }
      return PutioPlaybackRoute(name: route.name, description: route.description)
    }
  }

  public func setPlaybackRoute(name: String) async throws -> PutioAccountPreferencesMutationResult {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw PutioRuntimeError.invalidResponse
    }
    return try await savePreferences(.init(tunnelRouteName: name))
  }

  public func setResumePlaybackEnabled(_ enabled: Bool) async throws
    -> PutioAccountPreferencesMutationResult
  {
    try await savePreferences(.init(rememberVideoTime: enabled))
  }

  public func setPlayedThresholdPercent(_ percent: Int) async throws
    -> PutioAccountPreferencesMutationResult
  {
    guard (0...100).contains(percent) else { throw PutioRuntimeError.invalidResponse }
    return try await savePreferences(.init(playedThresholdPercent: percent))
  }

  public func setSubtitlesVisible(_ visible: Bool) async throws
    -> PutioAccountPreferencesMutationResult
  {
    try await savePreferences(.init(hideSubtitles: !visible))
  }

  public func setSubtitleAutoSelectionDisabled(_ disabled: Bool) async throws
    -> PutioAccountPreferencesMutationResult
  {
    try await savePreferences(.init(dontAutoSelectSubtitles: disabled))
  }

  public func setDiagnosticsEnabled(_ enabled: Bool) async throws
    -> PutioAccountPreferencesMutationResult
  {
    try await savePreferences(.init(diagnosticsEnabled: enabled))
  }

  public func setProductAnalyticsEnabled(_ enabled: Bool) async throws
    -> PutioAccountPreferencesMutationResult
  {
    try await savePreferences(.init(productAnalyticsEnabled: enabled))
  }

  public func resetFolderSorts() async throws -> PutioAccountPreferencesMutationResult {
    let generation = try await requireConfirmedSession()
    guard !session.isUpdatingAccountPreferences else { throw PutioRuntimeError.transient }
    session.beginAccountPreferencesUpdate()
    defer {
      session.invalidateFolderSorts(generation: generation)
      session.endAccountPreferencesUpdate(generation: generation)
    }
    let response = try await performAuthenticatedOperation(commits: true) {
      try await sdk.resetFileSpecificSortSettings()
    }
    guard response.status == "OK" else { throw PutioRuntimeError.invalidResponse }
    return await preferencesMutationResult(storageChanged: false)
  }

  private func savePreferences(
    _ patch: PutioAccountSettingsPatch, storageChanged: Bool = false,
    defaultSort: PutioFolderSort? = nil
  ) async throws -> PutioAccountPreferencesMutationResult {
    let generation = try await requireConfirmedSession()
    guard !session.isUpdatingAccountPreferences else { throw PutioRuntimeError.transient }
    session.beginAccountPreferencesUpdate()
    defer { session.endAccountPreferencesUpdate(generation: generation) }
    let response: PutioOKResponse
    var neverSent = false
    do {
      response = try await performAuthenticatedOperation(commits: true) {
        do {
          return try await sdk.saveAccountSettings(.patch(patch))
        } catch let error as PutioSDKError {
          if patch.tunnelRouteName != nil, error.matches(errorType: "UNAVAILABLE_VALUE") {
            throw PutioPlaybackRouteUnavailable()
          }
          neverSent = Self.neverLeftDevice(error)
          throw error
        }
      }
    } catch {
      guard !neverSent, isUnsettledWrite(error), generation == session.authenticationGeneration,
        case .signedIn = session.state
      else { throw error }
      // A lost response does not establish whether the server committed the
      // write. Reconcile before offering another potentially destructive save.
      let refreshed = await session.refreshAccountAfterPreferencesMutation(
        storageChanged: storageChanged)
      guard generation == session.authenticationGeneration,
        case .signedIn(let account) = session.state
      else { throw currentSessionError }
      if refreshed,
        defaultSort.map({ account.defaultSort == $0 }) ?? true,
        patch.trashEnabled.map({ account.trashEnabled == $0 }) ?? true,
        patch.historyEnabled.map({ account.historyEnabled == $0 }) ?? true,
        patch.tunnelRouteName.map({ account.routeName == $0 }) ?? true,
        patch.rememberVideoTime.map({ account.rememberVideoTime == $0 }) ?? true,
        patch.playedThresholdPercent.map({ account.playedThresholdPercent == $0 }) ?? true,
        patch.hideSubtitles.map({ account.hideSubtitles == $0 }) ?? true,
        patch.dontAutoSelectSubtitles.map({ account.dontAutoSelectSubtitles == $0 }) ?? true,
        patch.diagnosticsEnabled.map({ account.diagnosticsEnabled == $0 }) ?? true,
        patch.productAnalyticsEnabled.map({ account.productAnalyticsEnabled == $0 }) ?? true
      {
        return PutioAccountPreferencesMutationResult(accountRefreshed: true)
      }
      throw error
    }
    guard response.status == "OK" else { throw PutioRuntimeError.invalidResponse }
    // These values are acknowledged by the write, even if the following account
    // reload fails. In particular, stale Trash copy must not promise recovery.
    session.applyAcknowledgedPreferences(
      defaultSort: defaultSort, trashEnabled: patch.trashEnabled,
      historyEnabled: patch.historyEnabled, routeName: patch.tunnelRouteName,
      rememberVideoTime: patch.rememberVideoTime,
      hideSubtitles: patch.hideSubtitles, dontAutoSelectSubtitles: patch.dontAutoSelectSubtitles,
      diagnosticsEnabled: patch.diagnosticsEnabled,
      productAnalyticsEnabled: patch.productAnalyticsEnabled,
      playedThresholdPercent: patch.playedThresholdPercent)
    return await preferencesMutationResult(storageChanged: storageChanged)
  }

  /// Whether a failed write may still have been applied. A client-error
  /// rejection or a non-OK status is the server's answer, so an account that
  /// already holds the value does not turn it into a success.
  private func isUnsettledWrite(_ error: any Error) -> Bool {
    if error is CancellationError { return true }
    switch error as? PutioRuntimeError {
    case .transient, .invalidResponse: return true
    default: return false
    }
  }

  static func neverLeftDevice(_ error: PutioSDKError) -> Bool {
    guard let urlError = error.underlyingError as? URLError else { return false }
    switch urlError.code {
    case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
      .dataNotAllowed, .internationalRoamingOff, .callIsActive:
      return true
    default:
      return false
    }
  }

  private func preferencesMutationResult(storageChanged: Bool) async
    -> PutioAccountPreferencesMutationResult
  {
    PutioAccountPreferencesMutationResult(
      accountRefreshed: await session.refreshAccountAfterPreferencesMutation(
        storageChanged: storageChanged))
  }
}
