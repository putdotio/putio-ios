import Foundation

#if canImport(UIKit) && !os(watchOS)
  import PutioCore
  import UIKit
#endif

#if DEBUG
  final class HarnessResponseDeliveryGate: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0

    func begin() -> UInt64 {
      lock.lock()
      generation &+= 1
      let activeGeneration = generation
      lock.unlock()
      return activeGeneration
    }

    func cancel() {
      lock.lock()
      generation &+= 1
      lock.unlock()
    }

    func deliver(generation activeGeneration: UInt64, callbacks: () -> Void) {
      lock.lock()
      guard generation == activeGeneration else {
        lock.unlock()
        return
      }
      callbacks()
      lock.unlock()
    }
  }

  // Deterministic in-process API for signed-in harness scenarios. Anything
  // outside the seeded session and browser surface fails loudly with a named
  // fixture gap.
  final class HarnessSeededAPI: URLProtocol, @unchecked Sendable {
    private struct ActionFolder {
      var name: String
      var parentID: Int
    }

    private struct FilePreferences: Codable {
      var sortBy = "NAME_ASC"
      var historyEnabled = true
      var trashEnabled = true
      var overridesReset = false
      var historyCleared = false
      var routeName = "default"
      var hideSubtitles = false
      var dontAutoSelectSubtitles = false
      var autoplayNextVideo = false
      var rememberVideoTime: Bool?
      var playedThresholdPercent: Int?
      var streamingMethod: String?
      var diagnosticsEnabled = true
      var productAnalyticsEnabled = false
    }

    /// Config document values are process-scoped: the seeded journey never
    /// relaunches across a save.
    private static let configLock = NSLock()
    /// The recorded journey proves autoplay, so the default config document
    /// enables it. The playback-preferences fixture persists the production
    /// default (off) and fails the first save once for retry proof.
    nonisolated(unsafe) private static var autoplayNextVideo = accountSettingsMode == nil
    static let nextEpisodeArgument = "--putio-harness-next-episode"
    static let nextFileFailsArgument = "--putio-harness-next-file-fails"
    private static let servesNextEpisodes = ProcessInfo.processInfo.arguments.contains(
      nextEpisodeArgument)
    nonisolated(unsafe) private static var nextFileFailuresLeft: Int = {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: nextFileFailsArgument),
        arguments.indices.contains(flag + 1)
      else { return 0 }
      return Int(arguments[flag + 1]) ?? 0
    }()
    nonisolated(unsafe) private static var autoplaySaveFailed = false
    /// Unset like a fresh account, so playback holds landscape by default.
    nonisolated(unsafe) private static var autoRotateVideo: Bool? =
      ProcessInfo.processInfo.arguments.contains("--putio-harness-rotate-off") ? false : nil
    static let directPlayArgument = "--putio-harness-direct-play"
    nonisolated(unsafe) private static var streamingMethod: String? =
      failingOriginal != nil || ProcessInfo.processInfo.arguments.contains(directPlayArgument)
      ? "file" : nil
    nonisolated(unsafe) private static var streamingMethodSaveFailed = false
    /// Journeys never meet the analytics prompt: the document answers it
    /// unless a run asks for the prompt, which leaves the key unset.
    nonisolated(unsafe) private static var analyticsPromptAnswered = !ProcessInfo.processInfo
      .arguments.contains(HarnessLaunch.analyticsPromptArgument)

    /// Account security fixtures are process-scoped like config values:
    /// one launch revokes, links, and clears, with one transient failure on
    /// each mutating endpoint for retry proof.
    private static var usesAccountSecurity: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-account-security")
    }
    private static let securityLock = NSLock()
    nonisolated(unsafe) private static var securityTwoFactorEnabled = ProcessInfo.processInfo
      .arguments.contains(twoFactorOnArgument)
    nonisolated(unsafe) private static var securityRevokeFailed = false
    nonisolated(unsafe) private static var securityClearFailed = false
    nonisolated(unsafe) private static var securityGrants:
      [(id: Int, name: String, lastUsedAt: String?, hasIcon: Bool)] = [
        (3001, "put.io for iOS", "2026-11-12T09:41:00", true),
        (42, "put.io for Apple TV", "2026-11-09T12:00:00", true),
        (43, "put.io for Android", "2026-11-08T12:00:00", true),
        (44, "Infuse", "2026-10-30T12:00:00", false),
      ]
    static let twoFactorOnArgument = "--putio-harness-two-factor-on"
    static let twoFactorFlipsInBackgroundArgument =
      "--putio-harness-two-factor-flips-in-background"
    static let accountDestroyedInBackgroundArgument =
      "--putio-harness-account-destroyed-in-background"
    static let securityDeviceCode = "HARN42"
    static let boardDeviceCode = "X7K2QM"
    static let linkDeviceArgument = "--putio-harness-link-device"

    enum LinkDeviceMode: String {
      case hold
      case accept
    }

    private static let linkDeviceMode: LinkDeviceMode? = {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: linkDeviceArgument),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return LinkDeviceMode(rawValue: arguments[flag + 1])
    }()

    static let clearDataArgument = "--putio-harness-clear-data"

    enum ClearDataMode: String {
      case hold
      case accept
      case slow
    }

    private static let clearDataMode: ClearDataMode? = {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: clearDataArgument),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return ClearDataMode(rawValue: arguments[flag + 1])
    }()

    private static let slowClearDelay: TimeInterval = 4

    enum InactiveAccount: String {
      case owner
      case ownerNoDate = "owner-no-date"
      case family
    }

    static let pinsArgument = "--putio-harness-pins"
    private static let pinsKey = "putio.harness.pinned-files.server"
    private static let pinsLock = NSLock()
    nonisolated(unsafe) private static var storedPins: [Int]?

    private static var pinsMode: String? {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: pinsArgument),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return arguments[flag + 1]
    }

    private static func pinsLocked() -> [Int] {
      if let storedPins { return storedPins }
      let seeded: [Int]
      switch pinsMode {
      case "three": seeded = [seasonFolderID, 410, 412]
      case "home": seeded = [410, 412]
      case "seven": seeded = [seasonFolderID, 410, 412, 411, 413, imageFileID, 441]
      case "gone": seeded = [seasonFolderID, 999, 412]
      case "keep": seeded = UserDefaults.standard.array(forKey: pinsKey) as? [Int] ?? []
      default: seeded = []
      }
      storedPins = seeded
      UserDefaults.standard.set(seeded, forKey: pinsKey)
      return seeded
    }

    private static func readPins() -> (Int, String) {
      guard pinsMode != "fail" else {
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_PINS_UNAVAILABLE",
            message: "Pins fail to load for the absent-section proof")
        )
      }
      let pins = pinsLock.withLock { pinsLocked() }
      return (200, #"{"status":"OK","value":[\#(pins.map(String.init).joined(separator: ","))]}"#)
    }

    private static func writePins(request: URLRequest) -> (Int, String) {
      guard let values = requestPayload(request)?["value"] as? [Int] else {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "HARNESS_INVALID_PINS", message: "value must list file ids")
        )
      }
      pinsLock.withLock {
        storedPins = values
        UserDefaults.standard.set(values, forKey: pinsKey)
      }
      return (200, #"{"status":"OK"}"#)
    }

    static let searchHistoryArgument = "--putio-harness-search-history"
    private static let searchHistoryLock = NSLock()
    nonisolated(unsafe) private static var searchHistory =
      searchHistoryMode == nil ? [] : boardSearches
    nonisolated(unsafe) private static var searchHistoryWriteFailed = false
    private static let boardSearches = ["low tide", "northbound", "mp3", "static bloom"]

    private static var searchHistoryMode: String? {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: searchHistoryArgument),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return arguments[flag + 1]
    }

    private static func readSearchHistory() -> (Int, String) {
      let terms = searchHistoryLock.withLock { searchHistory }
      let data =
        (try? JSONSerialization.data(withJSONObject: ["status": "OK", "value": terms])) ?? Data()
      return (200, String(decoding: data, as: UTF8.self))
    }

    private static func readSearchHistoryEnabled() -> (Int, String) {
      (200, #"{"status":"OK","value":\#(searchHistoryMode != "off")}"#)
    }

    private static func writeSearchHistory(request: URLRequest) -> (Int, String) {
      guard let terms = requestPayload(request)?["value"] as? [String] else {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "HARNESS_INVALID_SEARCH_HISTORY",
            message: "value must list search terms")
        )
      }
      return searchHistoryLock.withLock {
        if searchHistoryMode == "fail-write", !searchHistoryWriteFailed {
          searchHistoryWriteFailed = true
          return (
            503,
            fixtureError(
              statusCode: 503, type: "HARNESS_SEARCH_HISTORY_WRITE",
              message: "The first recent-search write fails for the failure proof")
          )
        }
        searchHistory = terms
        return (200, #"{"status":"OK"}"#)
      }
    }

    static let inactiveAccountArgument = "--putio-harness-account-inactive"
    static let accountRenewsInBackgroundArgument = "--putio-harness-account-renews-in-background"
    static let inactiveAccountDeletionDays = 12
    static let storageFullArgument = "--putio-harness-account-storage-full"

    private static var storageFull: Bool {
      ProcessInfo.processInfo.arguments.contains(storageFullArgument)
    }

    static let storageAlmostFullArgument = "--putio-harness-account-storage-almost-full"

    private static var storageAlmostFull: Bool {
      ProcessInfo.processInfo.arguments.contains(storageAlmostFullArgument)
    }

    private static var inactiveAccount: InactiveAccount? {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: inactiveAccountArgument),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return InactiveAccount(rawValue: arguments[flag + 1])
    }

    private static let accountRenewalLock = NSLock()
    nonisolated(unsafe) private static var accountRenewed = false
    nonisolated(unsafe) private static var accountDestroyed = false
    nonisolated(unsafe) private static var backgroundObserver: NSObjectProtocol?

    static func observeBackgroundChanges() {
      #if canImport(UIKit) && !os(watchOS)
        let arguments = ProcessInfo.processInfo.arguments
        let renews = arguments.contains(accountRenewsInBackgroundArgument)
        let flipsTwoFactor = arguments.contains(twoFactorFlipsInBackgroundArgument)
        let destroys = arguments.contains(accountDestroyedInBackgroundArgument)
        guard renews || flipsTwoFactor || destroys, backgroundObserver == nil else { return }
        backgroundObserver = NotificationCenter.default.addObserver(
          forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { _ in
          accountRenewalLock.withLock {
            if renews { accountRenewed = true }
            if destroys { accountDestroyed = true }
          }
          if flipsTwoFactor { securityLock.withLock { securityTwoFactorEnabled.toggle() } }
        }
      #endif
    }

    static var refusesPlayback: Bool {
      inactiveAccount != nil && !accountRenewalLock.withLock { accountRenewed }
    }

    private static var isAccountDestroyed: Bool {
      accountRenewalLock.withLock { accountDestroyed }
    }

    private static var accountStatusFieldsLocked: String {
      let renewed = accountRenewalLock.withLock { accountRenewed }
      guard let inactiveAccount, !renewed else {
        return accountStatusFields(status: "active", subAccount: false, deletion: "")
      }
      let deletion: String
      switch inactiveAccount {
      case .ownerNoDate:
        deletion = ""
      case .owner, .family:
        let calendar = Calendar.current
        let day =
          calendar.date(
            byAdding: DateComponents(day: inactiveAccountDeletionDays, hour: 12),
            to: calendar.startOfDay(for: .now)) ?? .now
        deletion = ISO8601DateFormatter().string(from: day)
      }
      return accountStatusFields(
        status: "inactive", subAccount: inactiveAccount == .family, deletion: deletion)
    }

    private static func accountStatusFields(
      status: String, subAccount: Bool, deletion: String
    ) -> String {
      #""account_status": "\#(status)", "account_active": \#(status == "active"), "#
        + #""is_sub_account": \#(subAccount), "files_will_be_deleted_at": "\#(deletion)","#
    }

    /// The tvOS journey proves History gating follows an account change made
    /// elsewhere: once History is cleared, account loads report it off.
    private static var historyDisablesAfterClear: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-history-disabled-after-clear")
    }

    private static var historyDisablesAfterLoad: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-history-off-after-load")
    }

    private enum AccountSettingsMode: String {
      case slowLoad = "slow-load"
      case failLoad = "fail-load"
      case failLoads = "fail-loads"
    }

    private enum AccountSettingsFault {
      case unavailable
      case offline
    }

    private static let accountSettingsMode: AccountSettingsMode? = {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: "--putio-harness-account-settings"),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return AccountSettingsMode(rawValue: arguments[flag + 1])
    }()
    nonisolated(unsafe) private static var accountInfoRequests = 0
    static let accountSettingsReleaseNotification = "io.put.harness.account-settings-release"
    static var holdsAccountSettingsLoads: Bool { accountSettingsMode == .slowLoad }
    nonisolated(unsafe) private static var heldAccountSettingsLoads: [@Sendable () -> Void] = []
    nonisolated(unsafe) private static var accountSettingsReleased = false
    private static let accountSettingsReleaseObserver: Void = {
      CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), nil,
        { _, _, _, _, _ in HarnessSeededAPI.releaseAccountSettingsLoads() },
        accountSettingsReleaseNotification as CFString, nil, .deliverImmediately)
    }()

    enum ProxyMode: String {
      case ready
      case slow
      case refused
    }

    static let proxyArgument = "--putio-harness-proxy"
    private static let proxyRoutesDelay: TimeInterval = 6
    private static let proxyRoutes = [
      ("default", "Amsterdam (Direct)"), ("cdn77", "cdn77 (Automatic)"),
      ("Amsterdam", "Amsterdam"), ("London", "London"), ("Los Angeles", "Los Angeles"),
      ("Montreal", "Montreal"), ("New York", "New York"), ("Oregon", "Oregon"), ("Utah", "Utah"),
      ("Washington, D.C.", "Washington, D.C."),
    ]

    private static var seededRouteName: String { proxyMode == nil ? "default" : "cdn77" }

    private static let proxyMode: ProxyMode? = {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: proxyArgument),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return ProxyMode(rawValue: arguments[flag + 1])
    }()
    nonisolated(unsafe) private static var accountSettingsAutoplaySaves = 0

    private static let preferencesKey = "putio.harness.file-preferences.server"
    private static var usesFilePreferences: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-file-preferences")
        || ProcessInfo.processInfo.arguments.contains("--putio-harness-playback-preferences")
    }
    nonisolated(unsafe) private static var filePreferences: FilePreferences?

    private static func castMasterPlaylist(url: URL) -> String {
      let capped =
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .contains { $0.name == "max_subtitle_count" && $0.value == "0" } ?? false
      let hidden = capped || filePreferences?.hideSubtitles == true
      let defaults = filePreferences?.dontAutoSelectSubtitles == true ? "NO" : "YES"
      let subtitles =
        hidden
        ? []
        : [
          #"#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs0",LANGUAGE="en",NAME="English",AUTOSELECT=\#(defaults),DEFAULT=\#(defaults),URI="en.m3u8""#,
          #"#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs0",LANGUAGE="tr",NAME="Turkish",AUTOSELECT=NO,DEFAULT=NO,URI="tr.m3u8""#,
        ]
      return
        (["#EXTM3U"] + subtitles + [
          #"#EXT-X-STREAM-INF:BANDWIDTH=2030,RESOLUTION=320x180,SUBTITLES="subs0""#, "video.m3u8",
        ]).joined(separator: "\n")
    }

    nonisolated(unsafe) private static var preferencesSaveFailed = false
    nonisolated(unsafe) private static var preferencesRefreshFailed = false
    nonisolated(unsafe) private static var preferencesSortCommitted = false
    nonisolated(unsafe) private static var preferencesRouteCommitted = false
    nonisolated(unsafe) private static var preferencesRoutesFailed = false

    // Caller holds fileActionsLock. The separate namespace represents the fixture server across launches.
    private static func prepareFilePreferencesLocked() {
      guard usesFilePreferences, filePreferences == nil else { return }
      if ProcessInfo.processInfo.arguments.contains("--putio-harness-reset-file-preferences") {
        UserDefaults.standard.removeObject(forKey: preferencesKey)
      }
      let stored = UserDefaults.standard.data(forKey: preferencesKey)
      filePreferences =
        stored.flatMap { try? JSONDecoder().decode(FilePreferences.self, from: $0) }
        ?? FilePreferences()
      trashEnabled = filePreferences?.trashEnabled ?? true
      historyCleared = filePreferences?.historyCleared ?? false
      if !trashEnabled { trashFolders = [:] }
    }

    private static func persistFilePreferencesLocked() {
      guard let filePreferences, let data = try? JSONEncoder().encode(filePreferences) else {
        return
      }
      UserDefaults.standard.set(data, forKey: preferencesKey)
    }

    private static var autoplayConfigValue: Bool {
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      prepareFilePreferencesLocked()
      return usesFilePreferences ? filePreferences?.autoplayNextVideo ?? false : autoplayNextVideo
    }

    private static func updateAutoplayConfig(request: URLRequest) -> (Int, String) {
      guard let value = requestPayload(request)?["value"] as? Bool else {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "HARNESS_INVALID_AUTOPLAY",
            message: "value must be a boolean")
        )
      }
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      prepareFilePreferencesLocked()
      guard usesFilePreferences else {
        autoplayNextVideo = value
        return (200, #"{"status":"OK"}"#)
      }
      if !autoplaySaveFailed {
        autoplaySaveFailed = true
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_AUTOPLAY_SAVE_RETRY",
            message: "Retry saving autoplay")
        )
      }
      filePreferences?.autoplayNextVideo = value
      persistFilePreferencesLocked()
      return (200, #"{"status":"OK"}"#)
    }

    private static var streamingMethodConfigValue: String? {
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      prepareFilePreferencesLocked()
      return usesFilePreferences ? filePreferences?.streamingMethod : streamingMethod
    }

    private static func updateStreamingMethodConfig(request: URLRequest) -> (Int, String) {
      guard let value = requestPayload(request)?["value"] as? String,
        ["hls", "file"].contains(value)
      else {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "HARNESS_INVALID_STREAMING_METHOD",
            message: "value must be hls or file")
        )
      }
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      prepareFilePreferencesLocked()
      guard usesFilePreferences else {
        streamingMethod = value
        return (200, #"{"status":"OK"}"#)
      }
      if !streamingMethodSaveFailed {
        streamingMethodSaveFailed = true
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_STREAMING_METHOD_SAVE_RETRY",
            message: "Retry saving the playback method")
        )
      }
      filePreferences?.streamingMethod = value
      persistFilePreferencesLocked()
      return (200, #"{"status":"OK"}"#)
    }

    private static func updateFilePreferences(request: URLRequest) -> (Int, String) {
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      prepareFilePreferencesLocked()
      guard usesFilePreferences, let payload = requestPayload(request),
        !payload.isEmpty,
        Set(payload.keys).isSubset(of: [
          "sort_by", "trash_enabled", "history_enabled", "tunnel_route_name", "hide_subtitles",
          "dont_autoselect_subtitles", "diagnostics_enabled", "product_analytics_enabled",
          "start_from", "played_threshold_percent",
        ])
      else {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "HARNESS_SETTINGS_INPUT",
            message: "Expected a file-preferences patch")
        )
      }
      if !preferencesSaveFailed {
        preferencesSaveFailed = true
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_SETTINGS_SAVE", message: "Retry saving preferences")
        )
      }
      if let sort = payload["sort_by"] as? String {
        if preferencesSortCommitted, sort == filePreferences?.sortBy {
          return (
            409,
            fixtureError(
              statusCode: 409, type: "HARNESS_SETTINGS_ALREADY_COMMITTED",
              message: "Refresh the account instead of repeating the committed save")
          )
        }
        filePreferences?.sortBy = sort
        preferencesSortCommitted = true
      }
      if let route = payload["tunnel_route_name"] as? String {
        if preferencesRouteCommitted, route == filePreferences?.routeName {
          return (
            409,
            fixtureError(
              statusCode: 409, type: "HARNESS_SETTINGS_ALREADY_COMMITTED",
              message: "Refresh instead of repeating a committed route write")
          )
        }
        filePreferences?.routeName = route
        preferencesRouteCommitted = true
      }
      if let hidden = payload["hide_subtitles"] as? Bool { filePreferences?.hideSubtitles = hidden }
      if let remembers = payload["start_from"] as? Bool {
        filePreferences?.rememberVideoTime = remembers
        if !remembers {
          playbackPositionLock.withLock {
            playbackPositions = playbackPositions.mapValues { _ in 0 }
          }
        }
      }
      if let threshold = payload["played_threshold_percent"] as? Int {
        filePreferences?.playedThresholdPercent = threshold
      }
      if let diagnostics = payload["diagnostics_enabled"] as? Bool {
        filePreferences?.diagnosticsEnabled = diagnostics
      }
      if let analytics = payload["product_analytics_enabled"] as? Bool {
        filePreferences?.productAnalyticsEnabled = analytics
      }
      if let disabled = payload["dont_autoselect_subtitles"] as? Bool {
        filePreferences?.dontAutoSelectSubtitles = disabled
      }
      if let history = payload["history_enabled"] as? Bool {
        filePreferences?.historyEnabled = history
        if !history {
          historyCleared = true
          filePreferences?.historyCleared = true
        }
      }
      if let trash = payload["trash_enabled"] as? Bool {
        filePreferences?.trashEnabled = trash
        trashEnabled = trash
        if !trash {
          trashFreedBytes += Int64(trashFolders.count) * trashFolderBytes
          trashFolders = [:]
        }
      }
      persistFilePreferencesLocked()
      return (200, #"{"status":"OK"}"#)
    }

    private static func securityFixture(_ body: () -> (Int, String)) -> (Int, String) {
      guard usesAccountSecurity else {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "HARNESS_SECURITY_MODE",
            message: "Account security fixture is required")
        )
      }
      return securityLock.withLock(body)
    }

    private static func revokedGrantID(from path: String) -> Int? {
      let parts = path.split(separator: "/")
      guard parts.count == 5, parts[0] == "v2", parts[1] == "oauth", parts[2] == "grants",
        parts[4] == "delete"
      else { return nil }
      return Int(parts[3])
    }

    private static func revokeGrant(_ id: Int) -> (Int, String) {
      securityFixture {
        if id == 42, !securityRevokeFailed {
          securityRevokeFailed = true
          return (
            503,
            fixtureError(statusCode: 503, type: "HARNESS_REVOKE_RETRY", message: "Retry revoking")
          )
        }
        guard securityGrants.contains(where: { $0.id == id }) else {
          return (404, fixtureError(statusCode: 404, type: "NotFound", message: "No such grant"))
        }
        securityGrants.removeAll { $0.id == id }
        return (200, #"{"status":"OK"}"#)
      }
    }

    private static func servesAppIcon(_ request: URLRequest) -> Bool {
      guard usesAccountSecurity, request.httpMethod == "GET",
        let parts = request.url?.path.split(separator: "/"),
        parts.count == 5, parts[0] == "v2", parts[1] == "oauth", parts[2] == "apps",
        parts[4] == "icon", let id = Int(parts[3])
      else { return false }
      return securityLock.withLock { securityGrants.contains { $0.id == id && $0.hasIcon } }
    }

    // Account info reads security state under fileActionsLock, so this never
    // touches file state while holding securityLock.
    private static func clearAccountData(request: URLRequest) -> (Int, String) {
      guard let payload = requestPayload(request) as? [String: Bool],
        Set(payload.keys) == clearKeys
      else {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "HARNESS_CLEAR_INPUT", message: "Expected every clear flag")
        )
      }
      let outcome = securityFixture {
        if !securityClearFailed, clearDataMode == nil {
          securityClearFailed = true
          return (
            503,
            fixtureError(statusCode: 503, type: "HARNESS_CLEAR_RETRY", message: "Retry clearing")
          )
        }
        return (200, #"{"status":"OK"}"#)
      }
      guard outcome.0 == 200 else { return outcome }
      fileActionsLock.withLock {
        if payload["history"] == true { historyCleared = true }
        if payload["trash"] == true {
          trashFreedBytes += Int64(trashFolders.count) * trashFolderBytes
          trashFolders = [:]
        }
      }
      return outcome
    }

    private static let clearKeys: Set<String> = [
      "files", "finished_transfers", "active_transfers", "rss_feeds", "rss_logs", "history",
      "trash", "friends",
    ]

    private static func resetFileSorts() -> (Int, String) {
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      guard usesFilePreferences else {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "HARNESS_SETTINGS_MODE",
            message: "File preferences fixture is required")
        )
      }
      prepareFilePreferencesLocked()
      folderSorts = [:]
      persistFolderSortsLocked()
      filePreferences?.overridesReset = true
      persistFilePreferencesLocked()
      return (200, #"{"status":"OK"}"#)
    }

    nonisolated(unsafe) static var isEnabled = false
    /// Journeys hold some responses in flight for seconds so they can observe
    /// progress and retry states. Hosted tests turn this off.
    nonisolated(unsafe) static var delaysResponses = true
    /// `--putio-harness-trash-disabled` starts the account with Trash off,
    /// so file menus offer a confirmed permanent delete. A repeated delete
    /// of Videos then fails, so a duplicate request shows.
    private static var trashDisabledAtLaunch: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-trash-disabled")
    }
    nonisolated(unsafe) static var trashEnabled = !trashDisabledAtLaunch
    private static var refusesWatchedEpisode: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-watched-refusal")
    }
    private static var refusesBulkSeasonTrash: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-bulk-trash-refusal")
    }
    private static let initialPlaybackPositions = [411: 90, 412: 520, 414: 37, 442: 1_260]
    nonisolated(unsafe) private static var playbackPositions = initialPlaybackPositions
    nonisolated(unsafe) private static var watchedUpdateFailurePending = true
    nonisolated(unsafe) private static var conversionStarted = false
    nonisolated(unsafe) private static var conversionCompleted = false
    nonisolated(unsafe) private static var conversionStartAttempts = 0
    nonisolated(unsafe) private static var conversionStatusLoads = 0
    nonisolated(unsafe) private static var conversionCancelled = false
    nonisolated(unsafe) private static var episodeConversionReads = 0
    nonisolated(unsafe) private static var episodeConversionCompleted = false
    nonisolated(unsafe) private static var harnessFolderDeleted = false
    nonisolated(unsafe) private static var harnessFolderName = "Videos"
    nonisolated(unsafe) private static var actionFolders: [Int: ActionFolder] = [:]
    nonisolated(unsafe) private static var trashFolders = initialTrashFolders
    nonisolated(unsafe) private static var nextActionFolderID = 415
    nonisolated(unsafe) private static var historyRootLoads = 0
    nonisolated(unsafe) private static var historyListRequests = 0
    nonisolated(unsafe) private static var historyPageFailed = false
    nonisolated(unsafe) private static var historyDeleteFailed = false
    nonisolated(unsafe) private static var historyClearFailed = false
    nonisolated(unsafe) private static var historyDeletedIDs: Set<Int> = []
    nonisolated(unsafe) private static var historyCleared = false
    nonisolated(unsafe) private static var deepLinkLookupFailed = false
    /// `--putio-harness-offline-positions-fail` makes the seeded root video's
    /// start-from set return 503 so the downloads journey proves local
    /// recording and sync; other files keep reporting normally.
    private static var offlinePositionsFail: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-offline-positions-fail")
    }
    private static var downloadTokenField: String {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-download-token-missing")
        ? "" : #""download_token": "harness-download-token","#
    }
    private static var usesPreviews: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-previews")
    }
    private static var usesBoardDocument: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-board-document-name")
    }
    private static var documentName: String {
      usesBoardDocument ? "field-notes-march-2026.pdf" : "Field Notes.pdf"
    }
    private static var documentSize: Int { usesBoardDocument ? 1_100_000 : 1_048_576 }
    private static var documentCreatedAt: String {
      usesBoardDocument ? "2026-03-18T10:00:00Z" : "2026-08-28T10:00:00Z"
    }
    private static var documentUpdatedAt: String {
      usesBoardDocument ? "2026-03-18T10:00:00Z" : "2026-08-29T10:00:00Z"
    }
    nonisolated(unsafe) private static var longPreviewLookups = 0
    nonisolated(unsafe) private static var externalPlaybackFailurePending =
      ProcessInfo.processInfo.arguments.contains("--putio-harness-vlc-resolution-fails-once")
    nonisolated(unsafe) private static var createFolderFailurePending =
      ProcessInfo.processInfo.arguments.contains("--putio-harness-create-folder-fails-once")
    nonisolated(unsafe) private static var searchRetryFailed = false
    /// `--putio-harness-tv-browse` adds an empty folder and one whose first
    /// listing fails to the root, fails the root's first continuation and
    /// adds a second file to that page, and adds a root row once the Harness
    /// Folder is opened, and fails the root video's first delete, so the tvOS
    /// browser journey records empty, error, recovery, failed and later-page
    /// deletion, and refetch-on-return states.
    private static var usesTVBrowse: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-tv-browse")
    }
    static let tvEmptyFolderID = 423
    private static var servesNestedMovieSubtitle: Bool {
      #if os(tvOS)
        true
      #else
        false
      #endif
    }
    private static var servesPlaybackScreenshots: Bool {
      #if os(tvOS)
        true
      #else
        false
      #endif
    }
    private static var usesFolderStates: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-folder-states")
    }
    private static var emptyFolderName: String { usesTVBrowse ? "Drafts" : "Empty" }
    static let pagingFolderID = 460
    static let pagingFileCount = 450
    private static let pagingCursorPrefix = "paging-folder-offset-"
    nonisolated(unsafe) private static var pagingSecondPageFailed = false
    private static var holdsSeasonListing: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-hold-season-listing")
    }
    private static var holdsRootListing: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-hold-root-listing")
    }
    private static var holdsSeasonContinuation: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-season-more-held")
    }
    private static var holdsSearch: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-hold-search")
    }
    private static var searchesOffline: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-search-offline")
    }
    private static let downloadsFixture: String? = {
      let arguments = HarnessLaunch.arguments
      guard let flag = arguments.firstIndex(of: "--putio-harness-downloads"),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return arguments[flag + 1]
    }()
    private static let listsOnlySeasonVideos = downloadsFixture?.hasPrefix("file-") == true
    private static let downloadsNetworkLock = NSLock()
    nonisolated(unsafe) private static var downloadsNetworkCut =
      downloadsFixture == "offline" || cutsNetwork
    private static var downloadsOffline: Bool {
      downloadsNetworkLock.withLock { downloadsNetworkCut }
    }

    static func restoreDownloadsNetwork() {
      downloadsNetworkLock.withLock { downloadsNetworkCut = false }
    }
    private static let cutsNetwork = HarnessLaunch.arguments.contains(
      "--putio-harness-network-cut")
    private static let cutRequestLock = NSLock()
    nonisolated(unsafe) private static var cutRequests: [String] = []

    static func cutRequestCount() -> Int {
      cutRequestLock.withLock { cutRequests.count }
    }

    static func cutRequestPaths() -> [String] {
      cutRequestLock.withLock { cutRequests }
    }

    private static func recordCutRequest(_ request: URLRequest) {
      let entry = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
      cutRequestLock.withLock { cutRequests.append(entry) }
    }

    private static let cutsSession = HarnessLaunch.arguments.contains(
      "--putio-harness-session-cut")

    private static func reachesOffline(_ url: URL) -> Bool {
      !cutsSession && (url.path.hasPrefix("/v2/oauth2/") || url.path == "/v2/account/info")
    }

    static func observeSessionCutRestore() {
      guard cutsSession else { return }
      CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), nil,
        { _, _, _, _, _ in HarnessSeededAPI.restoreDownloadsNetwork() },
        "io.put.harness.downloads-network-restore" as CFString, nil, .deliverImmediately)
    }
    private static var failsSearchContinuation: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-search-more-fails")
    }
    private static var failsSeasonContinuation: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-season-more-fails")
    }
    static let seasonContinuationCursor = "season-page-2"
    static let tvFlakyFolderID = 424
    nonisolated(unsafe) private static var tvRootContinuationFailed = false
    nonisolated(unsafe) private static var tvFlakyFolderFailed = false
    nonisolated(unsafe) private static var tvSeasonPackTrashed = false
    nonisolated(unsafe) private static var tvHarnessFolderOpened = false
    static let tvSecondPageFileID = 426
    static let tvArrivedFileID = 427
    /// `--putio-harness-tv-move` adds Documentaries to the root, whose first
    /// listing fails, with Nature, Space and True crime inside, and puts two
    /// files beside The Glass Orchard (2021).mkv, so the tvOS Move boards show each sheet
    /// state and the moved banner.
    private static var usesTVMove: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-tv-move")
    }
    static let tvDocumentariesFolderID = 480
    static let tvNatureFolderID = 481
    static let tvSpaceFolderID = 482
    static let tvTrueCrimeFolderID = 483
    static let tvNestedSubtitleFileID = 484
    static let tvNestedPosterFileID = 485
    nonisolated(unsafe) private static var tvDocumentariesFailed = false
    /// Files the tvOS Move journeys moved, by destination folder.
    nonisolated(unsafe) private static var tvMovedFileParents: [Int: Int] = [:]
    private static var tvMovableFileIDs: Set<Int> {
      Set((usesTVBrowse ? [425] : []) + (usesTVMove ? [411] : []))
    }
    nonisolated(unsafe) private static var emptySearchLoads = 0
    nonisolated(unsafe) private static var searchRequests: [String] = []
    nonisolated(unsafe) private static var searchContinuationFailed = false
    nonisolated(unsafe) private static var renameAttempts = 0
    nonisolated(unsafe) private static var galleryEdits: [Int: (name: String, parentID: Int)] = [:]
    nonisolated(unsafe) private static var galleryRenameAttempts = 0
    nonisolated(unsafe) private static var galleryRemoved: [Int: Bool] = [:]
    nonisolated(unsafe) private static var logoutFails = false
    private enum FolderFault: Equatable {
      case status(Int)
      case offline
    }
    nonisolated(unsafe) private static var folderFaults = parseFolderFaults(
      ProcessInfo.processInfo.arguments)
    nonisolated(unsafe) private static var sessionExpiryPending = ProcessInfo.processInfo
      .arguments.contains("--putio-harness-session-expires")
    nonisolated(unsafe) private static var restoreOfflinePending = ProcessInfo.processInfo
      .arguments.contains("--putio-harness-restore-offline-once")
    nonisolated(unsafe) private static var bulkDeleteFailureDelivered = false
    nonisolated(unsafe) private static var offlineOriginalTrashed = false
    nonisolated(unsafe) private static var tvRootVideoDeleteFailureDelivered = false
    nonisolated(unsafe) private static var ambiguousMoveFailureDelivered = false
    nonisolated(unsafe) private static var partialMoveFailureDelivered = false
    nonisolated(unsafe) private static var movedSubtitleParents: [Int: Int] = [:]
    nonisolated(unsafe) private static var renamedSeasonSubtitles: [Int: String] = [:]
    private static var holdsMoveFolders: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-hold-move-folders")
    }
    nonisolated(unsafe) private static var trashDeleteFailureDelivered = false
    nonisolated(unsafe) private static var trashEmptyFailureDelivered = false
    private static var trashHitsChildrenLimit: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-trash-limit")
        || trashLimitArrivesLate
    }
    private static var trashLimitArrivesLate: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-trash-limit-late")
    }
    private static var settingsStayUnconfirmed: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-unconfirmed-settings")
    }
    nonisolated(unsafe) private static var settingsSaved = false
    nonisolated(unsafe) private static var removedSeasonFileIDs: Set<Int> = []
    nonisolated(unsafe) private static var trashedSeasonFileIDs: Set<Int> = []
    nonisolated(unsafe) private static var seasonDeleteFailureDelivered = false
    static let seasonDeleteFailureFileID = 444
    nonisolated(unsafe) private static var trashListRequests = 0
    // Server-side sort per folder id; only keys the app can decode are stored.
    nonisolated(unsafe) private static var folderSorts: [Int: String] = persistedFolderSorts()
    nonisolated(unsafe) private static var seasonSortFailureDelivered = false
    private static let folderSortsKey = "putio.harness.folder-sorts.server"
    private static var persistsFolderSorts: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-persist-folder-sorts")
    }

    private static func persistedFolderSorts() -> [Int: String] {
      guard persistsFolderSorts else { return [:] }
      if ProcessInfo.processInfo.arguments.contains("--putio-harness-reset-folder-sorts") {
        UserDefaults.standard.removeObject(forKey: folderSortsKey)
        return [:]
      }
      let stored = UserDefaults.standard.dictionary(forKey: folderSortsKey) as? [String: String]
      return Dictionary(
        uniqueKeysWithValues: (stored ?? [:]).compactMap { key, value in
          Int(key).map { ($0, value) }
        })
    }

    private static func persistFolderSortsLocked() {
      guard persistsFolderSorts else { return }
      UserDefaults.standard.set(
        Dictionary(uniqueKeysWithValues: folderSorts.map { (String($0.key), $0.value) }),
        forKey: folderSortsKey)
    }
    nonisolated(unsafe) private static var trashEmptyRefreshFailed = false
    // Bytes freed by permanent deletions; account storage reflects them.
    nonisolated(unsafe) private static var trashFreedBytes: Int64 = 0
    // The account refresh right after emptying fails once so the journey
    // proves storage catches up on the next load.
    nonisolated(unsafe) private static var accountRefreshFailuresRemaining = 0
    private static let trashFolderBytes: Int64 = 1_073_741_824
    private static let diskTotalBytes: Int64 = 1_099_511_627_776
    private static let diskUsedBytes: Int64 = 30_617_800_704
    private static let playbackPositionLock = NSLock()
    private static let conversionLock = NSLock()
    private static let fileActionsLock = NSLock()
    private static let galleryLock = NSLock()
    private static let logoutLock = NSLock()
    private let deliveryGate = HarnessResponseDeliveryGate()

    static let token = "putio-harness-session-token"
    // Device-code sign-in: the first code stays pending for three polls and
    // then expires. The second code's first three polls fail offline, the
    // next is pending, and the one after approves it. Later codes stay pending. The margin
    // lets the UI test observe each state.
    static let expiringDeviceCode = "TVXP1"
    static let approvedDeviceCode = "TVOK2"
    private static let offlineDeviceCodePolls = 3
    /// Signed-out launches show a code that never expires or signs in.
    static let pendingDeviceCode = "TVWT1"
    nonisolated(unsafe) static var holdsDeviceCodes = false
    private static let deviceCodeLock = NSLock()
    nonisolated(unsafe) private static var deviceCodesIssued = 0
    nonisolated(unsafe) private static var deviceCodePolls: [String: Int] = [:]
    static let bulkDeleteFailureFolderID = 416
    static let ambiguousMoveFailureFolderID = 418
    /// Reported as failed in the first batched move that includes it.
    static let partialMoveFailureFolderID = 416
    static let trashRestoreFolderID = 419
    static let trashDeleteFolderID = 420
    static let trashEmptyFolderID = 421
    private static let bulkDeleteProgressFolderIDs: Set<Int> = [416, 417]

    /// Fails the next account load once, for recovery tests.
    static func failNextAccountRefresh() {
      fileActionsLock.withLock { accountRefreshFailuresRemaining = 1 }
    }

    private static func consumeSessionExpiry() -> Bool {
      logoutLock.withLock {
        defer { sessionExpiryPending = false }
        return sessionExpiryPending
      }
    }

    private static func parseFolderFaults(_ arguments: [String])
      -> (folderID: Int, pending: [FolderFault])?
    {
      guard let flag = arguments.firstIndex(of: "--putio-harness-folder-fault"),
        arguments.indices.contains(flag + 1)
      else { return nil }
      let parts = arguments[flag + 1].split(separator: "@")
      guard parts.count == 2, let folderID = Int(parts[1]) else { return nil }
      let faults = parts[0].split(separator: ",").compactMap { token -> FolderFault? in
        token == "offline" ? .offline : Int(token).map(FolderFault.status)
      }
      return (folderID, faults)
    }

    private static func consumeFolderFault(for request: URLRequest) -> FolderFault? {
      guard request.httpMethod == "GET", let url = request.url, url.path == "/v2/files/list"
      else { return nil }
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      guard !query.contains(where: { $0.name == "file_type" }) else { return nil }
      return logoutLock.withLock {
        guard let faults = folderFaults, !faults.pending.isEmpty,
          query.contains(where: { $0.name == "parent_id" && $0.value == "\(faults.folderID)" })
        else { return nil }
        folderFaults?.pending.removeFirst()
        return faults.pending.first
      }
    }

    private static func consumeRestoreOffline() -> Bool {
      logoutLock.withLock {
        defer { restoreOfflinePending = false }
        return restoreOfflinePending
      }
    }

    private static func sessionProgressDelay(_ url: URL) -> TimeInterval {
      let argument =
        switch url.path {
        case "/v2/oauth2/validate": "--putio-harness-restore-seconds"
        case "/v2/oauth/grants/logout": "--putio-harness-sign-out-seconds"
        default: ""
        }
      let arguments = ProcessInfo.processInfo.arguments
      guard !argument.isEmpty, let index = arguments.firstIndex(of: argument),
        arguments.indices.contains(index + 1)
      else { return 0 }
      return TimeInterval(arguments[index + 1]) ?? 0
    }

    static func configureSignOutFailure(_ enabled: Bool) {
      logoutLock.withLock { logoutFails = enabled }
    }

    static func resetPlaybackPositions() {
      playbackPositionLock.lock()
      playbackPositions = initialPlaybackPositions
      watchedUpdateFailurePending = true
      playbackPositionLock.unlock()
    }

    static func resetVideoConversion() {
      conversionLock.lock()
      conversionStarted = false
      conversionCompleted = false
      conversionStartAttempts = 0
      conversionStatusLoads = 0
      conversionCancelled = false
      episodeConversionReads = 0
      episodeConversionCompleted = false
      conversionLock.unlock()
    }

    enum EpisodeConversion: String {
      case queued
      case converting
      case failed
      case offline
      case unavailable
      case completes
      case completesLate = "completes-late"
    }

    static let episodeConversionFileID = 441

    private enum FailingOriginal: String {
      case converted
      case none
    }

    private static let failingOriginal: FailingOriginal? = {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: "--putio-harness-original-fails"),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return FailingOriginal(rawValue: arguments[flag + 1])
    }()

    static var failingOriginalFileID: Int? {
      failingOriginal == nil ? nil : episodeConversionFileID
    }

    private static var failingOriginalStart: Int { failingOriginal == nil ? 0 : 120 }

    private static var episodePlaybackFields: String {
      if downloadsFixture == "corrupt-original" {
        return #","is_mp4_available":false,"media_info":\#(directPlayMediaInfo)"#
      }
      guard let failingOriginal else { return "" }
      let converted = failingOriginal == .converted
      return #","is_mp4_available":\#(converted),"media_info":\#(directPlayMediaInfo)"#
    }

    private static let episodeConversion: EpisodeConversion? = {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: "--putio-harness-episode-conversion"),
        arguments.indices.contains(flag + 1)
      else { return nil }
      return EpisodeConversion(rawValue: arguments[flag + 1])
    }()

    private static var episodeNeedsConversion: Bool {
      guard episodeConversion != nil else { return false }
      return conversionLock.withLock { !episodeConversionCompleted }
    }

    static var seedsEpisodeConversion: Bool { episodeConversion != nil }

    static func episodeConversionReadCount() -> Int {
      conversionLock.withLock { episodeConversionReads }
    }

    private static func consumeOfflineEpisodeConversionRead(_ request: URLRequest) -> Bool {
      guard episodeConversion == .offline, request.httpMethod == "GET",
        request.url?.path == "/v2/files/\(episodeConversionFileID)/mp4"
      else { return false }
      conversionLock.withLock { episodeConversionReads += 1 }
      return true
    }

    private static func episodeConversionStatus() -> (Int, String) {
      let response: (status: String, percentDone: Int) = conversionLock.withLock {
        episodeConversionReads += 1
        switch episodeConversion {
        case .queued, .offline, nil:
          return ("IN_QUEUE", 0)
        case .converting:
          return episodeConversionReads == 1 ? ("IN_QUEUE", 0) : ("CONVERTING", 62)
        case .failed:
          return ("ERROR", 0)
        case .unavailable:
          return ("NOT_AVAILABLE", 0)
        case .completesLate:
          guard episodeConversionReads > 8 else { return ("CONVERTING", 62) }
          episodeConversionCompleted = true
          return ("COMPLETED", 100)
        case .completes:
          switch episodeConversionReads {
          case 1: return ("IN_QUEUE", 0)
          case 2: return ("CONVERTING", 62)
          default:
            episodeConversionCompleted = true
            return ("COMPLETED", 100)
          }
        }
      }
      return (
        200,
        #"{"mp4":{"percent_done":\#(response.percentDone),"status":"\#(response.status)"}}"#
      )
    }

    static func resetFileActions() {
      fileActionsLock.lock()
      actionFolders = [:]
      harnessFolderDeleted = false
      harnessFolderName = "Videos"
      trashFolders = initialTrashFolders
      nextActionFolderID = 415
      historyRootLoads = 0
      historyListRequests = 0
      historyPageFailed = false
      historyDeleteFailed = false
      historyClearFailed = false
      historyDeletedIDs = []
      historyCleared = false
      deepLinkLookupFailed = false
      longPreviewLookups = 0
      externalPlaybackFailurePending =
        ProcessInfo.processInfo.arguments.contains("--putio-harness-vlc-resolution-fails-once")
      createFolderFailurePending =
        ProcessInfo.processInfo.arguments.contains("--putio-harness-create-folder-fails-once")
      searchRetryFailed = false
      tvRootContinuationFailed = false
      tvFlakyFolderFailed = false
      tvSeasonPackTrashed = false
      tvHarnessFolderOpened = false
      emptySearchLoads = 0
      searchRequests = []
      searchContinuationFailed = false
      renameAttempts = 0
      galleryLock.withLock {
        galleryEdits = [:]
        galleryRenameAttempts = 0
        galleryRemoved = [:]
      }
      bulkDeleteFailureDelivered = false
      offlineOriginalTrashed = false
      tvRootVideoDeleteFailureDelivered = false
      ambiguousMoveFailureDelivered = false
      partialMoveFailureDelivered = false
      movedSubtitleParents = [:]
      renamedSeasonSubtitles = [:]
      trashDeleteFailureDelivered = false
      trashEmptyFailureDelivered = false
      removedSeasonFileIDs = []
      trashedSeasonFileIDs = []
      seasonDeleteFailureDelivered = false
      settingsSaved = false
      trashListRequests = 0
      folderSorts = [:]
      persistFolderSortsLocked()
      seasonSortFailureDelivered = false
      trashEmptyRefreshFailed = false
      trashFreedBytes = 0
      accountRefreshFailuresRemaining = 0
      accountInfoRequests = 0
      accountSettingsAutoplaySaves = 0
      fileActionsLock.unlock()
      resetSharedItems()
    }

    override class func canInit(with request: URLRequest) -> Bool {
      isEnabled && request.url?.host == "api.put.io"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
      request
    }

    override func startLoading() {
      let generation = deliveryGate.begin()
      guard let url = request.url else {
        deliveryGate.deliver(generation: generation) {
          self.client?.urlProtocol(self, didFailWithError: URLError(.badURL))
        }
        return
      }
      if Self.cutsNetwork { Self.recordCutRequest(request) }
      if Self.servesAppIcon(request) {
        DispatchQueue.main.async { [weak self] in
          let icon = MainActor.assumeIsolated { HarnessAppIcon.png() }
          self?.deliveryGate.deliver(generation: generation) {
            guard let self else { return }
            let response = HTTPURLResponse(
              url: url, statusCode: 200, httpVersion: nil,
              headerFields: ["Content-Type": "image/png"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: icon)
            self.client?.urlProtocolDidFinishLoading(self)
          }
        }
        return
      }
      let progressDelay = Self.delaysResponses ? Self.sessionProgressDelay(url) : 0
      if Self.consumeDeviceCodeOffline(url) {
        deliveryGate.deliver(generation: generation) {
          self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        return
      }
      if url.path == "/v2/oauth2/validate", Self.consumeRestoreOffline() {
        let deliverFailure: @Sendable () -> Void = { [weak self] in
          self?.deliveryGate.deliver(generation: generation) {
            guard let self else { return }
            self.client?.urlProtocol(
              self, didFailWithError: URLError(.notConnectedToInternet))
          }
        }
        DispatchQueue.global().asyncAfter(
          deadline: .now() + progressDelay, execute: deliverFailure)
        return
      }
      let replayableRequest = Self.replayableRequest(request)
      if Self.usesAccountSecurity { HarnessAccountRequests.record(replayableRequest) }
      switch Self.consumeFolderFault(for: replayableRequest) {
      case .offline:
        deliveryGate.deliver(generation: generation) {
          self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        return
      case .status(let statusCode):
        let response = HTTPURLResponse(
          url: url, statusCode: statusCode, httpVersion: nil,
          headerFields: ["Content-Type": "application/json"])!
        let body = Self.fixtureError(
          statusCode: statusCode, type: "HARNESS_FOLDER_FAULT",
          message: "The seeded folder listing fails for the folder error states")
        deliveryGate.deliver(generation: generation) {
          self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
          self.client?.urlProtocol(self, didLoad: Data(body.utf8))
          self.client?.urlProtocolDidFinishLoading(self)
        }
        return
      case nil:
        break
      }
      if Self.consumeOfflineEpisodeConversionRead(replayableRequest)
        || HarnessTrash.consumeOfflineFailure(method: request.httpMethod ?? "GET", path: url.path)
        || HarnessHistory.consumeOfflineFailure(method: request.httpMethod ?? "GET", url: url)
      {
        deliveryGate.deliver(generation: generation) {
          self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        return
      }
      if Self.downloadsOffline, !Self.reachesOffline(url) {
        deliveryGate.deliver(generation: generation) {
          self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        return
      }
      if Self.searchesOffline, url.path == "/v2/files/search" {
        deliveryGate.deliver(generation: generation) {
          self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        return
      }
      let fault = Self.accountSettingsFault(for: replayableRequest)
      if fault == .offline {
        deliveryGate.deliver(generation: generation) {
          self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        return
      }
      let (statusCode, body) =
        fault == .unavailable
        ? (
          503,
          Self.fixtureError(
            statusCode: 503, type: "HARNESS_ACCOUNT_SETTINGS_SAVE",
            message: "The first autoplay save fails for revert proof")
        )
        : Self.fixture(for: replayableRequest)
      let response = HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: nil,
        headerFields: ["Content-Type": "application/json"]
      )!
      let deliverResponse: @Sendable () -> Void = { [weak self] in
        self?.deliveryGate.deliver(generation: generation) {
          guard let self else { return }
          self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
          self.client?.urlProtocol(self, didLoad: Data(body.utf8))
          self.client?.urlProtocolDidFinishLoading(self)
        }
      }
      let restorationDelay = Self.deepLinkRestorationDelay(url)
      if !Self.delaysResponses {
        deliverResponse()
      } else if progressDelay > 0 {
        DispatchQueue.global().asyncAfter(
          deadline: .now() + progressDelay, execute: deliverResponse)
      } else if restorationDelay > 0 {
        DispatchQueue.global().asyncAfter(
          deadline: .now() + restorationDelay, execute: deliverResponse)
      } else if HarnessHistory.delaysList(method: request.httpMethod ?? "GET", url: url) {
        HarnessHistory.hold(self)
        DispatchQueue.global().asyncAfter(
          deadline: .now() + HarnessHistory.slowDelay, execute: deliverResponse)
      } else if let delay = HarnessTrash.listDelay(
        method: request.httpMethod ?? "GET", path: url.path)
      {
        DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: deliverResponse)
      } else if HarnessPublicLinks.delaysList, url.path == HarnessPublicLinks.listPath {
        DispatchQueue.global().asyncAfter(
          deadline: .now() + HarnessPublicLinks.slowDelay, execute: deliverResponse)
      } else if HarnessPublicLinks.delaysCreate(
        method: request.httpMethod ?? "GET", path: url.path)
      {
        DispatchQueue.global().asyncAfter(
          deadline: .now() + HarnessPublicLinks.createDelay, execute: deliverResponse)
      } else if Self.proxyMode == .slow, url.path == "/v2/tunnel/routes" {
        DispatchQueue.global().asyncAfter(
          deadline: .now() + Self.proxyRoutesDelay, execute: deliverResponse)
      } else if Self.holdsAccountSettingsLoad(url, deliver: deliverResponse) {
        return
      } else if Self.clearsData(replayableRequest, mode: .slow) {
        DispatchQueue.global().asyncAfter(
          deadline: .now() + Self.slowClearDelay, execute: deliverResponse)
      } else if Self.delaysGalleryContinuation(replayableRequest) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: deliverResponse)
      } else if Self.holdsPreviewLookup(url) || Self.holdsMoveFolderListing(url)
        || Self.holdsSeasonFolderListing(url) || Self.holdsRootFolderListing(url)
        || Self.holdsSeasonPage(replayableRequest)
        || (Self.holdsSearch && url.path == "/v2/files/search")
        || Self.holdsDeviceLink(replayableRequest)
        || HarnessHistory.holdsPage(method: request.httpMethod ?? "GET", url: url)
        || Self.clearsData(replayableRequest, mode: .hold) || Self.holdsMusic(url)
      {
        return
      } else if statusCode == 503, url.path == "/v2/files/410" {
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: deliverResponse)
      } else if Self.shouldDelayAnalyticsAnswer(replayableRequest) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: deliverResponse)
      } else if Self.shouldDelayBulkDeleteResponse(replayableRequest) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: deliverResponse)
      } else if Self.trashLimitArrivesLate, Self.trashLimitRefuses(replayableRequest) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: deliverResponse)
      } else if url.path == "/v2/trash/restore" {
        // Long enough for the journey to see the row leave before the reply
        // and leave the screen, short enough that the destination refresh has
        // margin inside the journey's wait.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: deliverResponse)
      } else if statusCode == 503, url.path == "/v2/files/rename" {
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: deliverResponse)
      } else if url.path == "/v2/files/set-sort-by",
        Self.requestPayload(replayableRequest)?["file_id"] as? Int == Self.seasonFolderID
      {
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: deliverResponse)
      } else {
        deliverResponse()
      }
    }

    private static func accountSettingsFault(for request: URLRequest) -> AccountSettingsFault? {
      guard accountSettingsMode != nil, request.httpMethod == "PUT",
        request.url?.path == "/v2/config/autoplay_next_video"
      else { return nil }
      return fileActionsLock.withLock {
        accountSettingsAutoplaySaves += 1
        switch accountSettingsAutoplaySaves {
        case 1: return .unavailable
        case 2: return .offline
        default: return nil
        }
      }
    }

    private static func holdsAccountSettingsLoad(
      _ url: URL, deliver: @escaping @Sendable () -> Void
    ) -> Bool {
      guard holdsAccountSettingsLoads, url.path == "/v2/account/info", !asksForDownloadToken(url)
      else { return false }
      observeAccountSettingsRelease()
      return fileActionsLock.withLock {
        guard accountInfoRequests > 1, !accountSettingsReleased else { return false }
        heldAccountSettingsLoads.append(deliver)
        return true
      }
    }

    static func observeAccountSettingsRelease() {
      guard holdsAccountSettingsLoads else { return }
      _ = accountSettingsReleaseObserver
    }

    static func releaseAccountSettingsLoads() {
      let held = fileActionsLock.withLock {
        accountSettingsReleased = true
        defer { heldAccountSettingsLoads.removeAll() }
        return heldAccountSettingsLoads
      }
      for deliver in held { deliver() }
    }

    private static func holdsDeviceLink(_ request: URLRequest) -> Bool {
      guard usesAccountSecurity, linkDeviceMode == .hold, request.httpMethod == "POST",
        request.url?.path == "/v2/oauth2/oob/code"
      else { return false }
      return requestPayload(request)?["code"] as? String == boardDeviceCode
    }

    private static func clearsData(_ request: URLRequest, mode: ClearDataMode) -> Bool {
      usesAccountSecurity && clearDataMode == mode && request.httpMethod == "POST"
        && request.url?.path == "/v2/account/clear"
    }

    private static func delaysGalleryContinuation(_ request: URLRequest) -> Bool {
      usesPreviews && requestPayload(request)?["cursor"] as? String == galleryContinuationCursor
    }

    private static func holdsPreviewLookup(_ url: URL) -> Bool {
      guard usesPreviews, url.path == "/v2/files/\(longPreviewFileID)" else { return false }
      return fileActionsLock.withLock { longPreviewLookups == 1 }
    }

    private static func holdsMoveFolderListing(_ url: URL) -> Bool {
      guard holdsMoveFolders, url.path == "/v2/files/list" else { return false }
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      return query.contains { $0.name == "parent_id" && $0.value == "410" }
        && query.contains { $0.name == "file_type" && $0.value == "FOLDER" }
    }

    private static func holdsRootFolderListing(_ url: URL) -> Bool {
      guard holdsRootListing, url.path == "/v2/files/list" else { return false }
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      return query.contains { $0.name == "parent_id" && $0.value == "0" }
    }

    private static func holdsSeasonFolderListing(_ url: URL) -> Bool {
      guard holdsSeasonListing, url.path == "/v2/files/list" else { return false }
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      return query.contains { $0.name == "parent_id" && $0.value == "\(seasonFolderID)" }
        && !query.contains { $0.name == "file_type" }
    }

    private static func holdsSeasonPage(_ request: URLRequest) -> Bool {
      holdsSeasonContinuation
        && requestPayload(request)?["cursor"] as? String == seasonContinuationCursor
    }

    override func stopLoading() {
      deliveryGate.cancel()
      HarnessHistory.release(self)
    }

    private static func consumeDeviceCodeOffline(_ url: URL) -> Bool {
      guard url.path == "/v2/oauth2/oob/code/\(approvedDeviceCode)" else { return false }
      return deviceCodeLock.withLock {
        let polls = deviceCodePolls[approvedDeviceCode] ?? 0
        guard polls < offlineDeviceCodePolls else { return false }
        deviceCodePolls[approvedDeviceCode] = polls + 1
        return true
      }
    }

    private static func pollDeviceCode(_ code: String) -> (Int, String) {
      deviceCodeLock.withLock {
        let polls = (deviceCodePolls[code] ?? 0) + 1
        deviceCodePolls[code] = polls
        switch code {
        case expiringDeviceCode where polls > 3:
          return (
            404,
            fixtureError(
              statusCode: 404, type: "code_not_found", message: "The activation code expired")
          )
        case approvedDeviceCode where polls > offlineDeviceCodePolls + 1:
          return (200, #"{"oauth_token":"\#(token)"}"#)
        default:
          return (200, #"{"oauth_token":null}"#)
        }
      }
    }

    private static func deepLinkRestorationDelay(_ url: URL) -> TimeInterval {
      guard ProcessInfo.processInfo.arguments.contains("--putio-harness-link-restoration") else {
        return 0
      }
      if url.path == "/v2/files/412" { return 1 }
      guard url.path == "/v2/files/list",
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
          .contains(where: { $0.name == "parent_id" && $0.value == "410" }) == true
      else { return 0 }
      return 5
    }

    private static func shouldDelayAnalyticsAnswer(_ request: URLRequest) -> Bool {
      ProcessInfo.processInfo.arguments.contains(HarnessLaunch.analyticsPromptArgument)
        && request.httpMethod == "POST" && request.url?.path == "/v2/account/settings"
        && requestPayload(request)?["product_analytics_enabled"] != nil
    }

    private static func shouldDelayBulkDeleteResponse(_ request: URLRequest) -> Bool {
      guard
        request.url?.path == "/v2/files/delete",
        let fileIDs = requestFileIDs(request)
      else { return false }
      return !bulkDeleteProgressFolderIDs.isDisjoint(with: fileIDs)
    }

    private static func trashLimitRefuses(_ request: URLRequest) -> Bool {
      trashHitsChildrenLimit && request.url?.path == "/v2/files/delete"
        && !requestSkipsTrash(request) && requestFileIDs(request) == [albumCoverFileID]
    }

    private static func requestSkipsTrash(_ request: URLRequest) -> Bool {
      guard let url = request.url else { return false }
      return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .contains { $0.name == "skip_trash" && ($0.value == "true" || $0.value == "1") } == true
    }

    /// The comma-separated `file_ids` of a batched request, in order.
    static func requestFileIDs(_ request: URLRequest) -> [Int]? {
      guard
        let payload = requestPayload(request),
        let rawFileIDs = payload["file_ids"] as? String
      else { return nil }
      let fileIDs = rawFileIDs.split(separator: ",").compactMap { Int($0) }
      guard !fileIDs.isEmpty, fileIDs.count == rawFileIDs.split(separator: ",").count else {
        return nil
      }
      return fileIDs
    }

    // The root's second page holds one archive so the browser proves cursor
    // continuation without changing the first-page rows the journeys pin.
    private static func continueFiles(request: URLRequest) -> (Int, String) {
      let cursor = requestPayload(request)?["cursor"] as? String
      if usesPreviews, cursor == galleryContinuationCursor {
        return (200, "{\"files\":[\(galleryRows(gallerySecondPage))]}")
      }
      if cursor == seasonContinuationCursor, holdsSeasonContinuation || failsSeasonContinuation {
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_SEASON_CONTINUATION",
            message: "The Low Tide next page fails for the failed-page state")
        )
      }
      if usesFolderStates, let cursor, let page = pagingContinuation(cursor) {
        return page
      }
      guard cursor == rootContinuationCursor else {
        return (
          400,
          fixtureError(
            statusCode: 400,
            type: "HARNESS_FILES_CURSOR_INVALID",
            message: "The files fixture requires the root continuation cursor"
          )
        )
      }
      let failContinuation =
        usesTVBrowse
        && fileActionsLock.withLock {
          defer { tvRootContinuationFailed = true }
          return !tvRootContinuationFailed
        }
      if failContinuation {
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_FILES_CONTINUATION_RETRY",
            message: "The first root continuation fails for retry proof")
        )
      }
      let seasonPackTrashed = fileActionsLock.withLock { tvSeasonPackTrashed }
      var rows =
        seasonPackTrashed
        ? []
        : [
          """
          {
            "id": \(rootContinuationFileID),
            "name": "Low Tide Extras.zip",
            "file_type": "ARCHIVE",
            "parent_id": 0,
            "size": 2147483648,
            "created_at": "2026-08-27T10:00:00Z",
            "updated_at": "2026-08-27T10:00:00Z"
          }
          """
        ]
      if usesTVBrowse {
        rows.append(
          previewObject(
            id: tvSecondPageFileID, name: "Low Tide Extras 2.zip", type: "ARCHIVE", size: 4096))
      }
      return (200, "{\"files\":[\(rows.joined(separator: ","))]}")
    }

    private static func historyFailure(_ operation: String) -> (Int, String) {
      (
        503,
        fixtureError(
          statusCode: 503, type: "HARNESS_HISTORY_RETRY", message: "Retry History \(operation)")
      )
    }

    static func historyListRequestCount() -> Int {
      fileActionsLock.withLock { historyListRequests }
    }

    private static func listHistory(url: URL) -> (Int, String) {
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      historyListRequests += 1
      let before = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .first(where: { $0.name == "before" })?.value
      if historyCleared {
        return (200, #"{"status":"OK","has_more":false,"events":[]}"#)
      }
      if HarnessHistory.handles(method: "GET", url: url) {
        return HarnessHistory.response(excluding: historyDeletedIDs)
      }
      if HarnessHistory.handlesPage(method: "GET", url: url) {
        return historyFailure("continuation")
      }
      if before == nil {
        historyRootLoads += 1
        // The refresh failure belongs to the History journey; previews only
        // need a loaded list to open the image event from.
        let previews = ProcessInfo.processInfo.arguments.contains("--putio-harness-previews")
        if historyRootLoads == 2, !previews { return historyFailure("refresh") }
      } else {
        guard before == "807" else {
          return (
            400,
            fixtureError(
              statusCode: 400, type: "HARNESS_HISTORY_CURSOR",
              message: "History must continue after the last raw event")
          )
        }
        if !historyPageFailed {
          historyPageFailed = true
          return historyFailure("continuation")
        }
      }
      let today = Calendar.current.startOfDay(for: Date())
      let formatter = ISO8601DateFormatter()
      func event(_ id: Int, _ type: String, daysAgo: Int = 0, fields: String = "") -> String {
        let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: today) ?? today
        return
          "{\"id\":\(id),\"user_id\":1,\"type\":\(jsonString(type)),\"created_at\":\(jsonString(formatter.string(from: date)))\(fields.isEmpty ? "" : "," + fields)}"
      }
      var rows: [(Int, String)]
      if before == nil {
        rows = [
          (
            810,
            event(
              810, "upload", fields: #""file_name":"Videos","file_size":0,"file_id":410"#)
          ),
          (
            809,
            event(
              809, "transfer_completed",
              fields:
                #""transfer_name":"The Glass Orchard (2021).mkv","transfer_size":1073741824,"file_id":411"#
            )
          ),
          (
            808,
            event(
              808, "file_shared",
              fields:
                #""file_name":"Static Bloom Liner Notes.pdf","file_size":1024,"sharing_user_name":"Mira","file_id":999"#
            )
          ),
          (807, event(807, "future_event")),
        ]
        if ProcessInfo.processInfo.arguments.contains("--putio-harness-previews") {
          rows.insert(
            (
              811,
              event(
                811, "upload",
                fields:
                  #""file_name":"Northbound Poster.png","file_size":1856,"file_id":\#(imageFileID)"#
              )
            ), at: 0)
        }
      } else {
        rows = [
          (
            806,
            event(
              806, "transfer_error", daysAgo: 1,
              fields: #""transfer_name":"Glass Orchard Soundtrack.zip""#)
          ),
          (
            805,
            event(
              805, "file_from_rss_deleted_for_space", daysAgo: 1,
              fields: #""file_name":"Northbound – Teaser.mkv","file_size":1024"#)
          ),
          (
            804,
            event(
              804, "rss_filter_paused", daysAgo: 1,
              fields: #""rss_filter_title":"Low Tide – New Episodes""#
            )
          ),
          (
            803,
            event(
              803, "transfer_from_rss_error", daysAgo: 3,
              fields: #""transfer_name":"Quiet Hours – Trailer.mkv""#)
          ),
          (
            802,
            event(
              802, "transfer_callback_error", daysAgo: 3,
              fields: #""transfer_name":"Low Tide – Pilot.mkv""#)
          ),
          (
            801,
            event(
              801, "upload", daysAgo: 10,
              fields: #""file_name":"packing-list.txt","file_size":2048,"file_id":0"#)
          ),
        ]
      }
      let events = rows.filter { !historyDeletedIDs.contains($0.0) }.map(\.1).joined(separator: ",")
      return (200, "{\"status\":\"OK\",\"has_more\":\(before == nil),\"events\":[\(events)]}")
    }

    private static func deleteHistory(id: Int) -> (Int, String) {
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      if !historyDeleteFailed {
        historyDeleteFailed = true
        return historyFailure("deletion")
      }
      historyDeletedIDs.insert(id)
      return (200, #"{"status":"OK"}"#)
    }

    private static func clearHistory() -> (Int, String) {
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      if !historyClearFailed {
        historyClearFailed = true
        return historyFailure("clearing")
      }
      historyCleared = true
      return (200, #"{"status":"OK"}"#)
    }

    static func searchRequestSummary() -> String {
      fileActionsLock.withLock { searchRequests.joined(separator: ";") }
    }

    private static func searchFiles(url: URL) -> (Int, String) {
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let type = items.first { $0.name == "type" }?.value
      fileActionsLock.withLock {
        searchRequests.append(
          "\(items.first { $0.name == "query" }?.value ?? "")|\(type ?? "")")
      }
      guard !fileActionsLock.withLock({ harnessFolderDeleted }) else {
        return (200, #"{"total":0,"files":[]}"#)
      }
      let query = items.first { $0.name == "query" }?.value?.lowercased()
      if query == "tide", seasonFolderSeeded {
        return (200, tideSearch(types: type.map { Set($0.split(separator: ",").map(String.init)) }))
      }
      if query == "videos", type == nil || type == "FOLDER" { return deepSearchPage(1) }
      if query == "movies" {
        guard type == nil || type == "FOLDER" else { return (200, #"{"total":0,"files":[]}"#) }
        let folder = folderObject(id: 498, name: "Movies", parentID: 0)
        return (200, "{\"total\":1,\"files\":[\(folder)]}")
      }
      if query == "no-matching-file" {
        let shouldFail = fileActionsLock.withLock {
          emptySearchLoads += 1
          return emptySearchLoads == 2
        }
        if shouldFail {
          return (
            503,
            fixtureError(
              statusCode: 503, type: "HARNESS_EMPTY_SEARCH_REFRESH",
              message: "The empty search refresh fails once for retry proof")
          )
        }
      }
      if query == "retry" {
        let shouldFail = fileActionsLock.withLock {
          if searchRetryFailed { return false }
          searchRetryFailed = true
          return true
        }
        if shouldFail {
          return (
            503,
            fixtureError(
              statusCode: 503, type: "HARNESS_SEARCH_RETRY",
              message: "The first search fails for retry proof")
          )
        }
        if type == "VIDEO" {
          return (200, "{\"total\":1,\"files\":[\(nestedMovieObject())]}")
        }
      }
      if query == "poster" {
        return (
          200,
          """
          {"total":2,"files":[
            \(previewObject(id: imageFileID, name: "Northbound Poster.png", type: "IMAGE", size: 1856)),
            \(previewObject(id: archiveFileID, name: "Paper Satellites Extras.zip", type: "ARCHIVE", size: 4096))
          ]}
          """
        )
      }
      if query == "gallery", usesPreviews {
        return (
          200,
          "{\"total\":\(galleryFirstPage.count),\"files\":[\(galleryRows(galleryFirstPage, inFolder: nil))]}"
        )
      }
      guard query == "orchard" || query == "retry" else {
        return (200, #"{"total":0,"files":[]}"#)
      }
      return (
        200,
        """
        {"total":2,"cursor":"search-harness-page-2","files":[
          \(folderObject(
            id: 410, name: fileActionsLock.withLock { harnessFolderName }, parentID: 0,
            size: 1_073_741_824))
        ]}
        """
      )
    }

    private static func deepSearchPage(_ page: Int) -> (Int, String) {
      let child = fileActionsLock.withLock { actionFolders[415]?.name }
      var rows = (0..<60).map { index in
        if index == 50 { return folderObject(id: 410, name: "Videos", parentID: 0) }
        let suffix = index == 49 && child != nil ? " updated" : ""
        return folderObject(
          id: 7000 + index, name: "Videos Archive \(index + 1)\(suffix)", parentID: 0)
      }
      if let child, child.localizedCaseInsensitiveContains("videos") {
        rows.insert(folderObject(id: 415, name: child, parentID: 410), at: 0)
      }
      let cursor = page < 3 ? jsonString("deep-search-\(page + 1)") : "null"
      let slice = rows.dropFirst(20 * (page - 1)).prefix(page == 3 ? 21 : 20)
      return (
        200,
        """
        {"files":[\(slice.joined(separator: ","))],"total":\(rows.count),"cursor":\(cursor)}
        """
      )
    }

    private static func tideSearch(types: Set<String>?) -> String {
      let episodes = seasonEpisodes.prefix(2).map { episode in
        """
        {"id":\(episode.id),"name":\(jsonString(episode.name)),"file_type":"VIDEO",
        "parent_id":\(seasonFolderID),"size":\(episode.size),
        "created_at":"2026-10-\(episode.day)T10:00:00Z",
        "updated_at":"2026-10-\(episode.day)T10:00:00Z",
        "start_from":\(playbackPosition(fileID: episode.id))}
        """
      }
      let subtitle = seasonSubtitles[seasonSubtitleFileID].map {
        subtitleRow(
          id: seasonSubtitleFileID, name: $0.name, size: $0.size, parentID: seasonFolderID)
      }
      let rows: [(type: String, json: String)] =
        [("FOLDER", seasonFolderObject(sortBy: nil))] + episodes.map { ("VIDEO", $0) }
        + (subtitle.map { [("TEXT", $0)] } ?? [])
      let kept = rows.filter { types?.contains($0.type) ?? true }.map(\.json)
      let cursor = failsSearchContinuation ? #","cursor":"search-tide-page-2""# : ""
      return "{\"total\":\(kept.count)\(cursor),\"files\":[\(kept.joined(separator: ","))]}"
    }

    private static func nestedMovieObject() -> String {
      """
      {
        "id":411,"name":"The Glass Orchard (2021).mkv","file_type":"VIDEO","parent_id":410,
        "size":1073741824,"created_at":"2026-08-28T11:00:00Z",
        "updated_at":"2026-08-29T11:00:00Z","start_from":\(playbackPosition(fileID: 411))
      }
      """
    }

    private static func continueSearch(request: URLRequest) -> (Int, String) {
      let cursor = requestPayload(request)?["cursor"] as? String
      if cursor == "deep-search-2" { return deepSearchPage(2) }
      if cursor == "deep-search-3" { return deepSearchPage(3) }
      if cursor == "search-tide-page-2" {
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_SEARCH_MORE_FAILS",
            message: "The tide search's next page fails for the failed-page state")
        )
      }
      guard cursor == "search-harness-page-2" else {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "HARNESS_SEARCH_CURSOR_INVALID",
            message: "The search fixture requires its continuation cursor")
        )
      }
      guard !fileActionsLock.withLock({ harnessFolderDeleted }) else {
        return (200, #"{"total":0,"files":[]}"#)
      }
      let shouldFail = fileActionsLock.withLock {
        if searchContinuationFailed { return false }
        searchContinuationFailed = true
        return true
      }
      if shouldFail {
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_SEARCH_CONTINUATION_RETRY",
            message: "The first search continuation fails for retry proof")
        )
      }
      return (200, "{\"total\":2,\"files\":[\(nestedMovieObject())]}")
    }

    private static func setSortBy(request: URLRequest) -> (Int, String) {
      guard
        let payload = requestPayload(request),
        let fileID = payload["file_id"] as? Int,
        let sortBy = payload["sort_by"] as? String,
        !sortBy.isEmpty
      else {
        return (
          400,
          fixtureError(
            statusCode: 400,
            type: "HARNESS_SORT_INPUT_REQUIRED",
            message: "The sort fixture requires file_id and sort_by"
          )
        )
      }
      let fails = fileActionsLock.withLock {
        if fileID == seasonFolderID, sortBy == "TYPE_DESC", !seasonSortFailureDelivered {
          seasonSortFailureDelivered = true
          return true
        }
        folderSorts[fileID] = sortBy
        persistFolderSortsLocked()
        return false
      }
      guard !fails else {
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_SORT_FAILURE",
            message: "The season folder's first Type, Z to A request fails for rollback proof"
          )
        )
      }
      return (200, #"{"status":"OK"}"#)
    }

    private static func fixture(for request: URLRequest) -> (Int, String) {
      let (statusCode, body) = routedFixture(for: request)
      guard request.httpMethod ?? "GET" == "GET", let url = request.url,
        isFileDetailsPath(url.path), !requestsConversionStatus(url)
      else { return (statusCode, body) }
      return (statusCode, omittingConversionStatus(from: body))
    }

    private static func isFileDetailsPath(_ path: String) -> Bool {
      let prefix = "/v2/files/"
      guard path.hasPrefix(prefix) else { return false }
      let id = path.dropFirst(prefix.count)
      return !id.isEmpty && id.allSatisfy(\.isNumber)
    }

    private static func asksForDownloadToken(_ url: URL) -> Bool {
      URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .contains { $0.name == "download_token" && $0.value == "1" } ?? false
    }

    private static func requestsConversionStatus(_ url: URL) -> Bool {
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      return query.contains {
        ["mp4_status", "mp4_stream_url"].contains($0.name) && $0.value == "1"
      }
    }

    private static func omittingConversionStatus(from body: String) -> String {
      guard
        var envelope = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
        var file = envelope["file"] as? [String: Any],
        file.removeValue(forKey: "need_convert") != nil
      else { return body }
      envelope["file"] = file
      guard let data = try? JSONSerialization.data(withJSONObject: envelope) else { return body }
      return String(decoding: data, as: UTF8.self)
    }

    private static func routedFixture(for request: URLRequest) -> (Int, String) {
      guard let url = request.url else {
        return (
          400,
          fixtureError(statusCode: 400, type: "HARNESS_INVALID_REQUEST", message: "Missing URL")
        )
      }
      let routeKey = "\(request.httpMethod ?? "GET") \(url.path)"
      if isAccountDestroyed {
        return (
          401,
          fixtureError(statusCode: 401, type: "invalid_token", message: "Account destroyed")
        )
      }
      if routeKey == "GET /v2/files/list", consumeSessionExpiry() {
        return (
          401,
          fixtureError(statusCode: 401, type: "invalid_token", message: "Session expired")
        )
      }
      if HarnessTrash.handles(method: request.httpMethod ?? "GET", path: url.path) {
        return HarnessTrash.response(
          method: request.httpMethod ?? "GET", path: url.path, payload: requestPayload(request))
      }
      if HarnessPublicLinks.handles(method: request.httpMethod ?? "GET", path: url.path) {
        return HarnessPublicLinks.response(method: request.httpMethod ?? "GET", path: url.path)
      }
      if request.httpMethod == "GET", let fileID = dynamicFileID(from: url.path),
        let response = actionFolderResponse(fileID: fileID) ?? galleryFile(id: fileID)
      {
        return response
      }
      if request.httpMethod == "POST", let grantID = revokedGrantID(from: url.path) {
        return revokeGrant(grantID)
      }
      if let response = sharedItemsFixture(request, path: url.path) { return response }
      if let response = musicFixture(request, url: url) { return response }
      if let response = HarnessHistory.fileResponse(method: request.httpMethod ?? "GET", url: url) {
        return response
      }
      if let response = nextFileFixture(routeKey) { return response }
      if request.httpMethod == "GET", url.path.hasPrefix("/v2/oauth2/oob/code/") {
        return pollDeviceCode(String(url.path.dropFirst("/v2/oauth2/oob/code/".count)))
      }
      if request.httpMethod == "POST", url.path.hasPrefix("/v2/events/delete/"),
        let eventID = Int(url.path.dropFirst("/v2/events/delete/".count))
      {
        return deleteHistory(id: eventID)
      }
      switch routeKey {
      case "GET /v2/oauth2/oob/code":
        return deviceCodeLock.withLock {
          deviceCodesIssued += 1
          let code =
            switch deviceCodesIssued {
            case _ where holdsDeviceCodes: pendingDeviceCode
            case 1: expiringDeviceCode
            case 2: approvedDeviceCode
            default: "TVWT\(deviceCodesIssued)"
            }
          let qr = "https://api.put.io/v2/oauth2/oob/qr/\(code)"
          return (200, #"{"code":"\#(code)","qr_code_url":"\#(qr)"}"#)
        }
      case "GET /v2/oauth2/validate":
        return (
          200,
          #"{"result": true, "token_id": 1, "token_scope": "default", "user_id": 1001}"#
        )
      case "GET /v2/account/info":
        if asksForDownloadToken(url) {
          return fileActionsLock.withLock { (200, accountInfoLocked(downloadToken: true)) }
        }
        return fileActionsLock.withLock {
          accountInfoRequests += 1
          if accountSettingsMode == .failLoad && accountInfoRequests == 2
            || accountSettingsMode == .failLoads && accountInfoRequests >= 2
          {
            return (
              503,
              fixtureError(
                statusCode: 503, type: "HARNESS_ACCOUNT_SETTINGS_LOAD",
                message: "The first account settings load fails for retry proof")
            )
          }
          prepareFilePreferencesLocked()
          if settingsStayUnconfirmed, settingsSaved {
            return (
              503,
              fixtureError(
                statusCode: 503, type: "HARNESS_SETTINGS_UNCONFIRMED",
                message: "Account loads fail after a settings save")
            )
          }
          if usesFilePreferences, preferencesSortCommitted || preferencesRouteCommitted,
            !preferencesRefreshFailed
          {
            preferencesRefreshFailed = true
            return (
              503,
              fixtureError(
                statusCode: 503, type: "HARNESS_SETTINGS_REFRESH",
                message: "The save committed; retry the account refresh")
            )
          }
          if accountRefreshFailuresRemaining > 0 {
            accountRefreshFailuresRemaining -= 1
            return (
              503,
              fixtureError(
                statusCode: 503, type: "HARNESS_TRANSIENT_ACCOUNT_REFRESH_FAILURE",
                message: "The account refresh after emptying fails once for retry proof")
            )
          }
          return (200, accountInfoLocked(downloadToken: false))
        }
      case "GET /v2/config":
        let (answered, rotates) = configLock.withLock {
          (analyticsPromptAnswered, autoRotateVideo)
        }
        let prompt = answered ? #","dismissed.product_analytics_prompt":true"# : ""
        let rotation = rotates.map { #","auto_rotate_video":\#($0)"# } ?? ""
        let method = streamingMethodConfigValue.map { #","streaming_method":"\#($0)""# } ?? ""
        return (
          200,
          #"{"config":{"autoplay_next_video":\#(autoplayConfigValue)\#(method)\#(prompt)\#(rotation)}}"#
        )
      case "PUT /v2/config/dismissed.product_analytics_prompt":
        guard requestPayload(request)?["value"] as? Bool == true else {
          return (
            400,
            fixtureError(
              statusCode: 400, type: "HARNESS_INVALID_PROMPT_ANSWER", message: "value must be true")
          )
        }
        configLock.withLock { analyticsPromptAnswered = true }
        return (200, #"{"status":"OK"}"#)
      case "PUT /v2/config/autoplay_next_video":
        return updateAutoplayConfig(request: request)
      case "GET /v2/config/pinned_files":
        return readPins()
      case "PUT /v2/config/pinned_files":
        return writePins(request: request)
      case "GET /v2/config/searchHistory":
        return readSearchHistory()
      case "GET /v2/config/searchHistoryEnabled":
        return readSearchHistoryEnabled()
      case "PUT /v2/config/searchHistory":
        return writeSearchHistory(request: request)
      case "PUT /v2/config/streaming_method":
        return updateStreamingMethodConfig(request: request)
      case "PUT /v2/config/auto_rotate_video":
        guard let value = requestPayload(request)?["value"] as? Bool else {
          return (
            400,
            fixtureError(
              statusCode: 400, type: "HARNESS_INVALID_AUTO_ROTATE",
              message: "value must be a boolean")
          )
        }
        configLock.withLock { autoRotateVideo = value }
        return (200, #"{"status":"OK"}"#)
      case _
      where HarnessSubtitledStream.tracks() != nil
        && [412, 441, 442, 443, 444].map({ "GET /v2/files/\($0)/subtitles" }).contains(routeKey):
        let fileID = Int(url.deletingLastPathComponent().lastPathComponent) ?? 0
        return (200, HarnessSubtitledStream.listing(fileID: fileID) ?? "")
      case "GET /v2/files/441/subtitles", "GET /v2/files/442/subtitles",
        "GET /v2/files/443/subtitles", "GET /v2/files/444/subtitles":
        return seasonEpisodeSubtitles(
          id: Int(url.deletingLastPathComponent().lastPathComponent) ?? 0)
      case "GET /v2/files/412/hls/media.m3u8", "GET /v2/files/441/hls/media.m3u8":
        return (200, castMasterPlaylist(url: url))
      case "GET /v2/files/411/subtitles" where servesNestedMovieSubtitle:
        return (
          200,
          """
          {"default":"en","subtitles":[
            {"key":"en","language":"English","language_code":"eng","name":"The Glass Orchard (2021).en.srt","source":"folder","format":"srt","url":"https://api.put.io/v2/files/411/subtitles/en"}
          ]}
          """
        )
      case "GET /v2/files/412/subtitles" where servesNestedMovieSubtitle:
        return (
          200,
          """
          {"default":"en","subtitles":[
            {"key":"en","language":"English","language_code":"eng","name":"Quiet Hours.en.srt","source":"folder","format":"srt","url":"https://api.put.io/v2/files/412/subtitles/en"},
            {"key":"en-mkv","language":"English","language_code":"eng","name":"English","source":"mkv","format":"srt","url":"https://api.put.io/v2/files/412/subtitles/en-mkv"}
          ]}
          """
        )
      case "GET /v2/files/412/subtitles":
        return (
          200,
          """
          {"default":"en","subtitles":[
            {"key":"en","language":"English","language_code":"eng","name":"The.Glass.Orchard.2021.en.srt","source":"opensubtitles","format":"srt","url":"https://api.put.io/v2/files/412/subtitles/en"},
            {"key":"tr","language":"Turkish","language_code":"tur","name":"The.Glass.Orchard.2021.tr.srt","source":"opensubtitles","format":"srt","url":"https://api.put.io/v2/files/412/subtitles/tr"}
          ]}
          """
        )
      case "GET /v2/tunnel/routes" where proxyMode != nil:
        let routes = proxyRoutes.map { name, description in
          #"{"name":\#(jsonString(name)),"description":\#(jsonString(description))}"#
        }
        return (200, #"{"routes":[\#(routes.joined(separator: ","))]}"#)
      case "GET /v2/tunnel/routes":
        return fileActionsLock.withLock {
          if !preferencesRoutesFailed {
            preferencesRoutesFailed = true
            return (
              503,
              fixtureError(
                statusCode: 503, type: "HARNESS_ROUTES_RETRY", message: "Retry loading proxies")
            )
          }
          return (
            200,
            #"{"routes":[{"name":"default","description":"Default proxy"},{"name":"edge","description":"Alternate proxy"}]}"#
          )
        }
      case "POST /v2/account/settings"
      where settingsStayUnconfirmed && requestPayload(request)?["hide_subtitles"] != nil:
        fileActionsLock.withLock { settingsSaved = true }
        return (200, #"{"status":"OK"}"#)
      case "POST /v2/account/settings"
      where proxyMode == .refused && requestPayload(request)?["tunnel_route_name"] != nil:
        return (
          403,
          fixtureError(
            statusCode: 403, type: "UNAVAILABLE_VALUE",
            message: "The proxy is not available for this account")
        )
      case "POST /v2/account/settings":
        return updateFilePreferences(request: request)
      case "GET /v2/oauth/grants":
        return securityFixture {
          let apps = securityGrants.map {
            #"{"id":\#($0.id),"name":\#(jsonString($0.name)),"description":"","has_icon":\#($0.hasIcon)}"#
          }
          return (200, #"{"apps":[\#(apps.joined(separator: ","))]}"#)
        }
      case "GET /v2/oauth/clients":
        return securityFixture {
          let clients = securityGrants.map { grant in
            let lastUsed = grant.lastUsedAt.map(jsonString) ?? "null"
            return
              #"{"id":\#(grant.id + 9000),"app_id":\#(grant.id),"client_name":"","last_used_at":\#(lastUsed),"active":\#(grant.id == 3001)}"#
          }
          return (200, #"{"status":"OK","clients":[\#(clients.joined(separator: ","))]}"#)
        }
      case "POST /v2/oauth2/oob/code":
        return securityFixture {
          let code = requestPayload(request)?["code"] as? String
          if code == boardDeviceCode, linkDeviceMode == .accept {
            if !securityGrants.contains(where: { $0.id == 78 }) {
              securityGrants.append((78, "put.io for Apple TV", nil, true))
            }
            return (
              200, #"{"app":{"id":78,"name":"put.io for Apple TV","description":"Apple TV"}}"#
            )
          }
          guard code == securityDeviceCode else {
            return (
              400,
              fixtureError(
                statusCode: 400, type: "code_not_found", message: "Unknown device code")
            )
          }
          if !securityGrants.contains(where: { $0.id == 77 }) {
            securityGrants.append((77, "Bedroom TV", nil, false))
          }
          return (
            200, #"{"app":{"id":77,"name":"Bedroom TV","description":"Apple TV, linked just now"}}"#
          )
        }
      case "POST /v2/account/clear":
        return clearAccountData(request: request)
      case "POST /v2/files/remove-sort-by-settings":
        return resetFileSorts()
      case "POST /v2/oauth/grants/logout":
        return logoutLock.withLock {
          if logoutFails {
            return (
              503,
              fixtureError(
                statusCode: 503, type: "HARNESS_LOGOUT_FAILURE",
                message: "Retry the fixture sign-out")
            )
          }
          return (200, #"{"status":"OK"}"#)
        }
      case "GET /v2/events/list":
        return listHistory(url: url)
      case "POST /v2/events/delete":
        return clearHistory()
      case "GET /v2/files/410":
        fileActionsLock.lock()
        let failLookup =
          ProcessInfo.processInfo.arguments.contains("--putio-harness-deep-links")
          && !deepLinkLookupFailed
        if failLookup { deepLinkLookupFailed = true }
        fileActionsLock.unlock()
        if failLookup {
          return (
            503,
            fixtureError(statusCode: 503, type: "HARNESS_LINK_RETRY", message: "Retry file lookup")
          )
        }
        return (
          200,
          folderEnvelope(
            id: 410, name: "Videos", parentID: 0,
            size: seasonFolderSeeded ? 0 : 1_073_741_824)
        )
      case "GET /v2/files/\(seasonFolderID)" where seasonFolderSeeded:
        return (200, #"{"file":\#(seasonFolderObject(sortBy: nil))}"#)
      case "GET /v2/files/441" where seasonFolderSeeded:
        return (
          200,
          """
          {"file":{"id":441,"name":"\(seasonEpisodes[0].name)","file_type":"VIDEO",
          "parent_id":\(seasonFolderID),"size":\(seasonEpisodes[0].size),
          "created_at":"2026-10-07T10:00:00Z","updated_at":"2026-10-07T10:00:00Z",
          "need_convert":\(episodeNeedsConversion),"start_from":\(failingOriginalStart),
          "screenshot":"https://put.io/harness/screenshots/441.jpg",
          "video_metadata":\(seasonEpisodeMetadata)\(episodePlaybackFields)}}
          """
        )
      case "POST /v2/files/\(episodeConversionFileID)/mp4" where episodeConversion != nil:
        return (200, #"{"status":"OK"}"#)
      case "GET /v2/files/\(episodeConversionFileID)/mp4" where episodeConversion != nil:
        return episodeConversionStatus()
      case "GET /v2/files/413":
        return (
          200,
          """
          {"status":"OK","file":{"id":413,"parent_id":0,"name":\(jsonString(documentName)),
          "file_type":"PDF","size":\(documentSize),"created_at":"\(documentCreatedAt)",
          "updated_at":"\(documentUpdatedAt)"}}
          """
        )
      case "GET /v2/files/999":
        return (
          404,
          fixtureError(
            statusCode: 404, type: "FILE_NOT_FOUND", message: "This file no longer exists")
        )
      case "GET /v2/files/list":
        return filesListFixture(url: url)
      case "POST /v2/files/list/continue":
        return continueFiles(request: request)
      case "GET /v2/files/search":
        return searchFiles(url: url)
      case "POST /v2/files/search/continue":
        return continueSearch(request: request)
      case "POST /v2/files/set-sort-by":
        return setSortBy(request: request)
      case "POST /v2/files/create-folder":
        return createFolder(request: request)
      case "POST /v2/files/rename":
        return renameFile(request: request)
      case "POST /v2/files/delete":
        return deleteFiles(request: request)
      case "POST /v2/files/move":
        return moveFiles(request: request)
      case "GET /v2/trash/list":
        return listTrash()
      case "POST /v2/trash/list/continue":
        return continueTrash(request: request)
      case "POST /v2/trash/restore":
        return restoreTrash(request: request)
      case "POST /v2/trash/delete":
        return permanentlyDeleteTrash(request: request)
      case "POST /v2/trash/empty":
        return emptyTrash()
      case "GET /v2/files/411" where fileActionsLock.withLock({ harnessFolderDeleted }):
        return (
          404,
          fixtureError(
            statusCode: 404, type: "FILE_NOT_FOUND", message: "Videos is deleted")
        )
      case "GET /v2/files/411":
        return (
          200,
          playbackFile(
            id: 411,
            name: "The Glass Orchard (2021).mkv",
            startFrom: playbackPosition(fileID: 411)
          )
        )
      case "POST /v2/files/411/mp4":
        return startVideoConversion()
      case "GET /v2/files/411/mp4":
        return videoConversionStatus()
      case "DELETE /v2/files/411/mp4":
        return cancelVideoConversion()
      case "GET /v2/files/411/next-file":
        return (200, #"{"next_file":null}"#)
      case "GET /v2/files/412":
        fileActionsLock.lock()
        let failExternalPlayback = externalPlaybackFailurePending
        externalPlaybackFailurePending = false
        fileActionsLock.unlock()
        if failExternalPlayback {
          return (
            503,
            fixtureError(statusCode: 503, type: "HARNESS_VLC_RETRY", message: "Retry playback")
          )
        }
        return (
          200,
          playbackFile(
            id: 412,
            name: "Quiet Hours (2022).mkv",
            startFrom: playbackPosition(fileID: 412)
          )
        )
      case "GET /v2/files/412/next-file":
        return (
          200,
          #"{"next_file":{"id":414,"name":"Quiet Hours (2022) 2.mkv","parent_id":0}}"#
        )
      case "GET /v2/files/414":
        return (
          200,
          playbackFile(
            id: 414,
            name: "Quiet Hours (2022) 2.mkv",
            startFrom: playbackPosition(fileID: 414)
          )
        )
      case "GET /v2/files/414/next-file":
        return (200, #"{"next_file":null}"#)
      case "GET /v2/files/\(imageFileID)":
        return (
          200,
          previewFile(id: imageFileID, name: "Northbound Poster.png", type: "IMAGE", size: 1856)
        )
      case "GET /v2/files/\(longPreviewFileID)" where usesPreviews:
        let lookup = fileActionsLock.withLock {
          longPreviewLookups += 1
          return longPreviewLookups
        }
        if lookup == 2 {
          return (
            503,
            fixtureError(statusCode: 503, type: "HARNESS_PREVIEW_RETRY", message: "Retry preview")
          )
        }
        return (
          200,
          previewFile(id: longPreviewFileID, name: longPreviewName, type: "IMAGE", size: 1856)
        )
      case "GET /v2/files/\(corruptDocumentFileID)" where usesPreviews:
        return (
          200,
          previewFile(id: corruptDocumentFileID, name: corruptDocumentName, type: "PDF", size: 1856)
        )
      case "GET /v2/files/\(seasonSubtitleFileID)" where usesPreviews:
        return (
          200,
          previewFile(
            id: seasonSubtitleFileID, name: "Low Tide – Episode 1.en.srt", type: "TEXT",
            size: 41_000)
        )
      case "GET /v2/files/\(longTextFileID)" where usesPreviews:
        return (
          200, previewFile(id: longTextFileID, name: longTextName, type: "TEXT", size: 312_022)
        )
      case "GET /v2/files/\(shortTextFileID)" where usesPreviews:
        return (
          200, previewFile(id: shortTextFileID, name: shortTextName, type: "TEXT", size: 152)
        )
      case "GET /v2/files/\(binaryTextFileID)" where usesPreviews:
        return (
          200, previewFile(id: binaryTextFileID, name: binaryTextName, type: "TEXT", size: 1856)
        )
      case "GET /v2/files/\(archiveFileID)":
        return (
          200,
          previewFile(
            id: archiveFileID, name: "Paper Satellites Extras.zip", type: "ARCHIVE", size: 4096)
        )
      case "GET /v2/files/\(audioTrackFileID)":
        return (200, audioFile(id: audioTrackFileID, name: "Static Bloom – Main Theme.m4a"))
      case "GET /v2/files/\(audioSuccessorFileID)":
        return (200, audioFile(id: audioSuccessorFileID, name: "Static Bloom – Reprise.m4a"))
      case "POST /v2/files/\(audioTrackFileID)/start-from/set":
        return setPlaybackPosition(request: request, fileID: audioTrackFileID)
      case "POST /v2/files/\(audioSuccessorFileID)/start-from/set":
        return setPlaybackPosition(request: request, fileID: audioSuccessorFileID)
      case "POST /v2/files/411/start-from/set":
        return setPlaybackPosition(request: request, fileID: 411)
      case "POST /v2/files/412/start-from/set" where offlinePositionsFail:
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_OFFLINE_POSITION", message: "Position sync is offline")
        )
      case "POST /v2/files/412/start-from/set":
        return setPlaybackPosition(request: request, fileID: 412)
      case "POST /v2/files/414/start-from/set":
        return setPlaybackPosition(request: request, fileID: 414)
      case "GET /v2/files/411/start-from/delete":
        return clearPlaybackPosition(fileID: 411)
      case "GET /v2/files/412/start-from/delete":
        return clearPlaybackPosition(fileID: 412)
      case "GET /v2/files/441":
        return (200, seasonEpisodeFile(id: 441))
      case "GET /v2/files/442", "GET /v2/files/443", "GET /v2/files/444":
        let fileID = Int(url.lastPathComponent) ?? 0
        guard seasonFolderSeeded,
          !fileActionsLock.withLock({ removedSeasonFileIDs.contains(fileID) })
        else {
          return (
            404,
            fixtureError(statusCode: 404, type: "FILE_NOT_FOUND", message: "No such episode")
          )
        }
        return (200, seasonEpisodeFile(id: fileID))
      case "POST /v2/files/442/start-from/set":
        return setPlaybackPosition(request: request, fileID: 442)
      case "POST /v2/files/443/start-from/set":
        return setPlaybackPosition(request: request, fileID: 443)
      case "POST /v2/files/441/start-from/set" where refusesWatchedEpisode:
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_WATCHED_REFUSED",
            message: "The first episode refuses watch status")
        )
      case "POST /v2/files/441/start-from/set":
        return setPlaybackPosition(request: request, fileID: 441)
      case "GET /v2/files/442/start-from/delete":
        let fails = playbackPositionLock.withLock {
          defer { watchedUpdateFailurePending = false }
          return watchedUpdateFailurePending
        }
        guard !fails else {
          return (
            503,
            fixtureError(
              statusCode: 503, type: "HARNESS_WATCHED_RETRY", message: "Retry watch status")
          )
        }
        return clearPlaybackPosition(fileID: 442)
      default:
        return (
          404,
          fixtureError(
            statusCode: 404,
            type: "HARNESS_FIXTURE_NOT_FOUND",
            message: "No harness fixture for \(routeKey)"
          )
        )
      }
    }

    static let seasonFolderID = 440

    private static func nextFileFixture(_ routeKey: String) -> (Int, String)? {
      let prefix = "GET /v2/files/"
      let suffix = "/next-file"
      guard routeKey.hasPrefix(prefix), routeKey.hasSuffix(suffix) else { return nil }
      let fails = fileActionsLock.withLock {
        guard nextFileFailuresLeft > 0 else { return false }
        nextFileFailuresLeft -= 1
        return true
      }
      if fails {
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_NEXT_FILE_RETRY", message: "Retry finding the next file"
          )
        )
      }
      guard servesNextEpisodes,
        let fileID = Int(routeKey.dropFirst(prefix.count).dropLast(suffix.count)),
        let index = seasonEpisodes.firstIndex(where: { $0.id == fileID })
      else { return nil }
      guard seasonEpisodes.indices.contains(index + 1) else {
        return (200, #"{"next_file":null}"#)
      }
      let next = seasonEpisodes[index + 1]
      return (
        200,
        #"{"next_file":{"id":\#(next.id),"name":\#(jsonString(next.name)),"parent_id":\#(seasonFolderID)}}"#
      )
    }
    private static let seasonFolderSize: Int64 =
      listsOnlySeasonVideos ? seasonEpisodes.map(\.size).reduce(0, +) : 13_100_000_000
    private static let harnessFolderSize: Int64 = 1_073_741_824 + seasonFolderSize

    #if os(iOS)
      private static let seasonFolderSeeded = true
    #else
      private static let seasonFolderSeeded = false
    #endif

    private static let seasonEpisodes: [(id: Int, name: String, size: Int64, day: Int)] =
      [
        (441, "Low Tide – Episode 1.mkv", 3_200_000_000, 13),
        (442, "Low Tide – Episode 2.mkv", 3_300_000_000, 13),
        (443, "Low Tide – Episode 3.mkv", 3_100_000_000, 20),
        (444, "Low Tide – Episode 4.mkv", 3_400_000_000, 20),
      ] + (downloadsFixture == "file-states" ? fileStatesEpisodes : [])

    private static let fileStatesEpisodes: [(id: Int, name: String, size: Int64, day: Int)] = [
      (447, "Low Tide – Episode 5.mkv", 3_300_000_000, 20),
      (448, "Low Tide – Episode 6.mkv", 3_400_000_000, 20),
    ]

    static func publicLinkFile(id: Int) -> (name: String, fileType: String) {
      if id == seasonFolderID { return ("Low Tide", "FOLDER") }
      if let episode = seasonEpisodes.first(where: { $0.id == id }) {
        return (episode.name, "VIDEO")
      }
      if let subtitle = seasonSubtitles[id] { return (subtitle.name, "TEXT") }
      return ("File \(id)", "FILE")
    }

    private static func seasonFileSize(_ fileID: Int) -> Int64? {
      seasonEpisodes.first { $0.id == fileID }?.size ?? seasonSubtitles[fileID]?.size
    }

    private static func seasonEpisodeFile(id: Int) -> String {
      let episode = seasonEpisodes.first { $0.id == id }
      return """
        {"file":{"id":\(id),"name":\(jsonString(episode?.name ?? "")),"file_type":"VIDEO",
        "parent_id":\(seasonFolderID),"size":\(episode?.size ?? 0),
        "created_at":"2026-10-\(episode?.day ?? 13)T10:00:00Z",
        "updated_at":"2026-10-\(episode?.day ?? 13)T10:00:00Z",
        "need_convert":false,"start_from":\(playbackPosition(fileID: id)),
        "screenshot":"https://put.io/harness/screenshots/\(id).jpg",
        "video_metadata":\(seasonEpisodeMetadata)}}
        """
    }

    private static let seasonEpisodeMetadata =
      #"{"duration":2989,"codec":"h264","width":1920,"height":1080}"#

    private static func seasonEpisodeSubtitles(id: Int) -> (Int, String) {
      (
        200,
        """
        {"default":"en","subtitles":[
          {"key":"en","language":"English","language_code":"eng","name":"English.srt","source":"folder","format":"srt","url":"https://api.put.io/v2/files/\(id)/subtitles/en"},
          {"key":"tr","language":"Turkish","language_code":"tur","name":"Turkish.srt","source":"opensubtitles","format":"srt","url":"https://api.put.io/v2/files/\(id)/subtitles/tr"}
        ]}
        """
      )
    }

    private static var seasonFiles: String {
      let removed = fileActionsLock.withLock { removedSeasonFileIDs }
      let videoRows = seasonEpisodes.filter { !removed.contains($0.id) }.map { episode in
        SeasonRow(
          id: episode.id, name: episode.name, type: "VIDEO", size: episode.size,
          day: episode.day, watched: playbackPosition(fileID: episode.id) > 0,
          json: """
            {"id":\(episode.id),"name":\(jsonString(episode.name)),"file_type":"VIDEO",
            "parent_id":\(seasonFolderID),"size":\(episode.size),
            "created_at":"2026-10-\(episode.day)T10:00:00Z",
            "updated_at":"2026-10-\(episode.day)T10:00:00Z",
            "start_from":\(playbackPosition(fileID: episode.id))}
            """)
      }
      let (movedAway, folderRows, sortBy, renamed) = fileActionsLock.withLock {
        (
          Set(movedSubtitleParents.keys), childFolderRowsLocked(of: seasonFolderID),
          folderSorts[seasonFolderID], renamedSeasonSubtitles
        )
      }
      let subtitleRows = seasonSubtitles.keys.sorted().filter {
        !listsOnlySeasonVideos && !movedAway.contains($0) && !removed.contains($0)
      }.compactMap {
        id in
        seasonSubtitles[id].map {
          let name = renamed[id] ?? $0.name
          return SeasonRow(
            id: id, name: name, type: "TEXT", size: $0.size, day: 13, watched: false,
            json: subtitleRow(id: id, name: name, size: $0.size, parentID: seasonFolderID))
        }
      }
      let rows = folderRows + SeasonRow.ordered(videoRows + subtitleRows, by: sortBy).map(\.json)
      let cursor =
        holdsSeasonContinuation || failsSeasonContinuation
        ? jsonString(seasonContinuationCursor) : "null"
      return """
        {"parent":\(seasonFolderObject(sortBy: sortBy)),"files":[\(rows.joined(separator: ","))],
        "cursor":\(cursor),"total":\(rows.count)}
        """
    }

    private static let seasonSubtitles: [Int: (name: String, size: Int64)] = [
      seasonSubtitleFileID: ("Low Tide – Episode 1.en.srt", 41_000),
      446: ("Low Tide – Episode 2.en.srt", 39_000),
    ]

    private static func subtitleRow(id: Int, name: String, size: Int64, parentID: Int) -> String {
      """
      {"id":\(id),"name":\(jsonString(name)),"file_type":"TEXT",
      "parent_id":\(parentID),"size":\(size),
      "created_at":"2026-10-13T10:00:00Z","updated_at":"2026-10-13T10:00:00Z"}
      """
    }

    private static func childFolderRowsLocked(of parentID: Int) -> [String] {
      actionFolders
        .filter { $0.value.parentID == parentID }
        .sorted { $0.key < $1.key }
        .map { folderObject(id: $0.key, name: $0.value.name, parentID: parentID) }
    }

    private static func addedRowsLocked(in parentID: Int) -> [String] {
      let subtitleRows = movedSubtitleParents.filter { $0.value == parentID }.keys.sorted()
        .compactMap { id in
          seasonSubtitles[id].map {
            subtitleRow(id: id, name: $0.name, size: $0.size, parentID: parentID)
          }
        }
      return childFolderRowsLocked(of: parentID) + subtitleRows
    }

    private static func actionFolderListing(_ folderID: Int) -> (Int, String)? {
      fileActionsLock.withLock {
        guard let folder = actionFolders[folderID] else { return nil }
        let rows = addedRowsLocked(in: folderID)
        return (
          200,
          """
          {"parent":\(folderObject(id: folderID, name: folder.name, parentID: folder.parentID)),
          "files":[\(rows.joined(separator: ","))],"total":\(rows.count)}
          """
        )
      }
    }

    private struct SeasonRow {
      let id: Int
      let name: String
      let type: String
      let size: Int64
      let day: Int
      let watched: Bool
      let json: String

      static func ordered(_ rows: [SeasonRow], by sortBy: String?) -> [SeasonRow] {
        guard let sortBy, let split = sortBy.lastIndex(of: "_") else { return rows }
        let descending = sortBy[split...] == "_DESC"
        let ascending: (SeasonRow, SeasonRow) -> Bool
        switch sortBy[..<split] {
        case "NAME": ascending = { ($0.name, $0.id) < ($1.name, $1.id) }
        case "SIZE": ascending = { ($0.size, $0.id) < ($1.size, $1.id) }
        case "DATE", "MODIFIED": ascending = { ($0.day, $0.id) < ($1.day, $1.id) }
        case "TYPE": ascending = { ($0.type, $0.name) < ($1.type, $1.name) }
        case "WATCH":
          ascending = { ($0.watched ? 1 : 0, $0.id) < ($1.watched ? 1 : 0, $1.id) }
        default: return rows
        }
        return rows.sorted { descending ? ascending($1, $0) : ascending($0, $1) }
      }
    }

    private static var seasonFolderObject: String { seasonFolderObject(sortBy: nil) }

    private static func seasonFolderObject(sortBy: String?) -> String {
      let removed = fileActionsLock.withLock { removedSeasonFileIDs }
      let size = seasonFolderSize - removed.compactMap(seasonFileSize).reduce(0, +)
      return """
        {"id":\(seasonFolderID),"name":"Low Tide","file_type":"FOLDER","parent_id":410,
        "size":\(size),"created_at":"2026-10-20T10:00:00Z",
        "updated_at":"2026-10-20T10:00:00Z","sort_by":\(sortBy.map { jsonString($0) } ?? "null")}
        """
    }

    static let rootContinuationCursor = "files-root-page-2"
    static let rootContinuationFileID = 422
    static let imageFileID = 406
    static let archiveFileID = 407
    static let longPreviewFileID = 428
    static let longPreviewName = "field-notes-from-the-low-tide-shoot-weekend-2026.png"
    static let diskImageFileID = 429
    static let diskImageName = "Paper Satellites Bonus Disc.iso"
    static let oversizedImageFileID = 430
    static let corruptDocumentFileID = 431
    static let corruptDocumentName = "Northbound Script.pdf"
    static let longTextFileID = 432
    static let longTextName = "Low Tide – Complete Season.en.srt"
    static let binaryTextFileID = 433
    static let binaryTextName = "Production Notes.txt"
    static let shortTextFileID = 434
    static let shortTextName = "Low Tide.en.srt"
    static let seasonSubtitleFileID = 445
    static let audioTrackFileID = 408
    static let audioSuccessorFileID = 409

    private static func previewObject(
      id: Int, name: String, type: String, size: Int, parentID: Int = 0
    ) -> String {
      """
      {
        "id": \(id),
        "name": \(jsonString(name)),
        "file_type": \(jsonString(type)),
        "parent_id": \(parentID),
        "size": \(size),
        "created_at": "2026-08-28T10:00:00Z",
        "updated_at": "2026-08-29T10:00:00Z"
      }
      """
    }

    private static func previewFile(id: Int, name: String, type: String, size: Int) -> String {
      #"{"status":"OK","file":"# + previewObject(id: id, name: name, type: type, size: size) + "}"
    }

    static let galleryFolderID = 470
    static let galleryContinuationCursor = "gallery-page-2"
    private static let galleryFirstPage: [(id: Int, name: String, type: String)] =
      [
        (471, "Gallery 1.png", "IMAGE"),
        (472, "Gallery Clip.mkv", "VIDEO"),
        (473, "Gallery 2.png", "IMAGE"),
        (474, "Gallery 3.png", "IMAGE"),
      ] + (476...495).map { (id: $0, name: "Gallery Note \($0 - 475).txt", type: "TEXT") }
    private static let gallerySecondPage: [(id: Int, name: String, type: String)] = [
      (475, "Gallery 4.png", "IMAGE")
    ]
    static let albumFolderID = 496
    static let albumCoverFileID = 497
    private static let albumFiles: [(id: Int, name: String, type: String)] = [
      (albumCoverFileID, "Album Cover.png", "IMAGE")
    ]
    private static var allGalleryFiles: [(id: Int, name: String, type: String)] {
      galleryFirstPage + gallerySecondPage + albumFiles
    }

    private static func galleryEntries(
      _ page: [(id: Int, name: String, type: String)], inFolder folderID: Int? = galleryFolderID
    ) -> [(id: Int, name: String, type: String, parentID: Int)] {
      let (edits, removed) = galleryLock.withLock { (galleryEdits, galleryRemoved) }
      return page.filter { removed[$0.id] == nil }.map { file in
        let edit = edits[file.id]
        let home = albumFiles.contains { $0.id == file.id } ? albumFolderID : galleryFolderID
        return (file.id, edit?.name ?? file.name, file.type, edit?.parentID ?? home)
      }
      .filter { folderID == nil || $0.parentID == folderID }
    }

    private static func galleryRows(
      _ page: [(id: Int, name: String, type: String)], inFolder folderID: Int? = galleryFolderID
    ) -> String {
      galleryEntries(page, inFolder: folderID).map {
        previewObject(id: $0.id, name: $0.name, type: $0.type, size: 1856, parentID: $0.parentID)
      }
      .joined(separator: ",")
    }

    private static var galleryFiles: String {
      let total = galleryEntries(galleryFirstPage + gallerySecondPage).count + 1
      let album = folderObject(
        id: albumFolderID, name: "Glass Orchard Stills", parentID: galleryFolderID)
      let rows = [album, galleryRows(galleryFirstPage)].filter { !$0.isEmpty }
      return """
        {"cursor":\(jsonString(galleryContinuationCursor)),
        "parent":\(folderObject(id: galleryFolderID, name: "Stills", parentID: 0)),
        "files":[\(rows.joined(separator: ","))],
        "total":\(total)}
        """
    }

    private static var albumListing: String {
      let rows = galleryEntries(allGalleryFiles, inFolder: albumFolderID)
      return """
        {"parent":\(folderObject(id: albumFolderID, name: "Glass Orchard Stills", parentID: galleryFolderID)),
        "files":[\(galleryRows(allGalleryFiles, inFolder: albumFolderID))],
        "total":\(rows.count)}
        """
    }

    private static func removeGalleryFile(_ fileID: Int, skipsTrash: Bool) -> Bool {
      guard usesPreviews,
        galleryEntries(allGalleryFiles, inFolder: nil).contains(where: { $0.id == fileID })
      else { return false }
      let trashes = fileActionsLock.withLock { trashEnabled } && !skipsTrash
      galleryLock.withLock { galleryRemoved[fileID] = trashes }
      return true
    }

    private static func restoreGalleryFiles(_ fileIDs: [Int]) -> Bool {
      galleryLock.withLock {
        guard !fileIDs.isEmpty, fileIDs.allSatisfy({ galleryRemoved[$0] == true }) else {
          return false
        }
        for fileID in fileIDs { galleryRemoved[fileID] = nil }
        return true
      }
    }

    private static func galleryFile(id: Int) -> (Int, String)? {
      guard usesPreviews,
        let file = galleryEntries(allGalleryFiles, inFolder: nil)
          .first(where: { $0.id == id })
      else { return nil }
      return (
        200,
        #"{"status":"OK","file":"#
          + previewObject(
            id: file.id, name: file.name, type: file.type, size: 1856, parentID: file.parentID)
          + "}"
      )
    }

    private static func renameGalleryFile(_ fileID: Int, to name: String) -> (Int, String)? {
      guard usesPreviews,
        let file = galleryEntries(allGalleryFiles, inFolder: nil)
          .first(where: { $0.id == fileID })
      else { return nil }
      let attempt = galleryLock.withLock {
        galleryRenameAttempts += 1
        if galleryRenameAttempts > 1 { galleryEdits[fileID] = (name, file.parentID) }
        return galleryRenameAttempts
      }
      guard attempt > 1 else {
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_RENAME_FAILURE",
            message: "The first gallery rename fails for the failure toast"
          )
        )
      }
      return (200, #"{"status":"OK"}"#)
    }

    private static func moveGalleryFile(_ fileID: Int, to parentID: Int) -> Bool {
      guard usesPreviews,
        let file = galleryEntries(allGalleryFiles, inFolder: nil)
          .first(where: { $0.id == fileID })
      else { return false }
      galleryLock.withLock { galleryEdits[fileID] = (file.name, parentID) }
      return true
    }

    private static func audioObject(id: Int, name: String) -> String {
      """
      {
        "id": \(id),
        "name": \(jsonString(name)),
        "file_type": "AUDIO",
        "parent_id": 0,
        "size": 17772,
        "created_at": "2026-08-28T10:00:00Z",
        "updated_at": "2026-08-29T10:00:00Z",
        "start_from": \(playbackPosition(fileID: id))
      }
      """
    }

    private static func audioFile(id: Int, name: String) -> String {
      #"{"status":"OK","file":"# + audioObject(id: id, name: name) + "}"
    }

    /// The move picker asks for folders only, as the server filters them.
    private static func filesListFixture(url: URL) -> (Int, String) {
      let response = unfilteredFilesListFixture(url: url)
      guard
        response.0 == 200,
        let fileType = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
          .first(where: { $0.name == "file_type" })?.value,
        var listing = try? JSONSerialization.jsonObject(with: Data(response.1.utf8))
          as? [String: Any],
        let files = listing["files"] as? [[String: Any]]
      else { return response }
      listing["files"] = files.filter { $0["file_type"] as? String == fileType }
      if fileType != "FOLDER" { listing["cursor"] = "" }
      guard let data = try? JSONSerialization.data(withJSONObject: listing) else {
        return response
      }
      return (200, String(decoding: data, as: UTF8.self))
    }

    private static func unfilteredFilesListFixture(url: URL) -> (Int, String) {
      let parentID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?
        .first(where: { $0.name == "parent_id" })?
        .value
        .flatMap(Int.init)
      if let parentID {
        let deleted = fileActionsLock.withLock {
          harnessFolderDeleted
            && (parentID == 410 || parentID == seasonFolderID
              || actionFolders[parentID]?.parentID == 410)
        }
        if deleted {
          return (
            404,
            fixtureError(
              statusCode: 404, type: "FOLDER_NOT_FOUND",
              message: "The folder or its ancestor was deleted")
          )
        }
        let child = fileActionsLock.withLock { actionFolders[parentID] }
        if let child, child.name == "Deleted Ancestor Child" {
          return (
            200,
            "{\"parent\":\(folderObject(id: parentID, name: child.name, parentID: child.parentID)),\"files\":[],\"total\":0}"
          )
        }
      }
      switch parentID {
      case 0:
        return (200, rootFiles)
      case 410:
        if usesTVBrowse { fileActionsLock.withLock { tvHarnessFolderOpened = true } }
        return (200, nestedFiles)
      case seasonFolderID where seasonFolderSeeded:
        return (200, seasonFiles)
      case galleryFolderID where usesPreviews:
        return (200, galleryFiles)
      case albumFolderID where usesPreviews:
        return (200, albumListing)
      case tvEmptyFolderID where usesTVBrowse || usesFolderStates:
        let rows = fileActionsLock.withLock { childFolderRowsLocked(of: tvEmptyFolderID) }
        return (
          200,
          """
          {"parent":\(folderObject(id: tvEmptyFolderID, name: emptyFolderName, parentID: 0)),
          "files":[\(rows.joined(separator: ","))],"total":\(rows.count)}
          """
        )
      case pagingFolderID where usesFolderStates:
        let perPage =
          URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
          .first { $0.name == "per_page" }?.value.flatMap(Int.init) ?? 1000
        return pagingPage(offset: 0, perPage: perPage)
      case tvFlakyFolderID where usesTVBrowse:
        let fail = fileActionsLock.withLock {
          defer { tvFlakyFolderFailed = true }
          return !tvFlakyFolderFailed
        }
        if fail {
          return (
            503,
            fixtureError(
              statusCode: 503, type: "HARNESS_FOLDER_RETRY",
              message: "The first listing of the flaky folder fails for retry proof")
          )
        }
        let moved = fileActionsLock.withLock { tvMovedFileParents[425] != nil }
        let rows = moved ? [] : [flakyEpisodeObject(parentID: tvFlakyFolderID)]
        return (
          200,
          """
          {"parent":\(folderObject(id: tvFlakyFolderID, name: "Location Scouting", parentID: 0)),
          "files":[\(rows.joined(separator: ","))],"total":\(rows.count)}
          """
        )
      case tvDocumentariesFolderID where usesTVMove:
        let fail = fileActionsLock.withLock {
          defer { tvDocumentariesFailed = true }
          return !tvDocumentariesFailed
        }
        if fail {
          return (
            503,
            fixtureError(
              statusCode: 503, type: "HARNESS_FOLDER_RETRY",
              message: "The first listing of Documentaries fails for the Move error board")
          )
        }
        let rows = [
          folderObject(id: tvNatureFolderID, name: "Nature", parentID: tvDocumentariesFolderID),
          folderObject(id: tvSpaceFolderID, name: "Space", parentID: tvDocumentariesFolderID),
          folderObject(
            id: tvTrueCrimeFolderID, name: "True crime", parentID: tvDocumentariesFolderID),
        ]
        return (
          200,
          """
          {"parent":\(folderObject(id: tvDocumentariesFolderID, name: "Documentaries", parentID: 0)),
          "files":[\(rows.joined(separator: ","))],"total":\(rows.count)}
          """
        )
      case tvNatureFolderID where usesTVMove, tvSpaceFolderID where usesTVMove,
        tvTrueCrimeFolderID where usesTVMove:
        let names = [tvNatureFolderID: "Nature", tvSpaceFolderID: "Space"]
        let folder = folderObject(
          id: parentID ?? 0, name: names[parentID ?? 0] ?? "True crime",
          parentID: tvDocumentariesFolderID)
        return (200, "{\"parent\":\(folder),\"files\":[],\"total\":0}")
      case .none:
        return (
          400,
          fixtureError(
            statusCode: 400,
            type: "HARNESS_PARENT_ID_REQUIRED",
            message: "The files fixture requires parent_id"
          )
        )
      case .some(let parentID):
        if let listing = sharedFolderListing(parentID) { return listing }
        if let listing = actionFolderListing(parentID) { return listing }
        return (
          404,
          fixtureError(
            statusCode: 404,
            type: "HARNESS_FOLDER_NOT_FOUND",
            message: "No harness folder fixture for parent_id=\(parentID)"
          )
        )
      }
    }

    static func fixtureError(statusCode: Int, type: String, message: String) -> String {
      return """
        {
          "status": "ERROR",
          "status_code": \(statusCode),
          "error_type": "\(type)",
          "message": "\(message)"
        }
        """
    }

    static func playbackPosition(fileID: Int) -> Int {
      playbackPositionLock.lock()
      defer { playbackPositionLock.unlock() }
      return playbackPositions[fileID] ?? 0
    }

    private static func clearPlaybackPosition(fileID: Int) -> (Int, String) {
      playbackPositionLock.withLock { playbackPositions[fileID] = 0 }
      return (200, #"{"status":"OK"}"#)
    }

    private static func setPlaybackPosition(request: URLRequest, fileID: Int) -> (Int, String) {
      guard
        let body = requestBodyData(request),
        let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
        let seconds = payload["time"] as? Int,
        seconds >= 0
      else {
        return (
          400,
          fixtureError(
            statusCode: 400,
            type: "HARNESS_POSITION_REQUIRED",
            message: "The playback-position fixture requires a nonnegative integer time"
          )
        )
      }

      playbackPositionLock.lock()
      playbackPositions[fileID] = seconds
      playbackPositionLock.unlock()
      return (200, #"{"status":"OK"}"#)
    }

    private static func isDestination(_ parentID: Int) -> Bool {
      [0, 410].contains(parentID) || (seasonFolderSeeded && parentID == seasonFolderID)
        || (usesFolderStates && parentID == tvEmptyFolderID)
        || (usesTVMove && (tvDocumentariesFolderID...tvTrueCrimeFolderID).contains(parentID))
        || fileActionsLock.withLock { actionFolders[parentID] != nil }
    }

    private static func createFolder(request: URLRequest) -> (Int, String) {
      guard
        let payload = requestPayload(request),
        let name = payload["name"] as? String,
        !name.isEmpty,
        let parentID = payload["parent_id"] as? Int,
        isDestination(parentID)
      else {
        return (
          400,
          fixtureError(
            statusCode: 400,
            type: "HARNESS_FOLDER_INPUT_REQUIRED",
            message: "The create-folder fixture requires a seeded parent and name"
          )
        )
      }

      fileActionsLock.lock()
      guard !createFolderFailurePending else {
        createFolderFailurePending = false
        fileActionsLock.unlock()
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_CREATE_FOLDER_FAILURE",
            message: "The first create-folder request fails for the failure toast"
          )
        )
      }
      let id = nextActionFolderID
      nextActionFolderID += 1
      actionFolders[id] = ActionFolder(name: name, parentID: parentID)
      fileActionsLock.unlock()
      return (200, folderEnvelope(id: id, name: name, parentID: parentID))
    }

    private static func renameFile(request: URLRequest) -> (Int, String) {
      guard
        let payload = requestPayload(request),
        let fileID = payload["file_id"] as? Int,
        let name = payload["name"] as? String,
        !name.isEmpty
      else {
        return (
          400,
          fixtureError(
            statusCode: 400,
            type: "HARNESS_RENAME_INPUT_REQUIRED",
            message: "The rename fixture requires a file id and name"
          )
        )
      }

      if let response = renameGalleryFile(fileID, to: name) { return response }
      fileActionsLock.lock()
      if fileID == 410, !harnessFolderDeleted {
        harnessFolderName = name
        fileActionsLock.unlock()
        return (200, #"{"status":"OK"}"#)
      }
      let renamesSubtitle =
        seasonSubtitles[fileID] != nil && movedSubtitleParents[fileID] == nil
      guard actionFolders[fileID] != nil || renamesSubtitle else {
        fileActionsLock.unlock()
        return (
          404,
          fixtureError(
            statusCode: 404,
            type: "HARNESS_FILE_NOT_FOUND",
            message: "The rename fixture only changes harness-created folders"
          )
        )
      }
      renameAttempts += 1
      let attempt = renameAttempts
      if attempt > 1, renamesSubtitle {
        renamedSeasonSubtitles[fileID] = name
      } else if attempt > 1 {
        actionFolders[fileID]?.name = name
      }
      fileActionsLock.unlock()
      guard attempt > 1 else {
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_RENAME_FAILURE",
            message: "The first rename request fails for rollback proof"
          )
        )
      }
      return (200, #"{"status":"OK"}"#)
    }

    private static func moveFiles(request: URLRequest) -> (Int, String) {
      guard
        let fileIDs = requestFileIDs(request),
        let parentID = requestPayload(request)?["parent_id"] as? Int,
        isDestination(parentID)
      else {
        return (
          400,
          fixtureError(
            statusCode: 400,
            type: "HARNESS_MOVE_INPUT_REQUIRED",
            message: "The move fixture requires file ids and a seeded destination"
          )
        )
      }

      fileActionsLock.lock()
      // Like the server, an item it cannot move is reported, not the batch.
      var errors: [String] = []
      for fileID in fileIDs {
        if moveGalleryFile(fileID, to: parentID) { continue }
        if tvMovableFileIDs.contains(fileID) {
          tvMovedFileParents[fileID] = parentID
          continue
        }
        if fileID == seasonSubtitleFileID, parentID == 410 {
          errors.append(
            #"{"error_type":"NAME_ALREADY_EXIST","id":\#(fileID),"name":"Low Tide – Episode 1.en.srt","status_code":400}"#
          )
          continue
        }
        if seasonSubtitles[fileID] != nil {
          movedSubtitleParents[fileID] = parentID == seasonFolderID ? nil : parentID
          continue
        }
        guard actionFolders[fileID] != nil else {
          errors.append(
            #"{"error_type":"HARNESS_FILE_NOT_FOUND","id":\#(fileID),"status_code":404}"#)
          continue
        }
        if fileID == partialMoveFailureFolderID, fileIDs.count > 1, !partialMoveFailureDelivered {
          partialMoveFailureDelivered = true
          errors.append(
            #"{"error_type":"HARNESS_TRANSIENT_MOVE_FAILURE","id":\#(fileID),"status_code":503}"#)
          continue
        }
        actionFolders[fileID]?.parentID = parentID
      }
      if fileIDs.contains(ambiguousMoveFailureFolderID), !ambiguousMoveFailureDelivered {
        ambiguousMoveFailureDelivered = true
        fileActionsLock.unlock()
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_AMBIGUOUS_MOVE_FAILURE",
            message: "The move is applied before its first response fails"
          )
        )
      }
      fileActionsLock.unlock()
      return (200, #"{"status":"OK","errors":[\#(errors.joined(separator: ","))]}"#)
    }

    private static func deleteFiles(request: URLRequest) -> (Int, String) {
      guard let fileIDs = requestFileIDs(request) else {
        return (
          400,
          fixtureError(
            statusCode: 400,
            type: "HARNESS_DELETE_INPUT_REQUIRED",
            message: "The delete fixture requires file ids"
          )
        )
      }
      guard fileIDs.count == 1 else { return deleteActionFolders(fileIDs) }
      let fileID = fileIDs[0]

      if usesTVBrowse, fileID == rootContinuationFileID {
        fileActionsLock.withLock { tvSeasonPackTrashed = true }
        return (200, #"{"status":"OK"}"#)
      }
      if trashLimitRefuses(request) {
        return (
          400,
          fixtureError(
            statusCode: 400, type: "FileDeleteChildrenLimitError",
            message: "Album Cover is refused by Trash")
        )
      }
      if removeGalleryFile(fileID, skipsTrash: requestSkipsTrash(request)) {
        return (200, #"{"status":"OK"}"#)
      }
      fileActionsLock.lock()
      if fileID == 412 {
        defer { fileActionsLock.unlock() }
        if usesTVBrowse, !tvRootVideoDeleteFailureDelivered {
          tvRootVideoDeleteFailureDelivered = true
          return (
            503,
            fixtureError(
              statusCode: 503, type: "HARNESS_TRANSIENT_ROOT_VIDEO_DELETE_FAILURE",
              message: "The first delete of the root video fails for recovery proof")
          )
        }
        offlineOriginalTrashed = true
        return (200, #"{"status":"OK"}"#)
      }
      if fileID == 410, trashHitsChildrenLimit, !requestSkipsTrash(request) {
        fileActionsLock.unlock()
        return (
          400,
          fixtureError(
            statusCode: 400, type: "FileDeleteChildrenLimitError",
            message: "Videos holds too many files for Trash")
        )
      }
      if seasonFileSize(fileID) != nil, movedSubtitleParents[fileID] == nil {
        defer { fileActionsLock.unlock() }
        if fileID == seasonDeleteFailureFileID, !seasonDeleteFailureDelivered {
          seasonDeleteFailureDelivered = true
          return (
            503,
            fixtureError(
              statusCode: 503, type: "HARNESS_TRANSIENT_SEASON_DELETE_FAILURE",
              message: "The first delete of Episode 4 fails for rollback proof")
          )
        }
        removedSeasonFileIDs.insert(fileID)
        if trashEnabled, !requestSkipsTrash(request) { trashedSeasonFileIDs.insert(fileID) }
        return (200, #"{"status":"OK"}"#)
      }
      if fileID == 410 {
        if trashDisabledAtLaunch, harnessFolderDeleted {
          fileActionsLock.unlock()
          return (
            404,
            fixtureError(
              statusCode: 404, type: "FILE_NOT_FOUND", message: "Videos is already deleted")
          )
        }
        harnessFolderDeleted = true
        if trashEnabled, !requestSkipsTrash(request) {
          trashFolders[410] = ActionFolder(name: harnessFolderName, parentID: 0)
        }
        fileActionsLock.unlock()
        return (200, #"{"status":"OK"}"#)
      }
      guard actionFolders[fileID] != nil else {
        fileActionsLock.unlock()
        return (
          404,
          fixtureError(
            statusCode: 404,
            type: "HARNESS_FILE_NOT_FOUND",
            message: "The delete fixture only changes harness-created folders"
          )
        )
      }
      if fileID == bulkDeleteFailureFolderID, !bulkDeleteFailureDelivered {
        bulkDeleteFailureDelivered = true
        fileActionsLock.unlock()
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_DELETE_FAILURE",
            message: "The first delete of the second created folder fails for retry proof"
          )
        )
      }
      if trashEnabled, let folder = actionFolders.removeValue(forKey: fileID) {
        trashFolders[fileID] = folder
      } else {
        actionFolders.removeValue(forKey: fileID)
      }
      fileActionsLock.unlock()
      return (200, #"{"status":"OK"}"#)
    }

    /// A batch applies to every item or, like the server, to none.
    private static func deleteActionFolders(_ fileIDs: [Int]) -> (Int, String) {
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      if fileIDs.allSatisfy({ seasonFileSize($0) != nil && movedSubtitleParents[$0] == nil }) {
        guard !refusesBulkSeasonTrash else {
          return (
            503,
            fixtureError(
              statusCode: 503, type: "HARNESS_BULK_TRASH_REFUSED",
              message: "Multi-file season deletes fail under their launch flag")
          )
        }
        for fileID in fileIDs {
          removedSeasonFileIDs.insert(fileID)
          if trashEnabled { trashedSeasonFileIDs.insert(fileID) }
        }
        return (200, #"{"status":"OK"}"#)
      }
      guard fileIDs.allSatisfy({ actionFolders[$0] != nil }) else {
        return (
          404,
          fixtureError(
            statusCode: 404,
            type: "HARNESS_FILE_NOT_FOUND",
            message: "The delete fixture only changes harness-created folders"
          )
        )
      }
      if fileIDs.contains(bulkDeleteFailureFolderID), !bulkDeleteFailureDelivered {
        bulkDeleteFailureDelivered = true
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_DELETE_FAILURE",
            message: "The first delete of the second created folder fails for retry proof"
          )
        )
      }
      for fileID in fileIDs {
        guard let folder = actionFolders.removeValue(forKey: fileID) else { continue }
        if trashEnabled { trashFolders[fileID] = folder }
      }
      return (200, #"{"status":"OK"}"#)
    }

    private static func listTrash() -> (Int, String) {
      fileActionsLock.lock()
      trashListRequests += 1
      let failEmptyRefresh = trashFolders.isEmpty && !trashEmptyRefreshFailed
      if !usesFilePreferences && (trashListRequests == 2 || failEmptyRefresh) {
        if failEmptyRefresh { trashEmptyRefreshFailed = true }
        fileActionsLock.unlock()
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_TRASH_REFRESH_FAILURE",
            message: "The first populated and empty Trash refreshes fail for retry proof"
          )
        )
      }
      let folders = trashFolders.sorted { $0.key < $1.key }
      let rows = folders.prefix(2).map { id, folder in
        trashFolderObject(id: id, folder: folder)
      }
      let cursor = folders.count > 2 ? "trash-after-\(folders[1].key)" : ""
      fileActionsLock.unlock()
      return (
        200,
        """
        {
          "cursor": "\(cursor)",
          "total": \(folders.count),
          "trash_size": \(Int64(folders.count) * trashFolderBytes),
          "files": [\(rows.joined(separator: ","))]
        }
        """
      )
    }

    private static func continueTrash(request: URLRequest) -> (Int, String) {
      guard
        let payload = requestPayload(request),
        let cursor = payload["cursor"] as? String,
        cursor.hasPrefix("trash-after-"),
        let boundary = Int(cursor.dropFirst("trash-after-".count)),
        boundary > 0
      else {
        return (
          400,
          fixtureError(
            statusCode: 400,
            type: "HARNESS_TRASH_CURSOR_INVALID",
            message: "The Trash fixture requires its current continuation cursor"
          )
        )
      }
      fileActionsLock.lock()
      let folders = trashFolders.sorted { $0.key < $1.key }
      let rows = folders.filter { $0.key > boundary }.map { id, folder in
        trashFolderObject(id: id, folder: folder)
      }
      fileActionsLock.unlock()
      return (
        200,
        """
        {
          "cursor": "",
          "total": \(folders.count),
          "trash_size": \(Int64(folders.count) * trashFolderBytes),
          "files": [\(rows.joined(separator: ","))]
        }
        """
      )
    }

    private static var initialTrashFolders: [Int: ActionFolder] {
      [
        trashRestoreFolderID: ActionFolder(name: "Deleted Scenes", parentID: 0),
        trashDeleteFolderID: ActionFolder(name: "Old Drafts", parentID: 410),
        trashEmptyFolderID: ActionFolder(name: "Rough Cuts", parentID: 0),
      ]
    }

    private static func restoreTrash(request: URLRequest) -> (Int, String) {
      if restoreGalleryFiles(requestFileIDs(request) ?? []) { return (200, #"{"status":"OK"}"#) }
      fileActionsLock.lock()
      defer { fileActionsLock.unlock() }
      let fileIDs: [Int]
      if let cursor = requestPayload(request)?["cursor"] as? String, !cursor.isEmpty {
        // A listing cursor selects the whole Trash.
        guard cursor.hasPrefix("trash-after-") else { return trashMutationInputError() }
        fileIDs = Array(trashFolders.keys)
      } else if let requested = requestFileIDs(request) {
        fileIDs = requested
      } else {
        return trashMutationInputError()
      }
      guard fileIDs.allSatisfy({ trashFolders[$0] != nil || trashedSeasonFileIDs.contains($0) })
      else { return trashNotFoundError() }
      for fileID in fileIDs {
        if trashedSeasonFileIDs.remove(fileID) != nil {
          removedSeasonFileIDs.remove(fileID)
        } else {
          actionFolders[fileID] = trashFolders.removeValue(forKey: fileID)
        }
      }
      return (200, #"{"status":"OK"}"#)
    }

    private static func permanentlyDeleteTrash(request: URLRequest) -> (Int, String) {
      guard let fileIDs = requestFileIDs(request) else {
        return trashMutationInputError()
      }
      fileActionsLock.lock()
      guard fileIDs.allSatisfy({ trashFolders[$0] != nil }) else {
        fileActionsLock.unlock()
        return trashNotFoundError()
      }
      if fileIDs.contains(trashDeleteFolderID), !trashDeleteFailureDelivered {
        trashDeleteFailureDelivered = true
        fileActionsLock.unlock()
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_TRASH_DELETE_FAILURE",
            message: "The first permanent delete fails for retry proof"
          )
        )
      }
      for fileID in fileIDs {
        trashFolders.removeValue(forKey: fileID)
        trashFreedBytes += trashFolderBytes
      }
      fileActionsLock.unlock()
      return (200, #"{"status":"OK"}"#)
    }

    private static var trashEmptyFailsOnce: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-trash-empty-fails-once")
    }

    private static func emptyTrash() -> (Int, String) {
      fileActionsLock.lock()
      if trashEmptyFailsOnce, !trashEmptyFailureDelivered {
        trashEmptyFailureDelivered = true
        fileActionsLock.unlock()
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_TRASH_EMPTY_FAILURE",
            message: "The first Empty trash fails for retry proof"
          )
        )
      }
      trashFreedBytes += Int64(trashFolders.count) * trashFolderBytes
      trashFolders = [:]
      accountRefreshFailuresRemaining = 1
      fileActionsLock.unlock()
      return (200, #"{"status":"OK"}"#)
    }

    private static func trashMutationInputError() -> (Int, String) {
      (
        400,
        fixtureError(
          statusCode: 400,
          type: "HARNESS_TRASH_INPUT_REQUIRED",
          message: "The Trash fixture requires file ids or its listing cursor"
        )
      )
    }

    private static func trashNotFoundError() -> (Int, String) {
      (
        404,
        fixtureError(
          statusCode: 404,
          type: "HARNESS_TRASH_FILE_NOT_FOUND",
          message: "The Trash fixture only changes seeded Trash folders"
        )
      )
    }

    private static func dynamicFileID(from path: String) -> Int? {
      let prefix = "/v2/files/"
      guard path.hasPrefix(prefix) else { return nil }
      let suffix = path.dropFirst(prefix.count)
      guard !suffix.contains("/") else { return nil }
      return Int(suffix)
    }

    private static func actionFolderResponse(fileID: Int) -> (Int, String)? {
      fileActionsLock.lock()
      let folder = actionFolders[fileID]
      fileActionsLock.unlock()
      guard let folder else { return nil }
      return (200, folderEnvelope(id: fileID, name: folder.name, parentID: folder.parentID))
    }

    private static func trashFolderObject(id: Int, folder: ActionFolder) -> String {
      """
      {
        "id": \(id),
        "name": \(jsonString(folder.name)),
        "file_type": "FOLDER",
        "parent_id": \(folder.parentID),
        "size": \(trashFolderBytes),
        "created_at": "2026-08-28T10:00:00Z",
        "deleted_at": "2026-09-02T10:00:00Z",
        "expiration_date": "2026-10-02T10:00:00Z"
      }
      """
    }

    private static func startVideoConversion() -> (Int, String) {
      conversionLock.lock()
      defer { conversionLock.unlock() }
      conversionStartAttempts += 1
      guard conversionStartAttempts > 1 else {
        return (
          503,
          fixtureError(
            statusCode: 503,
            type: "HARNESS_TRANSIENT_CONVERSION_FAILURE",
            message: "The first conversion request fails for retry proof"
          )
        )
      }
      conversionStarted = true
      conversionStatusLoads = 0
      return (200, #"{"status":"OK"}"#)
    }

    /// Holds the first conversion at 35% until Cancel conversion drops it.
    private static var holdsConversionUntilCancel: Bool {
      ProcessInfo.processInfo.arguments.contains("--putio-harness-conversion-cancel")
    }

    private static func cancelVideoConversion() -> (Int, String) {
      conversionLock.lock()
      defer { conversionLock.unlock() }
      conversionCancelled = true
      conversionStarted = false
      conversionStatusLoads = 0
      return (200, #"{"status":"OK"}"#)
    }

    private static func videoConversionStatus() -> (Int, String) {
      conversionLock.lock()
      defer { conversionLock.unlock() }
      guard conversionStarted else {
        return (
          409,
          fixtureError(
            statusCode: 409,
            type: "HARNESS_CONVERSION_NOT_STARTED",
            message: "Conversion status was requested before conversion started"
          )
        )
      }

      if holdsConversionUntilCancel, !conversionCancelled, conversionStatusLoads > 0 {
        return (200, #"{"mp4":{"percent_done":35,"status":"CONVERTING"}}"#)
      }
      let response: (status: String, percentDone: Int)
      switch conversionStatusLoads {
      case 0:
        response = ("IN_QUEUE", 0)
      case 1:
        response = ("CONVERTING", 35)
      default:
        response = ("COMPLETED", 100)
        conversionCompleted = true
      }
      conversionStatusLoads += 1
      return (
        200,
        #"{"mp4":{"percent_done":\#(response.percentDone),"status":"\#(response.status)"}}"#
      )
    }

    static func requestBodyData(_ request: URLRequest) -> Data? {
      if let body = request.httpBody {
        return body
      }
      guard let stream = request.httpBodyStream else { return nil }

      stream.open()
      defer { stream.close() }
      let bufferSize = 1_024
      let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
      defer { buffer.deallocate() }

      var body = Data()
      while stream.hasBytesAvailable {
        let count = stream.read(buffer, maxLength: bufferSize)
        guard count >= 0 else { return nil }
        guard count > 0 else { break }
        body.append(buffer, count: count)
      }
      return body
    }

    private static func replayableRequest(_ request: URLRequest) -> URLRequest {
      guard request.httpBody == nil, request.httpBodyStream != nil,
        let body = requestBodyData(request)
      else { return request }
      var replayableRequest = request
      replayableRequest.httpBodyStream = nil
      replayableRequest.httpBody = body
      return replayableRequest
    }

    static func requestPayload(_ request: URLRequest) -> [String: Any]? {
      guard let body = requestBodyData(request) else { return nil }
      return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    }

    // Caller holds fileActionsLock.
    private static func accountInfoLocked(downloadToken: Bool) -> String {
      prepareFilePreferencesLocked()
      let historyEnabled =
        usesFilePreferences
        ? filePreferences?.historyEnabled ?? true
        : !ProcessInfo.processInfo.arguments.contains("--putio-harness-history-disabled")
          && !(historyDisablesAfterClear && historyCleared)
          && !(historyDisablesAfterLoad && historyListRequests > 0)
      let defaultSort = usesFilePreferences ? filePreferences?.sortBy ?? "NAME_ASC" : "NAME_ASC"
      let usedBytes =
        storageFull
        ? diskTotalBytes - trashFreedBytes
        : storageAlmostFull
          ? diskTotalBytes / 100 * 98 - trashFreedBytes : diskUsedBytes - trashFreedBytes
      let trashSizeBytes = Int64(trashFolders.count) * trashFolderBytes
      return """
        {
          "info": {
            "user_id": 1001,
            "username": "moviebuff",
            "mail": "harness@example.com",
            "avatar_url": "https://static.put.io/e2e-avatar.png",
            "user_hash": "harness-hash",
            "features": {},
            \(downloadToken ? downloadTokenField : "")
            "trash_size": \(trashSizeBytes),
            \(accountStatusFieldsLocked)
            "password_last_changed_at": "",
            "disk": {
              "avail": \(diskTotalBytes - usedBytes),
              "size": \(diskTotalBytes),
              "used": \(usedBytes)
            },
            "settings": {
              "tunnel_route_name": \(jsonString(filePreferences?.routeName ?? seededRouteName)),
              "next_episode": true,
              "start_from": \(filePreferences?.rememberVideoTime ?? true),
              "played_threshold_percent": \(filePreferences?.playedThresholdPercent ?? 90),
              "history_enabled": \(historyEnabled),
              "trash_enabled": \(trashEnabled),
              "sort_by": \(jsonString(defaultSort)),
              "show_optimistic_usage": false,
              "two_factor_enabled": \(securityLock.withLock { securityTwoFactorEnabled }),
              "hide_subtitles": \(filePreferences?.hideSubtitles ?? false),
              "dont_autoselect_subtitles": \(filePreferences?.dontAutoSelectSubtitles ?? false),
              "diagnostics_enabled": \(filePreferences?.diagnosticsEnabled ?? true),
              "product_analytics_enabled": \(filePreferences?.productAnalyticsEnabled ?? false)
            }
          }
        }
        """
    }

    private static var rootFiles: String {
      fileActionsLock.lock()
      let mutableFolderRows = addedRowsLocked(in: 0)
      prepareFilePreferencesLocked()
      let inheritsDefault =
        usesFilePreferences && filePreferences?.overridesReset == true
        && folderSorts[0] == nil
      let sortBy =
        folderSorts[0]
        ?? (inheritsDefault ? filePreferences?.sortBy ?? "NAME_ASC" : "NAME_ASC")
      let parentSort = inheritsDefault ? "null" : jsonString(sortBy)
      let folderName = harnessFolderName
      let folderDeleted = harnessFolderDeleted
      let rootVideoTrashed = offlineOriginalTrashed
      let arrived = usesTVBrowse && tvHarnessFolderOpened
      let episodeMovedToRoot = tvMovedFileParents[425] == 0
      let rootContinuationCount = (tvSeasonPackTrashed ? 0 : 1) + (usesTVBrowse ? 1 : 0)
      fileActionsLock.unlock()
      var rows =
        [
          """
          {
            "id": 410,
            "name": \(jsonString(folderName)),
            "file_type": "FOLDER",
            "parent_id": 0,
            "size": \(seasonFolderSeeded ? harnessFolderSize : 1_073_741_824),
            "created_at": "2026-08-28T10:00:00Z",
            "updated_at": "2026-08-29T10:00:00Z"
          }
          """,
          """
          {
            "id": 412,
            "name": "Quiet Hours (2022).mkv",
            "file_type": "VIDEO",
            "parent_id": 0,
            "size": 734003200,
            "created_at": "2026-08-28T10:00:00Z",
            "updated_at": "2026-08-29T10:00:00Z",
            "start_from": \(playbackPosition(fileID: 412))
          }
          """,
          previewObject(id: imageFileID, name: "Northbound Poster.png", type: "IMAGE", size: 1856),
          previewObject(
            id: archiveFileID, name: "Paper Satellites Extras.zip", type: "ARCHIVE", size: 4096),
          audioObject(id: audioTrackFileID, name: "Static Bloom – Main Theme.m4a"),
          audioObject(id: audioSuccessorFileID, name: "Static Bloom – Reprise.m4a"),
          """
          {
            "id": 413,
            "name": \(jsonString(documentName)),
            "file_type": "PDF",
            "parent_id": 0,
            "size": \(documentSize),
            "created_at": "\(documentCreatedAt)",
            "updated_at": "\(documentUpdatedAt)"
          }
          """,
        ] + mutableFolderRows
        + (usesTVBrowse
          ? [
            folderObject(id: tvEmptyFolderID, name: "Drafts", parentID: 0),
            folderObject(id: tvFlakyFolderID, name: "Location Scouting", parentID: 0),
          ] : [])
        + (arrived ? [folderObject(id: tvArrivedFileID, name: "New Arrivals", parentID: 0)] : [])
        + (episodeMovedToRoot ? [flakyEpisodeObject(parentID: 0)] : [])
        + (usesTVMove
          ? [folderObject(id: tvDocumentariesFolderID, name: "Documentaries", parentID: 0)] : [])
        + (usesFolderStates
          ? (usesTVBrowse
            ? [] : [folderObject(id: tvEmptyFolderID, name: emptyFolderName, parentID: 0)])
            + [folderObject(id: pagingFolderID, name: "Photo Archive", parentID: 0)]
          : [])
        + (usesPreviews
          ? [
            previewObject(id: longPreviewFileID, name: longPreviewName, type: "IMAGE", size: 1856),
            previewObject(
              id: diskImageFileID, name: diskImageName, type: "OTHER", size: 6_291_456_000),
            previewObject(
              id: oversizedImageFileID, name: "Northbound Panorama.png", type: "IMAGE",
              size: 83_886_080),
            previewObject(
              id: corruptDocumentFileID, name: corruptDocumentName, type: "PDF", size: 1856),
            previewObject(id: longTextFileID, name: longTextName, type: "TEXT", size: 312_022),
            previewObject(id: binaryTextFileID, name: binaryTextName, type: "TEXT", size: 1856),
            previewObject(id: shortTextFileID, name: shortTextName, type: "TEXT", size: 152),
            folderObject(id: galleryFolderID, name: "Stills", parentID: 0),
          ]
          : [])
      if usesSharedItems { rows.append(sharedRootRow) }
      rows += musicRootRows
      if folderDeleted { rows.removeFirst() }
      if rootVideoTrashed { rows.removeAll { $0.contains(#""id": 412,"#) } }
      rows = ordered(rows, by: sortBy)
      return """
        {
          "cursor": \(jsonString(rootContinuationCursor)),
          "parent": {
            "id": 0,
            "name": "Your Files",
            "file_type": "FOLDER",
            "parent_id": 0,
            "size": 0,
            "sort_by": \(parentSort),
            "created_at": "2026-08-01T10:00:00Z",
            "updated_at": "2026-08-01T10:00:00Z"
          },
          "files": [
            \(rows.joined(separator: ",\n"))
          ],
          "total": \(rows.count + rootContinuationCount)
        }
        """
    }

    private static func folderEnvelope(
      id: Int, name: String, parentID: Int, size: Int64 = 0
    ) -> String {
      """
      {
        "file": \(folderObject(id: id, name: name, parentID: parentID, size: size))
      }
      """
    }

    private static func folderObject(
      id: Int, name: String, parentID: Int, size: Int64 = 0
    ) -> String {
      """
      {
        "id": \(id),
        "name": \(jsonString(name)),
        "file_type": "FOLDER",
        "parent_id": \(parentID),
        "size": \(size),
        "created_at": "2026-09-01T20:00:00Z",
        "updated_at": "2026-09-01T20:00:00Z"
      }
      """
    }

    private static func pagingPage(offset: Int, perPage: Int) -> (Int, String) {
      let end = min(offset + perPage, pagingFileCount)
      let rows = (offset..<end).map { index in
        previewObject(
          id: 5_001 + index, name: String(format: "Paging File %03d.txt", index + 1),
          type: "TEXT", size: 1024, parentID: pagingFolderID)
      }
      let cursor =
        end < pagingFileCount ? jsonString("\(pagingCursorPrefix)\(end)-\(perPage)") : "null"
      return (
        200,
        """
        {"parent":\(folderObject(id: pagingFolderID, name: "Photo Archive", parentID: 0)),
        "files":[\(rows.joined(separator: ","))],"cursor":\(cursor),"total":\(pagingFileCount)}
        """
      )
    }

    private static func pagingContinuation(_ cursor: String) -> (Int, String)? {
      guard cursor.hasPrefix(pagingCursorPrefix) else { return nil }
      let parts = cursor.dropFirst(pagingCursorPrefix.count).split(separator: "-")
      guard parts.count == 2, let offset = Int(parts[0]), let perPage = Int(parts[1]),
        offset > 0, perPage > 0
      else { return nil }
      let fails = fileActionsLock.withLock {
        defer { if offset == perPage { pagingSecondPageFailed = true } }
        return offset == perPage && !pagingSecondPageFailed
      }
      if fails {
        return (
          503,
          fixtureError(
            statusCode: 503, type: "HARNESS_PAGING_RETRY",
            message: "The Photo Archive's second page fails once for retry proof")
        )
      }
      return pagingPage(offset: offset, perPage: perPage)
    }

    private static func ordered(_ rows: [String], by sortBy: String) -> [String] {
      switch sortBy {
      case "NAME_DESC":
        return rows.reversed()
      case "SIZE_ASC", "SIZE_DESC":
        let sized = rows.map { (size: rowSize($0), row: $0) }.sorted { $0.size < $1.size }
        let ascending = sized.map(\.row)
        return sortBy == "SIZE_ASC" ? ascending : ascending.reversed()
      default:
        return rows
      }
    }

    private static func rowSize(_ row: String) -> Int64 {
      let object = try? JSONSerialization.jsonObject(with: Data(row.utf8)) as? [String: Any]
      return (object?["size"] as? NSNumber)?.int64Value ?? 0
    }

    private static func jsonString(_ value: String) -> String {
      guard
        let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
        let encoded = String(data: data, encoding: .utf8)
      else { return "\"\"" }
      return encoded
    }

    private static var nestedFiles: String {
      fileActionsLock.lock()
      let folderName = harnessFolderName
      let mutableFolderRows = addedRowsLocked(in: 410)
      let movieMoved = tvMovedFileParents[411] != nil
      fileActionsLock.unlock()
      let folderRows = (seasonFolderSeeded ? [seasonFolderObject] : []) + mutableFolderRows
      let movie = """
        {
          "id": 411,
          "name": "The Glass Orchard (2021).mkv",
          "file_type": "VIDEO",
          "parent_id": 410,
          "size": 1073741824,
          "created_at": "2026-08-28T11:00:00Z",
          "updated_at": "2026-08-29T11:00:00Z",
          "start_from": \(playbackPosition(fileID: 411))
        }
        """
      let subtitle = previewObject(
        id: tvNestedSubtitleFileID, name: "The Glass Orchard (2021).en.srt", type: "TEXT",
        size: 140,
        parentID: 410)
      let poster = previewObject(
        id: tvNestedPosterFileID, name: "The Glass Orchard Poster.jpg", type: "IMAGE",
        size: 310_000,
        parentID: 410)
      let rows =
        (usesTVMove ? [subtitle] : []) + (movieMoved ? [] : [movie])
        + (usesTVMove ? [poster] : []) + folderRows
      return """
        {
          "parent": {
            "id": 410,
            "name": \(jsonString(folderName)),
            "file_type": "FOLDER",
            "parent_id": 0,
            "size": \(seasonFolderSeeded ? harnessFolderSize : 1_073_741_824),
            "created_at": "2026-08-28T10:00:00Z",
            "updated_at": "2026-08-29T10:00:00Z"
          },
          "files": [
            \(rows.joined(separator: ",\n"))
          ],
          "total": \(rows.count)
        }
        """
    }

    private static func flakyEpisodeObject(parentID: Int) -> String {
      """
      {"id":425,"name":"Northbound – Behind the Scenes.mkv","file_type":"VIDEO","parent_id":\(parentID),
      "size":524288000,"created_at":"2026-08-28T10:00:00Z","updated_at":"2026-08-29T10:00:00Z",
      "start_from":0}
      """
    }

    private static let directPlayMediaInfo = """
      {"mime_type": "video/x-matroska", "format": {"name": "matroska,webm"},
      "streams": [
      {"codec_type": "video", "codec_name": "h264", "width": 320, "height": 180,
      "profile": "High", "level": 13},
      {"codec_type": "audio", "codec_name": "aac", "profile": "LC", "channels": 2},
      {"codec_type": "audio", "codec_name": "eac3", "channels": 6},
      {"codec_type": "subtitle", "codec_name": "subrip"}],
      "playback_issues": []}
      """

    private static let playbackFileSizes: [Int: Int64] = [
      411: 1_073_741_824, 412: 734_003_200, 414: 712_441_856,
    ]

    private static func playbackFile(id: Int, name: String, startFrom: Int) -> String {
      let needsConversion: Bool
      if id == 411 {
        conversionLock.lock()
        needsConversion = !conversionCompleted
        conversionLock.unlock()
      } else {
        needsConversion = false
      }
      return """
        {
          "file": {
            "id": \(id),
            "name": "\(name)",
            "file_type": "VIDEO",
            "parent_id": \(id == 411 ? 410 : 0),
            "size": \(playbackFileSizes[id] ?? 0),
            "created_at": "2026-09-01T12:00:00",
            "updated_at": "2026-09-01T12:00:00",
            "need_convert": \(needsConversion),
            "is_mp4_available": false,
            "start_from": \(startFrom),
            "screenshot": "\(servesPlaybackScreenshots ? "https://put.io/harness/screenshots/\(id).jpg" : "")",
            "video_metadata": {"duration": 590, "codec": "h264", "width": 1920, "height": 1080},
            "media_info": \(directPlayMediaInfo)
          }
        }
        """
    }
  }
#endif
