import AVFoundation
import GoogleCast
import os
import PostHog
@testable import PutioSDK
import UIKit
import XCTest
@testable import Putio

final class ProductAnalyticsTests: XCTestCase {
    private let title = "Synthetic Feature Title"
    private let fileName = "Synthetic.Feature.Title.2001.mkv"
    private let host = "media.example.invalid"
    private let token = "synthetic-token-5f1c9e"
    private let email = "someone@example.invalid"
    private let address = "203.0.113.7"
    private var leaks: [String] { [title, fileName, host, token, email, address] }
    private var leak: String { "\(title) /Documents/\(fileName) https://\(host)/hls/master.m3u8?oauth_token=\(token) \(email) \(address)" }
    /// Every gate `makeGate` built, so a wait can flush their SDKs.
    private var gates: [ProductAnalyticsGate] = []

    /// What the SDK adds to an event before `beforeSend`, from PostHogContext
    /// and PostHogSDK.buildProperties in 3.93.6.
    private let sdkKeys = [
        "$app_name", "$app_version", "$app_build", "$app_namespace", "$is_testflight", "$is_sideloaded",
        "$device_manufacturer", "$device_model", "$device_type", "$device_name", "$is_emulator",
        "$is_ios_running_on_mac", "$is_mac_catalyst_app", "$os_name", "$os_version", "$screen_width",
        "$screen_height", "$hinge_status", "$locale", "$timezone", "$network_wifi", "$network_cellular",
        "$lib", "$lib_version", "$session_id", "$is_identified", "$process_person_profile", "$geoip_disable",
        "$recording_status", "$feature/synthetic", "$active_feature_flags", "$groups", "$screen_name",
        "$set", "$set_once", "$ip", "$anon_distinct_id", "$device_id", "$current_url"
    ]

    override func setUp() {
        super.setUp()
        RecordingURLProtocol.reset()
    }

    func testOnlyContractFieldsSurviveTheAllowlist() throws {
        var properties: [String: Any] = [leak: leak]
        for key in sdkKeys + ["file_name", "title", "url", "search", "magnet", "oauth_token", "error", "email"] {
            properties[key] = leak
        }
        properties.merge(validSDKProperties) { $1 }
        properties.merge(ProductAnalyticsGate.commonProperties()) { $1 }
        properties["screen"] = "files"

        let kept = try XCTUnwrap(AnalyticsAllowlist.allowedProperties(event: "screen_viewed", properties: properties))
        let json = String(decoding: try JSONSerialization.data(withJSONObject: kept), as: UTF8.self)

        for leaked in leaks {
            XCTAssertFalse(json.contains(leaked), "\(leaked) survived: \(json)")
        }
        XCTAssertEqual(Set(kept.keys), contractKeys(for: "screen_viewed"))
    }

    func testEventsOutsideTheContractAreDropped() {
        for name in [
            "$screen", "$identify", "$set", "$exception", "$feature_flag_called", "$pageview", "$autocapture",
            "$rageclick", "Application Opened", "Application Installed", "$push_notification_opened",
            "$snapshot", "survey shown", "page_viewed", "transfer_added", "registration_completed"
        ] {
            XCTAssertNil(AnalyticsAllowlist.allowedProperties(event: name, properties: validSDKProperties), name)
        }
    }

    func testOffListValuesAreDropped() throws {
        let cases: [(event: String, key: String, value: Any)] = [
            ("screen_viewed", "screen", "https://put.io/files/1"),
            ("screen_viewed", "screen", email),
            ("screen_viewed", "app", "magnet:?xt=urn:btih:synthetic"),
            ("screen_viewed", "app_version", "https://put.io/"),
            ("screen_viewed", "runtime_version", "26.4 (\(title))"),
            ("screen_viewed", "auth_state", "anonymous"),
            ("screen_viewed", "screen", true),
            ("settings_changed", "setting", "product_analytics_enabled"),
            ("settings_changed", "setting", "diagnostics_enabled"),
            ("settings_changed", "value", "true"),
            ("settings_changed", "value", "NAME_ASC"),
            ("settings_changed", "value_class", "on"),
            ("playback_failed", "error", "The operation couldn't be completed. (\(host))"),
            ("playback_failed", "error_class", "network"),
            ("playback_ended", "completion", "partial"),
            ("screen_viewed", "environment", "development"),
            ("screen_viewed", "$lib", leak),
            ("screen_viewed", "$lib_version", leak),
            ("screen_viewed", "$session_id", leak),
            ("screen_viewed", "$is_identified", leak),
            ("screen_viewed", "$geoip_disable", false),
            ("app_opened", "route", ""),
            ("app_opened", "route", String(repeating: "a", count: 65)),
            ("app_opened", "route", "default\n"),
            ("app_opened", "route", "\(title)/\(fileName)"),
            ("app_opened", "route", "https://\(host)/"),
            ("app_opened", "route", email),
            ("app_opened", "route", "Zürich\n"),
            ("app_opened", "route", 1),
            ("screen_viewed", "route", "default"),
            ("playback_started", "route", "default")
        ]
        for (event, key, value) in cases {
            let kept = try XCTUnwrap(AnalyticsAllowlist.allowedProperties(event: event, properties: [key: value]))
            XCTAssertNil(kept[key], "\(event).\(key) kept \(value)")
        }
    }

    func testAppOpenedKeepsAShortRouteName() throws {
        for route in [
            "default", "Amsterdam (NL)", "Washington, D.C.", "us-west_2.b", "Zürich", "Zu\u{0308}rich",
            "St. John's", "St. John’s", "東京", String(repeating: "a", count: 64)
        ] {
            let kept = try XCTUnwrap(AnalyticsAllowlist.allowedProperties(event: "app_opened", properties: ["entry": "direct", "route": route]))
            XCTAssertEqual(kept["route"] as? String, route)
        }
    }

    func testEveryTypedEventSurvivesTheAllowlistUnchanged() throws {
        for event in allEvents {
            let properties = ProductAnalyticsGate.commonProperties().merging(event.properties) { $1 }
            let kept = try XCTUnwrap(AnalyticsAllowlist.allowedProperties(event: event.name, properties: properties), event.name)
            XCTAssertEqual(kept as? [String: String], properties, "\(event) is not on the allowlist")
        }
    }

    /// Names and values as the Analytics event contract and the web app's
    /// `@putdotio/analytics` spell them, so one dashboard reads every app.
    func testEventsUseTheContractsNamesAndValues() throws {
        let video = AnalyticsEvent.Playback(media: .video, streamMethod: .hls, player: .avplayer)
        let expected: [(AnalyticsEvent, [String: String])] = [
            (.settingsChanged(.hideSubtitles, .init(true)), ["setting": "hide_subtitles", "value": "on"]),
            (.settingsChanged(.chromecastVideoPlaybackType, .init(.mp4)), ["setting": "chromecast_video_playback_type", "value": "mp4"]),
            (.settingsChanged(.sortBy, .changed), ["setting": "sort_by", "value": "changed"]),
            (.playbackStarted(video), ["media": "video", "stream_method": "hls", "player": "avplayer"]),
            (.playbackEnded(video, .under5m), ["media": "video", "stream_method": "hls", "player": "avplayer", "duration": "lt_5m"]),
            (.playbackFailed(video, .source), ["media": "video", "stream_method": "hls", "player": "avplayer", "error": "source"]),
            (.appOpened(.direct, route: "default"), ["entry": "direct", "route": "default"]),
            (.appOpened(.resume, route: nil), ["entry": "resume"]),
            (.appOpened(.deeplink, route: ""), ["entry": "deeplink", "route": "default"]),
            (.errorShown(.files), ["screen": "files", "error": "unknown"]),
            (.errorShown(.account), ["screen": "account", "error": "unknown"]),
            (.downloadStarted(.video), ["media": "video", "stream_method": "hls"]),
            (.downloadStarted(.audio), ["media": "audio", "stream_method": "progressive"]),
            (.downloadCompleted(.video), ["media": "video", "stream_method": "hls"]),
            (.downloadCompleted(.audio), ["media": "audio", "stream_method": "progressive"]),
            (.downloadFailed(.video, .network), ["media": "video", "stream_method": "hls", "error": "network"]),
            (.downloadFailed(.audio, .source), ["media": "audio", "stream_method": "progressive", "error": "source"])
        ]
        for (event, properties) in expected {
            XCTAssertEqual(event.properties, properties)
            let kept = try XCTUnwrap(AnalyticsAllowlist.allowedProperties(event: event.name, properties: properties))
            XCTAssertEqual(kept as? [String: String], properties)
        }
        XCTAssertEqual(ProductAnalyticsGate.commonProperties()["environment"], "production")

        let config = PutioSDKRequestConfig(apiConfig: PutioSDKConfig(clientID: "3001"), url: "/files/1", method: .get)
        for (status, error) in [(404, "source"), (402, "source"), (429, "source"), (503, "network"), (403, "unknown")] {
            let failure = PutioSDKError(
                request: PutioSDKErrorRequestInformation(config: config), statusCode: status, errorType: nil, message: "", underlyingError: URLError(.badServerResponse)
            )
            XCTAssertEqual(AnalyticsEvent.PlaybackError(failure).rawValue, error, "\(status)")
        }
        for (status, error) in [(404, "source"), (402, "source"), (429, "source"), (503, "network"), (408, "network"), (403, "unknown")] {
            let failure = DownloadSupport.ArtifactSaveError.httpStatus(status)
            XCTAssertEqual(AnalyticsEvent.PlaybackError(downloadError: failure).rawValue, error, "\(status)")
        }
        XCTAssertEqual(AnalyticsEvent.PlaybackError(downloadError: DownloadSupport.ArtifactSaveError.unresolvedDestination), .unknown)
        XCTAssertEqual(AnalyticsEvent.PlaybackError(downloadError: DownloadSupport.ArtifactSaveError.unsupportedMediaType), .unsupported)
        XCTAssertEqual(AnalyticsEvent.PlaybackError(downloadError: URLError(.networkConnectionLost)), .network)
    }

    func testBeforeSendStripsWhatTheSDKAndCallersAddOnTheWire() throws {
        let (gate, token) = makeGate()
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        var leaky: [String: Any] = [leak: leak, "screen": "files", "title": title, "url": leak, "$set": ["email": email]]
        for key in sdkKeys where !validSDKProperties.keys.contains(key) {
            leaky[key] = leak
        }

        try XCTUnwrap(gate.runningSDK).capture("screen_viewed", properties: leaky)
        let events = try waitForEvents(token: token, count: 1)

        let event = try XCTUnwrap(events.first)
        let body = String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
        for leaked in leaks {
            XCTAssertFalse(body.contains(leaked), "\(leaked) left the device: \(body)")
        }
        XCTAssertEqual(event["event"] as? String, "screen_viewed")
        XCTAssertEqual(event["distinct_id"] as? String, "1001")
        let properties = try XCTUnwrap(event["properties"] as? [String: Any])
        XCTAssertEqual(properties["screen"] as? String, "files")
        XCTAssertTrue(Set(properties.keys).isSubset(of: contractKeys(for: "screen_viewed")), "\(properties.keys)")
    }

    func testNoRequestBeforeSignInWithTheAnswerUnsetOrOff() throws {
        let (gate, token) = makeGate()
        gate.capture(.appOpened(.direct))

        for (accountID, enabled) in [(nil, nil), (1001, nil), (1001, false)] as [(Int?, Bool?)] {
            gate.update(accountID: accountID, productAnalyticsEnabled: enabled)
            allEvents.forEach(gate.capture)
            gate.settingDidSave(enabled: false)
        }
        spinRunLoop(seconds: 1)

        XCTAssertEqual(requests(token: token).map(\.url), [])
        XCTAssertNil(gate.runningSDK)
        XCTAssertFalse(FileManager.default.fileExists(atPath: gate.storageDirectory(token: token).path))

        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        gate.capture(.supportStarted)
        let events = try waitForEvents(token: token, count: 1)
        XCTAssertEqual(events.map { $0["event"] as? String }, ["support_started"], "an event from before the answer was sent")
    }

    func testOptInIdentifiesWithTheAccountIDWithoutIdentifyOrFlags() throws {
        let (gate, token) = makeGate()
        gate.capture(.appOpened(.direct))

        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        _ = try waitForEvents(token: token, count: 1)
        gate.capture(.screenViewed(.files))
        let events = try waitForEvents(token: token, count: 2)
        try waitForRemoteConfig(XCTUnwrap(gate.runningSDK))

        XCTAssertEqual(events.map { $0["event"] as? String }, ["app_opened", "screen_viewed"])
        XCTAssertEqual(Set(events.map { $0["distinct_id"] as? String }), ["1001"])
        let paths = requests(token: token).compactMap(\.url?.path)
        XCTAssertTrue(paths.contains("/array/\(token)/config"), "\(paths)")
        XCTAssertTrue(paths.contains("/i/v1/analytics/events"), "\(paths)")
        XCTAssertFalse(paths.contains { $0.hasPrefix("/flags") || $0.contains("push_subscriptions") }, "\(paths)")
        XCTAssertTrue(requests(token: token).allSatisfy { $0.url?.host == "burrow.put.io" })
        let properties = try XCTUnwrap(events.last?["properties"] as? [String: Any])
        XCTAssertEqual(properties["app"] as? String, "ios")
        XCTAssertEqual(properties["auth_state"] as? String, "signed_in")
        XCTAssertEqual(properties["$geoip_disable"] as? Bool, true)
    }

    func testOptOutStopsCaptureAndDeletesEverythingTheSDKStored() throws {
        let (gate, token) = makeGate()
        RecordingURLProtocol.hold(.config(token: token))
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        gate.capture(.screenViewed(.files))
        _ = try waitForEvents(token: token, count: 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: gate.storageDirectory(token: token).path))

        gate.settingDidSave(enabled: false)
        let sent = requests(token: token).count
        allEvents.forEach(gate.capture)
        spinRunLoop(seconds: 1)
        RecordingURLProtocol.release(.config(token: token))
        spinRunLoop(seconds: 1)

        let late = requests(token: token).dropFirst(sent).compactMap(\.url?.path)
        XCTAssertEqual(late.filter { $0 != "/array/\(token)/config" }, [], "a request left after the opt-out")
        XCTAssertFalse(gate.isCapturing)
        XCTAssertNil(gate.runningSDK)
        XCTAssertFalse(FileManager.default.fileExists(atPath: gate.storageDirectory(token: token).path))
        XCTAssertNil(UserDefaults.standard.object(forKey: "PHGVersionKey"))
        XCTAssertNil(UserDefaults.standard.object(forKey: "PHGBuildKeyV2"))
    }

    func testSwitchingAccountsStartsAFreshIdentity() throws {
        let (gate, token) = makeGate()
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        let first = try XCTUnwrap(gate.runningSDK)
        let (firstDevice, firstAnonymous) = (first.getDeviceId(), first.getAnonymousId())
        gate.capture(.screenViewed(.files))
        _ = try waitForEvents(token: token, count: 1)

        gate.update(accountID: 1002, productAnalyticsEnabled: true)
        let second = try XCTUnwrap(gate.runningSDK)
        gate.capture(.screenViewed(.account))
        let events = try waitForEvents(token: token, count: 2)

        XCTAssertFalse(first === second)
        XCTAssertEqual(second.getDistinctId(), "1002")
        XCTAssertNotEqual(second.getDeviceId(), firstDevice)
        XCTAssertNotEqual(second.getAnonymousId(), firstAnonymous)
        XCTAssertEqual(events.map { $0["distinct_id"] as? String }, ["1001", "1002"])
        XCTAssertFalse(events.contains { $0["event"] as? String == "$identify" })
    }

    func testAForegroundHoldsEventsUntilTheRefreshAnswers() throws {
        let (gate, token) = makeGate()
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        gate.capture(.screenViewed(.files))
        _ = try waitForEvents(token: token, count: 1)

        gate.awaitAnswer()
        gate.capture(.appOpened(.resume))
        spinRunLoop(seconds: 1)
        XCTAssertEqual(sentEvents(token: token).count, 1, "an open left before the refresh answered")
        gate.keepAnswer()
        _ = try waitForEvents(token: token, count: 2)

        // Turned off on another device while the app was away.
        gate.awaitAnswer()
        gate.capture(.appOpened(.resume))
        gate.update(accountID: 1001, productAnalyticsEnabled: false)
        spinRunLoop(seconds: 1)

        XCTAssertEqual(sentEvents(token: token).map { $0["event"] as? String }, ["screen_viewed", "app_opened"])
    }

    func testAHeldEventKeepsTheTimeItHappened() throws {
        let opened = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 600)
        var clock = opened
        let (gate, token) = makeGate(now: { clock })

        // The cold launch's open, then ten minutes offline before the account answers.
        gate.capture(.appOpened(.direct))
        clock += 600
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        _ = try waitForEvents(token: token, count: 1)
        gate.capture(.screenViewed(.files))
        let events = try waitForEvents(token: token, count: 2)

        XCTAssertEqual(events.map { ($0["timestamp"] as? String).flatMap(parsePostHogTimestamp) }, [opened, clock])
    }

    func testABackgroundWithoutAnOpenSinceTheStartIsDropped() throws {
        let (gate, token) = makeGate()
        gate.update(accountID: 1001, productAnalyticsEnabled: true)

        // The foreground began before the opt-in, so its length isn't the account's to send.
        gate.capture(.appBackgrounded(.over60m))
        gate.capture(.appOpened(.resume))
        _ = try waitForEvents(token: token, count: 1)
        gate.capture(.appBackgrounded(.under1m))
        let events = try waitForEvents(token: token, count: 2)

        XCTAssertEqual(events.map { $0["event"] as? String }, ["app_opened", "app_backgrounded"])
        XCTAssertEqual((events.last?["properties"] as? [String: Any])?["session_duration"] as? String, "lt_1m")
    }

    func testAnOptInWhileOpenSendsAnOpenTimedFromConsent() throws {
        var clock = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 600)
        let (gate, token) = makeGate(now: { clock }, route: { $0 == 1001 ? "europe" : nil })
        let session = AppSessionAnalytics(capture: gate.capture, now: { clock })

        gate.update(accountID: nil, productAnalyticsEnabled: nil)
        session.didBecomeActive()
        clock += 570
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        let consentAt = clock
        clock += 30
        session.didEnterBackground()
        let events = try waitForEvents(token: token, count: 2)

        XCTAssertEqual(events.map { $0["event"] as? String }, ["app_opened", "app_backgrounded"])
        XCTAssertEqual((events.first?["properties"] as? [String: Any])?["entry"] as? String, "direct")
        XCTAssertEqual((events.first?["properties"] as? [String: Any])?["route"] as? String, "europe")
        XCTAssertEqual((events.first?["timestamp"] as? String).flatMap(parsePostHogTimestamp), consentAt)
        XCTAssertEqual((events.last?["properties"] as? [String: Any])?["session_duration"] as? String, "lt_1m")
    }

    func testAnOptInFromSettingsDuringARefreshSendsOnlyTheConsentOpen() throws {
        var clock = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 600)
        let (gate, token) = makeGate(now: { clock })
        gate.update(accountID: 1001, productAnalyticsEnabled: false)

        gate.awaitAnswer()
        gate.capture(.appOpened(.resume))
        clock += 570
        gate.settingDidSave(enabled: true)
        let consentAt = clock
        clock += 30
        gate.capture(.appBackgrounded(.from5mTo15m))
        let events = try waitForEvents(token: token, count: 2)

        XCTAssertEqual(events.map { $0["event"] as? String }, ["app_opened", "app_backgrounded"])
        XCTAssertEqual((events.first?["properties"] as? [String: Any])?["entry"] as? String, "resume")
        XCTAssertEqual((events.first?["timestamp"] as? String).flatMap(parsePostHogTimestamp), consentAt)
        XCTAssertEqual((events.last?["properties"] as? [String: Any])?["session_duration"] as? String, "lt_1m")
    }

    func testARetryForTheSameAccountSendsNoSecondOpen() throws {
        let (gate, token) = makeGate()
        RecordingURLProtocol.hold(.batches(token: token))
        gate.capture(.appOpened(.direct))
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        _ = try waitForEvents(token: token, count: 1)

        gate.signOut(after: .sessionLoad)
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        gate.capture(.appBackgrounded(.under1m))
        RecordingURLProtocol.release(.batches(token: token))
        let events = try waitForEvents(token: token, count: 2)

        XCTAssertEqual(events.map { $0["event"] as? String }, ["app_opened", "app_backgrounded"])
        XCTAssertEqual(events.map { $0["distinct_id"] as? String }, ["1001", "1001"])
    }

    func testAnotherAccountAfterARetryGetsItsOwnOpen() throws {
        var clock = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 600)
        let (gate, token) = makeGate(now: { clock })
        gate.capture(.appOpened(.direct))
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        _ = try waitForEvents(token: token, count: 1)

        gate.signOut(after: .sessionLoad)
        gate.capture(.appBackgrounded(.under1m))
        clock += 570
        gate.capture(.appOpened(.resume))
        clock += 30
        gate.update(accountID: 1002, productAnalyticsEnabled: true)
        let events = try waitForEvents(token: token, count: 2)

        XCTAssertEqual(events.map { $0["event"] as? String }, ["app_opened", "app_opened"])
        XCTAssertEqual(events.map { $0["distinct_id"] as? String }, ["1001", "1002"])
        XCTAssertEqual((events.last?["timestamp"] as? String).flatMap(parsePostHogTimestamp), clock)
    }

    func testALoadThatFailsBeforeAnyAnswerTimesTheNextOpenFromConsent() throws {
        var clock = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 600)
        let (gate, token) = makeGate(now: { clock })
        gate.capture(.appOpened(.direct))
        clock += 600

        gate.signOut(after: .sessionLoad)
        gate.update(accountID: 1002, productAnalyticsEnabled: true)
        let events = try waitForEvents(token: token, count: 1)

        XCTAssertEqual((events.first?["timestamp"] as? String).flatMap(parsePostHogTimestamp), clock)
    }

    func testAResumeAfterHalfAnHourAwayOpensInANewSession() throws {
        var clock = Date().addingTimeInterval(-3600)
        let (gate, token) = makeGate(now: { clock })
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        gate.capture(.appOpened(.direct))
        clock += 60
        gate.capture(.appBackgrounded(.from1mTo5m))
        _ = try waitForEvents(token: token, count: 2)

        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        addTeardownBlock { NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil) }
        try XCTUnwrap(gate.runningSDK).endSession()
        clock = Date()
        gate.awaitAnswer()
        gate.capture(.appOpened(.resume))
        gate.keepAnswer()
        let events = try waitForEvents(token: token, count: 3)

        let sessions = events.map { $0["session_id"] as? String }
        let earlier = try XCTUnwrap(sessions[0])
        let resumed = try XCTUnwrap(sessions[2], "the resume open left without a session")
        XCTAssertNotEqual(resumed, earlier)
    }

    func testStorageThatCannotBeDeletedKeepsTheGateClosed() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ProductAnalyticsTests-\(UUID().uuidString)")
        let token = "phc_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        try FileManager.default.createDirectory(at: root.appending(path: token), withIntermediateDirectories: true)
        // A read-only parent keeps its token folder from being removed.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        let gate = ProductAnalyticsGate(environment: .init(
            token: token, isEligible: true, storageDirectory: root, urlSessionConfiguration: configuration, compression: .none
        ))
        addTeardownBlock { gate.update(accountID: nil, productAnalyticsEnabled: nil) }

        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        gate.capture(.screenViewed(.files))
        spinRunLoop(seconds: 1)

        XCTAssertNil(gate.runningSDK)
        XCTAssertEqual(requests(token: token).map(\.url), [])
    }

    func testASaveThatOutlivesItsSessionSendsNothing() throws {
        let (gate, token) = makeGate()
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        let session = AccountNoticeStore.shared.session

        // What signing out, then signing in again, does to the session.
        AccountNoticeStore.shared.clear()
        gate.capture(.settingsChanged(.sortBy, .changed), startedIn: session)
        gate.capture(.screenViewed(.files), startedIn: AccountNoticeStore.shared.session)
        let events = try waitForEvents(token: token, count: 1)

        XCTAssertEqual(events.map { $0["event"] as? String }, ["screen_viewed"])
    }

    func testAPlaybackThatOutlivesItsSessionSendsNothing() throws {
        let (gate, token) = makeGate()
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        let video = AnalyticsEvent.Playback(media: .video, streamMethod: .hls, player: .avplayer)
        let pictureInPicture = PlaybackAnalytics(video, fileID: 1, capture: gate.captureInCurrentSession())
        pictureInPicture.start()
        _ = try waitForEvents(token: token, count: 1)

        // Signed out and in again while Picture in Picture kept playing.
        AccountNoticeStore.shared.clear()
        pictureInPicture.didReachEnd()
        PlaybackAnalytics(video, fileID: 1, capture: gate.captureInCurrentSession()).fail(URLError(.timedOut))
        let events = try waitForEvents(token: token, count: 2)

        XCTAssertEqual(events.map { $0["event"] as? String }, ["playback_started", "playback_failed"])
    }

    func testAStartAfterAKilledLaunchDropsItsIdentity() throws {
        let (killed, token) = makeGate()
        killed.update(accountID: 1001, productAnalyticsEnabled: true)
        // As if the process died while capturing: the SDK's storage stays behind.
        try XCTUnwrap(killed.runningSDK).close()
        let folder = killed.storageDirectory(token: token)
        let writing = OSAllocatedUnfairLock(initialState: true)
        defer { writing.withLock { $0 = false } }
        Thread.detachNewThread {
            while writing.withLock({ $0 }) {
                try? Data("{}".utf8).write(to: folder.appending(path: "posthog.late-\(UUID().uuidString)"))
            }
        }

        let (relaunched, _) = makeGate(token: token)
        relaunched.update(accountID: 1002, productAnalyticsEnabled: true)
        writing.withLock { $0 = false }
        relaunched.capture(.screenViewed(.files))
        let events = try waitForEvents(token: token, count: 1)

        XCTAssertEqual(events.map { $0["distinct_id"] as? String }, ["1002"])
    }

    func testOnlyAPublicProjectTokenInTheAppStoreAppStartsTheSDK() throws {
        XCTAssertEqual(ProductAnalytics.projectToken("phc_SyntheticToken0123456789"), "phc_SyntheticToken0123456789")
        for unusable in ["", "$(PUTIO_POSTHOG_TOKEN)", "phc_", "phc_short", "phx_SyntheticToken0123456789", "phc_Synthetic Token 0123456789"] {
            XCTAssertNil(ProductAnalytics.projectToken(unusable), unusable)
        }
        XCTAssertNil(POSTHOG_PROJECT_TOKEN, "a Debug build carries a project token")

        XCTAssertTrue(ProductAnalytics.isEligible(bundleIdentifier: "com.putio.tvOS", isMockAPIEnabled: false, isRunningUnitTests: false))
        XCTAssertFalse(ProductAnalytics.isEligible(bundleIdentifier: "io.put.dev", isMockAPIEnabled: false, isRunningUnitTests: false))
        XCTAssertFalse(ProductAnalytics.isEligible(bundleIdentifier: "com.putio.tvOS", isMockAPIEnabled: true, isRunningUnitTests: false))
        XCTAssertFalse(ProductAnalytics.isEligible(bundleIdentifier: "com.putio.tvOS", isMockAPIEnabled: false, isRunningUnitTests: true))
        XCTAssertFalse(ProductAnalyticsGate.Environment.live.isEligible)

        for (gate, token) in [makeGate(token: nil), makeGate(eligible: false)] {
            gate.update(accountID: 1001, productAnalyticsEnabled: true)
            allEvents.forEach(gate.capture)
            XCTAssertNil(gate.runningSDK)
            spinRunLoop(seconds: 0.5)
            XCTAssertEqual(requests(token: token).map(\.url), [])
        }
    }

    func testScenesOpenOnceAndTimeTheSession() {
        var events: [AnalyticsEvent] = []
        var clock = Date(timeIntervalSince1970: 0)
        let session = AppSessionAnalytics(capture: { events.append($0) }, now: { clock })

        session.didOpenLink()
        session.willEnterForeground()
        session.didBecomeActive()
        session.didBecomeActive()
        clock += 400
        session.didEnterBackground()
        session.willEnterForeground()
        session.didBecomeActive()
        // A cold-launch link replays once the account loads, after the open it marked.
        session.didOpenLink()
        clock += 30
        session.didEnterBackground()
        session.willEnterForeground()
        session.didBecomeActive()

        XCTAssertEqual(events, [
            .appOpened(.deeplink), .appBackgrounded(.from5mTo15m), .appOpened(.resume), .appBackgrounded(.under1m), .appOpened(.resume)
        ])
    }

    func testAnOpenCarriesTheRouteOnlyOnceSettingsLoad() {
        var events: [AnalyticsEvent] = []
        var clock = Date(timeIntervalSince1970: 0)
        var route: String?
        let session = AppSessionAnalytics(capture: { events.append($0) }, route: { route }, now: { clock })

        // A fresh sign-in's cold launch opens before the account loads.
        session.didBecomeActive()
        clock += 30
        session.didEnterBackground()
        // Loaded, with no route ever picked.
        route = ""
        session.willEnterForeground()
        session.didBecomeActive()
        session.didEnterBackground()
        route = "Amsterdam (NL)"
        session.willEnterForeground()
        session.didBecomeActive()

        XCTAssertEqual(events.map(\.properties), [
            ["entry": "direct"], ["session_duration": "lt_1m"],
            ["entry": "resume", "route": "default"], ["session_duration": "lt_1m"],
            ["entry": "resume", "route": "Amsterdam (NL)"]
        ])
    }

    func testAnOpensRouteReachesTheWire() throws {
        let (gate, token) = makeGate()
        gate.update(accountID: 1001, productAnalyticsEnabled: true)
        gate.capture(.appOpened(.direct, route: "default"))
        gate.capture(.appOpened(.resume, route: "\(title) \(email)"))
        gate.capture(.appOpened(.resume, route: ""))
        gate.capture(.appOpened(.resume))
        let events = try waitForEvents(token: token, count: 4)

        let routes = events.map { ($0["properties"] as? [String: Any])?["route"] as? String }
        XCTAssertEqual(routes, ["default", nil, "default", nil])
    }

    func testPlaybackStartsOnceAndEndsOnlyAtTheEnd() {
        var events: [AnalyticsEvent] = []
        var clock = Date(timeIntervalSince1970: 0)
        let video = AnalyticsEvent.Playback(media: .video, streamMethod: .hls, player: .avplayer)
        let closedEarly = PlaybackAnalytics(video, fileID: 1, capture: { events.append($0) }, now: { clock })
        closedEarly.close()
        closedEarly.start()

        let playback = PlaybackAnalytics(video, fileID: 1, capture: { events.append($0) }, now: { clock })
        playback.start()
        playback.start()
        clock += 2000
        playback.didReachEnd()
        // The finished player stays open for an hour before it closes.
        clock += 3600
        playback.close()
        playback.fail(URLError(.timedOut))

        // Closed before the end: like the web app, no playback_ended.
        let closed = PlaybackAnalytics(video, fileID: 1, capture: { events.append($0) }, now: { clock })
        closed.start()
        closed.close()
        closed.didReachEnd()

        let failing = PlaybackAnalytics(video, fileID: 1, capture: { events.append($0) }, now: { clock })
        failing.fail(NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSLocalizedDescriptionKey: fileName]))
        failing.start()
        failing.didReachEnd()

        XCTAssertEqual(events, [
            .playbackStarted(video), .playbackEnded(video, .from30mTo90m),
            .playbackStarted(video),
            .playbackFailed(video, .media)
        ])
        XCTAssertEqual(AnalyticsEvent.PlaybackError(PutioSDKError.offline("/files/1")), .network)
        XCTAssertEqual(AnalyticsEvent.PlaybackError(URLError(.timedOut)), .network)
        XCTAssertEqual(AnalyticsEvent.PlaybackError(NSError(domain: "Missing Metadata", code: 0)), .unknown)
    }

    func testURLErrorsReadNetworkOnlyForTransportFailures() {
        let urlErrors: [(Int, AnalyticsEvent.PlaybackError)] = [
            (-1008, .source), (-1100, .source), (-1101, .source), (-1102, .source), (-1104, .source),
            (-1001, .network), (-1003, .network), (-1004, .network), (-1005, .network), (-1006, .network), (-1007, .network),
            (-1009, .network), (-1010, .network), (-1011, .network), (-1014, .network), (-1015, .network), (-1016, .network),
            (-1017, .network), (-1018, .network), (-1019, .network), (-1020, .network), (-1200, .network), (-1201, .network),
            (-1202, .network), (-1203, .network), (-1204, .network), (-1205, .network), (-1206, .network),
            (-1, .unknown), (-999, .unknown), (-1000, .unknown), (-1002, .unknown), (-1013, .unknown), (-1022, .unknown),
            (-1103, .unknown), (-2000, .unknown), (-3001, .unknown), (-3003, .unknown)
        ]
        for (code, playbackError) in urlErrors {
            XCTAssertEqual(AnalyticsEvent.PlaybackError(NSError(domain: NSURLErrorDomain, code: code)), playbackError, "\(code)")
        }
    }

    func testDownloadedVideoReachingForTheNetworkReadsSource() {
        var events: [AnalyticsEvent] = []
        let local = AnalyticsEvent.Playback(media: .video, streamMethod: .localFile, player: .avplayer)
        let hls = AnalyticsEvent.Playback(media: .video, streamMethod: .hls, player: .avplayer)
        let notConnectedToInternet = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)

        PlaybackAnalytics(local, fileID: 1, capture: { events.append($0) }, report: { _, _ in }).fail(notConnectedToInternet)
        PlaybackAnalytics(hls, fileID: 1, capture: { events.append($0) }, report: { _, _ in }).fail(notConnectedToInternet)

        XCTAssertEqual(events, [.playbackFailed(local, .source), .playbackFailed(hls, .network)])
        let codes = [
            NSURLErrorCannotFindHost, NSURLErrorResourceUnavailable, NSURLErrorNotConnectedToInternet,
            NSURLErrorUserAuthenticationRequired, NSURLErrorSecureConnectionFailed
        ]
        for code in codes {
            XCTAssertEqual(AnalyticsEvent.PlaybackError(NSError(domain: NSURLErrorDomain, code: code), streamMethod: .localFile), .source, "\(code)")
        }
        XCTAssertEqual(AnalyticsEvent.PlaybackError(NSError(domain: AVFoundationErrorDomain, code: AVError.mediaServicesWereReset.rawValue), streamMethod: .localFile), .media)
        XCTAssertEqual(AnalyticsEvent.PlaybackError(NSError(domain: "CoreMediaErrorDomain", code: -12971), streamMethod: .localFile), .media)
        XCTAssertEqual(AnalyticsEvent.PlaybackError(nil, streamMethod: .localFile), .unknown)
    }

    func testCastFailuresKeepTheirCause() {
        let expected: [(GCKErrorCode, AnalyticsEvent.PlaybackError)] = [
            (.networkError, .network), (.timeout, .network), (.networkNotReachable, .network), (.disconnected, .network),
            (.mediaLoadFailed, .media), (.mediaError, .media),
            (.invalidRequest, .unsupported), (.unsupportedFeature, .unsupported),
            (.cancelled, .unknown), (.unknown, .unknown)
        ]
        for (code, playbackError) in expected {
            XCTAssertEqual(AnalyticsEvent.PlaybackError(GCKError(code: code)), playbackError, "\(code.rawValue)")
        }
        XCTAssertEqual(AnalyticsEvent.PlaybackError(NSError(domain: kGCKErrorDomain, code: GCKErrorCode.timeout.rawValue)), .network)
    }

    func testACastEndsOnlyWhenItsOwnMediaSessionFinishes() {
        let cast = AnalyticsEvent.Playback(media: .video, streamMethod: .mp4, player: .chromecast)
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        var events: [AnalyticsEvent] = []
        let tracker = CastPlaybackTracker(capture: { event, _ in events.append(event) }, report: { _, _, _ in }, now: { clock })

        let unanswered = NSObject()
        tracker.loadStarted(unanswered, playback: cast, fileID: 1, session: 1)
        let load = NSObject()
        tracker.loadStarted(load, playback: cast, fileID: 1, session: 1)
        XCTAssertFalse(tracker.loadCompleted(unanswered, status: nil))
        XCTAssertTrue(tracker.loadCompleted(load, status: .init(playerState: .idle, idleReason: .interrupted, mediaSessionID: 0)))
        tracker.update(.init(playerState: .idle, idleReason: .finished, mediaSessionID: 0))
        tracker.update(.init(playerState: .buffering, mediaSessionID: 0))
        tracker.update(.init(playerState: .playing, mediaSessionID: 8))
        tracker.update(.init(playerState: .idle, idleReason: .interrupted, mediaSessionID: 7))
        clock += 2400
        tracker.update(.init(playerState: .idle, idleReason: .finished, mediaSessionID: 8))
        tracker.update(.init(playerState: .idle, idleReason: .finished, mediaSessionID: 8))

        XCTAssertEqual(events, [.playbackStarted(cast), .playbackEnded(cast, .from30mTo90m)])
    }

    func testACastThatStopsOrLosesItsSessionSendsNoEnd() {
        let cast = AnalyticsEvent.Playback(media: .video, streamMethod: .hls, player: .chromecast)
        var events: [AnalyticsEvent] = []
        let tracker = CastPlaybackTracker(capture: { event, _ in events.append(event) }, report: { _, _, _ in })

        for idleReason in [GCKMediaPlayerIdleReason.cancelled, .error, .interrupted] {
            let load = NSObject()
            tracker.loadStarted(load, playback: cast, fileID: 1, session: 1)
            XCTAssertTrue(tracker.loadCompleted(load, status: .init(playerState: .playing, mediaSessionID: 3)))
            tracker.update(.init(playerState: .idle, idleReason: idleReason, mediaSessionID: 3))
            tracker.update(.init(playerState: .idle, idleReason: .finished, mediaSessionID: 3))
        }
        let load = NSObject()
        tracker.loadStarted(load, playback: cast, fileID: 1, session: 1)
        XCTAssertTrue(tracker.loadCompleted(load, status: .init(playerState: .playing, mediaSessionID: 4)))
        tracker.sessionEnded()
        tracker.update(.init(playerState: .idle, idleReason: .finished, mediaSessionID: 4))

        XCTAssertEqual(events, Array(repeating: .playbackStarted(cast), count: 4))
    }

    func testAnEndFromAnotherThreadLeavesAfterTheStart() {
        let video = AnalyticsEvent.Playback(media: .video, streamMethod: .hls, player: .avplayer)
        let events = OSAllocatedUnfairLock(uncheckedState: [AnalyticsEvent]())
        let ending = DispatchGroup()
        var playback: PlaybackAnalytics?
        playback = PlaybackAnalytics(video, fileID: 1, capture: { event in
            if case .playbackStarted = event {
                // AVFoundation reports the end on its own thread while the start is on its way out.
                ending.enter()
                DispatchQueue.global().async {
                    playback?.didReachEnd()
                    ending.leave()
                }
                _ = ending.wait(timeout: .now() + 0.2)
            }
            events.withLock { $0.append(event) }
        })

        playback?.start()

        XCTAssertEqual(ending.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(events.withLock { $0 }, [.playbackStarted(video), .playbackEnded(video, .under5m)])
        playback = nil
    }

    private var validSDKProperties: [String: Any] {
        [
            "$lib": "posthog-ios", "$lib_version": "3.92.0", "$session_id": UUID().uuidString,
            "$is_identified": true, "$process_person_profile": true, "$geoip_disable": true
        ]
    }

    private func contractKeys(for event: String) -> Set<String> {
        Set(AnalyticsAllowlist.sdkProperties.keys)
            .union(AnalyticsAllowlist.commonProperties.keys)
            .union(AnalyticsAllowlist.patternProperties.keys)
            .union(AnalyticsAllowlist.eventPatternProperties[event].map { Array($0.keys) } ?? [])
            .union(AnalyticsAllowlist.eventProperties[event].map { Array($0.keys) } ?? [])
    }

    private var allEvents: [AnalyticsEvent] {
        let playbacks = AnalyticsEvent.Media.allCases.flatMap { media in
            AnalyticsEvent.StreamMethod.allCases.flatMap { method in
                AnalyticsEvent.Player.allCases.map { AnalyticsEvent.Playback(media: media, streamMethod: method, player: $0) }
            }
        }
        var events: [AnalyticsEvent] = [.supportStarted]
        events += AnalyticsEvent.Entry.allCases.map { AnalyticsEvent.appOpened($0) }
        events += AnalyticsEvent.Entry.allCases.map { AnalyticsEvent.appOpened($0, route: "default") }
        events += AnalyticsEvent.Entry.allCases.map { AnalyticsEvent.appOpened($0, route: "") }
        events += AnalyticsEvent.SessionDuration.allCases.map(AnalyticsEvent.appBackgrounded)
        events += AnalyticsEvent.Screen.allCases.map(AnalyticsEvent.screenViewed)
        events += AnalyticsEvent.Screen.allCases.map(AnalyticsEvent.errorShown)
        for media in AnalyticsEvent.Media.allCases {
            events += [.downloadStarted(media), .downloadCompleted(media)]
            events += AnalyticsEvent.PlaybackError.allCases.map { AnalyticsEvent.downloadFailed(media, $0) }
        }
        for setting in AnalyticsEvent.Setting.allCases {
            events += AnalyticsEvent.SettingValue.allCases.map { AnalyticsEvent.settingsChanged(setting, $0) }
        }
        for playback in playbacks {
            events.append(.playbackStarted(playback))
            events += AnalyticsEvent.PlaybackDuration.allCases.map { AnalyticsEvent.playbackEnded(playback, $0) }
            events += AnalyticsEvent.PlaybackError.allCases.map { AnalyticsEvent.playbackFailed(playback, $0) }
        }
        return events
    }

    /// A gate on a project token of its own, so no other test's SDK, requests,
    /// or storage are in the way.
    private func makeGate(
        token: String? = "phc_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))",
        eligible: Bool = true,
        now: @escaping () -> Date = Date.init,
        route: @escaping (Int) -> String? = { _ in nil }
    ) -> (ProductAnalyticsGate, String) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        let gate = ProductAnalyticsGate(environment: .init(
            token: token,
            isEligible: eligible,
            storageDirectory: URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? ""),
            urlSessionConfiguration: configuration,
            compression: .none,
            now: now,
            route: route
        ))
        gates.append(gate)
        addTeardownBlock { gate.update(accountID: nil, productAnalyticsEnabled: nil) }
        return (gate, token ?? "phc_none")
    }

    private func requests(token: String) -> [RecordingURLProtocol.Request] {
        RecordingURLProtocol.requests.filter { request in
            request.url?.path.contains(token) == true || request.token == token
        }
    }

    private func sentEvents(token: String) -> [[String: Any]] {
        requests(token: token).flatMap { $0.json?["batch"] as? [[String: Any]] ?? [] }
    }

    /// Set by the first wait that runs out, so a broken upload path fails
    /// the rest of the suite in seconds, well inside the CI job's limit.
    private static var aWaitTimedOut = false

    /// Returns as soon as the events arrive. The SDK uploads and writes its
    /// files on utility-QoS queues, which a busy CI runner has held for over
    /// 30 seconds, so the timeout only catches a request that never comes.
    /// Running out ends the test.
    private func waitForEvents(token: String, count: Int) throws -> [[String: Any]] {
        let deadline = Date().addingTimeInterval(Self.aWaitTimedOut ? 10 : 90)
        while sentEvents(token: token).count < count, Date() < deadline {
            // An event queued while a batch is in flight otherwise waits for
            // the SDK's 30-second flush timer.
            gates.forEach { $0.runningSDK?.flush() }
            spinRunLoop(seconds: 0.05)
        }
        let sent = sentEvents(token: token)
        guard sent.count >= count else {
            Self.aWaitTimedOut = true
            let stored = FileManager.default.subpaths(atPath: URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "").appending(path: token).path)
            throw MissingEvents(description: "\(sent.count) of \(count) events sent: \(requests(token: token).map(\.url)), stored: \(stored ?? [])")
        }
        XCTAssertEqual(sent.count, count, "\(requests(token: token).map(\.url))")
        return sent
    }

    private func waitForRemoteConfig(_ sdk: PostHogSDK) throws {
        var loaded: PostHogFeatureFlagsLoaded?
        let subscription = sdk.onFeatureFlags { loaded = $0 }
        defer { subscription.unsubscribe() }
        let deadline = Date().addingTimeInterval(Self.aWaitTimedOut ? 10 : 90)
        while loaded == nil, Date() < deadline {
            spinRunLoop(seconds: 0.05)
        }
        guard let loaded else {
            Self.aWaitTimedOut = true
            throw MissingEvents(description: "no /config reply: \(RecordingURLProtocol.requests.map(\.url))")
        }
        guard !loaded.errorsLoading else {
            throw MissingEvents(description: "the /config load failed: \(RecordingURLProtocol.requests.map(\.url))")
        }
    }

    private struct MissingEvents: Error, CustomStringConvertible {
        let description: String
    }

    private func spinRunLoop(seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}

/// Stands in for burrow.put.io: records each request with its body.
private final class RecordingURLProtocol: URLProtocol {
    struct Request {
        let url: URL?
        let body: Data?
        let authorization: String?

        var json: [String: Any]? {
            body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }

        var token: String? {
            authorization.flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil }
        }
    }

    private struct HeldLoad {
        let load: RecordingURLProtocol
        let thread: Thread
        let mode: RunLoop.Mode
    }

    enum Hold: Hashable {
        case batches(token: String)
        case config(token: String)
    }

    private struct Holds {
        var active: Set<Hold> = []
        var loads: [Hold: [HeldLoad]] = [:]
    }

    private static let configDelay: TimeInterval = 0.5
    private var isStopped = false
    private static let recorded = OSAllocatedUnfairLock(uncheckedState: [Request]())
    private static let holds = OSAllocatedUnfairLock(uncheckedState: Holds())

    static var requests: [Request] {
        recorded.withLock { $0 }
    }

    static func hold(_ hold: Hold) {
        holds.withLockUnchecked { _ = $0.active.insert(hold) }
    }

    static func release(_ hold: Hold) {
        let released = holds.withLockUnchecked { holds in
            holds.active.remove(hold)
            return holds.loads.removeValue(forKey: hold) ?? []
        }
        for held in released {
            held.load.perform(#selector(respond), on: held.thread, with: nil, waitUntilDone: false, modes: [held.mode.rawValue])
        }
    }

    static func reset() {
        recorded.withLock { $0.removeAll() }
        holds.withLockUnchecked { $0 = Holds() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let recorded = Request(
            url: request.url,
            body: request.httpBody ?? request.httpBodyStream.map(Self.read),
            authorization: request.value(forHTTPHeaderField: "Authorization")
        )
        Self.recorded.withLock { $0.append(recorded) }
        let isConfig = recorded.url?.path.hasSuffix("/config") == true
        let hold: Hold? = if isConfig {
            recorded.url.flatMap { $0.pathComponents.dropLast().last }.map { .config(token: $0) }
        } else {
            recorded.token.map { .batches(token: $0) }
        }
        let thread = Thread.current
        let mode = RunLoop.current.currentMode ?? .default
        let isHeld = Self.holds.withLockUnchecked { holds in
            guard let hold, holds.active.contains(hold) else { return false }
            holds.loads[hold, default: []].append(HeldLoad(load: self, thread: thread, mode: mode))
            return true
        }
        if isHeld { return }
        if isConfig {
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.configDelay) { [self] in
                perform(#selector(respond), on: thread, with: nil, waitUntilDone: false, modes: [mode.rawValue])
            }
        } else {
            respond()
        }
    }

    @objc private func respond() {
        guard !isStopped,
              let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(url.path.hasSuffix("/config") ? #"{"hasFeatureFlags":false}"#.utf8 : #"{"status":"Ok"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        isStopped = true
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private func parsePostHogTimestamp(_ value: String) -> Date? {
    for format in ["yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", "yyyy-MM-dd'T'HH:mm:ss'Z'"] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = format
        if let date = formatter.date(from: value) {
            return date
        }
    }
    return nil
}
