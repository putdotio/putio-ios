/// One playback's position saves: every 10 seconds once the player is ready
/// at its established position, at once on pause, seek, background and
/// error, and a final save when playback stops. A position the server already
/// holds is not sent again; a failed save is sent again on the next tick.
/// Nothing is saved while the account does not remember positions. Saves go
/// through the shared pipeline, which keeps them bounded and ordered per file.
///
/// The played rule comes from the pipeline when playback starts. Positions
/// under 5 seconds are not saved. A session that ends past the threshold, and
/// every ended event, writes 1. A file opened played saves nothing until
/// playback passes one minute. A file marked played during the session saves
/// nothing until playback moves back before the mark and passes one minute. A
/// file opened past the threshold writes 1.
@MainActor
public final class PutioVideoPositionReporter {
  public typealias Scheduler =
    @MainActor (
      Duration,
      @escaping @MainActor @Sendable () -> Void
    ) -> any PutioPositionReportSchedule

  public static let interval = Duration.seconds(10)

  public private(set) var isReady = false
  public private(set) var isPositionEstablished = false
  /// Set by the end save or the final sample; no later sample is reported
  /// until playback moves back into the item.
  public private(set) var hasReportedFinalPosition = false

  private let fileID: PutioFileID
  private let remembersPosition: Bool
  private let pipeline: PutioPlaybackPositionPipeline
  private let report: PutioPlaybackPositionReport
  private let currentPosition: @MainActor () -> Int?
  private let durationSeconds: @MainActor () -> Double?
  private let rule: PutioPlayedRule
  private let savedPosition: Int?
  private var isRewatching: Bool
  private var checksSavedPosition = false
  private let schedule: Scheduler
  private var activeSchedule: (any PutioPositionReportSchedule)?
  private var isStopped = false
  private var requestedPosition: Int?
  private var finalPosition: Int?
  private var markedPosition: Int?

  public init(
    fileID: PutioFileID,
    remembersPosition: Bool,
    pipeline: PutioPlaybackPositionPipeline,
    report: @escaping PutioPlaybackPositionReport,
    currentPosition: @escaping @MainActor () -> Int?,
    savedPosition: Int? = nil,
    durationSeconds: @escaping @MainActor () -> Double? = { nil },
    schedule: @escaping Scheduler = { interval, callback in
      PutioMonotonicPositionReportSchedule(interval: interval, callback: callback)
    }
  ) {
    self.fileID = fileID
    self.remembersPosition = remembersPosition
    self.pipeline = pipeline
    self.report = report
    self.currentPosition = currentPosition
    self.requestedPosition = savedPosition
    self.savedPosition = savedPosition
    self.durationSeconds = durationSeconds
    self.rule = pipeline.playedRule
    self.isRewatching = savedPosition == PutioPlayedRule.playedMarker
    self.schedule = schedule
  }

  /// The player is at the position it started from: after the resume seek
  /// finished, or at once when there is nothing to seek to.
  public func positionEstablished() {
    guard !isPositionEstablished else { return }
    isPositionEstablished = true
    checksSavedPosition = true
    healSavedPosition()
  }

  /// A saved position past the threshold writes 1 once the length is known.
  private func healSavedPosition() {
    guard checksSavedPosition, let savedPosition, !isRewatching else {
      checksSavedPosition = false
      return
    }
    let duration = durationSeconds()
    guard
      rule.isPastThreshold(
        positionSeconds: PutioPlayedRule.resumeSeconds(startFrom: savedPosition),
        durationSeconds: duration)
    else {
      if duration != nil { checksSavedPosition = false }
      return
    }
    checksSavedPosition = false
    isRewatching = true
    enqueue(PutioPlayedRule.playedMarker, preservesOrdering: true)
  }

  public func ready() {
    guard !isStopped else { return }
    isReady = true
    startReporting()
  }

  /// Starts the cadence. Samples taken before readiness are skipped.
  public func startReporting() {
    guard !isStopped, remembersPosition, isPositionEstablished, activeSchedule == nil else {
      return
    }
    activeSchedule = schedule(Self.interval) { [weak self] in
      self?.savePosition()
    }
  }

  public func savePosition() {
    guard !isStopped, isReady, isPositionEstablished else { return }
    guard !hasReportedFinalPosition else { return resendUnsavedFinalPosition() }
    guard let position = currentPosition(), let saved = sessionPosition(position, ends: false)
    else { return }
    enqueue(saved)
  }

  /// A save as the session pauses for good, such as the app going to the
  /// background: past the threshold it writes 1.
  public func saveEndingSession() {
    guard !isStopped, isReady, isPositionEstablished else { return }
    guard !hasReportedFinalPosition else { return resendUnsavedFinalPosition() }
    guard let position = currentPosition(), let saved = sessionPosition(position, ends: true)
    else { return }
    enqueue(saved)
  }

  public func playbackFailed() {
    savePosition()
    cancel()
  }

  /// Returns whether this end counts: only a ready player that reached its
  /// start position and has not ended already.
  public func playbackEnded() -> Bool {
    guard !isStopped, isReady, isPositionEstablished, !hasReportedFinalPosition else {
      return false
    }
    hasReportedFinalPosition = true
    guard remembersPosition else { return true }
    isRewatching = true
    markedPosition = currentPosition()
    finalPosition = PutioPlayedRule.playedMarker
    enqueue(PutioPlayedRule.playedMarker, preservesOrdering: true)
    return true
  }

  /// Returns whether playback moved back into the item after it ended, so
  /// samples and the final position count again.
  public func playbackRestarted() -> Bool {
    guard !isStopped, hasReportedFinalPosition else { return false }
    hasReportedFinalPosition = false
    finalPosition = nil
    return true
  }

  /// Takes the final sample, then ends the cadence. Call before the player
  /// lets go of its item.
  public func stop() {
    guard !isStopped else { return }
    if hasReportedFinalPosition {
      resendUnsavedFinalPosition()
    } else if isReady, isPositionEstablished, let position = currentPosition() {
      hasReportedFinalPosition = true
      if let saved = sessionPosition(position, ends: true) { enqueue(saved) }
    }
    cancel()
  }

  /// Ends the cadence without a final sample.
  public func cancel() {
    isStopped = true
    activeSchedule?.invalidate()
    activeSchedule = nil
  }

  private func sessionPosition(_ position: Int, ends: Bool) -> Int? {
    healSavedPosition()
    if ends, rule.isPastThreshold(positionSeconds: position, durationSeconds: durationSeconds()) {
      isRewatching = true
      markedPosition =
        requestedPosition == PutioPlayedRule.playedMarker
        ? min(markedPosition ?? position, position) : position
      return PutioPlayedRule.playedMarker
    }
    if let markedPosition {
      guard position < markedPosition - 1 else { return nil }
      self.markedPosition = nil
    }
    if isRewatching {
      guard position > PutioPlayedRule.rewatchSeconds else { return nil }
      isRewatching = false
    }
    return position >= PutioPlayedRule.minimumPositionSeconds ? position : nil
  }

  private func resendUnsavedFinalPosition() {
    guard let finalPosition, requestedPosition == nil else { return }
    enqueue(finalPosition, preservesOrdering: true)
  }

  private func enqueue(_ position: Int, preservesOrdering: Bool = false) {
    guard remembersPosition, preservesOrdering || position != requestedPosition else { return }
    requestedPosition = position
    let report = report
    pipeline.enqueue(
      fileID: fileID, position: position, preservesOrdering: preservesOrdering
    ) { [weak self] fileID, seconds in
      do {
        try await report(fileID, seconds)
        self?.saveSucceeded(seconds)
      } catch {
        self?.saveFailed(seconds)
        throw error
      }
    }
  }

  private func saveSucceeded(_ position: Int) {
    if requestedPosition == nil { requestedPosition = position }
  }

  private func saveFailed(_ position: Int) {
    if requestedPosition == position { requestedPosition = nil }
  }

  /// Whole seconds from a player clock reading; `nil` for readings that are
  /// not a real position.
  public nonisolated static func normalizedPosition(seconds: Double) -> Int? {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return nil }
    return Int(seconds.rounded(.down))
  }

  /// A reading within the last second counts as the end. HLS discontinuities
  /// at the end jump to the duration, which is not a restart.
  public nonisolated static func isAtEnd(positionSeconds: Double, durationSeconds: Double) -> Bool {
    guard positionSeconds.isFinite, durationSeconds.isFinite, durationSeconds > 0 else {
      return false
    }
    return positionSeconds >= durationSeconds - 1
  }
}
