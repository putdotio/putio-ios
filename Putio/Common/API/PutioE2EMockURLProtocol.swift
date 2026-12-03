import Foundation
import os

#if DEBUG
// swiftlint:disable static_over_final_class
final class PutioE2EMockURLProtocol: URLProtocol {
    private let isStopped = OSAllocatedUnfairLock(initialState: false)

    override class func canInit(with request: URLRequest) -> Bool {
        guard ProcessInfo.processInfo.environment["PUTIO_E2E_MOCK_API"] == "1" else {
            return false
        }

        return request.url?.host == "api.put.io"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        PutioE2EPerfProbe.recordRequest(path: url.path)

        guard let latency = PutioE2EMockAPI.latency else {
            return respond(to: url)
        }

        DispatchQueue.global().asyncAfter(deadline: .now() + latency) { [weak self] in
            guard let self, !self.isStopped.withLock({ $0 }) else { return }
            self.respond(to: url)
        }
    }

    private func respond(to url: URL) {
        if PutioE2EMockAPI.isOffline(request, url: url) {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }

        let fixture = PutioE2EMockAPI.fixture(for: request, url: url)
        var headerFields = ["Content-Type": fixture.contentType]
        if fixture.isStreamed {
            // Lets the client report progress against the full length.
            headerFields["Content-Length"] = String(fixture.body.count)
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: fixture.statusCode,
            httpVersion: nil,
            headerFields: headerFields
        )!

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard !fixture.isStreamed else {
            return stream(fixture.body, from: 0)
        }
        client?.urlProtocol(self, didLoad: fixture.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    /// Hands the body over a chunk at a time, so download progress moves the
    /// way it does on a real connection; stops as soon as the task cancels.
    private func stream(_ body: Data, from offset: Int) {
        guard !isStopped.withLock({ $0 }) else { return }
        guard offset < body.count else {
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        let end = min(offset + PutioE2EMockAPI.streamChunkSize, body.count)
        client?.urlProtocol(self, didLoad: body.subdata(in: offset..<end))
        DispatchQueue.global().asyncAfter(deadline: .now() + PutioE2EMockAPI.streamChunkInterval) { [weak self] in
            self?.stream(body, from: end)
        }
    }

    override func stopLoading() {
        isStopped.withLock { $0 = true }
    }
}
// swiftlint:enable static_over_final_class

private enum PutioE2EMockAPI {
    struct Fixture {
        let statusCode: Int
        let contentType: String
        let body: Data
        /// Delivered in chunks over a few seconds instead of all at once.
        var isStreamed = false

        init(statusCode: Int = 200, contentType: String = "application/json", body: String) {
            self.statusCode = statusCode
            self.contentType = contentType
            self.body = Data(body.utf8)
        }

        init(original body: Data) {
            statusCode = 200
            contentType = "application/octet-stream"
            self.body = body
            isStreamed = true
        }

        init(_ response: PutioE2ELargeFixture.Response) {
            statusCode = response.statusCode
            contentType = response.contentType
            body = response.body
        }
    }

    static func fixture(for request: URLRequest, url: URL) -> Fixture {
        let routeKey = "\(request.httpMethod ?? "GET") \(url.path)"

        if failRoutes.contains(routeKey) {
            return Fixture(statusCode: 500, body: """
            {
              "status": "ERROR",
              "status_code": 500,
              "error_type": "E2E_FORCED_FAILURE",
              "message": "Forced failure for \(routeKey)"
            }
            """)
        }

        if missingRoutes.contains(routeKey) {
            return notFound(errorType: "E2E_FORCED_NOT_FOUND", message: "Forced not found for \(routeKey)")
        }

        if routeKey == "POST /v2/account/settings" {
            rememberPrivacySettings(from: request)
        }

        if let list = listsEmptiedBy[routeKey] {
            answersSinceEmptying.withLock { $0[list] = 0 }
        }

        if let emptiedList = emptiedLists[routeKey], let answered = answersSinceEmptying.withLock({ answers -> Int? in
            guard let answered = answers[routeKey] else { return nil }
            answers[routeKey] = answered + 1
            return answered
        }) {
            return emptiedList.answersBeforeRefill.indices.contains(answered) ? emptiedList.answersBeforeRefill[answered] : emptiedList.refilled
        }

        if let response = PutioE2ELargeFixture.response(method: request.httpMethod ?? "GET", url: url) {
            return Fixture(response)
        }

        if routeKey == "GET /v2/account/info" {
            return Fixture(body: accountScenario == "inactive" ? inactiveAccountInfo : accountInfo)
        }

        if routeKey == "GET /v2/files/42/hls/media.m3u8" || routeKey == "GET /v2/files/43/hls/media.m3u8" {
            return Fixture(contentType: "application/vnd.apple.mpegurl", body: hlsPlaylist)
        }

        if let fixture = routes[routeKey] ?? originalDownload(for: routeKey) {
            return fixture
        }

        return notFound(errorType: "E2E_FIXTURE_NOT_FOUND", message: "No e2e fixture for \(routeKey)")
    }

    private static func notFound(errorType: String, message: String) -> Fixture {
        Fixture(statusCode: 404, body: """
        {
          "status": "ERROR",
          "status_code": 404,
          "error_type": "\(errorType)",
          "message": "\(message)"
        }
        """)
    }

    static func isOffline(_ request: URLRequest, url: URL) -> Bool {
        offlineRoutes.contains("\(request.httpMethod ?? "GET") \(url.path)")
    }

    private static let failRoutes = routeSet("PUTIO_E2E_FAIL_ROUTES")
    private static let missingRoutes = routeSet("PUTIO_E2E_MISSING_ROUTES")
    // Fail with a transport error, the way a request does with no connection.
    private static let offlineRoutes = routeSet("PUTIO_E2E_OFFLINE_ROUTES")

    // "METHOD /path", comma-separated.
    private static func routeSet(_ key: String) -> Set<String> {
        guard let raw = ProcessInfo.processInfo.environment[key] else {
            return []
        }

        return Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    // PUTIO_E2E_LATENCY_MS delays every response, so the serial round trips a
    // real network adds show up in launch measurements. Unset answers at once.
    static let latency: DispatchTimeInterval? = {
        guard let milliseconds = ProcessInfo.processInfo.environment["PUTIO_E2E_LATENCY_MS"].flatMap(Int.init),
              milliseconds > 0 else { return nil }
        return .milliseconds(milliseconds)
    }()

    // Any file's original, as "Save Original to Files" fetches it. Large-fixture
    // images and PDFs answer first with their own bodies.
    private static func originalDownload(for routeKey: String) -> Fixture? {
        let components = routeKey.split(separator: " ", maxSplits: 1)
        guard components.count == 2, components[0] == "GET" else { return nil }
        let path = components[1].split(separator: "/")
        guard path.count == 4, path[0] == "v2", path[1] == "files", Int(path[2]) != nil, path[3] == "download" else {
            return nil
        }
        return Fixture(original: originalBody)
    }

    // 8 MiB in 64 chunks, 200 ms apart: about 13 seconds, long enough to watch
    // or capture the progress, short enough for a test to wait out.
    private static let originalBody = Data(count: 8 * 1_024 * 1_024)
    static let streamChunkSize = 128 * 1_024
    static let streamChunkInterval: DispatchTimeInterval = .milliseconds(200)

    // "inactive" answers /account/info as a deactivated account; unset is active.
    private static let accountScenario = ProcessInfo.processInfo.environment["PUTIO_E2E_ACCOUNT"]

    private static let ok = #"{"status":"OK"}"#

    private static let listsEmptiedBy: [String: String] = [
        "POST /v2/trash/empty": "GET /v2/trash/list",
        "POST /v2/events/delete": "GET /v2/events/list"
    ]

    private struct EmptiedList {
        let answersBeforeRefill: [Fixture]
        let refilled: Fixture
    }

    private static let emptiedLists: [String: EmptiedList] = [
        "GET /v2/trash/list": EmptiedList(
            answersBeforeRefill: [Fixture(body: #"{"status":"OK","cursor":null,"total":0,"trash_size":0,"files":[]}"#)],
            refilled: Fixture(body: trashListAfterEmptying)
        ),
        "GET /v2/events/list": EmptiedList(
            answersBeforeRefill: [],
            refilled: Fixture(body: historyEventsAfterClearing)
        )
    ]

    private static let answersSinceEmptying = OSAllocatedUnfairLock(initialState: [String: Int]())

    private static let trashListAfterEmptying = """
    {
      "status": "OK",
      "cursor": null,
      "total": 1,
      "trash_size": 1503238553,
      "files": [
        {
          "id": 71,
          "name": "Sintel.mp4",
          "icon": "video",
          "parent_id": 0,
          "size": 1503238553,
          "created_at": "2026-04-24T10:00:00Z",
          "updated_at": "2026-04-24T10:00:00Z",
          "file_type": "VIDEO",
          "is_shared": false,
          "sort_by": "NAME_ASC",
          "deleted_at": "2026-07-15T10:00:00Z",
          "expiration_date": "2026-08-15T10:00:00Z"
        }
      ]
    }
    """

    private static let historyEventsAfterClearing = """
    {
      "status": "OK",
      "has_more": false,
      "events": [
        {
          "id": 9004,
          "user_id": 1001,
          "type": "upload",
          "created_at": "2026-07-15T10:00:00Z",
          "file_id": 71,
          "file_name": "Sintel.mp4",
          "file_size": 1503238553
        }
      ]
    }
    """

    // Without the flag the account has already answered, so no other test meets
    // the prompt.
    private static let isProductAnalyticsPromptUnanswered =
        ProcessInfo.processInfo.environment["PUTIO_E2E_PRODUCT_ANALYTICS_UNANSWERED"] == "1"

    private static let routes: [String: Fixture] = [
        "POST /v2/account/clear": Fixture(body: ok),
        "GET /v2/config": Fixture(body: config),
        "PUT /v2/config/dismissed.product_analytics_prompt": Fixture(body: ok),
        "PUT /v2/config/auto_rotate_video": Fixture(body: ok),
        "POST /v2/account/settings": Fixture(body: ok),
        "GET /v2/files/list": Fixture(body: filesList),
        "POST /v2/files/move": Fixture(body: #"{"status":"OK","errors":[]}"#),
        "GET /v2/files/42": Fixture(body: fileDetails),
        "GET /v2/files/42/start-from": Fixture(body: #"{"start_from":125}"#),
        "POST /v2/files/42/start-from/set": Fixture(body: ok),
        "GET /v2/files/42/start-from/delete": Fixture(body: ok),
        "GET /v2/files/42/subtitles": Fixture(body: subtitles),
        "GET /v2/files/42/next-file": Fixture(body: nextFile),
        "GET /v2/files/42/mp4": Fixture(body: mp4Status),
        "POST /v2/files/42/mp4": Fixture(body: ok),
        "POST /v2/ifttt-client/event": Fixture(body: ok),
        "GET /v2/events/list": Fixture(body: historyEvents),
        "POST /v2/events/delete": Fixture(body: ok),
        "GET /v2/trash/list": Fixture(body: trashList),
        "POST /v2/trash/empty": Fixture(body: ok),
        "GET /v2/tunnel/routes": Fixture(body: tunnelRoutes),
        "GET /v2/oauth/grants": Fixture(body: grants),
        "GET /v2/files/43": Fixture(body: audioFileDetails),
        "GET /v2/files/43/start-from": Fixture(body: #"{"start_from":0}"#),
        "GET /v2/files/43/next-file": Fixture(body: #"{"next_file":null}"#),
        "GET /v2/files/43/subtitles": Fixture(body: #"{"default":null,"subtitles":[]}"#)
    ]

    private static let tunnelRoutes = """
    {
      "status": "OK",
      "routes": [
        { "name": "default", "description": "Fastest route for your location", "hosts": [] },
        { "name": "ams", "description": "Amsterdam", "hosts": [] },
        { "name": "fra", "description": "Frankfurt", "hosts": [] }
      ]
    }
    """

    private static let grants = """
    {
      "status": "OK",
      "apps": [
        {
          "id": 5001,
          "name": "put.io Web",
          "description": "Browser session",
          "website": "https://app.put.io",
          "has_icon": false
        },
        {
          "id": 5002,
          "name": "put.io for Apple TV",
          "description": "Living room",
          "website": "https://put.io",
          "has_icon": false
        }
      ]
    }
    """

    // expiration_date renders as an absolute "Expires on <month day>", so these
    // are fixed: a relative date would change the rendered text daily.
    private static let trashList = """
    {
      "status": "OK",
      "cursor": null,
      "total": 1,
      "trash_size": 189792256,
      "files": [
        {
          "id": 77,
          "name": "Elephants Dream.mp4",
          "icon": "video",
          "parent_id": 0,
          "size": 189792256,
          "created_at": "2026-04-24T10:00:00Z",
          "updated_at": "2026-04-24T10:00:00Z",
          "file_type": "VIDEO",
          "is_shared": false,
          "sort_by": "NAME_ASC",
          "deleted_at": "2026-07-14T10:00:00Z",
          "expiration_date": "2026-08-14T10:00:00Z"
        }
      ]
    }
    """

    // The privacy switches as last saved, so a read after a save answers the
    // way put.io does. Every launch starts from the fixture's answers.
    private struct PrivacySettings {
        var diagnosticsEnabled = true
        var productAnalyticsEnabled = false
    }

    private static let privacySettings = OSAllocatedUnfairLock(initialState: PrivacySettings())

    private static func rememberPrivacySettings(from request: URLRequest) {
        guard let body = requestBody(request),
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return }
        privacySettings.withLock { settings in
            if let enabled = json["diagnostics_enabled"] as? Bool {
                settings.diagnosticsEnabled = enabled
            }
            if let enabled = json["product_analytics_enabled"] as? Bool {
                settings.productAnalyticsEnabled = enabled
            }
        }
    }

    // URLProtocol hands a body set with httpBody back as a stream.
    private static func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private static var accountInfo: String { accountInfoBody(status: """
            "account_active": true,
            "account_status": "active",
            "is_sub_account": false,
            "files_will_be_deleted_at": "",
    """) }

    // The API's shape for a lapsed plan: account_active is null rather than
    // false, and the deletion date is a naive UTC datetime. Fourteen days out
    // in the device's calendar, which the notice counts in too, so the
    // countdown reads 14 at any hour of the run.
    private static var inactiveAccountInfo: String {
        let deletionDate = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate, .withColonSeparatorInTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        return accountInfoBody(status: """
                "account_active": null,
                "account_status": "inactive",
                "is_sub_account": false,
                "files_will_be_deleted_at": "\(formatter.string(from: deletionDate)).123456",
        """)
    }

    private static func accountInfoBody(status: String) -> String {
        let privacy = privacySettings.withLock { $0 }
        return """
        {
          "info": {
            "user_id": 1001,
            "username": "moviebuff",
            "mail": "e2e@example.com",
            "avatar_url": "https://static.put.io/e2e-avatar.png",
            "user_hash": "e2e-hash",
            "features": {},
            "download_token": "e2e-download-token",
            "trash_size": 189792256,
        \(status)
            "password_last_changed_at": "",
            "disk": {
              "avail": 1068893827072,
              "size": 1099511627776,
              "used": 30617800704
            },
            "settings": {
              "tunnel_route_name": "default",
              "next_episode": true,
              "start_from": true,
              "history_enabled": true,
              "trash_enabled": true,
              "sort_by": "NAME_ASC",
              "show_optimistic_usage": false,
              "two_factor_enabled": false,
              "hide_subtitles": false,
              "dont_autoselect_subtitles": false,
              "diagnostics_enabled": \(privacy.diagnosticsEnabled),
              "product_analytics_enabled": \(privacy.productAnalyticsEnabled)
            }
          }
        }
        """
    }

    private static let rotatesVideo =
        ProcessInfo.processInfo.environment["PUTIO_E2E_AUTO_ROTATE_VIDEO"] != "0"

    private static let config: String = {
        var entries = [#""chromecast_playback_type": "hls""#]
        if !isProductAnalyticsPromptUnanswered {
            entries.append(#""dismissed.product_analytics_prompt": true"#)
        }
        if !rotatesVideo {
            entries.append(#""auto_rotate_video": false"#)
        }
        return #"{ "config": { "# + entries.joined(separator: ", ") + " } }"
    }()

    private static let filesList = """
    {
      "parent": {
        "id": 0,
        "name": "Home",
        "icon": "folder",
        "parent_id": 0,
        "size": 0,
        "created_at": "2026-04-24T10:00:00Z",
        "updated_at": "2026-04-24T10:00:00Z",
        "file_type": "FOLDER",
        "is_shared": false,
        "sort_by": "NAME_ASC"
      },
      "files": [
        \(rootFiles.joined(separator: ",\n"))
      ],
      "cursor": null,
      "total": \(rootFiles.count)
    }
    """

    // One array so `total` is counted rather than tallied by hand.
    private static let rootFiles: [String] =
        [
            folder(id: 101, name: "Downloads", size: 3_221_225_472),
            folder(id: 102, name: "Movies", size: 8_589_934_592),
            folder(id: 103, name: "Music", size: 1_073_741_824),
            folder(id: 104, name: "Pictures", size: 268_435_456),
            folder(id: 105, name: "Series", size: 12_884_901_888),
            folder(id: 106, name: "Items shared with you", size: 4_294_967_296),
            listedVideoFile,
            audioFile
        ] + libraryFiles

    private static let listedVideoFile = videoFileJSON(
        needConvert: ProcessInfo.processInfo.environment["PUTIO_E2E_VIDEO_NEEDS_CONVERSION"] == "1"
    )

    // Padding past the eight rows the walk interacts with, so the list fills a
    // 13-inch iPad — the App Store set is cropped from it. Appended rather than
    // interleaved so ids 42 and 43 keep positions 7 and 8.
    //
    // Blender Studio open movies: these titles reach the App Store listing, so
    // they must be free content rather than a catalogue put.io does not have.
    private static let libraryTitles = [
        "Agent 327 - Operation Barbershop",
        "Caminandes - Gran Dillama",
        "Charge",
        "Coffee Run",
        "Dogwalk",
        "Glass Half",
        "Hero",
        "Nina",
        "Pets",
        "Settlers",
        "Sprite Fright",
        "The Daily Dweebs",
        "Wing It!"
    ]

    private static let libraryFiles: [String] = libraryTitles
        .enumerated()
        .map { index, title in
            // Varied so the subtitle column does not repeat, index-derived so a
            // compared baseline sees the same pixels every run.
            libraryFile(id: 200 + index, name: "\(title).mp4", size: 314_572_800 + index * 41_943_040)
        }

    private static func libraryFile(id: Int, name: String, size: Int) -> String {
      """
      {
        "id": \(id),
        "name": "\(name)",
        "icon": "video",
        "parent_id": 0,
        "size": \(size),
        "created_at": "\(fixtureFileDate)",
        "updated_at": "\(fixtureFileDate)",
        "file_type": "VIDEO",
        "is_shared": false,
        "sort_by": "NAME_ASC",
        "need_convert": false,
        "is_mp4_available": true
      }
      """
    }

    private static func folder(id: Int, name: String, size: Int) -> String {
      """
      {
        "id": \(id),
        "name": "\(name)",
        "icon": "folder",
        "parent_id": 0,
        "size": \(size),
        "created_at": "\(fixtureFileDate)",
        "updated_at": "\(fixtureFileDate)",
        "file_type": "FOLDER",
        "is_shared": false,
        "sort_by": "NAME_ASC"
      }
      """
    }


    // Streams point at the HLS playlist fixture so AVPlayer reaches a ready
    // state without real media bytes.
    private static let audioFile = """
    {
      "id": 43,
      "name": "Sintel Theme.mp3",
      "icon": "audio",
      "parent_id": 0,
      "size": 8388608,
      "created_at": "\(fixtureFileDate)",
      "updated_at": "\(fixtureFileDate)",
      "file_type": "AUDIO",
      "is_shared": false,
      "sort_by": "NAME_ASC",
      "stream_url": "https://api.put.io/v2/files/43/hls/media.m3u8",
      "mp4_stream_url": "https://api.put.io/v2/files/43/hls/media.m3u8"
    }
    """

    private static let audioFileDetails = """
    {
      "file": \(audioFile)
    }
    """

    private static let fileDetails = """
    {
      "file": \(videoFile)
    }
    """

    // Two hours back renders "2 hours ago" in every calendar; day-scale offsets
    // can straddle a month bucket.
    private static let fixtureFileDate: String = {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60 * 60 * 2))
    }()

    private static let videoFile = videoFileJSON(needConvert: false)

    private static func videoFileJSON(needConvert: Bool) -> String {
        """
    {
      "id": 42,
      "name": "Big Buck Bunny.mp4",
      "icon": "video",
      "parent_id": 0,
      "size": 276205568,
      "created_at": "\(fixtureFileDate)",
      "updated_at": "\(fixtureFileDate)",
      "file_type": "VIDEO",
      "is_shared": false,
      "sort_by": "NAME_ASC",
      "video_metadata": {
        "height": 720,
        "width": 1280,
        "codec": "h264",
        "duration": 300,
        "aspect_ratio": 1.777
      },
      "screenshot": "https://api.put.io/v2/files/42/screenshot",
      "start_from": 125,
      "need_convert": \(needConvert),
      "is_mp4_available": true,
      "mp4_size": 7340032,
      "mp4_stream_url": "https://api.put.io/v2/files/42/mp4/stream?oauth_token=e2e-token",
      "stream_url": "https://api.put.io/v2/files/42/stream?oauth_token=e2e-token"
    }
    """
    }

    private static let subtitles = """
    {
      "default": "e2e-subtitle",
      "subtitles": [
        {
          "key": "e2e-subtitle",
          "language": "English",
          "language_code": "en",
          "name": "English",
          "source": "uploaded",
          "url": "https://api.put.io/v2/files/42/subtitles/e2e-subtitle",
          "format": "srt"
        }
      ]
    }
    """

    private static let nextFile = """
    {
      "next_file": {
        "id": 44,
        "name": "Sintel.mp4",
        "parent_id": 0,
        "file_type": "VIDEO"
      }
    }
    """

    private static let mp4StatusValue: String = {
        let requested = ProcessInfo.processInfo.environment["PUTIO_E2E_MP4_STATUS"] ?? ""
        return ["IN_QUEUE", "CONVERTING", "COMPLETED", "ERROR", "NOT_AVAILABLE"].contains(requested) ? requested : "COMPLETED"
    }()

    private static let mp4Status = """
    {
      "mp4": {
        "status": "\(mp4StatusValue)",
        "percent_done": 100,
        "start_from": 0
      }
    }
    """

    private static let hlsPlaylist = """
    #EXTM3U
    #EXT-X-VERSION:3
    #EXT-X-TARGETDURATION:1
    #EXT-X-ENDLIST
    """

    // Dates are computed at first access so the fixture events always land in the
    // Today / Yesterday / Ancient Times buckets regardless of when tests run.
    private static let historyEvents: String = {
        let formatter = ISO8601DateFormatter()
        let now = Date()
        let today = formatter.string(from: now.addingTimeInterval(-60 * 60))
        let yesterday = formatter.string(from: now.addingTimeInterval(-60 * 60 * 25))
        let ancient = formatter.string(from: now.addingTimeInterval(-60 * 60 * 24 * 30))

        return """
        {
          "status": "OK",
          "has_more": false,
          "events": [
            {
              "id": 9001,
              "user_id": 1001,
              "type": "upload",
              "created_at": "\(today)",
              "file_id": 78,
              "file_name": "Tears of Steel.mp4",
              "file_size": 734003200
            },
            {
              "id": 9002,
              "user_id": 1001,
              "type": "transfer_completed",
              "created_at": "\(yesterday)",
              "file_id": 79,
              "transfer_name": "Cosmos Laundromat",
              "transfer_size": 1073741824,
              "source": "magnet"
            },
            {
              "id": 9003,
              "user_id": 1001,
              "type": "file_shared",
              "created_at": "\(ancient)",
              "file_id": 80,
              "file_name": "Caminandes - Llama Drama.mp4",
              "sharing_user_name": "sam"
            }
          ]
        }
        """
    }()
}
#endif
