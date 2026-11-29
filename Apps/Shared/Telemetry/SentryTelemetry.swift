import Foundation
import PutioCore
import Sentry
import os

/// The app's only Sentry entry point. `scripts/test.sh` rejects `import Sentry`
/// anywhere else, so only the SDK fills the contexts and user that
/// `allowlisted` keeps. `PutioDiagnostics` decides when it runs.
enum SentryTelemetry {
  private static let capturing = OSAllocatedUnfairLock(initialState: false)

  /// Also read by the SDK's callbacks, so a report racing a switch-off is dropped.
  static var isCapturing: Bool {
    get { capturing.withLock { $0 } }
    set { capturing.withLock { $0 = newValue } }
  }

  static let cacheDirectory = URL.cachesDirectory.appending(path: "io.put.diagnostics")

  /// The SDK holds its session delegate weakly.
  private static let transportGate = SentryTransportGate()

  /// `SentrySDK.close()` uploads cached envelopes and a final session without
  /// `beforeSend`. The transport gate cancels those uploads and the cache is
  /// deleted, so nothing recorded before a switch-off leaves later either.
  static func setCapturing(_ enabled: Bool, configuration: SentryConfiguration) {
    isCapturing = enabled
    if enabled {
      if !SentrySDK.isEnabled { SentrySDK.start(options: options(configuration)) }
    } else {
      if SentrySDK.isEnabled { SentrySDK.close() }
      try? FileManager.default.removeItem(at: cacheDirectory)
    }
  }

  static func options(_ configuration: SentryConfiguration) -> Options {
    let options = Options()
    options.dsn = configuration.dsn
    options.environment = configuration.environment
    options.enableAutoSessionTracking = true
    options.sessionTrackingIntervalMillis = 60000
    options.cacheDirectoryPath = cacheDirectory.path
    options.urlSessionDelegate = transportGate
    options.maxBreadcrumbs = 0
    options.enableCaptureFailedRequests = false
    options.tracePropagationTargets = []
    options.enableAppHangTracking = true
    options.appHangTimeoutInterval = 2
    options.enableReportNonFullyBlockingAppHangs = false
    #if os(iOS)
      options.enableMetricKit = true
      options.enableMetricKitRawPayload = false
    #endif
    options.beforeSend = { isCapturing ? allowlisted($0) : nil }
    return options
  }

  @discardableResult
  static func report(_ report: PutioPlaybackFailureReport) -> Bool {
    guard isCapturing, SentrySDK.isEnabled else { return false }
    SentrySDK.capture(event: event(for: report))
    return true
  }

  static func report(_ report: PutioDiagnosticReport) {
    guard isCapturing, SentrySDK.isEnabled else { return }
    SentrySDK.capture(event: event(for: report))
  }

  static func event(for report: PutioDiagnosticReport) -> Event {
    let event = Event(level: .warning)
    event.tags = report.tags
    return event
  }

  static func reportPushRegistrationFailure(_ error: any Error) {
    guard isCapturing, SentrySDK.isEnabled else { return }
    SentrySDK.capture(event: pushRegistrationFailureEvent(error))
  }

  static func pushRegistrationFailureEvent(_ error: any Error) -> Event {
    let event = Event(level: .warning)
    let exception = Exception(
      value: nil, type: "PushRegistrationFailure.\((error as NSError).code)")
    let mechanism = Mechanism(type: "push-registration")
    mechanism.handled = true
    exception.mechanism = mechanism
    event.exceptions = [exception]
    return event
  }

  static func event(for report: PutioPlaybackFailureReport) -> Event {
    let event = Event(level: report.isRescue ? .warning : .error)
    event.tags = report.tags
    return event
  }

  /// Copies listed fields into a new event, so unlisted ones, including any a
  /// Sentry upgrade adds to the event, stay on the device. Assumes tracing stays
  /// off: a transaction would lose its spans and trace state here.
  static func allowlisted(_ event: Event) -> Event {
    let sent = Event(level: event.level)
    sent.eventId = event.eventId
    sent.timestamp = event.timestamp
    sent.releaseName = event.releaseName
    sent.dist = event.dist
    sent.environment = event.environment
    sent.sdk = event.sdk
    sent.threads = event.threads
    sent.debugMeta = event.debugMeta
    sent.context = event.context?.filter { ["app", "device", "os", "runtime"].contains($0.key) }
    if PutioPlaybackFailureReport.isPlaybackFailure(tags: event.tags) {
      let tags = event.tags?.filter { PutioPlaybackFailureReport.tagKeys.contains($0.key) } ?? [:]
      sent.tags = tags
      sent.message = SentryMessage(formatted: PutioPlaybackFailureReport.message(tags: tags))
      sent.fingerprint = PutioPlaybackFailureReport.fingerprint(tags: tags)
      return sent
    }
    if PutioDiagnosticReport.event(tags: event.tags) != nil {
      let tags = event.tags?.filter { PutioDiagnosticReport.tagKeys.contains($0.key) } ?? [:]
      sent.tags = tags
      sent.message = SentryMessage(formatted: PutioDiagnosticReport.message(tags: tags))
      sent.fingerprint = PutioDiagnosticReport.fingerprint(tags: tags)
      return sent
    }
    sent.user = event.user?.userId.map(Sentry.User.init(userId:))
    sent.exceptions = event.exceptions?.map { exception in
      let kept = Exception(value: nil, type: exception.type)
      kept.threadId = exception.threadId
      kept.stacktrace = exception.stacktrace
      kept.mechanism = exception.mechanism.map { mechanism in
        let kept = Mechanism(type: mechanism.type)
        kept.handled = mechanism.handled
        kept.synthetic = mechanism.synthetic
        kept.meta = mechanism.meta
        return kept
      }
      return kept
    }
    return sent
  }
}

final class SentryTransportGate: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
    if !SentryTelemetry.isCapturing { task.cancel() }
  }
}
