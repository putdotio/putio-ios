import AVFoundation
import Foundation
import PutioSDK

struct MediaPlayerItem {
    enum ConsumptionType: String {
        case online = "ONLINE", offline = "OFFLINE"
    }

    enum FileType {
        case audio, video
    }

    var id: Int
    var name: String
    var url: URL
    var fileType: FileType
    var consumptionType: ConsumptionType
    var startFrom: Int

    init(id: Int, name: String, url: URL, fileType: FileType, consumptionType: ConsumptionType, startFrom: Int = 0) {
        self.id = id
        self.name = name
        self.url = url
        self.fileType = fileType
        self.consumptionType = consumptionType
        self.startFrom = startFrom
    }

    init(download: Download, url: URL) {
        self.id = download.id
        self.name = download.name
        self.url = url
        self.fileType = download.fileType == Download.self.FileType.video ? .video : .audio
        self.consumptionType = .offline
        self.startFrom = download.startFrom
    }

    init(file: PutioFile, mediaToken: String) {
        self.id = file.id
        self.name = file.name
        self.url = PutioE2EPlaybackAsset.url(for: file) ?? Self.streamURL(for: file, mediaToken: mediaToken)
        self.fileType = file.type == PutioFileType.video ? .video : .audio
        self.consumptionType = .online
        self.startFrom = file.startFrom
    }

    init(file: PutioNextFile, mediaToken: String) {
        self.id = file.id
        self.name = file.name
        let streamURL = file.getStreamURL(downloadToken: mediaToken)
        self.url = file.type == PutioNextFileType.video
            ? streamURL.applyingSubtitlePreference(hideSubtitles: Self.hidesSubtitles)
            : streamURL
        self.fileType = file.type == PutioNextFileType.video ? .video : .audio
        self.consumptionType = .online
        self.startFrom = 0
    }

    func startsWithSubtitlesOff(hideSubtitles: Bool) -> Bool {
        consumptionType == .offline && hideSubtitles
    }

    private static func streamURL(for file: PutioFile, mediaToken: String) -> URL {
        file.type == PutioFileType.video
            ? file.getHlsStreamURL(downloadToken: mediaToken).applyingSubtitlePreference(hideSubtitles: hidesSubtitles)
            : file.getAudioStreamURL(downloadToken: mediaToken)
    }

    private static var hidesSubtitles: Bool {
        UserSettings.hidesSubtitles(context: "MediaPlayerItem.hidesSubtitles")
    }
}

extension MediaPlayerItem {
    var analyticsPlayback: AnalyticsEvent.Playback {
        let streamMethod: AnalyticsEvent.StreamMethod
        switch (consumptionType, fileType) {
        case (.offline, _): streamMethod = .localFile
        case (.online, .video): streamMethod = .hls
        case (.online, .audio): streamMethod = .progressive
        }
        return AnalyticsEvent.Playback(media: fileType == .video ? .video : .audio, streamMethod: streamMethod, player: .avplayer)
    }
}

extension MediaPlayerItem {
    func withMediaToken(_ mediaToken: String) -> MediaPlayerItem? {
        guard consumptionType == .online,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let index = components.queryItems?.firstIndex(where: { $0.name == "oauth_token" }) else { return nil }
        components.queryItems?[index].value = mediaToken
        guard let url = components.url else { return nil }
        var item = self
        item.url = url
        return item
    }
}

struct MediaTokenRetry {
    enum State {
        case available, recovering, spent
    }

    enum Decision {
        case retry, wait, fail
    }

    private(set) var state = State.available

    mutating func decide(for item: MediaPlayerItem, error: Error?, httpStatusCode: Int?) -> Decision {
        switch state {
        case .recovering:
            return .wait
        case .spent:
            return .fail
        case .available:
            guard item.consumptionType == .online, Self.isRefusedToken(error, httpStatusCode: httpStatusCode) else { return .fail }
            state = .recovering
            return .retry
        }
    }

    mutating func finish() {
        state = .spent
    }

    static func isRefusedToken(_ error: Error?, httpStatusCode: Int?) -> Bool {
        httpStatusCode == 401 || URLError(in: error)?.code == .userAuthenticationRequired
    }

    static func httpStatusCode(of playerItem: AVPlayerItem?) -> Int? {
        playerItem?.errorLog()?.events.last?.errorStatusCode
    }
}

extension URLError {
    init?(in error: Error?) {
        var current = error as NSError?
        for _ in 0..<8 {
            guard let error = current else { return nil }
            if error.domain == NSURLErrorDomain {
                self.init(URLError.Code(rawValue: error.code), userInfo: error.userInfo)
                return
            }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }
}

struct VideoPlaybackPositionEntry: Codable {
    let position: Int
    let updatedAt: Date
    let lastConfirmedRemotePosition: Int?
    let lastConfirmedRemoteAt: Date?

    var hasPendingRemoteConfirmation: Bool {
        guard let lastConfirmedRemotePosition,
              let lastConfirmedRemoteAt else {
            return true
        }

        return position != lastConfirmedRemotePosition || updatedAt > lastConfirmedRemoteAt
    }
}

final class VideoPlaybackPositionStore {
    static let shared = VideoPlaybackPositionStore()

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let userDefaults: UserDefaults
    private static let keyPrefix = "putio.video-playback-position."

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    func entry(for fileID: Int) -> VideoPlaybackPositionEntry? {
        guard let data = userDefaults.data(forKey: key(for: fileID)) else { return nil }
        return try? decoder.decode(VideoPlaybackPositionEntry.self, from: data)
    }

    @discardableResult
    func saveLocalPosition(for fileID: Int, position: Int, at updatedAt: Date = Date()) -> VideoPlaybackPositionEntry {
        let existingEntry = entry(for: fileID)
        let entry = VideoPlaybackPositionEntry(
            position: position,
            updatedAt: updatedAt,
            lastConfirmedRemotePosition: existingEntry?.lastConfirmedRemotePosition,
            lastConfirmedRemoteAt: existingEntry?.lastConfirmedRemoteAt
        )

        persist(entry, for: fileID)
        return entry
    }

    func saveRemoteSnapshot(for fileID: Int, position: Int, observedAt: Date = Date()) {
        persist(
            VideoPlaybackPositionEntry(
                position: position,
                updatedAt: observedAt,
                lastConfirmedRemotePosition: position,
                lastConfirmedRemoteAt: observedAt
            ),
            for: fileID
        )
    }

    func clearAllPositions() {
        for key in userDefaults.dictionaryRepresentation().keys where key.hasPrefix(Self.keyPrefix) {
            userDefaults.removeObject(forKey: key)
        }
    }

    private func persist(_ entry: VideoPlaybackPositionEntry, for fileID: Int) {
        guard let data = try? encoder.encode(entry) else { return }
        userDefaults.set(data, forKey: key(for: fileID))
    }

    private func key(for fileID: Int) -> String {
        return "\(Self.keyPrefix)\(fileID)"
    }
}

private enum PutioE2EPlaybackAsset {
    static func url(for file: PutioFile) -> URL? {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["PUTIO_E2E_MOCK_API"] == "1" else {
            return nil
        }

        switch file.type {
        case PutioFileType.video:
            return Bundle.main.url(forResource: "big-buck-bunny", withExtension: "mp4")
                ?? Bundle.main.url(forResource: "downloadsTutorial", withExtension: "mov")
        case PutioFileType.audio:
            return silentAudioURL
        default:
            return nil
        }
        #else
        return nil
        #endif
    }

    #if DEBUG
    private static let silentAudioURL: URL? = {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("putio-e2e-audio-fixture.wav")

        let sampleRate: UInt32 = 8000
        let durationSeconds: UInt32 = 600
        let pcmFormat: UInt16 = 1
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let blockAlign = channels * bitsPerSample / 8
        let byteRate = sampleRate * UInt32(blockAlign)
        let dataSize = byteRate * durationSeconds

        var wav = Data()
        func append(_ ascii: String) { wav.append(contentsOf: ascii.utf8) }
        func append32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }

        append("RIFF"); append32(36 + dataSize); append("WAVE")
        append("fmt "); append32(16)
        append16(pcmFormat)
        append16(channels)
        append32(sampleRate)
        append32(byteRate)
        append16(blockAlign)
        append16(bitsPerSample)
        append("data"); append32(dataSize)
        wav.append(Data(count: Int(dataSize)))

        do {
            try wav.write(to: url, options: .atomic)
            return url
        } catch {
            InternalFailurePresenter.logLocally("PutioE2EPlaybackAsset: cannot write audio fixture: \(error)")
            return nil
        }
    }()
    #endif
}
