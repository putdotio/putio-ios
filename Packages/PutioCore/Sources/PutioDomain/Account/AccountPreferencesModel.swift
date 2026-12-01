import Foundation
import Observation

public enum PutioAccountPreferenceMutation: Equatable, Sendable {
  case defaultSort(PutioFolderSort)
  case resetFolderSorts
  case trash(Bool)
  case history(Bool)
  case route(String)
  case resumePlayback(Bool)
  case playedThreshold(Int)
  case showSubtitles(Bool)
  case dontAutoSelectSubtitles(Bool)
  case diagnostics(Bool)
  case productAnalytics(Bool)
}

public struct PutioAccountPreferenceActions: Sendable {
  let save:
    @MainActor @Sendable (PutioAccountPreferenceMutation) async throws ->
      PutioAccountPreferencesMutationResult
  let refresh: @MainActor @Sendable () async -> Bool
  let account: @MainActor @Sendable () -> PutioAccountSnapshot?
  let accountRevision: @MainActor @Sendable () -> UInt64
  let isStale: @MainActor @Sendable () -> Bool
  let isUpdating: @MainActor @Sendable () -> Bool

  public init(runtime: PutioRuntime) {
    save = { mutation in
      switch mutation {
      case .defaultSort(let sort): try await runtime.setDefaultFolderSort(sort)
      case .resetFolderSorts: try await runtime.resetFolderSorts()
      case .trash(let enabled): try await runtime.setTrashEnabled(enabled)
      case .history(let enabled): try await runtime.setHistoryEnabled(enabled)
      case .route(let name): try await runtime.setPlaybackRoute(name: name)
      case .resumePlayback(let enabled): try await runtime.setResumePlaybackEnabled(enabled)
      case .playedThreshold(let percent): try await runtime.setPlayedThresholdPercent(percent)
      case .showSubtitles(let show): try await runtime.setSubtitlesVisible(show)
      case .dontAutoSelectSubtitles(let disabled):
        try await runtime.setSubtitleAutoSelectionDisabled(disabled)
      case .diagnostics(let enabled): try await runtime.setDiagnosticsEnabled(enabled)
      case .productAnalytics(let enabled): try await runtime.setProductAnalyticsEnabled(enabled)
      }
    }
    refresh = { await runtime.refreshAccount() }
    account = { runtime.session.state.account }
    accountRevision = { runtime.session.accountSnapshotRevision }
    isStale = { runtime.session.isAccountPreferencesStale }
    isUpdating = { runtime.session.isUpdatingAccountPreferences }
  }

  init(
    save:
      @escaping @MainActor @Sendable (PutioAccountPreferenceMutation) async throws ->
      PutioAccountPreferencesMutationResult,
    refresh: @escaping @MainActor @Sendable () async -> Bool,
    account: @escaping @MainActor @Sendable () -> PutioAccountSnapshot?,
    accountRevision: @escaping @MainActor @Sendable () -> UInt64,
    isStale: @escaping @MainActor @Sendable () -> Bool,
    isUpdating: @escaping @MainActor @Sendable () -> Bool
  ) {
    self.save = save
    self.refresh = refresh
    self.account = account
    self.accountRevision = accountRevision
    self.isStale = isStale
    self.isUpdating = isUpdating
  }
}

public enum PutioSettingSaveOutcome: Equatable, Sendable {
  case saved
  case savedUnconfirmed
  case failed
  case unavailable
  case skipped
}

extension PutioSettingSaveOutcome {
  public func requireSaved() throws {
    switch self {
    case .saved, .savedUnconfirmed: return
    case .skipped: throw CancellationError()
    case .failed, .unavailable: throw PutioSettingNotSaved()
    }
  }
}

public enum PutioAccountSettingsState: Equatable, Sendable {
  case loading
  case failed
  case ready
}

@MainActor
@Observable
public final class PutioAccountPreferencesModel {
  private enum SettingsLoad: Equatable {
    case notStarted
    case loaded
    case failed(accountRevision: UInt64)
  }

  private(set) var saving: PutioAccountPreferenceMutation?
  private var settingsLoad = SettingsLoad.notStarted
  public private(set) var isRefreshing = false
  public private(set) var failure: String?
  public private(set) var failedMutation: PutioAccountPreferenceMutation?
  @ObservationIgnored private let actions: PutioAccountPreferenceActions
  public init(actions: PutioAccountPreferenceActions) {
    self.actions = actions
  }

  public var account: PutioAccountSnapshot? { actions.account() }
  public var isStale: Bool { actions.isStale() }
  public var isSaving: Bool { saving != nil || actions.isUpdating() }
  public var isBusy: Bool { isSaving || isRefreshing }
  public var canSave: Bool { !isBusy && !isStale && account != nil }

  public var settingsState: PutioAccountSettingsState {
    if isRefreshing || settingsLoad == .notStarted { return .loading }
    if isSettingsLoadFailed || (isStale && !isSaving) { return .failed }
    return .ready
  }

  private var isSettingsLoadFailed: Bool {
    guard case .failed(let revision) = settingsLoad else { return false }
    return revision == actions.accountRevision()
  }

  public func loadSettingsIfNeeded() async {
    guard settingsLoad == .notStarted else { return }
    await loadSettings()
  }

  public func loadSettings() async {
    guard !isRefreshing else { return }
    let revision = actions.accountRevision()
    guard account != nil else {
      settingsLoad = .failed(accountRevision: revision)
      return
    }
    isRefreshing = true
    failure = nil
    let task = Task { @MainActor in
      defer { isRefreshing = false }
      settingsLoad = await actions.refresh() ? .loaded : .failed(accountRevision: revision)
    }
    await task.value
  }

  @discardableResult
  public func save(_ mutation: PutioAccountPreferenceMutation) async
    -> PutioSettingSaveOutcome
  {
    guard canSave else { return .skipped }
    saving = mutation
    failure = nil
    failedMutation = nil
    // The view can disappear while disabling History or signing out. Once
    // started, a mutation must settle even when its calling task is cancelled.
    let task = Task { @MainActor () -> PutioSettingSaveOutcome in
      defer { saving = nil }
      do {
        let result = try await actions.save(mutation)
        guard result.accountRefreshed else {
          failure =
            String(
              localized:
                "Saved, but the latest account settings could not be loaded. Refresh to continue.",
              bundle: .module)
          return .savedUnconfirmed
        }
        return .saved
      } catch is PutioPlaybackRouteUnavailable {
        failure = String(
          localized: "That proxy isn’t available for your account. Choose another one.",
          bundle: .module)
        return .unavailable
      } catch {
        guard let message = Self.message(for: error) else { return .skipped }
        if isStale {
          failure = String(
            localized: "Could not confirm your change. Refresh account settings before continuing.",
            bundle: .module)
        } else {
          failure = message
          failedMutation = mutation
        }
        return .failed
      }
    }
    return await task.value
  }

  public func retrySave() async {
    guard let failedMutation else { return }
    await save(failedMutation)
  }

  public func retryRefresh() async {
    guard !isBusy, account != nil else { return }
    isRefreshing = true
    failure = nil
    let task = Task { @MainActor in
      defer { isRefreshing = false }
      if await actions.refresh() {
        settingsLoad = .loaded
      } else if account != nil {
        failure = String(
          localized: "Could not refresh account settings. Try again.", bundle: .module)
      }
    }
    await task.value
  }

  /// Repeats a failed save, or refreshes a stale or unloaded account.
  public func retry() async {
    if isStale || failedMutation == nil {
      await retryRefresh()
    } else {
      await retrySave()
    }
  }

  /// What a settings screen says about the last refresh or save.
  public var statusMessage: String? {
    guard isStale else { return failure }
    return failure ?? Self.staleMessage
  }

  /// The title of the button that runs `retry()`.
  public var retryTitle: String {
    if isRefreshing { return String(localized: "Refreshing…", bundle: .module) }
    return isStale || failedMutation == nil
      ? String(localized: "Refresh account", bundle: .module)
      : String(localized: "Try again", bundle: .module)
  }

  public static var staleMessage: String {
    String(
      localized: "Account settings could not be confirmed. Refresh to continue.", bundle: .module)
  }

  public static var savingTitle: String {
    String(localized: "Saving settings", bundle: .module)
  }

  private static func message(for error: Error) -> String? {
    guard !(error is CancellationError) else { return nil }
    switch error as? PutioRuntimeError {
    case .authenticationRequired, .sessionExpired: return nil
    case .transient:
      return String(localized: "Check your connection and try again.", bundle: .module)
    case .rateLimited:
      return String(
        localized: "put.io is receiving too many requests. Try again shortly.", bundle: .module)
    case .invalidResponse:
      return String(localized: "put.io returned an invalid response. Try again.", bundle: .module)
    case .notFound, .unknown, nil:
      return String(localized: "Could not save account settings. Try again.", bundle: .module)
    }
  }
}

/// Account changes can arrive after the settings screen has been dismissed,
/// including through a storage refresh following an uncertain settings write.
public enum PutioAccountPreferencesReconciliation {
  @MainActor
  public static func apply(
    previous: PutioAccountSnapshot, current: PutioAccountSnapshot,
    folders: PutioFolderRefreshRequests, trash: PutioTrashReconciliation
  ) {
    guard previous.id == current.id else { return }
    if previous.defaultSort != current.defaultSort || previous.trashEnabled != current.trashEnabled
      || previous.rememberVideoTime != current.rememberVideoTime
      || previous.playedThresholdPercent != current.playedThresholdPercent
    {
      folders.requestAllLoadedFolders()
    }
    if previous.trashEnabled && !current.trashEnabled {
      trash.recordEmptied()
    }
  }
}
