import Foundation
import XCTest

@testable import PutioDomain

@MainActor
private final class ManualSchedule: PutioPositionReportSchedule {
  let interval: Duration
  private(set) var invalidated = false
  private let callback: @MainActor @Sendable () -> Void

  init(interval: Duration, callback: @escaping @MainActor @Sendable () -> Void) {
    self.interval = interval
    self.callback = callback
  }

  func invalidate() { invalidated = true }

  /// Fires like a schedule that missed its cancellation would.
  func tick() { callback() }
}

@MainActor
private final class ReporterHarness {
  var position: Int? = 0
  private(set) var schedules: [ManualSchedule] = []
  private(set) var reported: [Int] = []
  private(set) var attempted: [Int] = []
  var failingSaves = 0
  var saveError = PutioRuntimeError.invalidResponse
  let pipeline = PutioPlaybackPositionPipeline()
  let fileID = PutioFileID(rawValue: 7)

  func reporter(
    remembersPosition: Bool = true,
    savedPosition: Int? = nil,
    durationSeconds: Double? = nil
  ) -> PutioVideoPositionReporter {
    PutioVideoPositionReporter(
      fileID: fileID,
      remembersPosition: remembersPosition,
      pipeline: pipeline,
      report: { [weak self] _, seconds in try self?.save(seconds) },
      currentPosition: { [weak self] in self?.position },
      savedPosition: savedPosition,
      durationSeconds: { durationSeconds },
      schedule: { [weak self] interval, callback in
        let schedule = ManualSchedule(interval: interval, callback: callback)
        self?.schedules.append(schedule)
        return schedule
      }
    )
  }

  func drain() async {
    await pipeline.waitForPendingReports(fileID: fileID)
  }

  private func save(_ seconds: Int) throws {
    attempted.append(seconds)
    if failingSaves > 0 {
      failingSaves -= 1
      throw saveError
    }
    reported.append(seconds)
  }
}

final class PutioVideoResumePromptTests: XCTestCase {
  func testPromptAppearsOnlyWithAnUnwatchedRememberedPositionAndDuration() {
    XCTAssertNotNil(
      PutioVideoResumePrompt(
        startFromSeconds: 90, durationSeconds: 5400, remembersPosition: true, rule: .default))
    XCTAssertNil(
      PutioVideoResumePrompt(
        startFromSeconds: 90, durationSeconds: 5400, remembersPosition: false, rule: .default))
    XCTAssertNil(
      PutioVideoResumePrompt(
        startFromSeconds: 0, durationSeconds: 5400, remembersPosition: true, rule: .default))
    XCTAssertNil(
      PutioVideoResumePrompt(
        startFromSeconds: 5130, durationSeconds: 5400, remembersPosition: true, rule: .default),
      "a watched position")
    XCTAssertNil(
      PutioVideoResumePrompt(
        startFromSeconds: 90, durationSeconds: nil, remembersPosition: true, rule: .default))
    XCTAssertNil(
      PutioVideoResumePrompt(
        startFromSeconds: 90, durationSeconds: 0, remembersPosition: true, rule: .default))
    XCTAssertNil(
      PutioVideoResumePrompt(
        startFromSeconds: 90, durationSeconds: .infinity, remembersPosition: true, rule: .default))
  }

  func testChoicesStartAtThePositionOrTheBeginningAndPreviewTheirProgress() throws {
    let prompt = try XCTUnwrap(
      PutioVideoResumePrompt(
        startFromSeconds: 1350, durationSeconds: 5400, remembersPosition: true, rule: .default)
    )
    XCTAssertEqual(prompt.startSeconds(for: .resume), 1350)
    XCTAssertEqual(prompt.startSeconds(for: .startOver), 0)
    XCTAssertEqual(prompt.progress(for: .resume), 0.25, accuracy: 0.0001)
    XCTAssertEqual(prompt.progress(for: .startOver), 0)
  }

  func testOneCopySetUsesThePlaybackClockAndVoiceOverHearsADuration() throws {
    let short = try XCTUnwrap(
      PutioVideoResumePrompt(
        startFromSeconds: 1931, durationSeconds: 5400, remembersPosition: true, rule: .default)
    )
    XCTAssertEqual(
      PutioVideoResumePrompt.question(positionSeconds: short.positionSeconds), "Resume from 32:11?")
    XCTAssertEqual(
      PutioVideoResumePrompt.resumeAccessibilityLabel(positionSeconds: short.positionSeconds),
      "Resume from 32 minutes, 11 seconds")
    let long = try XCTUnwrap(
      PutioVideoResumePrompt(
        startFromSeconds: 3725, durationSeconds: 7200, remembersPosition: true, rule: .default)
    )
    XCTAssertEqual(
      PutioVideoResumePrompt.question(positionSeconds: long.positionSeconds), "Resume from 1:02:05?"
    )
    XCTAssertEqual(PutioVideoResumePrompt.question(positionSeconds: 37), "Resume from 0:37?")
    XCTAssertEqual(PutioVideoResumePrompt.resumeTitle, "Resume")
    XCTAssertEqual(PutioVideoResumePrompt.startOverTitle, "Start over")
  }

  func testThePlaybackClockDropsTheHourUnderAnHour() {
    XCTAssertEqual(
      [0, 37, 599, 3599, 3600, 3723, 36_000].map { PutioPlaybackClock.text(seconds: $0) },
      ["0:00", "0:37", "9:59", "59:59", "1:00:00", "1:02:03", "10:00:00"])
    XCTAssertEqual(PutioPlaybackClock.text(-.infinity), "0:00")
    XCTAssertEqual(PutioPlaybackClock.text(59.9), "0:59")
  }
}

final class PutioVideoStartTests: XCTestCase {
  func testAsksOnlyForAPositionAboveZeroAndBelowTheWatchedMarkWithTheSettingOn() {
    func asks(_ saved: Int, _ duration: Double?, remembers: Bool = true) -> Bool {
      PutioVideoStart.asksWhereToStart(
        savedSeconds: saved, durationSeconds: duration, remembersPosition: remembers,
        rule: .default)
    }
    XCTAssertFalse(asks(0, 5400), "no saved position")
    XCTAssertFalse(asks(1, 5400), "played")
    XCTAssertFalse(asks(4, 5400), "not started")
    XCTAssertTrue(asks(5, 5400), "the 5 second floor")
    XCTAssertTrue(asks(1122, 5400), "mid-file")
    XCTAssertTrue(asks(4859, 5400), "just below 90%")
    XCTAssertFalse(asks(4860, 5400), "90%")
    XCTAssertFalse(asks(5184, 5400), "96%")
    XCTAssertFalse(asks(1122, 5400, remembers: false), "setting off")
    XCTAssertTrue(asks(1122, nil), "an unknown length cannot be watched")
  }

  func testStartOverPlaysFromZeroAndResumeKeepsTheSavedPosition() {
    let url = URL(string: "https://media.example.test/video.m3u8")!
    let saved = PutioPlaybackSource(url: url, startFromSeconds: 1122)
    XCTAssertEqual(PutioVideoStart.source(saved, startingWith: .resume), saved)
    XCTAssertEqual(
      PutioVideoStart.source(saved, startingWith: .startOver),
      PutioPlaybackSource(url: url, startFromSeconds: 0))
  }

  @MainActor
  func testThePlayerAsksOnlyShortOfTheWatchedMarkAndAWatchedPositionPlaysFromTheStart()
    async throws
  {
    let url = try XCTUnwrap(URL(string: "https://media.example.test/video.m3u8"))
    func start(_ saved: Int, _ duration: Double?, remembers: Bool = true) async -> (
      asked: (Int, Double?)?, source: PutioPlaybackSource
    ) {
      var asked: (Int, Double?)?
      let choose = PutioVideoStart.choice(
        for: .asksInPlayer, remembersPosition: remembers, rule: .default,
        durationSeconds: { _ in duration },
        ask: {
          asked = ($0, $1)
          return .resume
        })
      let source = await choose(PutioPlaybackSource(url: url, startFromSeconds: saved), false)
      return (asked, source)
    }
    let asked = await start(4859, 5400)
    XCTAssertEqual(asked.asked?.0, 4859, "just below 90%")
    XCTAssertEqual(asked.asked?.1, 5400)
    for (saved, duration, remembers, label) in [
      (4860, 5400.0, true, "90%"), (600, 590, true, "past the end"),
      (1122, 5400, false, "setting off"), (0, 5400, true, "no saved position"),
      (1, 5400, true, "played"),
    ] {
      let result = await start(saved, duration, remembers: remembers)
      XCTAssertNil(result.asked, label)
      XCTAssertEqual(result.source.startFromSeconds, saved, label)
    }
    let unknown = await start(1122, nil)
    XCTAssertEqual(unknown.asked?.0, 1122, "an unknown length cannot be watched")
    XCTAssertNil(unknown.asked?.1)
  }

  @MainActor
  func testAnOriginalAVFoundationCannotMeasureUsesPutioMetadataForTheWatchedMark() async throws {
    let url = try XCTUnwrap(URL(string: "https://media.example.test/original.mkv"))
    func start(_ saved: Int, metadata: Double?) async -> (
      asked: (Int, Double?)?, source: PutioPlaybackSource
    ) {
      var asked: (Int, Double?)?
      let choose = PutioVideoStart.choice(
        for: .asksInPlayer, remembersPosition: true, rule: .default, durationSeconds: { _ in nil },
        metadataDurationSeconds: { metadata },
        ask: {
          asked = ($0, $1)
          return .resume
        })
      let source = await choose(PutioPlaybackSource(url: url, startFromSeconds: saved), false)
      return (asked, source)
    }
    let watched = await start(5300, metadata: 5400)
    XCTAssertNil(watched.asked, "a watched original plays without asking")
    XCTAssertEqual(watched.source.startFromSeconds, 5300)
    let partway = await start(1122, metadata: 5400)
    XCTAssertEqual(partway.asked?.0, 1122)
    XCTAssertEqual(partway.asked?.1, 5400, "the prompt previews progress against put.io's length")
  }

  @MainActor
  func testPutioMetadataIsAskedOnlyWithoutAUsableLength() async throws {
    let url = try XCTUnwrap(URL(string: "https://media.example.test/original.mkv"))
    var lookups = 0
    func start(_ saved: Int, measured: Double?) async -> (Int, Double?)? {
      var asked: (Int, Double?)?
      let choose = PutioVideoStart.choice(
        for: .asksInPlayer, remembersPosition: true, rule: .default,
        durationSeconds: { _ in measured },
        metadataDurationSeconds: {
          lookups += 1
          return 5400
        },
        ask: {
          asked = ($0, $1)
          return .resume
        })
      _ = await choose(PutioPlaybackSource(url: url, startFromSeconds: saved), false)
      return asked
    }
    let measured = await start(1122, measured: 2000)
    XCTAssertEqual(measured?.1, 2000, "a measured length wins over put.io's")
    XCTAssertEqual(lookups, 0)
    let zero = await start(5300, measured: 0)
    XCTAssertNil(zero, "a zero length falls back to put.io's")
    XCTAssertEqual(lookups, 1)
  }

  @MainActor
  func testACancelledStartNeverAsks() async throws {
    let url = try XCTUnwrap(URL(string: "https://media.example.test/original.mkv"))
    var asked = false
    let choose = PutioVideoStart.choice(
      for: .asksInPlayer, remembersPosition: true, rule: .default, durationSeconds: { _ in nil },
      metadataDurationSeconds: {
        withUnsafeCurrentTask { $0?.cancel() }
        return nil
      },
      ask: { _, _ in
        asked = true
        return .startOver
      })
    let source = await Task { @MainActor in
      await choose(PutioPlaybackSource(url: url, startFromSeconds: 1122), false)
    }.value
    XCTAssertFalse(asked, "a cancelled start must not answer a newer prompt")
    XCTAssertEqual(source.startFromSeconds, 1122)
  }

  func testRouteCarriesTheChoiceMade() {
    let route = PutioVideoRoute(
      id: PutioFileID(rawValue: 7), parentID: PutioFileID(rawValue: 1), title: "Movie.mkv")
    XCTAssertEqual(route.start, .asksAfterConversion)
    XCTAssertEqual(route.starting(with: .startOver).start, .chosen(.startOver))
    XCTAssertEqual(route.starting(with: .resume).start, .chosen(.resume))
  }
}

@MainActor
final class PutioVideoResumePrompterTests: XCTestCase {
  func testAnAnswerReachesTheAskerAndClosesThePrompt() async {
    let prompter = PutioVideoResumePrompter()
    let asking = Task { await prompter.ask(positionSeconds: 1122) }
    while !prompter.isAsking { await Task.yield() }
    XCTAssertEqual(prompter.positionSeconds, 1122)
    XCTAssertNil(prompter.prompt, "no length, no progress preview")
    prompter.answer(.startOver)
    let measured = Task { await prompter.ask(positionSeconds: 1122, durationSeconds: 4488) }
    while !prompter.isAsking { await Task.yield() }
    XCTAssertEqual(prompter.prompt?.progress(for: .resume) ?? 0, 0.25, accuracy: 0.0001)
    prompter.answer(.resume)
    _ = await measured.value
    let choice = await asking.value
    XCTAssertEqual(choice, .startOver)
    XCTAssertFalse(prompter.isAsking)
  }

  func testDismissingOrCancellingAnswersNothing() async {
    let prompter = PutioVideoResumePrompter()
    let dismissed = Task { await prompter.ask(positionSeconds: 60) }
    while !prompter.isAsking { await Task.yield() }
    prompter.answer(nil)
    let dismissedChoice = await dismissed.value
    XCTAssertNil(dismissedChoice)

    let cancelled = Task { await prompter.ask(positionSeconds: 60) }
    while !prompter.isAsking { await Task.yield() }
    cancelled.cancel()
    let cancelledChoice = await cancelled.value
    XCTAssertNil(cancelledChoice)
    XCTAssertFalse(prompter.isAsking)
  }
}

@MainActor
final class PutioVideoPositionReporterTests: XCTestCase {
  func testSamplesOnTheTenSecondCadenceOnlyOnceReady() async throws {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.startReporting()
    let schedule = try XCTUnwrap(harness.schedules.first)
    XCTAssertEqual(schedule.interval, .seconds(10))

    harness.position = 4
    schedule.tick()
    await harness.drain()
    XCTAssertEqual(harness.reported, [], "a sample before readiness is not a position")

    reporter.ready()
    XCTAssertEqual(harness.schedules.count, 1, "readiness keeps the running cadence")
    harness.position = 10
    schedule.tick()
    await harness.drain()
    harness.position = 20
    schedule.tick()
    await harness.drain()
    XCTAssertEqual(harness.reported, [10, 20])
  }

  func testPauseSeekAndBackgroundSaveAtOnceAndAHeldPositionIsNotSentAgain() async throws {
    let harness = ReporterHarness()
    let reporter = harness.reporter(savedPosition: 90)
    reporter.positionEstablished()
    reporter.ready()
    let schedule = try XCTUnwrap(harness.schedules.first)

    harness.position = 90
    reporter.savePosition()
    await harness.drain()
    XCTAssertEqual(harness.attempted, [], "the server already holds the start position")

    harness.position = 94
    reporter.savePosition()
    await harness.drain()
    schedule.tick()
    reporter.savePosition()
    await harness.drain()
    XCTAssertEqual(harness.attempted, [94], "a paused player saves once")

    harness.position = 300
    reporter.savePosition()
    await harness.drain()
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [94, 300])
  }

  func testAFailedSaveIsSentAgainOnTheNextTick() async throws {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.ready()
    let schedule = try XCTUnwrap(harness.schedules.first)

    harness.failingSaves = 1
    harness.position = 40
    reporter.savePosition()
    await harness.drain()
    XCTAssertEqual(harness.reported, [])
    schedule.tick()
    await harness.drain()
    XCTAssertEqual(harness.attempted, [40, 40])
    XCTAssertEqual(harness.reported, [40])
  }

  func testASaveThatLandsOnTheTransientRetryIsNotSentAgain() async throws {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.ready()
    let schedule = try XCTUnwrap(harness.schedules.first)

    harness.failingSaves = 1
    harness.saveError = .transient
    harness.position = 40
    reporter.savePosition()
    await harness.drain()
    schedule.tick()
    await harness.drain()
    XCTAssertEqual(harness.attempted, [40, 40])
    XCTAssertEqual(harness.reported, [40])
  }

  func testPlaybackFailureSavesThePositionAndEndsTheCadence() async throws {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.ready()
    let schedule = try XCTUnwrap(harness.schedules.first)
    harness.position = 61
    reporter.playbackFailed()
    XCTAssertTrue(schedule.invalidated)
    harness.position = 70
    schedule.tick()
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [61])
  }

  func testAFailedEndSaveIsSentAgainOnTheNextTick() async throws {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.ready()
    let schedule = try XCTUnwrap(harness.schedules.first)

    harness.failingSaves = 1
    harness.position = 590
    XCTAssertTrue(reporter.playbackEnded())
    await harness.drain()
    XCTAssertEqual(harness.reported, [])
    schedule.tick()
    await harness.drain()
    XCTAssertEqual(harness.attempted, [1, 1])
    XCTAssertEqual(harness.reported, [1])
    schedule.tick()
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.attempted, [1, 1])
  }

  func testNoCadenceBeforeThePositionIsEstablished() async {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.ready()
    XCTAssertTrue(harness.schedules.isEmpty, "a pending resume seek must not report position 0")
    reporter.positionEstablished()
    reporter.startReporting()
    XCTAssertEqual(harness.schedules.count, 1)
  }

  func testStopFlushesTheExitPositionOnceAndEndsTheCadence() async throws {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.ready()
    let schedule = try XCTUnwrap(harness.schedules.first)
    harness.position = 42
    reporter.stop()
    reporter.stop()
    XCTAssertTrue(schedule.invalidated)
    harness.position = 50
    schedule.tick()
    await harness.drain()
    XCTAssertEqual(harness.reported, [42])
  }

  func testStopBeforeReadinessKeepsTheServerPosition() async {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    harness.position = 0
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [], "a teardown during the resume seek must not erase it")
  }

  func testEndWritesPlayedAndTheExitDoesNotRestoreTheDuration() async {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.ready()
    harness.position = 590
    XCTAssertTrue(reporter.playbackEnded())
    XCTAssertFalse(reporter.playbackEnded(), "one end per pass")
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1])
  }

  func testRestartAfterTheEndReportsTheNewExitPosition() async {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.ready()
    harness.position = 600
    XCTAssertTrue(reporter.playbackEnded())
    XCTAssertTrue(reporter.playbackRestarted())
    XCTAssertFalse(reporter.playbackRestarted())
    harness.position = 90
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1, 90])
  }

  func testAReplayAfterTheEndKeepsThePlayedMarkUntilOneMinute() async {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.ready()
    XCTAssertTrue(reporter.playbackEnded())
    XCTAssertTrue(reporter.playbackRestarted())
    harness.position = 15
    reporter.savePosition()
    harness.position = 40
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1], "a replay under one minute keeps the played mark")
  }

  func testRememberPositionOffReportsNothingButStillCountsTheEnd() async {
    let harness = ReporterHarness()
    let reporter = harness.reporter(remembersPosition: false)
    reporter.positionEstablished()
    reporter.ready()
    XCTAssertTrue(harness.schedules.isEmpty)
    XCTAssertTrue(reporter.playbackEnded(), "continuation still follows the end")
    harness.position = 30
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [])
  }

  func testCancelEndsTheCadenceWithoutAFinalSample() async throws {
    let harness = ReporterHarness()
    let reporter = harness.reporter()
    reporter.positionEstablished()
    reporter.ready()
    harness.position = 20
    reporter.cancel()
    try XCTUnwrap(harness.schedules.first).tick()
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [])
  }

  func testPlayerClockReadings() async {
    XCTAssertEqual(PutioVideoPositionReporter.normalizedPosition(seconds: 12.9), 12)
    XCTAssertNil(PutioVideoPositionReporter.normalizedPosition(seconds: .nan))
    XCTAssertNil(PutioVideoPositionReporter.normalizedPosition(seconds: -1))
    XCTAssertTrue(PutioVideoPositionReporter.isAtEnd(positionSeconds: 589.5, durationSeconds: 590))
    XCTAssertFalse(PutioVideoPositionReporter.isAtEnd(positionSeconds: 12, durationSeconds: 590))
    XCTAssertFalse(PutioVideoPositionReporter.isAtEnd(positionSeconds: 12, durationSeconds: .nan))
  }
}

final class PutioPlayedRuleTests: XCTestCase {
  private let rule = PutioPlayedRule.default

  func testOneIsPlayedAndTheThresholdOnlyChangesTheEyeAtZero() {
    XCTAssertEqual([0, 1, 3, 5, 300].map(rule.isPlayed), [false, true, false, false, false])
    let anyProgress = PutioPlayedRule(thresholdPercent: 0)
    XCTAssertEqual([0, 1, 3, 5, 300].map(anyProgress.isPlayed), [false, true, false, true, true])
  }

  func testResumeReadsOneAndUnderFiveSecondsAsTheStart() {
    XCTAssertEqual(
      [0, 1, 2, 4, 5, 300].map(PutioPlayedRule.resumeSeconds), [0, 0, 0, 0, 5, 300])
    XCTAssertEqual(rule.startSeconds(savedSeconds: 300, durationSeconds: 600), 300)
    XCTAssertEqual(rule.startSeconds(savedSeconds: 580, durationSeconds: 600), 0, "legacy past 90%")
    XCTAssertEqual(rule.startSeconds(savedSeconds: 580, durationSeconds: nil), 580)
    XCTAssertEqual(
      PutioPlayedRule(thresholdPercent: 0).startSeconds(savedSeconds: 300, durationSeconds: 600),
      300, "any progress still resumes")
  }

  func testOnlyAThresholdBetweenOneAndNinetyNineEndsASessionPlayed() {
    XCTAssertFalse(rule.isPastThreshold(positionSeconds: 539, durationSeconds: 600))
    XCTAssertTrue(rule.isPastThreshold(positionSeconds: 540, durationSeconds: 600))
    XCTAssertFalse(rule.isPastThreshold(positionSeconds: 560, durationSeconds: nil))
    XCTAssertFalse(rule.isPastThreshold(positionSeconds: 560, durationSeconds: .nan))
    for percent in [0, 100] {
      XCTAssertFalse(
        PutioPlayedRule(thresholdPercent: percent).isPastThreshold(
          positionSeconds: 600, durationSeconds: 600), "\(percent)")
    }
  }

  func testContinuePlayingKeepsPositionsFromFiveSecondsToTheThreshold() {
    XCTAssertEqual(
      [3, 5, 300, 539, 540, 600].map {
        rule.isInProgress(positionSeconds: $0, durationSeconds: 600)
      },
      [false, true, true, true, false, false])
    XCTAssertFalse(rule.isInProgress(positionSeconds: 300, durationSeconds: 0))
    XCTAssertTrue(
      PutioPlayedRule(thresholdPercent: 0).isInProgress(positionSeconds: 300, durationSeconds: 600))
  }
}

@MainActor
final class PutioPlayedSessionTests: XCTestCase {
  private func started(
    saved: Int? = nil, duration: Double? = 600, at position: Int = 0
  ) -> (ReporterHarness, PutioVideoPositionReporter) {
    let harness = ReporterHarness()
    harness.position = position
    let reporter = harness.reporter(savedPosition: saved, durationSeconds: duration)
    reporter.positionEstablished()
    reporter.ready()
    return (harness, reporter)
  }

  func testStopUnderFiveSecondsSavesNothing() async {
    let (harness, reporter) = started(at: 3)
    reporter.savePosition()
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [])
  }

  func testStopBelowTheThresholdSavesThePosition() async {
    let (harness, reporter) = started(at: 300)
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [300])
  }

  func testStopPastTheThresholdWritesPlayedAfterSavingRealPositions() async {
    let (harness, reporter) = started(at: 560)
    reporter.savePosition()
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [560, 1])
  }

  func testSeekingBackBelowTheThresholdSavesThatPosition() async {
    let (harness, reporter) = started(at: 570)
    reporter.savePosition()
    harness.position = 250
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [570, 250])
  }

  func testGoingToTheBackgroundPastTheThresholdWritesPlayed() async {
    let (harness, reporter) = started(at: 560)
    reporter.saveEndingSession()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1])
  }

  func testASecondBackgroundKeepsTheFirstMarkAndAnEndReplacesIt() async {
    let (harness, reporter) = started(at: 540)
    reporter.saveEndingSession()
    harness.position = 575
    reporter.saveEndingSession()
    harness.position = 560
    reporter.savePosition()
    harness.position = 600
    XCTAssertTrue(reporter.playbackEnded())
    XCTAssertTrue(reporter.playbackRestarted())
    harness.position = 550
    reporter.savePosition()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1, 1, 550])
  }

  func testAnEndMarksAtTheEndSoAJumpToTheEndDoesNotOverwriteIt() async {
    let (harness, reporter) = started(at: 540)
    reporter.saveEndingSession()
    harness.position = 600
    XCTAssertTrue(reporter.playbackEnded())
    XCTAssertTrue(reporter.playbackRestarted())
    reporter.savePosition()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1, 1])
  }

  func testAFailedBackgroundMarkLeavesTheBoundaryToTheMarkThatLands() async {
    let (harness, reporter) = started(at: 540)
    harness.failingSaves = 1
    reporter.saveEndingSession()
    await harness.drain()
    harness.position = 575
    reporter.saveEndingSession()
    await harness.drain()
    harness.position = 550
    reporter.savePosition()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1, 550])
  }

  func testABackgroundPlayedMarkKeepsAShortRewindFromOverwritingIt() async {
    let (harness, reporter) = started(at: 560)
    reporter.saveEndingSession()
    reporter.savePosition()
    harness.position = 575
    reporter.savePosition()
    harness.position = 20
    reporter.savePosition()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1])
    harness.position = 70
    reporter.savePosition()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1, 70])
  }

  func testAnUnknownLengthWritesPlayedOnlyOnTheEndedEvent() async {
    let (harness, reporter) = started(duration: nil, at: 560)
    reporter.saveEndingSession()
    XCTAssertTrue(reporter.playbackEnded())
    await harness.drain()
    XCTAssertEqual(harness.reported, [560, 1])
  }

  func testAnyProgressNeverEndsASessionPlayed() async {
    let harness = ReporterHarness()
    harness.pipeline.playedRule = PutioPlayedRule(thresholdPercent: 0)
    harness.position = 590
    let reporter = harness.reporter(durationSeconds: 600)
    reporter.positionEstablished()
    reporter.ready()
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [590])
  }

  func testARewatchSavesNothingUntilOneMinute() async {
    let (short, shortReporter) = started(saved: 1, at: 40)
    shortReporter.stop()
    await short.drain()
    XCTAssertEqual(short.reported, [], "still played")

    let (long, longReporter) = started(saved: 1, at: 90)
    longReporter.stop()
    await long.drain()
    XCTAssertEqual(long.reported, [90], "in progress again")
  }

  func testOpeningALegacyPositionPastTheThresholdWritesPlayed() async {
    let (harness, reporter) = started(saved: 580, at: 0)
    harness.position = 30
    reporter.stop()
    await harness.drain()
    XCTAssertEqual(harness.reported, [1], "healed, and the rewatch saves nothing yet")
  }
}

private final class ScheduleHolder: @unchecked Sendable {
  var schedule: PutioMonotonicPositionReportSchedule?
}

@MainActor
final class PutioMonotonicPositionReportScheduleTests: XCTestCase {
  func testReleasingTheLastReferenceOffTheMainActorCancelsTheSchedule() async {
    let sleeping = expectation(description: "schedule sleeping")
    let cancelled = expectation(description: "schedule cancelled")
    let holder = ScheduleHolder()
    holder.schedule = PutioMonotonicPositionReportSchedule(
      interval: .seconds(3_600),
      sleep: { interval in
        sleeping.fulfill()
        do {
          try await Task.sleep(for: interval)
        } catch {
          cancelled.fulfill()
          throw error
        }
      },
      callback: {}
    )
    await fulfillment(of: [sleeping], timeout: 2)

    await Task.detached {
      XCTAssertFalse(Thread.isMainThread)
      holder.schedule = nil
    }.value

    await fulfillment(of: [cancelled], timeout: 2)
  }
}
