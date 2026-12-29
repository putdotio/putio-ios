import AVFoundation
import Foundation
import GoogleCast
import PutioSDK

enum AnalyticsEvent: Equatable {
    enum Entry: String, CaseIterable {
        case direct, deeplink, resume
    }

    enum Screen: String, CaseIterable {
        case files, account, player
    }

    enum SessionDuration: String, CaseIterable {
        case under1m = "lt_1m", from1mTo5m = "1m_5m", from5mTo15m = "5m_15m", from15mTo60m = "15m_60m", over60m = "gt_60m"

        init(seconds: TimeInterval) {
            switch seconds {
            case ..<60: self = .under1m
            case ..<300: self = .from1mTo5m
            case ..<900: self = .from5mTo15m
            case ..<3600: self = .from15mTo60m
            default: self = .over60m
            }
        }
    }

    enum Setting: String, CaseIterable {
        case showOptimisticUsage = "show_optimistic_usage"
        case trashEnabled = "trash_enabled"
        case historyEnabled = "history_enabled"
        case sortBy = "sort_by"
        case hideSubtitles = "hide_subtitles"
        case dontAutoSelectSubtitles = "dont_autoselect_subtitles"
        case tunnelRoute = "tunnel_route_name"
        case chromecastVideoPlaybackType = "chromecast_video_playback_type"
        case downloadConcurrency = "download_concurrency"
    }

    enum SettingValue: String, CaseIterable {
        case on, off, hls, mp4, changed

        init(_ enabled: Bool) {
            self = enabled ? .on : .off
        }

        init(_ playbackType: PutioChromecastPlaybackType) {
            switch playbackType {
            case .hls: self = .hls
            case .mp4: self = .mp4
            }
        }
    }

    enum Media: String, CaseIterable {
        case video, audio
    }

    enum StreamMethod: String, CaseIterable {
        case hls, progressive, mp4, localFile = "local_file"
    }

    enum Player: String, CaseIterable {
        case avplayer, chromecast
    }

    struct Playback: Equatable {
        let media: Media
        let streamMethod: StreamMethod
        let player: Player
    }

    enum PlaybackDuration: String, CaseIterable {
        case under5m = "lt_5m", from5mTo30m = "5m_30m", from30mTo90m = "30m_90m", over90m = "gt_90m"

        init(seconds: TimeInterval) {
            switch seconds {
            case ..<300: self = .under5m
            case ..<1800: self = .from5mTo30m
            case ..<5400: self = .from30mTo90m
            default: self = .over90m
            }
        }
    }

    enum PlaybackError: String, CaseIterable {
        case network, media, source, unsupported, unknown

        init(_ error: Error?) {
            if let error = error as? PutioSDKError {
                switch error.type {
                case .networkError: self = .network
                case .httpError(let status, _): self.init(httpStatus: status)
                default: self = .unknown
                }
                return
            }
            if let error = error as? URLError {
                self.init(urlErrorCode: error.code)
                return
            }
            let error = error as NSError?
            switch error?.domain {
            case AVFoundationErrorDomain?, "CoreMediaErrorDomain"?: self = .media
            case kGCKErrorDomain?: self = error.map { Self(castCode: $0.code) } ?? .unknown
            default: self = .unknown
            }
        }

        init(_ error: Error?, streamMethod: StreamMethod) {
            if streamMethod == .localFile, error is URLError {
                self = .source
                return
            }
            self.init(error)
        }

        init(httpStatus status: Int) {
            switch status {
            case 402, 404, 429: self = .source
            case 0, 408, 500...: self = .network
            default: self = .unknown
            }
        }

        private init(urlErrorCode code: URLError.Code) {
            switch code {
            case .resourceUnavailable, .fileDoesNotExist, .fileIsDirectory, .noPermissionsToReadFile,
                URLError.Code(rawValue: NSURLErrorFileOutsideSafeArea):
                self = .source
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed, .httpTooManyRedirects,
                .notConnectedToInternet, .redirectToNonExistentLocation, .badServerResponse, .zeroByteResource, .cannotDecodeRawData,
                .cannotDecodeContentData, .cannotParseResponse, .internationalRoamingOff, .callIsActive, .dataNotAllowed, .secureConnectionFailed,
                .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                .clientCertificateRejected, .clientCertificateRequired:
                self = .network
            default:
                self = .unknown
            }
        }

        private init(castCode: Int) {
            switch GCKErrorCode(rawValue: castCode) {
            case .networkError?, .timeout?, .networkNotReachable?, .channelNotConnected?, .deviceNotConnected?, .disconnected?:
                self = .network
            case .mediaLoadFailed?, .mediaError?:
                self = .media
            case .invalidRequest?, .unsupportedFeature?, .deviceCapabilityNotSupported?:
                self = .unsupported
            default:
                self = .unknown
            }
        }
    }

    case appOpened(Entry, route: String? = nil)
    case appBackgrounded(SessionDuration)
    case screenViewed(Screen)
    case settingsChanged(Setting, SettingValue)
    case supportStarted
    case playbackStarted(Playback)
    case playbackEnded(Playback, PlaybackDuration)
    case playbackFailed(Playback, PlaybackError)
    case downloadStarted(Media)
    case downloadCompleted(Media)
    case downloadFailed(Media, PlaybackError)
    case errorShown(Screen)

    var name: String {
        switch self {
        case .appOpened: return "app_opened"
        case .appBackgrounded: return "app_backgrounded"
        case .screenViewed: return "screen_viewed"
        case .settingsChanged: return "settings_changed"
        case .supportStarted: return "support_started"
        case .playbackStarted: return "playback_started"
        case .playbackEnded: return "playback_ended"
        case .playbackFailed: return "playback_failed"
        case .downloadStarted: return "download_started"
        case .downloadCompleted: return "download_completed"
        case .downloadFailed: return "download_failed"
        case .errorShown: return "error_shown"
        }
    }

    var properties: [String: String] {
        switch self {
        case .appOpened(let entry, let route):
            guard let route else { return ["entry": entry.rawValue] }
            return ["entry": entry.rawValue, "route": route.isEmpty ? "default" : route]
        case .appBackgrounded(let duration):
            return ["session_duration": duration.rawValue]
        case .screenViewed(let screen):
            return ["screen": screen.rawValue]
        case .settingsChanged(let setting, let value):
            return ["setting": setting.rawValue, "value": value.rawValue]
        case .supportStarted:
            return [:]
        case .playbackStarted(let playback):
            return playback.properties
        case .playbackEnded(let playback, let duration):
            return playback.properties.merging(["duration": duration.rawValue]) { $1 }
        case .playbackFailed(let playback, let error):
            return playback.properties.merging(["error": error.rawValue]) { $1 }
        case .downloadStarted(let media), .downloadCompleted(let media):
            return media.downloadProperties
        case .downloadFailed(let media, let error):
            return media.downloadProperties.merging(["error": error.rawValue]) { $1 }
        case .errorShown(let screen):
            return ["screen": screen.rawValue, "error": "unknown"]
        }
    }
}

private extension AnalyticsEvent.Media {
    var downloadProperties: [String: String] {
        let streamMethod: AnalyticsEvent.StreamMethod = self == .video ? .hls : .progressive
        return ["media": rawValue, "stream_method": streamMethod.rawValue]
    }
}

private extension AnalyticsEvent.Playback {
    var properties: [String: String] {
        ["media": media.rawValue, "stream_method": streamMethod.rawValue, "player": player.rawValue]
    }
}

enum AnalyticsAllowlist {
    private static let playback: [String: Set<String>] = [
        "media": ["video", "audio"],
        "stream_method": ["hls", "progressive", "mp4", "local_file"],
        "player": ["avplayer", "chromecast"]
    ]

    private static let download: [String: Set<String>] = [
        "media": ["video", "audio"],
        "stream_method": ["hls", "progressive"]
    ]

    static let eventProperties: [String: [String: Set<String>]] = [
        "app_opened": ["entry": ["direct", "deeplink", "resume"]],
        "app_backgrounded": ["session_duration": ["lt_1m", "1m_5m", "5m_15m", "15m_60m", "gt_60m"]],
        "screen_viewed": ["screen": ["files", "account", "player"]],
        "settings_changed": [
            "setting": [
                "show_optimistic_usage", "trash_enabled", "history_enabled", "sort_by", "hide_subtitles",
                "dont_autoselect_subtitles", "tunnel_route_name", "chromecast_video_playback_type", "download_concurrency"
            ],
            "value": ["on", "off", "hls", "mp4", "changed"]
        ],
        "support_started": [:],
        "playback_started": playback,
        "playback_ended": playback.merging(["duration": ["lt_5m", "5m_30m", "30m_90m", "gt_90m"]]) { $1 },
        "playback_failed": playback.merging(["error": ["network", "media", "source", "unsupported", "unknown"]]) { $1 },
        "download_started": download,
        "download_completed": download,
        "download_failed": download.merging(["error": ["network", "media", "source", "unsupported", "unknown"]]) { $1 },
        "error_shown": ["screen": ["files", "account", "player"], "error": ["unknown"]]
    ]

    static let commonProperties: [String: Set<String>] = [
        "app": ["ios"],
        "runtime": ["ios"],
        "device_class": ["phone", "tablet", "desktop", "unknown"],
        "auth_state": ["signed_in"],
        "environment": ["production"],
        "release_channel": ["stable", "beta"]
    ]

    static let eventPatternProperties: [String: [String: String]] = [
        "app_opened": ["route": #"^[\p{L}\p{M}0-9_ .,'’()-]{1,64}\z"#]
    ]

    static let patternProperties: [String: String] = [
        "app_version": "^[A-Za-z0-9_.+-]{1,64}$",
        "runtime_version": "^[0-9]+(\\.[0-9]+){0,2}$"
    ]

    static let sdkProperties: [String: (Any) -> Bool] = [
        "$lib": { $0 as? String == "posthog-ios" },
        "$lib_version": { ($0 as? String)?.range(of: "^[0-9]+(\\.[0-9]+){1,3}$", options: .regularExpression) != nil },
        "$session_id": { ($0 as? String).flatMap(UUID.init(uuidString:)) != nil },
        "$is_identified": { $0 is Bool },
        "$process_person_profile": { $0 is Bool },
        "$geoip_disable": { $0 as? Bool == true }
    ]

    static func allowedProperties(event: String, properties: [String: Any]) -> [String: Any]? {
        guard let eventValues = eventProperties[event] else { return nil }
        return properties.filter { key, value in
            if let isValid = sdkProperties[key] { return isValid(value) }
            guard let value = value as? String else { return false }
            if let listed = eventValues[key] ?? commonProperties[key] { return listed.contains(value) }
            if let pattern = eventPatternProperties[event]?[key] ?? patternProperties[key] { return value.range(of: pattern, options: .regularExpression) != nil }
            return false
        }
    }
}

final class AppSessionAnalytics {
    private let capture: (AnalyticsEvent) -> Void
    private let route: () -> String?
    private let now: () -> Date
    private var opensOnActive = true
    private var openedFromLink = false
    private var hasOpened = false
    private var activeSince: Date?

    init(capture: @escaping (AnalyticsEvent) -> Void, route: @escaping () -> String? = { nil }, now: @escaping () -> Date = Date.init) {
        self.capture = capture
        self.route = route
        self.now = now
    }

    func willEnterForeground() {
        opensOnActive = true
    }

    func didOpenLink() {
        openedFromLink = true
    }

    func didBecomeActive() {
        guard opensOnActive else { return }
        let entry: AnalyticsEvent.Entry = openedFromLink ? .deeplink : (hasOpened ? .resume : .direct)
        opensOnActive = false
        openedFromLink = false
        hasOpened = true
        activeSince = now()
        capture(.appOpened(entry, route: route()))
    }

    func didEnterBackground() {
        openedFromLink = false
        guard let activeSince else { return }
        self.activeSince = nil
        capture(.appBackgrounded(.init(seconds: now().timeIntervalSince(activeSince))))
    }
}

final class PlaybackAnalytics {
    private let playback: AnalyticsEvent.Playback
    private let fileID: Int
    private let capture: (AnalyticsEvent) -> Void
    private let report: (SentryTelemetry.PlaybackFailure, Error?) -> Void
    private let now: () -> Date
    private let lock = NSLock()
    private var startedAt: Date?
    private var hasPlayed = false
    private let itemSources = NSMapTable<AVPlayerItem, ItemSource>.weakToStrongObjects()
    private let playedItems = NSHashTable<AVPlayerItem>.weakObjects()
    private var isFinished = false
    private var queueObservation: NSKeyValueObservation?
    private var playingObservations: [NSKeyValueObservation] = []

    init(
        _ playback: AnalyticsEvent.Playback,
        fileID: Int,
        capture: @escaping (AnalyticsEvent) -> Void = ProductAnalytics.captureInCurrentSession(),
        report: @escaping (SentryTelemetry.PlaybackFailure, Error?) -> Void = SentryTelemetry.captureInCurrentSession(),
        now: @escaping () -> Date = Date.init
    ) {
        self.playback = playback
        self.fileID = fileID
        self.capture = capture
        self.report = report
        self.now = now
    }

    func start() {
        lock.withLock {
            guard startedAt == nil, !isFinished else { return }
            startedAt = now()
            capture(.playbackStarted(playback))
        }
    }

    func start(following player: AVPlayer?, onItemFailure: @escaping (AVPlayerItem) -> Void) {
        let observation = player?.observe(\.currentItem?.status, options: [.new]) { [weak self] player, _ in
            guard let item = player.currentItem else {
                self?.didReachEnd()
                return
            }
            if item.status == .failed { onItemFailure(item) }
        }
        lock.withLock { queueObservation = observation }
        observePlaying(player)
        start()
    }

    private final class ItemSource {
        let playback: AnalyticsEvent.Playback
        let fileID: Int

        init(playback: AnalyticsEvent.Playback, fileID: Int) {
            self.playback = playback
            self.fileID = fileID
        }
    }

    func track(_ item: AVPlayerItem, playback: AnalyticsEvent.Playback, fileID: Int) {
        lock.withLock { itemSources.setObject(ItemSource(playback: playback, fileID: fileID), forKey: item) }
    }

    func observePlaying(_ player: AVPlayer?) {
        guard let player else { return }
        let didChange: (AVPlayer) -> Void = { [weak self] player in
            if player.timeControlStatus == .playing { self?.didPlay(player.currentItem) }
        }
        let observations = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) { player, _ in didChange(player) },
            player.observe(\.currentItem, options: [.new]) { player, _ in didChange(player) }
        ]
        lock.withLock { playingObservations = observations }
    }

    private func didPlay(_ item: AVPlayerItem?) {
        lock.withLock {
            hasPlayed = true
            item.map(playedItems.add)
        }
    }

    func didReachEnd() {
        lock.withLock {
            queueObservation = nil
            playingObservations = []
            defer { isFinished = true }
            guard let startedAt, !isFinished else { return }
            capture(.playbackEnded(playback, .init(seconds: now().timeIntervalSince(startedAt))))
        }
    }

    func close() {
        lock.withLock {
            queueObservation = nil
            playingObservations = []
            isFinished = true
        }
    }

    func fail(_ error: Error?) {
        fail(error, item: nil)
    }

    func fail(_ error: Error?, item: AVPlayerItem?) {
        let failure = lock.withLock { () -> SentryTelemetry.PlaybackFailure? in
            guard !isFinished else { return nil }
            isFinished = true
            playingObservations = []
            capture(.playbackFailed(playback, .init(error, streamMethod: playback.streamMethod)))
            guard let item else { return SentryTelemetry.PlaybackFailure(playback: playback, fileID: fileID, started: hasPlayed) }
            let source = itemSources.object(forKey: item)
            return SentryTelemetry.PlaybackFailure(
                playback: source?.playback ?? playback, fileID: source?.fileID ?? fileID, started: playedItems.contains(item)
            )
        }
        if let failure { report(failure, error) }
    }
}
