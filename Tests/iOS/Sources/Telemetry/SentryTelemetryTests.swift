import PutioCore
import Sentry
import XCTest
import os

@testable import Putio

final class SentryTelemetryTests: XCTestCase {
  private let configuration = SentryConfiguration(info: [
    "PUTIO_SENTRY_ENABLED": "YES", "PUTIO_SENTRY_DSN": "https://synthetickey@relay.put.io/1",
  ])

  func testOnlyAllowlistedFieldsLeaveTheDevice() throws {
    let title = "Synthetic Feature Title"
    let fileName = "Synthetic.Feature.Title.2001.mkv"
    let host = "media.example.invalid"
    let token = "synthetic-token-5f1c9e"
    let leak =
      "\(title) /Documents/\(fileName) https://\(host)/hls/master.m3u8?oauth_token=\(token)"

    let event = Event(level: .error)
    event.message = SentryMessage(formatted: leak)
    event.logger = leak
    event.serverName = leak
    event.transaction = leak
    event.type = leak
    event.modules = [leak: leak]
    event.extra = [leak: leak]
    event.fingerprint = [leak]
    event.tags = [leak: leak]
    event.releaseName = "io.put.synthetic@1.0+1"
    event.context = [
      "os": ["name": "iOS"], "culture": [leak: leak], "user info": [leak: leak],
      "response": [leak: leak],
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
    event.exceptions = [
      {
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
      }()
    ]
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

    allowCapture(true)
    let options = SentryTelemetry.options(
      try XCTUnwrap(configuration), limit: SentryReportLimit())
    let sent = try XCTUnwrap(options.beforeSend?(event))
    let json = String(
      decoding: try JSONSerialization.data(withJSONObject: sent.serialize()), as: UTF8.self)

    for leaked in [title, fileName, host, token] {
      XCTAssertFalse(json.contains(leaked), "\(leaked) left the device: \(json)")
    }
    XCTAssertEqual(sent.exceptions?.first?.type, "NSURLErrorDomain")
    XCTAssertEqual(sent.exceptions?.first?.mechanism?.meta?.error?.code, -1009)
    XCTAssertEqual(sent.exceptions?.first?.threadId, 1)
    XCTAssertEqual(sent.exceptions?.first?.stacktrace?.frames.count, 1)
    XCTAssertEqual(sent.threads?.first?.threadId, 1)
    XCTAssertEqual(sent.debugMeta?.count, 1)
    XCTAssertEqual(sent.context?["os"]?["name"] as? String, "iOS")
    XCTAssertEqual(sent.user?.userId, "synthetic-installation")
    XCTAssertEqual(sent.releaseName, "io.put.synthetic@1.0+1")
  }

  func testAppRequestsCarryNoTraceHeaders() throws {
    let options = SentryTelemetry.options(
      try XCTUnwrap(configuration), limit: SentryReportLimit())
    XCTAssertTrue(options.tracePropagationTargets.isEmpty)
  }

  func testAPlaybackFailureSendsOnlyTheContractsTagsAndNoUser() throws {
    let source = PutioPlaybackSource(
      url: try XCTUnwrap(URL(string: "https://media.example.invalid/hls/master.m3u8")),
      startFromSeconds: 0,
      facts: PutioPlaybackFacts(method: .standard, sourceKind: .hls, deviceCheck: .skipped))
    let report = PutioPlaybackFailureReport(
      platform: .ios, fileID: PutioFileID(rawValue: 42), source: source,
      error: PutioPlayerError(
        avPlayerError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)),
      playbackStarted: true, outcome: .failed)
    let event = SentryTelemetry.event(for: report)
    event.tags?["roku_model"] = "synthetic"
    event.user = Sentry.User(userId: "synthetic-installation")

    allowCapture(true)
    let options = SentryTelemetry.options(
      try XCTUnwrap(configuration), limit: SentryReportLimit())
    let sent = try XCTUnwrap(options.beforeSend?(event))

    XCTAssertEqual(sent.level, .error)
    XCTAssertNil(sent.user)
    XCTAssertNil(sent.exceptions)
    XCTAssertNil(sent.tags?["roku_model"])
    XCTAssertEqual(sent.tags?["telemetry_event"], "playback_failure")
    XCTAssertEqual(sent.tags?["schema_version"], "2")
    XCTAssertEqual(sent.tags?["platform"], "ios")
    XCTAssertEqual(sent.tags?["failure_mode"], "network")
    XCTAssertEqual(sent.tags?["file_id"], "42")
    XCTAssertEqual(sent.message?.formatted, "playback failed: network")
    XCTAssertEqual(sent.fingerprint, ["ios", "failed", "network", "-1009"])
  }

  func testDiagnosticReportsSendOnlyTheirTagsAndNoUser() throws {
    let token = "synthetic-token-5f1c9e"
    let fileName = "Synthetic.Feature.Title.2001.mkv"
    let url = "https://media.example.invalid/download/\(fileName)?oauth_token=\(token)"
    let userID = "synthetic-user-7731"
    let leaking = NSError(
      domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
      userInfo: [
        NSLocalizedDescriptionKey: "\(fileName) \(token)", NSURLErrorFailingURLStringErrorKey: url,
        "user": userID,
      ])
    let reports: [(PutioDiagnosticReport, [String: String])] = [
      (
        .session(.restore, PutioTokenStoreError.keychainFailure(-25308)),
        [
          "telemetry_event": "session_failure", "phase": "restore", "cause": "secure_storage",
          "keychain_status": "-25308",
        ]
      ),
      (
        .session(.signIn, leaking),
        [
          "telemetry_event": "session_failure", "phase": "sign_in", "cause": "other",
          "error_domain": NSURLErrorDomain, "error_code": "-1001",
        ]
      ),
      (
        .offlineDownload("download", leaking),
        [
          "telemetry_event": "offline_download_failure", "cause": "download",
          "error_domain": NSURLErrorDomain,
          "error_code": "-1001",
        ]
      ),
      (
        .audioPlayback(.engine, leaking),
        [
          "telemetry_event": "audio_playback_failure", "phase": "engine",
          "error_domain": NSURLErrorDomain, "error_code": "-1001",
        ]
      ),
      (
        .supportLogin(leaking),
        [
          "telemetry_event": "support_login", "error_domain": NSURLErrorDomain,
          "error_code": "-1001",
        ]
      ),
    ]
    allowCapture(true)
    let options = SentryTelemetry.options(
      try XCTUnwrap(configuration), limit: SentryReportLimit())

    for (report, expected) in reports {
      let event = SentryTelemetry.event(for: report)
      event.tags?["file_name"] = fileName
      event.extra = ["url": url]
      event.user = Sentry.User(userId: userID)
      let sent = try XCTUnwrap(options.beforeSend?(event))
      let json = String(
        decoding: try JSONSerialization.data(withJSONObject: sent.serialize()), as: UTF8.self)

      for leaked in [token, fileName, "media.example.invalid", userID] {
        XCTAssertFalse(json.contains(leaked), "\(leaked) left the device: \(json)")
      }
      XCTAssertEqual(sent.level, .warning)
      XCTAssertNil(sent.user)
      for (key, value) in expected {
        XCTAssertEqual(sent.tags?[key], value, "\(report.tags) sent \(key)")
      }
      XCTAssertNil(sent.tags?["file_name"])
      XCTAssertEqual(sent.message?.formatted.hasPrefix(expected["telemetry_event"] ?? "-"), true)
    }
  }

  func testMetricKitSendsNoRawPayloadAndOnlyFullyBlockingHangsReport() throws {
    let options = SentryTelemetry.options(
      try XCTUnwrap(configuration), limit: SentryReportLimit())
    XCTAssertTrue(options.enableMetricKit)
    XCTAssertFalse(options.enableMetricKitRawPayload)
    XCTAssertTrue(options.enableAppHangTracking)
    XCTAssertEqual(options.appHangTimeoutInterval, 2)
    XCTAssertFalse(options.enableReportNonFullyBlockingAppHangs)
  }

  func testAReportIsNotSentWhileDiagnosticsAreOffOrSentryIsStopped() throws {
    let source = PutioPlaybackSource(
      url: try XCTUnwrap(URL(string: "https://media.example.invalid/stream")),
      startFromSeconds: 0,
      facts: PutioPlaybackFacts(method: .standard, sourceKind: .hls, deviceCheck: .skipped))
    let report = PutioPlaybackFailureReport(
      platform: .tvos, fileID: PutioFileID(rawValue: 42), source: source,
      error: PutioPlayerError(
        avPlayerError: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)),
      playbackStarted: true, outcome: .failed)
    XCTAssertFalse(SentrySDK.isEnabled)

    allowCapture(false)
    XCTAssertFalse(SentryTelemetry.report(report))
    allowCapture(true)
    XCTAssertFalse(SentryTelemetry.report(report))
  }

  func testARescueIsAWarningNamedByItsReason() throws {
    let source = PutioPlaybackSource(
      url: try XCTUnwrap(URL(string: "https://media.example.invalid/stream")),
      startFromSeconds: 0,
      facts: PutioPlaybackFacts(method: .directPlay, sourceKind: .original, deviceCheck: .pass))
    let report = PutioPlaybackFailureReport(
      platform: .ios, fileID: PutioFileID(rawValue: 42), source: source,
      error: PutioPlayerError(aetherKind: "softwarePipelineFailed", domain: nil, code: nil),
      playbackStarted: false, outcome: .rescued(reason: "decoder_error", to: .converted))

    allowCapture(true)
    let options = SentryTelemetry.options(
      try XCTUnwrap(configuration), limit: SentryReportLimit())
    let sent = try XCTUnwrap(options.beforeSend?(SentryTelemetry.event(for: report)))

    XCTAssertEqual(sent.level, .warning)
    XCTAssertEqual(sent.tags?["playback_outcome"], "rescued")
    XCTAssertEqual(sent.tags?["rescue_to"], "converted")
    XCTAssertEqual(sent.message?.formatted, "playback rescued: decoder_error")
  }

  func testSwitchingOffSendsNothingRecordedBefore() throws {
    let configuration = try XCTUnwrap(self.configuration)
    let options = SentryTelemetry.options(configuration, limit: SentryReportLimit())
    XCTAssertEqual(options.cacheDirectoryPath, SentryTelemetry.cacheDirectory.path)
    let pending = SentryTelemetry.cacheDirectory.appending(path: "envelopes/pending")
    try FileManager.default.createDirectory(
      at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("synthetic".utf8).write(to: pending)
    let gate = try XCTUnwrap(options.urlSessionDelegate as? URLSessionTaskDelegate)
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let envelope = try XCTUnwrap(URL(string: "https://relay.example.invalid/api/1/envelope/"))
    func upload() -> URLSessionTask {
      let task = session.dataTask(with: envelope)
      gate.urlSession?(session, didCreateTask: task)
      return task
    }

    allowCapture(true)
    XCTAssertNotNil(options.beforeSend?(Event(level: .error)))
    XCTAssertEqual(upload().state, .suspended)

    SentryTelemetry.setCapturing(false, configuration: configuration)

    XCTAssertNil(options.beforeSend?(Event(level: .error)))
    XCTAssertNotEqual(upload().state, .suspended, "an upload left while diagnostics were off")
    XCTAssertFalse(FileManager.default.fileExists(atPath: SentryTelemetry.cacheDirectory.path))
  }

  func testTwoErrorsTakingTurnsSendThreeReportsEach() throws {
    allowCapture(true)
    let send = try beforeSend()

    let sent = (0..<200).compactMap { send(error($0.isMultiple(of: 2) ? "First" : "Second")) }

    XCTAssertEqual(sent.count, 6)
  }

  func testALaunchSendsAtMostTwentyReports() throws {
    allowCapture(true)
    let send = try beforeSend()

    XCTAssertEqual((0..<200).compactMap { send(error("Error\($0)")) }.count, 20)
  }

  func testTheSamePlaybackFailureIsLimitedPerFile() throws {
    allowCapture(true)
    let send = try beforeSend()

    let first = try (0..<5).compactMap { _ in
      send(SentryTelemetry.event(for: try playbackFailure(fileID: 42)))
    }

    XCTAssertEqual(first.count, 3)
    XCTAssertEqual(Set(first.compactMap { $0.tags?["error_reference"] }).count, 3)
    XCTAssertNotNil(send(SentryTelemetry.event(for: try playbackFailure(fileID: 43))))
  }

  func testTheSameDiagnosticReportIsLimited() throws {
    allowCapture(true)
    let send = try beforeSend()
    func report(_ code: Int) -> Event {
      SentryTelemetry.event(for: .supportLogin(NSError(domain: "io.put.synthetic", code: code)))
    }

    XCTAssertEqual((0..<5).compactMap { _ in send(report(401)) }.count, 3)
    XCTAssertNotNil(send(report(500)))
  }

  func testCrashesAreNeverLimitedOrCounted() throws {
    allowCapture(true)
    let send = try beforeSend()
    func crash(_ level: SentryLevel, handled: NSNumber?) -> Event {
      let event = error("SIGABRT", level: level)
      event.exceptions?.first?.mechanism?.handled = handled
      return event
    }

    for _ in 0..<30 {
      XCTAssertNotNil(send(crash(.fatal, handled: false)))
      XCTAssertNotNil(send(crash(.fatal, handled: nil)))
      XCTAssertNotNil(send(crash(.error, handled: false)), "a MetricKit crash")
    }
    XCTAssertEqual((0..<50).compactMap { send(error("Error\($0)")) }.count, 20)
    XCTAssertNotNil(send(crash(.fatal, handled: false)))
  }

  func testReportsDroppedWhileDiagnosticsAreOffDoNotCount() throws {
    let send = try beforeSend()
    allowCapture(false)
    for _ in 0..<50 { XCTAssertNil(send(error("Synthetic"))) }

    allowCapture(true)
    XCTAssertEqual((0..<5).compactMap { _ in send(error("Synthetic")) }.count, 3)
  }

  func testSwitchingDiagnosticsOffAndOnKeepsTheLaunchLimit() throws {
    allowCapture(true)
    let limit = SentryReportLimit()
    let before = try beforeSend(limit)
    XCTAssertEqual((0..<5).compactMap { _ in before(error("Synthetic")) }.count, 3)

    XCTAssertNil(try beforeSend(limit)(error("Synthetic")))
  }

  func testConcurrentReportsStayWithinTheLimit() throws {
    let limit = SentryReportLimit()
    let allowed = OSAllocatedUnfairLock(initialState: 0)

    DispatchQueue.concurrentPerform(iterations: 2_000) { index in
      let event = Event(level: .error)
      event.exceptions = [Exception(value: nil, type: "Error\(index % 50)")]
      if limit.allows(event) { allowed.withLock { $0 += 1 } }
    }

    XCTAssertEqual(allowed.withLock { $0 }, 20)
  }

  func testAPlaybackFailureOverTheLimitIsNotReportedAsSent() throws {
    allowCapture(true)
    let options = SentryTelemetry.options(
      try XCTUnwrap(configuration), limit: SentryReportLimit())
    options.dsn = "https://synthetickey@relay.example.invalid/1"
    options.enableCrashHandler = false
    options.enableAutoSessionTracking = false
    options.enableAppHangTracking = false
    options.enableWatchdogTerminationTracking = false
    options.enableMetricKit = false
    options.enableSwizzling = false
    SentrySDK.start(options: options)
    addTeardownBlock {
      SentrySDK.close()
      try? FileManager.default.removeItem(at: SentryTelemetry.cacheDirectory)
    }

    let sent = try (0..<4).map { _ in SentryTelemetry.report(try playbackFailure(fileID: 42)) }

    XCTAssertEqual(sent, [true, true, true, false])
  }

  private func beforeSend(_ limit: SentryReportLimit = SentryReportLimit()) throws
    -> (Event) -> Event?
  {
    try XCTUnwrap(
      SentryTelemetry.options(try XCTUnwrap(configuration), limit: limit).beforeSend)
  }

  private func error(_ type: String, level: SentryLevel = .error) -> Event {
    let event = Event(level: level)
    let exception = Exception(value: nil, type: type)
    exception.mechanism = Mechanism(type: "synthetic")
    event.exceptions = [exception]
    return event
  }

  private func playbackFailure(fileID: Int) throws -> PutioPlaybackFailureReport {
    PutioPlaybackFailureReport(
      platform: .tvos, fileID: PutioFileID(rawValue: fileID),
      source: PutioPlaybackSource(
        url: try XCTUnwrap(URL(string: "https://media.example.invalid/stream")),
        startFromSeconds: 0,
        facts: PutioPlaybackFacts(method: .standard, sourceKind: .hls, deviceCheck: .skipped)),
      error: PutioPlayerError(
        avPlayerError: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)),
      playbackStarted: true, outcome: .failed)
  }

  private func allowCapture(_ enabled: Bool) {
    let previous = SentryTelemetry.isCapturing
    SentryTelemetry.isCapturing = enabled
    addTeardownBlock { SentryTelemetry.isCapturing = previous }
  }
}
