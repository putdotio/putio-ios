import AVFoundation
import GoogleCast
import os
import RealmSwift
import Sentry
import UIKit
import XCTest
@testable import Putio
@testable import PutioSDK

final class SentryTelemetryTests: XCTestCase {
    private let dsn = "https://synthetickey@relay.example.invalid/1"

    func testOnlyAllowlistedFieldsLeaveTheDevice() throws {
        let title = "Synthetic Feature Title"
        let fileName = "Synthetic.Feature.Title.2001.mkv"
        let host = "media.example.invalid"
        let token = "synthetic-token-5f1c9e"
        let leak = "\(title) /Documents/\(fileName) https://\(host)/hls/master.m3u8?oauth_token=\(token)"

        let event = Event(level: .error)
        event.message = SentryMessage(formatted: leak)
        event.logger = leak
        event.serverName = leak
        event.transaction = leak
        event.type = leak
        event.modules = [leak: leak]
        event.extra = [leak: leak]
        event.fingerprint = [leak]
        event.releaseName = "io.put.synthetic@1.0+1"
        event.tags = ["category": "downloads_observation", leak: leak]
        event.context = [
            "os": ["name": "iOS"],
            "device": [
                "model": "iPhone18,1", "connection_type": "wifi", "connection_effective_type": "5g", "hinge_status": "open", leak: leak
            ],
            "culture": [leak: leak],
            "user info": [leak: leak],
            "response": [leak: leak]
        ]
        event.user = {
            let user = Sentry.User(userId: "synthetic-installation")
            user.email = leak
            user.username = leak
            user.name = leak
            user.ipAddress = leak
            user.data = [leak: leak]
            return user
        }()
        event.request = {
            let request = SentryRequest()
            request.method = leak
            request.url = leak
            request.queryString = leak
            request.fragment = leak
            request.headers = [leak: leak]
            request.cookies = leak
            return request
        }()
        event.exceptions = [{
            let exception = Exception(value: leak, type: "NSURLErrorDomain")
            exception.module = leak
            exception.threadId = 1
            exception.stacktrace = SentryStacktrace(frames: [Frame()], registers: [:])
            exception.mechanism = Mechanism(type: "NSError")
            exception.mechanism?.desc = leak
            exception.mechanism?.data = [leak: leak]
            exception.mechanism?.helpLink = leak
            exception.mechanism?.meta = MechanismContext()
            exception.mechanism?.meta?.error = SentryNSError(domain: "NSURLErrorDomain", code: -1009)
            return exception
        }()]
        event.threads = [SentryThread(threadId: 1)]
        event.debugMeta = [DebugMeta()]
        let breadcrumb = Breadcrumb(level: .info, category: leak)
        breadcrumb.type = leak
        breadcrumb.origin = leak
        breadcrumb.message = leak
        breadcrumb.data = [leak: leak]
        event.breadcrumbs = [breadcrumb]
        // Watchdog terminations carry breadcrumbs read back from disk here.
        event.setValue([breadcrumb.serialize()], forKey: "serializedBreadcrumbs")

        allowCapture()
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())
        let sent = try XCTUnwrap(options.beforeSend?(event))
        let json = String(decoding: try JSONSerialization.data(withJSONObject: sent.serialize()), as: UTF8.self)

        for leaked in [title, fileName, host, token] {
            XCTAssertFalse(json.contains(leaked), "\(leaked) left the device: \(json)")
        }
        XCTAssertEqual(sent.tags, ["category": "downloads_observation"])
        XCTAssertEqual(sent.exceptions?.first?.type, "NSURLErrorDomain")
        XCTAssertEqual(sent.exceptions?.first?.value, "downloads_observation")
        XCTAssertEqual(sent.exceptions?.first?.mechanism?.meta?.error?.code, -1009)
        XCTAssertEqual(sent.exceptions?.first?.threadId, 1)
        XCTAssertEqual(sent.exceptions?.first?.stacktrace?.frames.count, 1)
        XCTAssertEqual(sent.threads?.first?.threadId, 1)
        XCTAssertEqual(sent.debugMeta?.count, 1)
        XCTAssertEqual(sent.context?["os"]?["name"] as? String, "iOS")
        XCTAssertEqual(sent.context?["device"]?.keys.sorted(), ["model"])
        XCTAssertEqual(sent.user?.userId, "synthetic-installation")
        XCTAssertEqual(sent.releaseName, "io.put.synthetic@1.0+1")
    }

    func testSwitchingOffDropsEventsCancelsUploadsAndDeletesTheCache() throws {
        let defaults = try isolatedDefaults()
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())
        XCTAssertEqual(options.cacheDirectoryPath, SentryTelemetry.cacheDirectory.path)
        try cacheEnvelope()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SentryTransportGate.self, RecordingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        func uploadReachesTheNetwork() throws -> Bool {
            let envelope = try XCTUnwrap(URL(string: "https://relay.example.invalid/api/1/envelope/?\(UUID().uuidString)"))
            let finished = expectation(description: "upload finished")
            session.dataTask(with: URLRequest(url: envelope)) { _, _, _ in finished.fulfill() }.resume()
            wait(for: [finished], timeout: 5)
            return RecordingURLProtocol.loaded(envelope)
        }

        SentryTelemetry.update(diagnosticsEnabled: true, dsn: dsn, defaults: defaults)
        XCTAssertNotNil(options.beforeSend?(Event(level: .error)))
        XCTAssertTrue(try uploadReachesTheNetwork(), "the gate held an upload while diagnostics were on")

        SentryTelemetry.update(diagnosticsEnabled: false, dsn: dsn, defaults: defaults)

        XCTAssertNil(options.beforeSend?(Event(level: .error)))
        XCTAssertFalse(try uploadReachesTheNetwork(), "an upload left while diagnostics were off")
        XCTAssertFalse(FileManager.default.fileExists(atPath: SentryTelemetry.cacheDirectory.path))
    }

    func testAGatedUploadFinishesOnlyAfterItStarts() throws {
        let previous = SentryTelemetry.isCapturing
        addTeardownBlock { SentryTelemetry.isCapturing = previous }
        SentryTelemetry.isCapturing = false
        let session = URLSession(configuration: SentryTelemetry.transportConfiguration())
        defer { session.invalidateAndCancel() }
        let envelope = try XCTUnwrap(URL(string: "https://relay.example.invalid/api/1/envelope/?\(UUID().uuidString)"))
        let early = expectation(description: "finished before it started")
        early.isInverted = true
        let finished = expectation(description: "finished")
        let code = OSAllocatedUnfairLock<URLError.Code?>(initialState: nil)
        let task = session.dataTask(with: URLRequest(url: envelope)) { _, _, error in
            code.withLock { $0 = (error as? URLError)?.code }
            early.fulfill()
            finished.fulfill()
        }

        wait(for: [early], timeout: 0.5)
        task.resume()
        wait(for: [finished], timeout: 5)

        XCTAssertEqual(code.withLock { $0 }, .cancelled)
    }

    func testColdLaunchHonoursAStoredOptOut() throws {
        let defaults = try isolatedDefaults()
        SentryTelemetry.update(diagnosticsEnabled: false, dsn: nil, defaults: defaults)
        try cacheEnvelope()
        allowCapture()

        SentryTelemetry.start(dsn: dsn, defaults: defaults)

        XCTAssertFalse(SentryTelemetry.isCapturing)
        XCTAssertFalse(SentrySDK.isEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: SentryTelemetry.cacheDirectory.path))
    }

    func testReportsWhenTheAnswerIsOnMissingOrSignedOut() throws {
        let defaults = try isolatedDefaults()
        addTeardownBlock { SentryTelemetry.update(diagnosticsEnabled: false, dsn: self.dsn, defaults: defaults) }
        func assertReports(_ moment: String) {
            XCTAssertTrue(SentryTelemetry.isCapturing, moment)
            XCTAssertTrue(SentrySDK.isEnabled, moment)
        }

        SentryTelemetry.start(dsn: dsn, defaults: defaults)
        assertReports("before any account loads")

        SentryTelemetry.update(diagnosticsEnabled: false, dsn: dsn, defaults: defaults)
        SentryTelemetry.update(diagnosticsEnabled: nil, dsn: dsn, defaults: defaults)
        assertReports("after signing out")

        SentryTelemetry.update(diagnosticsEnabled: true, dsn: dsn, defaults: defaults)
        assertReports("while diagnostics are on")
    }

    func testDiagnosticsCheckSendsOneAllowlistedEventOnlyFromASandboxReceipt() throws {
        let sent = try startRecordingSentEvents()
        allowCapture()
        let receipts = URL(filePath: "/synthetic/StoreKit", directoryHint: .isDirectory)

        XCTAssertFalse(SentryTelemetry.captureDiagnosticsCheck(receiptURL: receipts.appending(path: "receipt")))
        XCTAssertFalse(SentryTelemetry.captureDiagnosticsCheck(receiptURL: nil))
        XCTAssertTrue(sent().isEmpty, "an App Store install sent the check")

        XCTAssertTrue(SentryTelemetry.captureDiagnosticsCheck(receiptURL: receipts.appending(path: "sandboxReceipt")))
        XCTAssertEqual(sent().count, 1)
        XCTAssertEqual(sent().first?.tags, ["category": "diagnostics_check"])
        XCTAssertEqual(sent().first?.exceptions?.first?.value, "diagnostics_check")

        SentryTelemetry.isCapturing = false
        SentryTelemetry.captureDiagnosticsCheck(receiptURL: receipts.appending(path: "sandboxReceipt"))
        XCTAssertEqual(sent().count, 1, "the check skipped the diagnostics gate")
    }

    func testAPlaybackFailureSendsOneAnonymousSchema2ReportWhileDiagnosticsAreOn() throws {
        let sent = try startRecordingSentEvents()
        allowCapture()
        SentrySDK.setUser(Sentry.User(userId: "synthetic-user"))
        addTeardownBlock { SentrySDK.setUser(nil) }
        let title = "Synthetic Feature Title"
        let fileName = "Synthetic.Feature.Title.2001.mkv"
        let host = "media.example.invalid"
        let token = "synthetic-token-5f1c9e"
        let streamFailure = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [
            NSLocalizedDescriptionKey: fileName,
            NSURLErrorFailingURLStringErrorKey: "https://\(host)/hls/master.m3u8?oauth_token=\(token)",
            NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -12971, userInfo: [NSLocalizedDescriptionKey: title])
        ])
        let missingDownload = NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist, userInfo: [
            NSURLErrorFailingURLErrorKey: URL(filePath: "/Documents/\(fileName)")
        ])

        let streamed = PlaybackAnalytics(AnalyticsEvent.Playback(media: .video, streamMethod: .hls, player: .avplayer), fileID: 41, capture: { _ in })
        streamed.fail(streamFailure)
        streamed.fail(streamFailure)
        PlaybackAnalytics(AnalyticsEvent.Playback(media: .video, streamMethod: .localFile, player: .avplayer), fileID: 42, capture: { _ in })
            .fail(missingDownload)
        drainMainQueue()
        SentryTelemetry.isCapturing = false
        PlaybackAnalytics(AnalyticsEvent.Playback(media: .audio, streamMethod: .progressive, player: .avplayer), fileID: 43, capture: { _ in })
            .fail(streamFailure)
        drainMainQueue()

        XCTAssertEqual(sent().map(\.tags), [
            playbackTags([
                "player": "avplayer", "playback_started": "false", "failure_mode": "unknown", "streaming_method": "hls", "source_kind": "hls",
                "device_check": "skipped", "engine_error_domain": "NSOSStatusErrorDomain", "engine_error_code": "-12971",
                "source_request_status": "unknown", "file_id": "41"
            ]),
            playbackTags([
                "player": "avplayer", "playback_started": "false", "failure_mode": "load", "streaming_method": "hls", "source_kind": "local_file",
                "device_check": "skipped", "engine_error_domain": "NSURLErrorDomain", "engine_error_code": "-1100",
                "source_request_status": "none", "file_id": "42"
            ])
        ])
        XCTAssertEqual(sent().map(\.level), [.error, .error])
        XCTAssertEqual(sent().map { $0.message?.formatted }, ["playback failed: unknown", "playback failed: load"])
        XCTAssertEqual(sent().map(\.fingerprint), [["ios", "failed", "unknown", "-12971"], ["ios", "failed", "load", "-1100"]])
        XCTAssertEqual(sent().map { $0.user == nil }, [true, true])
        XCTAssertEqual(sent().map { $0.exceptions == nil }, [true, true])
        let json = String(decoding: try JSONSerialization.data(withJSONObject: sent().map { $0.serialize() }), as: UTF8.self)
        for leaked in [title, fileName, host, token, "synthetic-user"] {
            XCTAssertFalse(json.contains(leaked), "\(leaked) left the device: \(json)")
        }
    }

    func testEachPlayerReportsItsSourceOncePerAttempt() throws {
        let sent = try startRecordingSentEvents()
        allowCapture()
        let streamed = PlaybackAnalytics(AnalyticsEvent.Playback(media: .audio, streamMethod: .progressive, player: .avplayer), fileID: 7, capture: { _ in })
        streamed.fail(URLError(.networkConnectionLost))
        streamed.fail(URLError(.networkConnectionLost))
        drainMainQueue()
        let cast = CastPlaybackTracker(capture: { _, _ in })
        let load = NSObject()
        cast.loadStarted(
            load, playback: AnalyticsEvent.Playback(media: .video, streamMethod: .mp4, player: .chromecast), fileID: 8, session: AccountNoticeStore.shared.session
        )
        cast.loadFailed(load, error: GCKError(code: .mediaLoadFailed))
        cast.loadFailed(load, error: GCKError(code: .mediaLoadFailed))
        SentryTelemetry.capture(
            .init(playback: AnalyticsEvent.Playback(media: .video, streamMethod: .progressive, player: .chromecast), fileID: 9, started: false),
            error: NSError(domain: "io.synthetic.unlisted", code: 7),
            startedIn: AccountNoticeStore.shared.session
        )
        SentryTelemetry.capture(
            .init(playback: AnalyticsEvent.Playback(media: .video, streamMethod: .hls, player: .chromecast), fileID: 10, started: true),
            error: nil,
            startedIn: AccountNoticeStore.shared.session
        )

        XCTAssertEqual(sent().map(\.tags), [
            playbackTags([
                "player": "avplayer", "playback_started": "false", "failure_mode": "network", "streaming_method": "file", "source_kind": "original",
                "device_check": "skipped", "engine_error_domain": "NSURLErrorDomain", "engine_error_code": "-1005",
                "source_request_status": "unknown", "file_id": "7"
            ]),
            playbackTags([
                "player": "chromecast", "playback_started": "false", "failure_mode": "load", "streaming_method": "file", "source_kind": "converted",
                "device_check": "skipped", "engine_error_domain": "com.google.cast.GCKError", "engine_error_code": "30",
                "source_request_status": "unknown", "file_id": "8"
            ]),
            playbackTags([
                "player": "chromecast", "playback_started": "false", "failure_mode": "unknown", "streaming_method": "file", "source_kind": "original",
                "device_check": "pass", "engine_error_domain": "other", "engine_error_code": "7",
                "source_request_status": "unknown", "file_id": "9"
            ]),
            playbackTags([
                "player": "chromecast", "playback_started": "true", "failure_mode": "unknown", "streaming_method": "hls", "source_kind": "hls",
                "device_check": "skipped", "engine_error_domain": "none", "engine_error_code": "none",
                "source_request_status": "unknown", "file_id": "10"
            ])
        ])
    }

    func testAFailingQueuedItemReportsItsOwnFileSourceAndStart() throws {
        let sent = try startRecordingSentEvents()
        allowCapture()
        let downloaded = AnalyticsEvent.Playback(media: .audio, streamMethod: .localFile, player: .avplayer)
        let streamed = AnalyticsEvent.Playback(media: .audio, streamMethod: .progressive, player: .avplayer)
        let first = AVPlayerItem(url: URL(filePath: "/dev/null"))
        let second = AVPlayerItem(url: URL(filePath: "/dev/null"))
        let queue = PlaybackAnalytics(downloaded, fileID: 21, capture: { _ in })
        queue.track(first, playback: downloaded, fileID: 21)
        queue.track(second, playback: streamed, fileID: 22)
        queue.observePlaying(AVPlayer(playerItem: first))
        queue.fail(URLError(.networkConnectionLost), item: second)
        drainMainQueue()

        XCTAssertEqual(sent().map { $0.tags?["file_id"] }, ["22"])
        XCTAssertEqual(sent().map { $0.tags?["playback_started"] }, ["false"])
        XCTAssertEqual(sent().map { $0.tags?["source_kind"] }, ["original"])
        XCTAssertEqual(sent().map { $0.tags?["source_request_status"] }, ["unknown"])
    }

    func testAPlaybackFailureKeepsOnlyContractTagsAndValues() throws {
        let fileName = "Synthetic.Feature.Title.2001.mkv"
        let event = Event(level: .info)
        event.message = SentryMessage(formatted: fileName)
        event.fingerprint = [fileName]
        event.tags = playbackTags([
            "player": "vlc", "playback_started": "false", "failure_mode": "decode", "streaming_method": "file", "source_kind": "direct",
            "device_check": "skipped", "engine_error_domain": "io.synthetic.unlisted", "engine_error_code": fileName,
            "source_request_status": "404", "file_id": "-3"
        ]).merging([
            "category": "playback", "stream_method": "progressive", "video_codec": "hevc", "playback_outcome": "rescued", fileName: fileName
        ]) { _, new in new }
        event.user = Sentry.User(userId: "synthetic-installation")
        event.exceptions = [Exception(value: fileName, type: AVFoundationErrorDomain)]
        let screen = Breadcrumb(level: .info, category: "ui.lifecycle")
        screen.data = ["screen": "VideoPlayerViewController"]
        event.breadcrumbs = [screen]

        allowCapture()
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())
        XCTAssertNotNil(options.beforeBreadcrumb?(screen), "the breadcrumb is one other events keep")
        let sent = try XCTUnwrap(options.beforeSend?(event))

        var expected = playbackTags(["playback_started": "false", "failure_mode": "decode", "streaming_method": "file", "device_check": "skipped"])
        for dropped in ["player", "source_kind", "engine_error_domain", "engine_error_code", "source_request_status", "file_id", "video_codec", "playback_outcome"] {
            expected[dropped] = nil
        }
        XCTAssertEqual(sent.tags, expected)
        XCTAssertEqual(sent.level, .error)
        XCTAssertEqual(sent.message?.formatted, "playback failed: decode")
        XCTAssertEqual(sent.fingerprint, ["ios", "unknown", "decode", "unknown"])
        XCTAssertNil(sent.user)
        XCTAssertNil(sent.exceptions)
        XCTAssertNil(sent.breadcrumbs)
    }

    func testAnUnreadableLocalFileReportsALoadFailureWithNoRequestStatus() {
        let unreadable = [
            NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist),
            NSError(domain: NSURLErrorDomain, code: NSURLErrorNoPermissionsToReadFile),
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError),
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError),
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOENT.rawValue)),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EACCES.rawValue)),
            NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue, userInfo: [
                NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist)
            ])
        ]
        func tags(_ method: AnalyticsEvent.StreamMethod, _ error: NSError) -> [SentryTelemetry.PlaybackFailure.Tag: String] {
            SentryTelemetry.PlaybackFailure(
                playback: AnalyticsEvent.Playback(media: .video, streamMethod: method, player: .avplayer), fileID: 42, started: false
            ).tags(error: error)
        }

        for error in unreadable {
            let local = tags(.localFile, error)
            XCTAssertEqual(local[.failureMode], "load", "\(error)")
            XCTAssertEqual(local[.sourceRequestStatus], "none", "\(error)")
        }
        XCTAssertEqual(tags(.progressive, unreadable[0])[.failureMode], "source_gone", "a stream's missing source stays source_gone")
        XCTAssertEqual(tags(.localFile, NSError(domain: AVFoundationErrorDomain, code: AVError.Code.decodeFailed.rawValue))[.failureMode], "decode")
    }

    func testAPlaybackFailureThatOutlivesItsSessionSendsNothing() throws {
        let sent = try startRecordingSentEvents()
        allowCapture()
        let video = AnalyticsEvent.Playback(media: .video, streamMethod: .hls, player: .avplayer)
        let pictureInPicture = PlaybackAnalytics(video, fileID: 1, capture: { _ in })
        let cast = CastPlaybackTracker(capture: { _, _ in })
        let load = NSObject()
        cast.loadStarted(
            load, playback: AnalyticsEvent.Playback(media: .video, streamMethod: .mp4, player: .chromecast), fileID: 2, session: AccountNoticeStore.shared.session
        )

        AccountNoticeStore.shared.clear()
        pictureInPicture.fail(URLError(.timedOut))
        cast.loadFailed(load, error: GCKError(code: .timeout))
        PlaybackAnalytics(video, fileID: 3, capture: { _ in }).fail(URLError(.timedOut))
        drainMainQueue()

        XCTAssertEqual(sent().map { $0.tags?["file_id"] }, ["3"])
    }

    /// The contract's fixed tags for an iOS terminal failure, with `overrides` on top.
    private func playbackTags(_ overrides: [String: String]) -> [String: String] {
        [
            "telemetry_event": "playback_failure", "schema_version": "2", "platform": "ios", "playback_outcome": "failed",
            "playback_terminal": "true", "rescue_reason": "none", "rescue_to": "none", "engine_error_category": "none",
            "container_family": "unknown", "video_codec": "unknown", "video_profile": "unknown", "video_level": "unknown",
            "video_bit_depth": "unknown", "video_resolution": "unknown", "video_hdr": "unknown", "audio_codec": "unknown",
            "audio_channels": "unknown"
        ].merging(overrides) { _, new in new }
    }

    func testUnhandledCrashesKeepATokenizedReasonOnly() throws {
        let path = "/var/mobile/Containers/Data/Application/SYNTHETIC/Documents/default.realm"
        let fixtures: [(type: String, reason: String?, token: String?)] = [
            ("RLMException", "Realm accessed from incorrect thread.", "realm_incorrect_thread"),
            ("RLMException", "Object has been deleted or invalidated.", "realm_object_invalidated"),
            ("RLMException", "Accessing object of type Download which has been invalidated or deleted", "realm_object_invalidated"),
            ("RLMException", "Cannot modify managed RLMArray outside of a write transaction.", "realm_write_outside_transaction"),
            ("RLMException", "Cannot modify managed objects outside of a write transaction.", "realm_write_outside_transaction"),
            ("RLMException", "Can only add, remove, or create objects in a Realm in a write transaction - call beginWriteTransaction on an RLMRealm instance first.", "realm_write_outside_transaction"),
            ("RLMException", "Index 2 is out of bounds (must be less than 2).", "table_row_out_of_bounds"),
            ("NSRangeException", "*** -[__NSArrayM objectAtIndexedSubscript:]: index 5 beyond bounds [0 .. 3]", "table_row_out_of_bounds"),
            ("NSInternalInconsistencyException", "attempt to delete row 3 from section 0 which only contains 2 rows before the update", "table_row_out_of_bounds"),
            ("NSInternalInconsistencyException", "Invalid update: invalid number of rows in section 0.", "table_row_out_of_bounds"),
            ("NSRangeException", "-[__NSCFString substringWithRange:]: Range {5, 3} out of bounds; string length 4", "other"),
            ("RLMException", "Unable to open a realm at path '\(path)': Permission denied.", "other"),
            ("RLMException", nil, "other"),
            ("NSInvalidArgumentException", "Synthetic reason at \(path)", nil),
        ]
        allowCapture()
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())

        for fixture in fixtures {
            let sent = try XCTUnwrap(options.beforeSend?(crash(type: fixture.type, reason: fixture.reason, handled: false)))
            let json = String(decoding: try JSONSerialization.data(withJSONObject: sent.serialize()), as: UTF8.self)
            XCTAssertEqual(sent.exceptions?.first?.value, fixture.token, fixture.reason ?? fixture.type)
            XCTAssertEqual(sent.exceptions?.first?.type, fixture.type)
            XCTAssertFalse(json.contains("/var/mobile"), json)
        }

        let handled = try XCTUnwrap(options.beforeSend?(crash(type: "RLMException", reason: "Realm accessed from incorrect thread.", handled: true)))
        XCTAssertNil(handled.exceptions?.first?.value, "a handled exception is not a crash")
    }

    func testFailureTagsKeepOnlyTheirFixedVocabulary() throws {
        let sent = try startRecordingSentEvents()
        allowCapture()
        let config = PutioSDKRequestConfig(apiConfig: PutioSDKConfig(clientID: "3001"), url: "/config", method: .get)
        let decoding = PutioSDKError(
            request: PutioSDKErrorRequestInformation(config: config),
            decodingError: URLError(.cannotParseResponse),
            responseBody: "{}"
        )
        let leak = "Synthetic Feature Title /Documents/Synthetic.mkv"

        SentryTelemetry.capture(.sessionLoad, error: decoding, reason: .init(decoding), endpoint: .config)
        SentryTelemetry.capture(.realmWrite, error: Realm.Error(.fail), context: "DownloadManager.persistTask.write")
        SentryTelemetry.capture(.realmWrite, context: leak)

        XCTAssertEqual(sent().map(\.tags), [
            ["category": "session_load", "reason": "decoding", "endpoint": "config"],
            ["category": "realm_write", "context": "DownloadManager.persistTask.write"],
            ["category": "realm_write"],
        ])
        XCTAssertEqual(sent()[1].exceptions?.first?.mechanism?.meta?.error?.domain, "io.realm")
        XCTAssertEqual(sent()[1].exceptions?.first?.mechanism?.meta?.error?.code, Realm.Error.Code.fail.rawValue)

        let forged = Event(level: .error)
        forged.tags = ["category": "session_load", "reason": leak, "endpoint": "https://media.example.invalid/config"]
        XCTAssertEqual(SentryTelemetry.allowlisted(forged).tags, ["category": "session_load"])

        forged.tags = ["category": leak]
        forged.exceptions = [Exception(value: leak, type: "NSError")]
        let unlisted = SentryTelemetry.allowlisted(forged)
        XCTAssertNil(unlisted.tags)
        XCTAssertNil(unlisted.exceptions?.first?.value)
    }

    func testRealmOpenFailuresReportOncePerContextWhileCapturing() throws {
        let previous = SentryTelemetry.isCapturing
        addTeardownBlock { SentryTelemetry.isCapturing = previous }
        let missing = Realm.Configuration(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).realm"),
            readOnly: true
        )
        let context = ("SentryTelemetryTests.open" as PutioRealm.Context).appending("currentState")
        PutioRealm.reportedFailures.withLock { _ = $0.remove("realm_open:SentryTelemetryTests.open.currentState") }

        SentryTelemetry.isCapturing = false
        XCTAssertNil(PutioRealm.open(context: context, configuration: missing))
        let sent = try startRecordingSentEvents()
        allowCapture()
        XCTAssertNil(PutioRealm.open(context: context, configuration: missing))
        XCTAssertNil(PutioRealm.open(context: context, configuration: missing))

        XCTAssertEqual(sent().map(\.tags), [["category": "realm_open", "context": "SentryTelemetryTests.open.currentState"]])
    }

    func testInternalFailuresReportOncePerSiteWithAStaticContextOnly() throws {
        let previous = SentryTelemetry.isCapturing
        addTeardownBlock { SentryTelemetry.isCapturing = previous }
        let reported = InternalFailurePresenter.ReportedContexts(initialState: [])
        let fileName = "Synthetic.Feature.Title.2001.mkv"
        let leak = "Synthetic Feature Title /Documents/\(fileName)"
        let cause = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.Code.fileWriteNoPermission.rawValue,
            userInfo: [NSFilePathErrorKey: "/Documents/\(fileName)"]
        )
        func logFailure(row: Int) {
            InternalFailurePresenter.log(
                "Unable to access file row \(row) for \(fileName)",
                context: "SentryTelemetryTests.internalFailure",
                error: cause,
                reportingOnceIn: reported
            )
        }

        SentryTelemetry.isCapturing = false
        logFailure(row: 7)
        let sent = try startRecordingSentEvents()
        allowCapture()
        logFailure(row: 7)
        logFailure(row: 8)
        InternalFailurePresenter.logLocally("SentryTelemetry: cache not deleted: \(leak)")
        SentryTelemetry.capture(.internalFailure, context: leak)

        XCTAssertEqual(sent().map(\.tags), [
            ["category": "internal_failure", "context": "SentryTelemetryTests.internalFailure"],
            ["category": "internal_failure"],
        ])
        XCTAssertEqual(sent().first?.exceptions?.first?.value, "internal_failure")
        XCTAssertEqual(sent().first?.exceptions?.first?.mechanism?.meta?.error?.domain, NSCocoaErrorDomain)
        XCTAssertEqual(sent().first?.exceptions?.first?.mechanism?.meta?.error?.code, CocoaError.Code.fileWriteNoPermission.rawValue)
        let json = String(decoding: try JSONSerialization.data(withJSONObject: sent().map { $0.serialize() }), as: UTF8.self)
        XCTAssertFalse(json.contains(fileName), "\(fileName) left the device: \(json)")
    }

    func testASupportLoginFailureSendsNoHashTokenOrAccountID() throws {
        let previous = SentryTelemetry.isCapturing
        addTeardownBlock { SentryTelemetry.isCapturing = previous }
        let accountID = 7_301_946
        let hash = "synthetic-user-hash-9c41d2"
        let token = "synthetic-oauth-token-b7e2"
        let rejection = NSError(domain: "io.intercom.ios.error.network", code: 401, userInfo: [
            NSLocalizedDescriptionKey: "user \(accountID) rejected with \(hash)",
            NSUnderlyingErrorKey: NSError(domain: "com.intercom.sdk", code: 1, userInfo: ["token": token]),
            "user_id": String(accountID)
        ])
        let sent = try startRecordingSentEvents()
        allowCapture()

        SupportIdentity.signIn(accountID: accountID, userHash: hash, messenger: FailingSupportMessenger(error: rejection))

        XCTAssertEqual(sent().map(\.tags), [["category": "support_login", "context": "fresh.hash_set.no_token_before.intercom_network"]])
        XCTAssertEqual(sent().first?.exceptions?.first?.mechanism?.meta?.error?.domain, "io.put.support-login.rejected")
        XCTAssertEqual(sent().first?.exceptions?.first?.mechanism?.meta?.error?.code, 401)
        let json = String(decoding: try JSONSerialization.data(withJSONObject: sent().map { $0.serialize() }), as: UTF8.self)
        for secret in [String(accountID), hash, token] {
            XCTAssertFalse(json.contains(secret), "\(secret) left the device: \(json)")
        }
    }

    func testSDKFailureReasons() {
        let config = PutioSDKRequestConfig(apiConfig: PutioSDKConfig(clientID: "3001"), url: "/account/info", method: .get)
        let request = PutioSDKErrorRequestInformation(config: config)
        let cases: [(PutioSDKError, SentryTelemetry.Reason)] = [
            (PutioSDKError(request: request, decodingError: URLError(.cannotParseResponse), responseBody: ""), .decoding),
            (PutioSDKError(request: request, error: URLError(.notConnectedToInternet)), .network),
            (PutioSDKError(request: request, unknownError: URLError(.badServerResponse)), .unknown),
            (PutioSDKError(request: request, statusCode: 404, errorType: nil, message: "", underlyingError: URLError(.badServerResponse)), .http4xx),
            (PutioSDKError(request: request, statusCode: 503, errorType: nil, message: "", underlyingError: URLError(.badServerResponse)), .http5xx),
            (PutioSDKError(request: request, statusCode: 0, errorType: nil, message: "", underlyingError: URLError(.badServerResponse)), .unknown),
        ]
        for (error, reason) in cases {
            XCTAssertEqual(SentryTelemetry.Reason(error), reason, "\(error.type)")
        }
    }

    func testAppHangTrackingKeepsNonFullyBlockingHangsOnAtTheSDKDefaultTimeout() {
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())
        XCTAssertTrue(options.enableAppHangTracking)
        XCTAssertTrue(options.enableReportNonFullyBlockingAppHangs)
        XCTAssertEqual(options.appHangTimeoutInterval, 2)
    }

    func testMetricKitHangsLeaveWithTheirMechanism() throws {
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())
        XCTAssertTrue(options.enableMetricKit)
        XCTAssertFalse(options.enableMetricKitRawPayload)

        let hang = Event(level: .warning)
        let exception = Exception(value: "MXHangDiagnostic hangDuration:3 sec", type: "MXHangDiagnostic")
        exception.mechanism = Mechanism(type: "mx_hang_diagnostic")
        exception.mechanism?.handled = NSNumber(value: true)
        exception.mechanism?.synthetic = NSNumber(value: true)
        exception.stacktrace = SentryStacktrace(frames: [Frame()], registers: [:])
        hang.exceptions = [exception]
        hang.threads = [SentryThread(threadId: 0)]
        allowCapture()

        let sent = try XCTUnwrap(options.beforeSend?(hang))
        let kept = try XCTUnwrap(sent.exceptions?.first)
        XCTAssertEqual(kept.type, "MXHangDiagnostic")
        XCTAssertEqual(kept.mechanism?.type, "mx_hang_diagnostic")
        XCTAssertEqual(kept.mechanism?.handled?.boolValue, true)
        XCTAssertEqual(kept.mechanism?.synthetic?.boolValue, true)
        XCTAssertEqual(kept.stacktrace?.frames.count, 1)
        XCTAssertEqual(sent.threads?.count, 1)
    }

    func testMetricKitDropsDiagnosticsFromBeforeAnOptIn() throws {
        let defaults = try isolatedDefaults()
        let cleared = try isolatedDefaults()
        addTeardownBlock { SentryTelemetry.start(dsn: nil, defaults: cleared) }
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())
        func hang(at timestamp: Date) -> Event {
            let event = Event(level: .warning)
            event.timestamp = timestamp
            let exception = Exception(value: nil, type: "MXHangDiagnostic")
            exception.mechanism = Mechanism(type: "mx_hang_diagnostic")
            event.exceptions = [exception]
            return event
        }
        allowCapture()
        let beforeOptIn = Date()

        SentryTelemetry.update(diagnosticsEnabled: true, dsn: nil, defaults: defaults)
        XCTAssertNotNil(options.beforeSend?(hang(at: beforeOptIn)), "never opted out, so nothing predates consent")

        SentryTelemetry.update(diagnosticsEnabled: false, dsn: nil, defaults: defaults)
        SentryTelemetry.update(diagnosticsEnabled: true, dsn: nil, defaults: defaults)
        XCTAssertNil(options.beforeSend?(hang(at: beforeOptIn)), "a payload from the opt-out window left")
        XCTAssertNotNil(options.beforeSend?(hang(at: Date().addingTimeInterval(1))))
        XCTAssertNotNil(options.beforeSend?(crash(type: "RLMException", reason: nil, handled: false)), "only MetricKit payloads predate consent")
    }

    func testDeletesTheLegacySentryCacheOnly() throws {
        let caches = FileManager.default.temporaryDirectory.appending(path: "SentryTelemetryTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: caches) }
        // Paths from Sentry 7.9.0's SentryFileManager, SentryCrash and SentryInstallation, as 2.58.0 ran them.
        let legacy = ["io.sentry/0123abcd/envelopes/pending", "SentryCrash/put.io/Reports/report.json", "INSTALLATION"]
        let kept = ["io.put.diagnostics/envelopes/pending", "io.put.diagnostics/INSTALLATION"]
        for path in legacy + kept {
            let file = caches.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("synthetic".utf8).write(to: file)
        }

        XCTAssertTrue(SentryTelemetry.deleteLegacyCache(in: caches))

        for path in ["io.sentry", "SentryCrash", "INSTALLATION"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: caches.appending(path: path).path), path)
        }
        for path in kept {
            XCTAssertTrue(FileManager.default.fileExists(atPath: caches.appending(path: path).path), path)
        }
        XCTAssertTrue(SentryTelemetry.deleteLegacyCache(in: caches), "nothing left to delete is done")
    }

    func testReportsThroughTheRelay() {
        XCTAssertEqual(
            SentryTelemetry.relayDSN("https://synthetickey@o0.ingest.example.invalid/5282170"),
            "https://synthetickey@relay.put.io/5282170"
        )
        for unusable in ["", "$(PUTIO_SENTRY_DSN)", "http://k@host/1", "https://sentry.example.invalid/12", "https://k@host/not-a-project"] {
            XCTAssertNil(SentryTelemetry.relayDSN(unusable), unusable)
        }
    }

    func testBreadcrumbsKeepScreensLifecyclePutioRequestsAndActionsOnly() throws {
        let title = "Synthetic Feature Title"
        let fileName = "Synthetic.Feature.Title.2001.mkv"
        let token = "synthetic-token-5f1c9e"
        func crumb(_ category: String, message: String? = nil, data: [String: Any]) -> Breadcrumb {
            let crumb = Breadcrumb(level: .info, category: category)
            crumb.type = "navigation"
            crumb.message = message
            crumb.data = data
            return crumb
        }
        let trail = [
            crumb("ui.lifecycle", data: [
                "screen": "FilesViewController",
                "parentViewController": "MainTabBarController",
                "title": title,
                "window": "<UIWindow: 0x1; \(title)>"
            ]),
            crumb("ui.lifecycle", data: ["screen": title]),
            crumb("app.lifecycle", data: ["state": "background"]),
            crumb("app.lifecycle", data: ["state": title]),
            crumb("http", data: [
                "url": "https://api.put.io/v2/files/\(fileName)",
                "http.query": "oauth_token=\(token)",
                "method": "GET",
                "status_code": NSNumber(value: 404),
                "reason": title
            ]),
            crumb("http", data: ["url": "https://media.example.invalid/\(fileName)", "method": "GET", "status_code": NSNumber(value: 200)]),
            crumb("touch", message: "playTapped:", data: ["title": title]),
            crumb("device.event", data: ["action": "BATTERY_STATE_CHANGE"]),
            crumb("sentry.event", message: title, data: [:]),
            crumb("putio.\(title)", message: title, data: [:]),
            crumb("putio.tab", message: "Selected tab", data: ["tab": "downloads"]),
            crumb("putio.tab", message: "Selected \(fileName)", data: ["tab": "downloads"]),
            crumb("putio.tab", message: "Selected tab", data: ["tab": "downloads", "file_id": NSNumber(value: 987_654_321), "path": "/Documents/\(fileName)"]),
            crumb("putio.tab", message: "Selected tab", data: ["tab": title]),
            crumb("putio.tab", message: "Selected tab", data: [:]),
            crumb("putio.playback", message: "Selected tab", data: ["tab": "downloads", "url": "https://media.example.invalid/hls/master.m3u8?oauth_token=\(token)"])
        ]

        allowCapture()
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())
        XCTAssertEqual(options.maxBreadcrumbs, 30)
        let beforeBreadcrumb = try XCTUnwrap(options.beforeBreadcrumb)
        let kept = trail.compactMap(beforeBreadcrumb)
        func sentTrail(_ breadcrumbs: [Breadcrumb]) throws -> [Breadcrumb] {
            let event = Event(level: .error)
            event.breadcrumbs = breadcrumbs
            return try XCTUnwrap(options.beforeSend?(event)).breadcrumbs ?? []
        }

        for crumbs in try [kept, sentTrail(kept), sentTrail(trail)] {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: crumbs.map { $0.serialize() }), as: UTF8.self)
            for leaked in [title, fileName, token, "/v2/files", "/Documents", "987654321", "media.example.invalid", "playTapped"] {
                XCTAssertFalse(json.contains(leaked), "\(leaked) left the device: \(json)")
            }
            XCTAssertEqual(crumbs.map(\.category), ["ui.lifecycle", "app.lifecycle", "http", "putio.tab"])
            XCTAssertEqual(crumbs.first?.data as? [String: String], ["screen": "FilesViewController", "parentViewController": "MainTabBarController"])
            let request = try XCTUnwrap(crumbs.first { $0.category == "http" })
            XCTAssertEqual(request.data?["host"] as? String, "api.put.io")
            XCTAssertEqual(request.data?["method"] as? String, "GET")
            XCTAssertEqual(request.data?["status_code"] as? Int, 404)
            XCTAssertEqual(crumbs.last?.message, "Selected tab")
            XCTAssertEqual(crumbs.last?.data as? [String: String], ["tab": "downloads"])
        }

        SentryTelemetry.isCapturing = false
        XCTAssertNil(beforeBreadcrumb(trail[0]), "a breadcrumb was kept while diagnostics were off")
    }

    func testTheTrailShowsEveryTabTheUserLandsOn() throws {
        let sent = try startRecordingSentEvents()
        allowCapture()
        let previousRealm = Realm.Configuration.defaultConfiguration
        let deeplinkReadiness = DeeplinkManager.sharedInstance.isReadyToHandleURL
        addTeardownBlock {
            Realm.Configuration.defaultConfiguration = previousRealm
            DeeplinkManager.sharedInstance.isReadyToHandleURL = deeplinkReadiness
        }
        let configuration = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        Realm.Configuration.defaultConfiguration = configuration
        let realm = try XCTUnwrap(PutioRealm.open(context: "SentryTelemetryTests.tabs", configuration: configuration))
        let user = Putio.User()
        user.settings = UserSettings()
        XCTAssertTrue(PutioRealm.write(realm, context: "SentryTelemetryTests.tabs.user") { realm.add(user) })
        let tabs = MainTabBarController()
        tabs.viewControllers = MainTabBarController.Tab.allCases.map { tab in
            let navigationController = UINavigationController(rootViewController: UIViewController())
            navigationController.tabBarItem = UITabBarItem(title: nil, image: nil, tag: tab.rawValue)
            return navigationController
        }
        tabs.loadViewIfNeeded()
        tabs.cachedViewControllers = tabs.viewControllers
        let downloads = try XCTUnwrap(tabs.viewControllers?.first { $0.tabBarItem.tag == MainTabBarController.Tab.downloads.rawValue })

        tabs.selectedViewController = downloads
        tabs.delegate?.tabBarController?(tabs, didSelect: downloads)
        tabs.delegate?.tabBarController?(tabs, didSelect: downloads)
        tabs.setSelectedTab(.history)
        XCTAssertNotNil(tabs.userSettings)
        XCTAssertTrue(PutioRealm.write(realm, context: "SentryTelemetryTests.tabs.history") { user.settings?.historyEnabled = false })
        tabs.updateHistoryTabVisibility()
        XCTAssertEqual(tabs.viewControllers?.count, MainTabBarController.Tab.allCases.count - 1)
        SentryTelemetry.capture(.diagnosticsCheck)

        let report = try XCTUnwrap(sent().first { $0.tags?["category"] == "diagnostics_check" })
        let actions = (report.breadcrumbs ?? []).filter { $0.category.hasPrefix("putio.") }
        XCTAssertEqual(actions.map { $0.data as? [String: String] }, [["tab": "files"], ["tab": "downloads"], ["tab": "history"], ["tab": "downloads"]])
    }

    func testSampledTimingsSendOnlyStaticTransactions() throws {
        let fileName = "Synthetic.Feature.Title.2001.mkv"
        let url = "https://api.put.io/v2/files/list?oauth_token=synthetic-token-5f1c9e"
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())
        XCTAssertEqual(options.tracesSampleRate?.doubleValue, 0.1)
        for interval in SentryTelemetry.Interval.allCases {
            XCTAssertEqual("\(interval.signpostName)", interval.rawValue)
        }
        for traced in [options.enableAutoPerformanceTracing, options.enableNetworkTracking, options.enableFileIOTracing, options.enableCoreDataTracing, options.enableUIViewControllerTracing, options.enableUserInteractionTracing] {
            XCTAssertFalse(traced)
        }
        XCTAssertTrue(options.tracePropagationTargets.isEmpty)

        let sent = try startRecordingSentEvents(tracesSampleRate: 1)
        allowCapture()
        SentrySDK.configureScope { scope in
            scope.setTag(value: fileName, key: "file")
            scope.setExtra(value: url, key: "url")
            scope.setContext(value: ["url": url], key: "request")
        }

        SentrySDK.startTransaction(name: url, operation: "http.client").finish()
        let withSpan = SentrySDK.startTransaction(name: SentryTelemetry.Interval.filesFetch.rawValue, operation: SentryTelemetry.Interval.filesFetch.operation)
        withSpan.startChild(operation: "file.read", description: fileName).finish()
        withSpan.finish()
        let withData = SentrySDK.startTransaction(name: SentryTelemetry.Interval.fetchUser.rawValue, operation: SentryTelemetry.Interval.fetchUser.operation)
        withData.setData(value: url, key: "url")
        withData.finish()

        for interval in SentryTelemetry.Interval.allCases {
            PerfSignpost.end(PerfSignpost.begin(interval), outcome: interval == .playbackStart ? .failed : .succeeded)
        }

        let transactions = { sent().filter { $0.type == "transaction" } }
        let arrived = expectation(for: NSPredicate { _, _ in transactions().count >= SentryTelemetry.Interval.allCases.count }, evaluatedWith: nil)
        wait(for: [arrived], timeout: 10)
        drainMainQueue()

        let payloads = transactions().map { $0.serialize() }
        XCTAssertEqual(Set(payloads.compactMap { $0["transaction"] as? String }), Set(SentryTelemetry.Interval.allCases.map(\.rawValue)))
        XCTAssertEqual(payloads.count, SentryTelemetry.Interval.allCases.count, "an unlisted transaction left the device")
        for payload in payloads {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            for leaked in [fileName, url, "api.put.io", "oauth_token", "thread.name"] {
                XCTAssertFalse(json.contains(leaked), "\(leaked) left the device: \(json)")
            }
            let interval = try XCTUnwrap((payload["transaction"] as? String).flatMap(SentryTelemetry.Interval.init(rawValue:)))
            let trace = try XCTUnwrap((payload["contexts"] as? [String: Any])?["trace"] as? [String: Any])
            XCTAssertEqual(trace["op"] as? String, interval.operation)
            XCTAssertEqual(trace["status"] as? String, interval == .playbackStart ? "internal_error" : "ok")
            XCTAssertEqual((payload["spans"] as? [Any])?.count ?? 0, 0)
            XCTAssertNil(payload["user"])
        }
    }

    func testEachDownloadAttemptSendsOneStaticStartTransaction() throws {
        let fileName = "Synthetic.Feature.Title.2001.mkv"
        let url = "https://api.put.io/v2/files/9005501/hls/media.m3u8?oauth_token=synthetic-token-5f1c9e"
        let sent = try startRecordingSentEvents(tracesSampleRate: 1)
        allowCapture()
        SentrySDK.configureScope { scope in
            scope.setTag(value: fileName, key: "file")
            scope.setExtra(value: url, key: "url")
            scope.setContext(value: ["url": url], key: "request")
        }
        let lifecycle = NotificationCenter()
        var inBackground = false
        let timings = DownloadStartTimings(notificationCenter: lifecycle, isInBackground: { inBackground })
        let (firstByte, failed, cancelled, suspended, restarted, wokenInBackground) =
            (9_005_501, 9_005_502, 9_005_503, 9_005_504, 9_005_505, 9_005_506)

        inBackground = true
        timings.begin(id: wokenInBackground)
        inBackground = false
        timings.end(id: wokenInBackground, outcome: .succeeded)
        timings.begin(id: firstByte)
        timings.end(id: firstByte, outcome: .succeeded)
        timings.end(id: firstByte, outcome: .succeeded)
        timings.end(id: firstByte, outcome: .failed)
        timings.begin(id: failed)
        timings.end(id: failed, outcome: .failed)
        timings.begin(id: cancelled)
        timings.end(id: cancelled, outcome: .cancelled)
        timings.begin(id: suspended)
        lifecycle.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        timings.end(id: suspended, outcome: .succeeded)
        timings.begin(id: restarted)
        timings.begin(id: restarted)
        timings.end(id: restarted, outcome: .succeeded)

        let transactions = { sent().filter { $0.type == "transaction" } }
        let arrived = expectation(for: NSPredicate { _, _ in transactions().count >= 6 }, evaluatedWith: nil)
        wait(for: [arrived], timeout: 10)
        let extra = expectation(for: NSPredicate { _, _ in transactions().count > 6 }, evaluatedWith: nil)
        extra.isInverted = true
        wait(for: [extra], timeout: 2)
        drainMainQueue()

        let payloads = transactions().map { $0.serialize() }
        var statuses = [String]()
        for payload in payloads {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            for leaked in [fileName, url, "api.put.io", "oauth_token", "9005501", "media.m3u8"] {
                XCTAssertFalse(json.contains(leaked), "\(leaked) left the device: \(json)")
            }
            XCTAssertEqual(payload["transaction"] as? String, "DownloadStart")
            let trace = try XCTUnwrap((payload["contexts"] as? [String: Any])?["trace"] as? [String: Any])
            XCTAssertEqual(trace["op"] as? String, "putio.download_start")
            statuses.append(try XCTUnwrap(trace["status"] as? String))
        }
        XCTAssertEqual(statuses.sorted(), ["cancelled", "cancelled", "cancelled", "internal_error", "ok", "ok"])
    }

    func testTwoErrorsTakingTurnsSendThreeReportsEach() throws {
        allowCapture()
        let send = try limitedSend()

        let sent = (0..<200).compactMap { send(failure($0.isMultiple(of: 2) ? "realm_open" : "support_login")) }

        XCTAssertEqual(sent.count, 6)
    }

    func testALaunchSendsAtMostTwentyReports() throws {
        allowCapture()
        let send = try limitedSend()

        XCTAssertEqual((0..<200).compactMap { send(failure("support_login", type: "Error\($0)")) }.count, 20)
    }

    func testTheSamePlaybackFailureIsLimitedPerFile() throws {
        allowCapture()
        let send = try limitedSend()
        func playbackFailure(fileID: String, codec: String) -> Event {
            let event = Event(level: .error)
            event.tags = ["telemetry_event": "playback_failure", "failure_mode": "network", "file_id": fileID, "video_codec": codec]
            return event
        }

        XCTAssertEqual(["h264", "hevc", "av1", "vp9"].compactMap { send(playbackFailure(fileID: "42", codec: $0)) }.count, 3)
        XCTAssertNotNil(send(playbackFailure(fileID: "43", codec: "h264")))
    }

    func testCrashesAreNeverLimitedOrCounted() throws {
        allowCapture()
        let send = try limitedSend()
        func metricKitCrash() -> Event {
            let event = failure("support_login", type: "MXCrashDiagnostic")
            event.exceptions?.first?.mechanism = Mechanism(type: "MXCrashDiagnostic")
            event.exceptions?.first?.mechanism?.handled = false
            return event
        }

        for _ in 0..<30 {
            XCTAssertNotNil(send(crash(type: "SIGABRT", reason: nil, handled: false)))
            XCTAssertNotNil(send(metricKitCrash()))
        }
        XCTAssertEqual((0..<50).compactMap { send(failure("support_login", type: "Error\($0)")) }.count, 20)
        XCTAssertNotNil(send(crash(type: "SIGABRT", reason: nil, handled: false)))
    }

    func testReportsDroppedWhileDiagnosticsAreOffDoNotCount() throws {
        let send = try limitedSend()
        for _ in 0..<50 { XCTAssertNil(send(failure("support_login"))) }

        allowCapture()
        XCTAssertEqual((0..<5).compactMap { _ in send(failure("support_login")) }.count, 3)
    }

    func testSwitchingDiagnosticsOffAndOnKeepsTheLaunchLimit() throws {
        allowCapture()
        let limit = SentryReportLimit()
        let before = try limitedSend(limit)
        XCTAssertEqual((0..<5).compactMap { _ in before(failure("support_login")) }.count, 3)

        XCTAssertNil(try limitedSend(limit)(failure("support_login")))
    }

    func testTracesAreNotCountedAsReports() throws {
        let sent = try startRecordingSentEvents(tracesSampleRate: 1)
        allowCapture()
        for _ in 0..<25 { SentryTelemetry.end(SentryTelemetry.begin(.filesFetch), outcome: .succeeded) }
        SentryTelemetry.capture(.supportLogin)

        let settled = expectation(for: NSPredicate { _, _ in sent().count == 26 }, evaluatedWith: nil)
        wait(for: [settled], timeout: 10)
    }

    func testConcurrentReportsStayWithinTheLimit() {
        let limit = SentryReportLimit()
        let allowed = OSAllocatedUnfairLock(initialState: 0)

        DispatchQueue.concurrentPerform(iterations: 2_000) { index in
            if limit.allows(failure("support_login", type: "Error\(index % 50)")) { allowed.withLock { $0 += 1 } }
        }

        XCTAssertEqual(allowed.withLock { $0 }, 20)
    }

    private func limitedSend(_ limit: SentryReportLimit = SentryReportLimit()) throws -> (Event) -> Event? {
        try XCTUnwrap(SentryTelemetry.options(dsn: dsn, limit: limit).beforeSend)
    }

    private func failure(_ category: String, type: String = "io.put.telemetry") -> Event {
        let event = Event(level: .error)
        event.tags = ["category": category]
        event.exceptions = [Exception(value: nil, type: type)]
        return event
    }

    private func crash(type: String, reason: String?, handled: Bool) -> Event {
        let event = Event(level: .fatal)
        let exception = Exception(value: reason, type: type)
        exception.mechanism = Mechanism(type: "nsexception")
        exception.mechanism?.handled = NSNumber(value: handled)
        event.exceptions = [exception]
        return event
    }

    private func cacheEnvelope() throws {
        let pending = SentryTelemetry.cacheDirectory.appending(path: "envelopes/pending")
        try FileManager.default.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("synthetic".utf8).write(to: pending)
    }


    private func startRecordingSentEvents(tracesSampleRate: Double? = nil) throws -> () -> [Event] {
        let defaults = try isolatedDefaults()
        addTeardownBlock { SentryTelemetry.update(diagnosticsEnabled: false, dsn: self.dsn, defaults: defaults) }
        let options = SentryTelemetry.options(dsn: dsn, limit: SentryReportLimit())
        tracesSampleRate.map { options.tracesSampleRate = NSNumber(value: $0) }
        let beforeSend = try XCTUnwrap(options.beforeSend)
        let sent = OSAllocatedUnfairLock(initialState: [Event]())
        options.beforeSend = { event in
            if let kept = beforeSend(event) { sent.withLock { $0.append(kept) } }
            return nil
        }
        SentrySDK.start(options: options)
        return { sent.withLock { $0 } }
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "SentryTelemetryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
    }

    private func allowCapture() {
        let previous = SentryTelemetry.isCapturing
        SentryTelemetry.isCapturing = true
        addTeardownBlock { SentryTelemetry.isCapturing = previous }
    }
}

private struct FailingSupportMessenger: SupportMessenger {
    let error: Error
    var isUserLoggedIn: Bool { false }
    var loggedInUserID: String? { nil }
    func setUserHash(_ hash: String) {}
    func setDeviceToken(_ token: Data) {}
    func loginUser(id: String, completion: @escaping (Result<Void, Error>) -> Void) { completion(.failure(error)) }
    func logout() {}
    func present() {}
}

/// Stands in for the network: records every request that starts loading.
private final class RecordingURLProtocol: URLProtocol {
    private static let loadedURLs = OSAllocatedUnfairLock(initialState: Set<URL>())

    static func loaded(_ url: URL) -> Bool {
        loadedURLs.withLock { $0.contains(url) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        Self.loadedURLs.withLock { _ = $0.insert(url) }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
