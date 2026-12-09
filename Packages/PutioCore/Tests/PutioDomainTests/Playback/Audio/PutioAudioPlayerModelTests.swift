import Foundation
import XCTest

@testable import PutioDomain

@MainActor
private final class AudioEngineSpy: PutioAudioEngine {
  var onReady: (@MainActor (_ startSeconds: Int) -> Void)?
  var onEnded: (@MainActor () -> Void)?
  var onFailed: (@MainActor ((any Error)?) -> Void)?
  var onPositionChanged: (@MainActor (Int) -> Void)?
  var onPlayingChanged: (@MainActor (Bool) -> Void)?
  var durationSeconds: Int? = 240
  var readiesOnLoad = true
  private(set) var events: [String] = []

  func load(url: URL, startFromSeconds: Int, rule: PutioPlayedRule) {
    events.append("load:\(url.lastPathComponent)@\(startFromSeconds)")
    if readiesOnLoad { onReady?(startFromSeconds) }
  }
  func play(rate: Float) { events.append("play:\(rate)") }
  func pause() { events.append("pause") }
  func seek(to seconds: Int) { events.append("seek:\(seconds)") }
  func setRate(_ rate: Float) { events.append("rate:\(rate)") }
  func stop() { events.append("stop") }
}

@MainActor
private final class NowPlayingSpy: PutioNowPlayingSurface {
  private(set) var published: [PutioNowPlayingInfo] = []
  private(set) var clearCount = 0
  private(set) var detachCount = 0
  private(set) var attachmentCount = 0
  private var handler: (@MainActor (PutioRemoteAudioCommand) -> Void)?

  func publish(_ info: PutioNowPlayingInfo) { published.append(info) }
  func clear() { clearCount += 1 }
  func detachCommands() {
    detachCount += 1
    handler = nil
  }
  func setCommandHandler(_ handler: @escaping @MainActor (PutioRemoteAudioCommand) -> Void) {
    attachmentCount += 1
    self.handler = handler
  }
  private(set) var trackCommands: (previous: Bool, next: Bool) = (false, false)
  func setTrackCommands(previous: Bool, next: Bool) { trackCommands = (previous, next) }
  func send(_ command: PutioRemoteAudioCommand) { handler?(command) }
}

@MainActor
private final class AudioSessionSpy: PutioAudioSessioning {
  var activationError: Error?
  private(set) var events: [String] = []
  func activate() throws {
    events.append("activate")
    if let activationError { throw activationError }
  }
  func deactivate() { events.append("deactivate") }
}

@MainActor
private final class SessionEventsSpy: PutioAudioSessionEvents {
  private(set) var startCount = 0
  private(set) var stopCount = 0
  private var handler: (@MainActor (PutioAudioSessionEvent) -> Void)?

  func start(_ handler: @escaping @MainActor (PutioAudioSessionEvent) -> Void) {
    startCount += 1
    self.handler = handler
  }
  func stop() {
    stopCount += 1
    handler = nil
  }
  func send(_ event: PutioAudioSessionEvent) { handler?(event) }
}

@MainActor
private final class SettingBox {
  var remembers = true
}

@MainActor
private final class ReportRecorder {
  private(set) var reports: [(PutioFileID, Int)] = []
  var failingReports = 0
  func report(_ fileID: PutioFileID, _ seconds: Int) async throws {
    if failingReports > 0 {
      failingReports -= 1
      throw PutioRuntimeError.transient
    }
    reports.append((fileID, seconds))
  }
}

@MainActor
private final class ReportClock {
  private(set) var intervals: [Duration] = []
  private var callbacks: [@MainActor @Sendable () -> Void] = []
  private var invalidated: Set<Int> = []

  func schedule(
    _ interval: Duration, _ callback: @escaping @MainActor @Sendable () -> Void
  ) -> any PutioPositionReportSchedule {
    intervals.append(interval)
    callbacks.append(callback)
    return Schedule(clock: self, index: callbacks.count - 1)
  }

  func tick() {
    for (index, callback) in callbacks.enumerated() where !invalidated.contains(index) {
      callback()
    }
  }

  private final class Schedule: PutioPositionReportSchedule {
    let clock: ReportClock
    let index: Int
    init(clock: ReportClock, index: Int) {
      self.clock = clock
      self.index = index
    }
    func invalidate() { clock.invalidated.insert(index) }
  }
}

@MainActor
final class PutioAudioPlayerModelTests: XCTestCase {
  /// Yields until the condition holds or a short deadline passes, so a
  /// regression fails the test instead of hanging it.
  private func waitUntil(
    _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) async {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition() {
      if ContinuousClock.now > deadline {
        return XCTFail("condition not met before the deadline", file: file, line: line)
      }
      await Task.yield()
    }
  }

  private let track = PutioAudioTrack(
    id: PutioFileID(rawValue: 430), parentID: .root, title: "Track.m4a")
  private let successor = PutioQueuedAudio(
    id: PutioFileID(rawValue: 431), parentID: .root, name: "Track 2.m4a")

  private struct Harness {
    let model: PutioAudioPlayerModel
    let engine: AudioEngineSpy
    let nowPlaying: NowPlayingSpy
    let session: AudioSessionSpy
    let reports: ReportRecorder
    let events: SessionEventsSpy
    let pipeline: PutioPlaybackPositionPipeline
    let clock: ReportClock
  }

  private func makeHarness(
    defaults: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!,
    resolve: @escaping PutioAudioResolve = { id in
      PutioPlaybackSource(
        url: URL(string: "https://media.example.test/\(id.rawValue).m4a?oauth_token=secret")!,
        startFromSeconds: 12)
    },
    loadNeighbours: PutioAudioNeighboursLoad? = nil,
    remembersPlaybackPosition: @escaping PutioPlaybackPositionSetting = { true },
    reportFailure: @escaping (PutioDiagnosticReport) -> Void = { _ in }
  ) -> Harness {
    let engine = AudioEngineSpy()
    let nowPlaying = NowPlayingSpy()
    let session = AudioSessionSpy()
    let reports = ReportRecorder()
    let events = SessionEventsSpy()
    let pipeline = PutioPlaybackPositionPipeline()
    let clock = ReportClock()
    let successor = successor
    let current = PutioQueuedAudio(id: track.id, parentID: track.parentID, name: track.title)
    let model = PutioAudioPlayerModel(
      track: track,
      engine: engine,
      nowPlaying: nowPlaying,
      audioSession: session,
      sessionEvents: events,
      speedStore: PutioAudioSpeedStore(defaults: defaults),
      positionPipeline: pipeline,
      remembersPlaybackPosition: remembersPlaybackPosition,
      schedulePositionReports: { clock.schedule($0, $1) },
      reportPosition: { try await reports.report($0, $1) },
      resolve: resolve,
      loadNeighbours: loadNeighbours ?? { track in
        track.id == current.id
          ? PutioAudioNeighbours(next: successor, folderName: "Music")
          : PutioAudioNeighbours(previous: current, folderName: "Music")
      },
      reportFailure: reportFailure
    )
    return Harness(
      model: model, engine: engine, nowPlaying: nowPlaying, session: session,
      reports: reports, events: events, pipeline: pipeline, clock: clock)
  }

  func testMinimizingAndReopeningKeepsTheSamePlaybackAndRemoteCommands() async {
    let h = makeHarness()
    let playback = PutioAudioPlaybackSession(
      sleepTimer: PutioAudioSleepTimer(clock: ManualSleepClock()))
    defer { playback.stop() }
    playback.present(h.model)
    await waitUntil { h.model.isPlaying }
    let events = h.engine.events
    playback.isPresented = false
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(24)
    XCTAssertTrue(h.model.isPlaying)
    XCTAssertEqual(h.model.elapsedSeconds, 24)
    XCTAssertTrue(playback.model === h.model)
    XCTAssertEqual(h.engine.events, events)
    h.model.togglePlayPause()
    XCTAssertFalse(h.model.isPlaying)
    playback.isPresented = true
    XCTAssertEqual(h.model.elapsedSeconds, 24)
    XCTAssertFalse(h.model.isPlaying)
    XCTAssertFalse(h.engine.events.contains("stop"))
    playback.stop()
    XCTAssertNil(playback.model)
    XCTAssertFalse(playback.isPresented)
    XCTAssertEqual(h.engine.events.last, "stop")
  }

  func testReplacingMiniPlayerStopsPreviousTrack() async {
    let first = makeHarness()
    let second = makeHarness()
    let playback = PutioAudioPlaybackSession(
      sleepTimer: PutioAudioSleepTimer(clock: ManualSleepClock()))
    defer { playback.stop() }
    playback.present(first.model)
    await waitUntil { first.model.isPlaying }
    playback.isPresented = false
    playback.present(second.model)
    await waitUntil { second.model.isPlaying }
    XCTAssertEqual(first.engine.events.last, "stop")
    XCTAssertTrue(playback.model === second.model)
    XCTAssertTrue(playback.isPresented)
  }

  func testStartResolvesActivatesSessionAndPlaysFromSavedPosition() async {
    let h = makeHarness()

    await h.model.start()

    XCTAssertEqual(h.model.state, .playing(track))
    XCTAssertEqual(h.session.events, ["activate"])
    XCTAssertEqual(h.engine.events, ["load:430.m4a@12", "play:1.0"])
    XCTAssertEqual(h.nowPlaying.published.last?.title, "Track.m4a")
    XCTAssertEqual(h.nowPlaying.published.last?.rate, 1)
    XCTAssertEqual(h.model.elapsedSeconds, 12)
    // Samples before the start seek lands describe position 0, not the resume.
    h.engine.onPositionChanged?(0)
    XCTAssertEqual(h.model.elapsedSeconds, 12)
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(13)
    XCTAssertEqual(h.model.elapsedSeconds, 13)
  }

  func testAccountWithoutRememberedPositionsStartsAtZeroAndNeverReports() async {
    let h = makeHarness(remembersPlaybackPosition: { false })

    await h.model.start()
    XCTAssertEqual(h.engine.events, ["load:430.m4a@0", "play:1.0"])
    for second in 1...40 { h.engine.onPositionChanged?(second) }
    h.model.pause()
    h.model.resume()
    h.model.seek(to: 90)
    h.engine.onEnded?()
    await waitUntil { h.model.track.id == successor.id && h.model.isPlaying }
    h.model.stop()
    await h.pipeline.waitForPendingReports(fileID: track.id)
    await h.pipeline.waitForPendingReports(fileID: successor.id)

    XCTAssertTrue(h.reports.reports.isEmpty)
  }

  func testRememberPositionSettingIsReadAtEveryLoadAndReport() async {
    let setting = SettingBox()
    let h = makeHarness(remembersPlaybackPosition: { setting.remembers })

    await h.model.start()
    XCTAssertEqual(h.engine.events, ["load:430.m4a@12", "play:1.0"])
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(30)
    h.clock.tick()
    // Turned off after the 30 s report was queued but before it was sent.
    setting.remembers = false
    h.engine.onPositionChanged?(50)
    h.model.pause()
    h.model.resume()
    h.engine.onEnded?()
    let next = PutioAudioTrack(id: successor.id, parentID: .root, title: successor.name)
    await waitUntil { h.model.state == .playing(next) }
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertTrue(h.reports.reports.isEmpty)
    XCTAssertEqual(h.engine.events.suffix(2), ["load:431.m4a@0", "play:1.0"])
  }

  func testTurningRememberPositionOnDuringATrackSavesFromThen() async {
    let setting = SettingBox()
    setting.remembers = false
    let h = makeHarness(remembersPlaybackPosition: { setting.remembers })

    await h.model.start()
    XCTAssertEqual(h.engine.events, ["load:430.m4a@0", "play:1.0"])
    h.engine.onPositionChanged?(8)
    h.clock.tick()
    await h.pipeline.waitForPendingReports(fileID: track.id)
    setting.remembers = true
    h.engine.onPositionChanged?(30)
    h.model.pause()
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.reports.reports.map(\.1), [30])
  }

  func testAPositionHeldBackWhileRememberingIsOffIsSavedOnceItTurnsOn() async {
    let setting = SettingBox()
    setting.remembers = false
    let h = makeHarness(remembersPlaybackPosition: { setting.remembers })

    await h.model.start()
    h.engine.onPositionChanged?(20)
    h.model.pause()
    await h.pipeline.waitForPendingReports(fileID: track.id)
    setting.remembers = true
    h.model.stop()
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.reports.reports.map(\.1), [20])
  }

  func testUnstartedViewModelDoesNotRegisterOrClearRemotePlayback() async {
    let h = makeHarness()

    XCTAssertEqual(h.nowPlaying.attachmentCount, 0)
    h.model.stop()

    XCTAssertEqual(h.nowPlaying.clearCount, 0)
    XCTAssertEqual(h.nowPlaying.detachCount, 0)
    XCTAssertTrue(h.engine.events.isEmpty)
  }

  func testRepeatedStartPreservesPausedPlaybackWithoutRegisteringAgain() async {
    let h = makeHarness()
    defer { h.model.stop() }
    await h.model.start()
    h.nowPlaying.send(.pause)

    await h.model.start()

    XCTAssertEqual(h.model.state, .paused(track))
    XCTAssertEqual(h.nowPlaying.attachmentCount, 1)
    XCTAssertEqual(h.engine.events.filter { $0.hasPrefix("load:") }.count, 1)
  }

  func testRestartRestoresRemoteCommandsAndHeadphoneRemovalObserver() async {
    let h = makeHarness()
    defer { h.model.stop() }
    await h.model.start()
    h.model.stop()

    await h.model.start()
    h.nowPlaying.send(.pause)
    XCTAssertEqual(h.model.state, .paused(track))
    h.nowPlaying.send(.play)
    XCTAssertEqual(h.model.state, .playing(track))
    XCTAssertEqual(h.nowPlaying.attachmentCount, 2)

    h.events.send(.outputLost)
    await waitUntil { h.model.state == .paused(track) }
  }

  func testResolutionFailureIsTypedAndRetryRecovers() async {
    var attempts = 0
    let h = makeHarness(resolve: { id in
      attempts += 1
      if attempts == 1 { throw PutioRuntimeError.transient }
      return PutioPlaybackSource(
        url: URL(string: "https://m.test/\(id.rawValue)")!, startFromSeconds: 0)
    })

    await h.model.start()
    h.engine.onPositionChanged?(12)
    guard case .failed(_, let failure) = h.model.state else {
      return XCTFail("expected a typed failure")
    }
    XCTAssertEqual(failure.kind, .transient)
    XCTAssertEqual(h.nowPlaying.clearCount, 1)
    XCTAssertEqual(h.nowPlaying.detachCount, 0, "a failure must keep lock-screen commands")

    await h.model.retry()
    XCTAssertEqual(h.model.state, .playing(track))
    h.nowPlaying.send(.pause)
    XCTAssertEqual(h.model.state, .paused(track))
  }

  func testPauseReportsPositionAndResumeContinuesAtTheChosenSpeed() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)
    h.model.setSpeed(.faster)
    h.engine.onPositionChanged?(40)

    h.model.pause()
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.model.state, .paused(track))
    XCTAssertEqual(h.reports.reports.map(\.1), [40])
    XCTAssertEqual(h.nowPlaying.published.last?.rate, 0)

    h.model.resume()
    XCTAssertEqual(h.model.state, .playing(track))
    XCTAssertEqual(h.engine.events.last, "play:1.25")
    XCTAssertEqual(h.nowPlaying.published.last?.rate, 1.25)
  }

  func testSpeedPersistsAcrossModelsAndAppliesImmediately() async {
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    let first = makeHarness(defaults: defaults)
    await first.model.start()
    first.engine.onPositionChanged?(12)
    first.model.setSpeed(.quadruple)
    XCTAssertEqual(first.engine.events.last, "rate:4.0")

    let second = makeHarness(defaults: defaults)
    XCTAssertEqual(second.model.speed, .quadruple)
    await second.model.start()
    second.engine.onPositionChanged?(12)
    XCTAssertEqual(second.engine.events.last, "play:4.0")
  }

  func testSpeedsSpanAQuarterToFourTimesAndTheSlowestPersists() async {
    XCTAssertEqual(
      PutioAudioSpeed.allCases.map(\.rawValue),
      [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3, 3.5, 4])
    XCTAssertEqual(
      PutioAudioSpeed.allCases.map(\.title),
      ["0.25×", "0.5×", "0.75×", "1×", "1.25×", "1.5×", "2×", "2.5×", "3×", "3.5×", "4×"])
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    let first = makeHarness(defaults: defaults)
    await first.model.start()
    first.model.setSpeed(.quarter)
    XCTAssertEqual(first.engine.events.last, "rate:0.25")

    let second = makeHarness(defaults: defaults)
    XCTAssertEqual(second.model.speed, .quarter)
    XCTAssertEqual(second.model.speed.title, "0.25×")
  }

  func testSkipMovesTenSecondsWithinTheTrackFromTheTransportAndRemote() async {
    let h = makeHarness()
    await h.model.start()

    h.model.skip(by: PutioAudioPlayerModel.skipInterval)
    XCTAssertEqual(h.engine.events.last, "seek:22")
    XCTAssertEqual(h.model.elapsedSeconds, 22)
    h.model.skip(by: -PutioAudioPlayerModel.skipInterval)
    XCTAssertEqual(h.engine.events.last, "seek:12")
    h.nowPlaying.send(.skip(seconds: -10))
    XCTAssertEqual(h.engine.events.last, "seek:2")
    h.nowPlaying.send(.skip(seconds: -10))
    XCTAssertEqual(h.engine.events.last, "seek:0")
    h.model.seek(to: 235)
    h.nowPlaying.send(.skip(seconds: 10))
    XCTAssertEqual(h.engine.events.last, "seek:240")
  }

  func testPositionSavesEveryTenSecondsOfTheClockWhilePlaying() async {
    let h = makeHarness()
    await h.model.start()
    XCTAssertEqual(h.clock.intervals, [.seconds(10)])
    h.engine.onPositionChanged?(12)
    h.clock.tick()
    for seconds in [13, 20, 22] {
      h.engine.onPositionChanged?(seconds)
    }
    h.clock.tick()
    await h.pipeline.waitForPendingReports(fileID: track.id)
    h.engine.onPositionChanged?(32)
    h.clock.tick()
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.reports.reports.map(\.1), [22, 32])
  }

  func testBackgroundSavesThePositionAndAFailedSaveIsRetriedOnTheNextTick() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(47)
    h.reports.failingReports = 2

    h.events.send(.enteredBackground)
    await waitUntil { h.reports.failingReports == 0 }
    await h.pipeline.waitForPendingReports(fileID: track.id)
    XCTAssertTrue(h.reports.reports.isEmpty)
    XCTAssertTrue(h.model.isPlaying, "a failed save never interrupts playback")

    h.clock.tick()
    await h.pipeline.waitForPendingReports(fileID: track.id)
    XCTAssertEqual(h.reports.reports.map(\.1), [47])
  }

  func testEngineFailureSavesThePositionItFailedAt() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(73)

    h.engine.onFailed?(nil)
    h.clock.tick()
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.model.state, .failed(track, .playback))
    XCTAssertEqual(h.reports.reports.map(\.1), [73])
  }

  func testEngineFailureReportsOnlyItsErrorDomainAndCode() async {
    var sent: [PutioDiagnosticReport] = []
    let h = makeHarness(reportFailure: { sent.append($0) })
    await h.model.start()

    h.engine.onFailed?(
      NSError(
        domain: "AVFoundationErrorDomain", code: -11800,
        userInfo: [NSURLErrorFailingURLStringErrorKey: "https://media.example.test/a.m4a"]))

    XCTAssertEqual(
      sent.map(\.tags),
      [
        [
          "telemetry_event": "audio_playback_failure", "phase": "engine",
          "error_domain": "AVFoundationErrorDomain", "error_code": "-11800",
        ]
      ])
  }

  func testAWatchedTrackStartsFromTheBeginning() async {
    let h = makeHarness(resolve: { id in
      PutioPlaybackSource(
        url: URL(string: "https://media.example.test/\(id.rawValue).m4a")!, startFromSeconds: 235)
    })
    h.engine.readiesOnLoad = false
    await h.model.start()
    XCTAssertEqual(h.model.elapsedSeconds, 235)

    h.engine.onReady?(0)
    XCTAssertEqual(h.model.elapsedSeconds, 0)
    h.engine.onPositionChanged?(1)
    XCTAssertEqual(h.model.elapsedSeconds, 1, "samples from the start count once it starts there")
  }

  func testAPlayedTrackWhoseDurationArrivesLateKeepsItsMarkThroughARewatch() async {
    let h = makeHarness(resolve: { id in
      PutioPlaybackSource(
        url: URL(string: "https://media.example.test/\(id.rawValue).m4a")!, startFromSeconds: 235)
    })
    h.engine.durationSeconds = nil
    h.engine.readiesOnLoad = false
    await h.model.start()
    h.engine.durationSeconds = 240
    h.engine.onReady?(0)
    h.engine.onPositionChanged?(12)
    h.clock.tick()
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.reports.reports.map(\.1), [1])
  }

  func testAPlayedTrackStoppedBeforeItsFirstReportKeepsItsMark() async {
    let h = makeHarness(resolve: { id in
      PutioPlaybackSource(
        url: URL(string: "https://media.example.test/\(id.rawValue).m4a")!, startFromSeconds: 235)
    })
    h.engine.durationSeconds = nil
    h.engine.readiesOnLoad = false
    await h.model.start()
    h.engine.durationSeconds = 240
    h.engine.onReady?(0)
    h.engine.onPositionChanged?(5)
    h.model.stop()
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.reports.reports.map(\.1), [1])
  }

  func testTheTrackAndItsLengthAreKnownBeforeAnyReport() async {
    let h = makeHarness()
    h.engine.durationSeconds = nil
    var known: [(PutioFileID, Int)] = []
    h.model.onTrackDuration = { known.append(($0.id, $1)) }
    h.engine.readiesOnLoad = false
    await h.model.start()
    XCTAssertTrue(known.isEmpty)

    h.engine.durationSeconds = 240
    h.engine.onReady?(0)
    XCTAssertEqual(known.map(\.0), [track.id])
    XCTAssertEqual(known.map(\.1), [240])
  }

  func testATrackIsLoadingUntilTheEngineIsReady() async {
    let h = makeHarness()
    h.engine.readiesOnLoad = false
    await h.model.start()

    XCTAssertEqual(h.model.state, .loading(track))
    XCTAssertEqual(h.engine.events.last, "play:1.0")
    XCTAssertEqual(h.nowPlaying.published.last?.rate, 0)
    h.engine.onReady?(12)
    XCTAssertEqual(h.model.state, .playing(track))
    XCTAssertEqual(h.nowPlaying.published.last?.rate, 1)
  }

  func testATrackThatFailsBeforeItIsReadyNeverPlays() async {
    let h = makeHarness()
    h.engine.readiesOnLoad = false
    await h.model.start()

    h.engine.onFailed?(nil)
    XCTAssertEqual(h.model.state, .failed(track, .playback))
    XCTAssertEqual(h.nowPlaying.published.map(\.rate).filter { $0 > 0 }, [])
  }

  func testAPauseBeforeTheEngineIsReadyHoldsTheTrack() async {
    let h = makeHarness()
    h.engine.readiesOnLoad = false
    await h.model.start()

    h.model.pause()
    XCTAssertEqual(h.engine.events.last, "pause")
    h.engine.onReady?(12)
    XCTAssertEqual(h.model.state, .paused(track))
    h.model.resume()
    XCTAssertEqual(h.model.state, .playing(track))
    XCTAssertEqual(h.engine.events.last, "play:1.0")
  }

  func testASeekBeforeTheTrackIsReadyKeepsTheSeekPosition() async {
    let h = makeHarness()
    h.engine.readiesOnLoad = false
    await h.model.start()

    h.model.seek(to: 100)
    h.engine.onReady?(0)
    XCTAssertEqual(h.model.elapsedSeconds, 100)
    h.engine.onPositionChanged?(0)
    XCTAssertEqual(h.model.elapsedSeconds, 100)
    h.engine.onPositionChanged?(100)
    h.engine.onPositionChanged?(101)
    XCTAssertEqual(h.model.elapsedSeconds, 101)
  }

  func testEndOfTrackSavesThePlayedMarkThenAdvancesToTheSuccessor() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(200)

    h.engine.onEnded?()
    XCTAssertEqual(h.nowPlaying.published.last?.elapsedSeconds, 0)
    h.engine.onPositionChanged?(240)
    h.clock.tick()
    let next = PutioAudioTrack(id: successor.id, parentID: .root, title: successor.name)
    await waitUntil { h.model.state == .playing(next) }
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.reports.reports.map(\.1), [1])
    XCTAssertEqual(h.engine.events.filter { $0 == "pause" }.count, 1)
    XCTAssertEqual(h.engine.events.suffix(2), ["load:431.m4a@12", "play:1.0"])
  }

  func testAFailedEndOfTrackSaveIsSentAgainBeforeTheSuccessorLoads() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(200)
    h.reports.failingReports = 2

    h.engine.onEnded?()
    let next = PutioAudioTrack(id: successor.id, parentID: .root, title: successor.name)
    await waitUntil { h.model.state == .playing(next) }

    XCTAssertEqual(h.reports.reports.map(\.0), [track.id])
    XCTAssertEqual(h.reports.reports.map(\.1), [1])
  }

  func testEndOfFolderEndsWithoutLoadingAnotherSource() async {
    let h = makeHarness(loadNeighbours: { _ in PutioAudioNeighbours() })
    await h.model.start()
    h.engine.onPositionChanged?(12)

    h.engine.onEnded?()
    await waitUntil { h.model.state == .ended(track) }

    XCTAssertEqual(h.engine.events.filter { $0.hasPrefix("load") }.count, 1)
    XCTAssertEqual(h.nowPlaying.published.last?.rate, 0)
    XCTAssertEqual(h.nowPlaying.published.last?.elapsedSeconds, 0)
    XCTAssertEqual(h.model.elapsedSeconds, 0)

    h.model.togglePlayPause()
    await waitUntil { h.model.state == .playing(track) }
    XCTAssertEqual(h.engine.events.last(where: { $0.hasPrefix("load") }), "load:430.m4a@0")
  }

  func testInterruptionPausesAndResumesOnlyWhenTheSystemAsks() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)

    h.events.send(.interruptionBegan)
    await waitUntil { h.model.state == .interrupted(track) }
    XCTAssertEqual(h.model.state, .interrupted(track))
    XCTAssertEqual(h.engine.events.last, "pause")

    h.events.send(.interruptionEnded(shouldResume: false))
    await waitUntil { h.model.state == .paused(track) }
    XCTAssertEqual(h.model.state, .paused(track))

    h.model.resume()
    h.events.send(.interruptionBegan)
    await waitUntil { h.model.state == .interrupted(track) }
    h.events.send(.interruptionEnded(shouldResume: true))
    await waitUntil { h.model.state == .playing(track) }
    XCTAssertEqual(h.model.state, .playing(track))
    // Each interruption releases the session; every resume activates again.
    XCTAssertEqual(h.session.events.filter { $0 == "activate" }.count, 3)
  }

  func testStoppedPlayerDoesNotRepublishAfterPendingSuccessorReturnsNone() async {
    var pending: CheckedContinuation<PutioAudioNeighbours, Never>?
    weak var retiringModel: PutioAudioPlayerModel?
    let nowPlaying: NowPlayingSpy
    let publicationCount: Int
    do {
      let h = makeHarness(loadNeighbours: { _ in
        await withCheckedContinuation { pending = $0 }
      })
      retiringModel = h.model
      nowPlaying = h.nowPlaying
      await h.model.start()
      h.engine.onPositionChanged?(12)
      h.engine.onEnded?()
      await waitUntil { pending != nil }
      h.model.stop()
      publicationCount = nowPlaying.published.count
    }
    guard let pending else { return XCTFail("successor lookup did not start") }
    pending.resume(returning: PutioAudioNeighbours())
    // The transition retains its model until advance finishes, including any
    // state publication after the suspended lookup returns.
    await waitUntil { retiringModel == nil }
    XCTAssertEqual(nowPlaying.published.count, publicationCount)
    XCTAssertEqual(nowPlaying.clearCount, 1)
  }

  func testSkipReportsTheAbandonedPositionBeforeAdvancing() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(180)
    await waitUntil { h.model.canSkipToNext }

    h.nowPlaying.send(.next)
    XCTAssertEqual(h.model.state, .loading(track), "a skip shows the transition immediately")
    XCTAssertEqual(h.nowPlaying.published.last?.rate, 0)
    let next = PutioAudioTrack(id: successor.id, parentID: .root, title: successor.name)
    await waitUntil { h.model.state == .playing(next) }
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.reports.reports.map(\.1), [180])
  }

  func testRemotePlayReplaysAnEndedFolderFromTheStart() async {
    let h = makeHarness(loadNeighbours: { _ in PutioAudioNeighbours() })
    await h.model.start()
    h.engine.onPositionChanged?(12)
    h.engine.onEnded?()
    await waitUntil { h.model.state == .ended(track) }

    h.nowPlaying.send(.play)
    await waitUntil { h.model.state == .playing(track) }

    XCTAssertEqual(h.engine.events.last(where: { $0.hasPrefix("load") }), "load:430.m4a@0")
  }

  func testPreviousAndNextFollowTheFolderAndTheLockScreenOffersOnlyWhatExists() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)
    await waitUntil { h.model.neighbours != nil }

    XCTAssertEqual(h.model.neighbours?.folderName, "Music")
    XCTAssertFalse(h.model.canSkipToPrevious)
    XCTAssertTrue(h.model.canSkipToNext)
    XCTAssertTrue(h.nowPlaying.trackCommands == (false, true))
    h.nowPlaying.send(.previous)
    XCTAssertEqual(h.model.state, .playing(track))

    h.model.skipToNext()
    let next = PutioAudioTrack(id: successor.id, parentID: .root, title: successor.name)
    await waitUntil { h.model.state == .playing(next) && h.model.neighbours != nil }
    XCTAssertTrue(h.model.canSkipToPrevious)
    XCTAssertFalse(h.model.canSkipToNext)
    XCTAssertTrue(h.nowPlaying.trackCommands == (true, false))

    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(70)
    h.nowPlaying.send(.previous)
    await waitUntil { h.model.state == .playing(track) }
    await h.pipeline.waitForPendingReports(fileID: successor.id)
    XCTAssertEqual(h.reports.reports.last.map(\.0), successor.id)
    XCTAssertEqual(h.reports.reports.last.map(\.1), 70)
    XCTAssertEqual(h.engine.events.suffix(2), ["load:430.m4a@12", "play:1.0"])
  }

  func testARestartedPlayerStillAdvancesFromTheFolderItAlreadyRead() async {
    var reads = 0
    let next = successor
    let h = makeHarness(loadNeighbours: { _ in
      reads += 1
      return PutioAudioNeighbours(next: next)
    })
    defer { h.model.stop() }
    await h.model.start()
    await waitUntil { h.model.neighbours != nil }
    h.model.stop()
    await h.model.start()
    h.engine.onPositionChanged?(12)

    h.engine.onEnded?()
    let successorTrack = PutioAudioTrack(id: next.id, parentID: .root, title: next.name)
    await waitUntil { h.model.state == .playing(successorTrack) && reads == 2 }
    XCTAssertEqual(reads, 2, "one read per track")
  }

  func testAFailedFolderReadIsRetriedBeforeTheFolderEnds() async {
    var reads = 0
    let next = successor
    let h = makeHarness(loadNeighbours: { _ in
      reads += 1
      if reads == 1 { throw PutioRuntimeError.transient }
      return PutioAudioNeighbours(next: next)
    })
    defer { h.model.stop() }
    await h.model.start()
    await waitUntil { reads == 1 }
    h.engine.onPositionChanged?(12)

    h.engine.onEnded?()
    let successorTrack = PutioAudioTrack(id: next.id, parentID: .root, title: next.name)
    await waitUntil { h.model.state == .playing(successorTrack) }
  }

  func testTheOnlyFileInAFolderOffersNeitherPreviousNorNext() async {
    let h = makeHarness(loadNeighbours: { _ in PutioAudioNeighbours(folderName: "Music") })
    await h.model.start()
    h.engine.onPositionChanged?(12)
    await waitUntil { h.model.neighbours != nil }

    XCTAssertFalse(h.model.canSkipToPrevious)
    XCTAssertFalse(h.model.canSkipToNext)
    XCTAssertTrue(h.nowPlaying.trackCommands == (false, false))
    h.model.skipToNext()
    h.model.skipToPrevious()
    h.nowPlaying.send(.next)
    XCTAssertEqual(h.model.state, .playing(track))
    XCTAssertEqual(h.engine.events.filter { $0.hasPrefix("load") }.count, 1)
  }

  private func folder(_ ids: [Int]) -> [PutioQueuedAudio] {
    ids.map { PutioQueuedAudio(id: PutioFileID(rawValue: $0), parentID: .root, name: "\($0).m4a") }
  }

  func testUpNextPlaysATappedFileAndTheMarkFollowsTheFolderWhenItCannotBeReadAgain() async {
    let queue = folder([429, 430, 431, 432])
    var reads = 0
    let h = makeHarness(loadNeighbours: { track in
      reads += 1
      if reads > 1 { throw PutioRuntimeError.transient }
      return PutioAudioNeighbours(of: track.id, in: queue, folderName: "Music")
    })
    defer { h.model.stop() }
    await h.model.start()
    await waitUntil { h.model.queue == queue }

    h.model.play(queue[2])
    let third = PutioAudioTrack(id: queue[2].id, parentID: .root, title: queue[2].name)
    await waitUntil { h.model.state == .playing(third) && reads == 2 }
    XCTAssertEqual(h.model.queue, queue, "the list stays while the tapped file loads")
    XCTAssertEqual(h.model.neighbours?.next, queue[3])

    h.engine.onPositionChanged?(12)
    h.engine.onEnded?()
    let fourth = PutioAudioTrack(id: queue[3].id, parentID: .root, title: queue[3].name)
    await waitUntil { h.model.state == .playing(fourth) && reads == 3 }
    XCTAssertEqual(h.model.queue, queue)
    XCTAssertEqual(h.model.neighbours?.previous, queue[2])
    XCTAssertFalse(h.model.canSkipToNext)
    XCTAssertTrue(h.nowPlaying.trackCommands == (true, false))
    XCTAssertEqual(h.engine.events.filter { $0.hasPrefix("load") }.count, 3)
  }

  func testUpNextTakesTheFolderAsReadAgainForEachFile() async {
    var queue = folder([430, 431])
    let h = makeHarness(loadNeighbours: { track in
      PutioAudioNeighbours(of: track.id, in: queue, folderName: "Music")
    })
    defer { h.model.stop() }
    await h.model.start()
    await waitUntil { h.model.queue == queue }
    queue = folder([430, 431, 433])

    h.model.play(queue[1])

    await waitUntil { h.model.queue == queue }
    XCTAssertEqual(h.model.neighbours?.next, queue[2])
  }

  func testUpNextTapOnThePausedFileResumesItAndOnAFailedFileRetriesIt() async {
    let queue = folder([430, 431])
    var failsNext = false
    let h = makeHarness(
      resolve: { id in
        if failsNext {
          failsNext = false
          throw PutioRuntimeError.transient
        }
        return PutioPlaybackSource(
          url: URL(string: "https://media.example.test/\(id.rawValue).m4a")!, startFromSeconds: 0)
      },
      loadNeighbours: { track in
        PutioAudioNeighbours(of: track.id, in: queue, folderName: "Music")
      })
    defer { h.model.stop() }
    await h.model.start()
    await waitUntil { h.model.queue == queue }
    h.model.pause()

    h.model.play(queue[0])
    XCTAssertEqual(h.model.state, .playing(track))
    XCTAssertEqual(h.engine.events.filter { $0.hasPrefix("load") }.count, 1)

    failsNext = true
    h.model.play(queue[1])
    let second = PutioAudioTrack(id: queue[1].id, parentID: .root, title: queue[1].name)
    await waitUntil {
      if case .failed(second, _) = h.model.state { return true }
      return false
    }
    h.model.play(queue[1])
    await waitUntil { h.model.state == .playing(second) }
  }

  func testStoredAudioListsTheFolderDownloadsAndThePlayingFileWhenPutioCannotListIt() async {
    func file(_ id: Int, _ name: String, kind: PutioFileKind = .audio, parent: Int = 7)
      -> PutioFileItem
    {
      PutioFileItem(
        id: PutioFileID(rawValue: id), parentID: PutioFileID(rawValue: parent), name: name,
        kind: kind, sizeBytes: 1, createdAt: .now, updatedAt: .now, resumePositionSeconds: 0)
    }
    let downloads = [
      file(6, "Track 1.mp3"), file(5, "Clip.mp4", kind: .video), file(4, "Track 10.mp3"),
      file(7, "Elsewhere.mp3", parent: 8),
    ]
    let streamed = PutioAudioTrack(
      id: PutioFileID(rawValue: 9), parentID: PutioFileID(rawValue: 7), title: "Track 2.mp3")
    let downloaded = PutioAudioTrack(
      id: PutioFileID(rawValue: 6), parentID: PutioFileID(rawValue: 7), title: "Track 1.mp3")

    let aroundStreamed = PutioAudioNeighbours.stored(downloads, around: streamed)
    let aroundDownloaded = PutioAudioNeighbours.stored(downloads, around: downloaded)

    XCTAssertEqual(aroundStreamed?.queue.map(\.id.rawValue), [6, 9, 4])
    XCTAssertEqual(aroundStreamed?.previous?.id.rawValue, 6)
    XCTAssertEqual(aroundStreamed?.next?.id.rawValue, 4)
    XCTAssertEqual(aroundDownloaded?.queue.map(\.id.rawValue), [6, 4])
    XCTAssertEqual(aroundDownloaded?.next?.id.rawValue, 4)
    XCTAssertNil(PutioAudioNeighbours.stored([downloads[1], downloads[3]], around: streamed))
  }

  func testAudioFailuresSayPutioIsUnavailableUnlessRateLimited() async {
    XCTAssertEqual(
      PutioVideoPlaybackFailure.playback.audioMessage,
      "put.io is temporarily unavailable. Try again.")
    XCTAssertEqual(
      PutioVideoPlaybackFailure.resolving(PutioRuntimeError.transient)?.audioMessage,
      "put.io is temporarily unavailable. Try again.")
    XCTAssertEqual(
      PutioVideoPlaybackFailure.resolving(PutioRuntimeError.rateLimited)?.audioMessage,
      "put.io is receiving too many requests. Try again shortly.")
  }

  func testRemoteCommandsDriveTheTransport() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)

    h.nowPlaying.send(.pause)
    XCTAssertEqual(h.model.state, .paused(track))
    h.nowPlaying.send(.play)
    XCTAssertEqual(h.model.state, .playing(track))
    h.nowPlaying.send(.seek(seconds: 500))
    XCTAssertEqual(h.engine.events.last, "seek:240")
    // A stale pre-seek tick is ignored; the landed position is accepted.
    h.engine.onPositionChanged?(30)
    XCTAssertEqual(h.model.elapsedSeconds, 240)
    h.engine.onPositionChanged?(240)
    h.engine.onPositionChanged?(20)
    XCTAssertEqual(h.model.elapsedSeconds, 20)
    h.nowPlaying.send(.toggle)
    XCTAssertEqual(h.model.state, .paused(track))
  }

  func testStaleEngineFailureDuringTransitionIsIgnored() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)
    await waitUntil { h.model.canSkipToNext }

    h.model.skipToNext()
    h.engine.onFailed?(nil)
    let next = PutioAudioTrack(id: successor.id, parentID: .root, title: successor.name)
    await waitUntil { h.model.state == .playing(next) }

    XCTAssertEqual(h.model.state, .playing(next))
  }

  func testSeekIsIgnoredBeforeDurationIsKnownOrWhileNotPlayable() async {
    let h = makeHarness()
    h.engine.durationSeconds = nil
    await h.model.start()

    h.model.seek(to: 500)
    XCTAssertFalse(h.engine.events.contains { $0.hasPrefix("seek") })
    await h.pipeline.waitForPendingReports(fileID: track.id)
    XCTAssertTrue(h.reports.reports.isEmpty)

    let resolving = expectation(description: "audio source resolution started")
    let stalled = makeHarness(resolve: { _ in
      resolving.fulfill()
      try await Task.sleep(for: .seconds(60))
      throw PutioRuntimeError.transient
    })
    let start = Task { await stalled.model.start() }
    defer {
      start.cancel()
      stalled.model.stop()
    }
    await fulfillment(of: [resolving], timeout: 2)
    XCTAssertEqual(stalled.nowPlaying.attachmentCount, 1)
    XCTAssertEqual(stalled.model.state, .loading(track))
    stalled.nowPlaying.send(.seek(seconds: 30))
    start.cancel()
    await start.value
    XCTAssertTrue(stalled.engine.events.isEmpty)
  }

  func testStopReportsFinalPositionClearsNowPlayingAndReleasesTheSession() async {
    let h = makeHarness()
    await h.model.start()
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(90)

    h.model.stop()
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.reports.reports.map(\.1), [90])
    XCTAssertEqual(h.engine.events.last, "stop")
    XCTAssertEqual(h.nowPlaying.clearCount, 1)
    XCTAssertEqual(h.nowPlaying.detachCount, 1)
    XCTAssertEqual(h.session.events, ["activate", "deactivate"])
  }

  func testSleepTimerPausesAndSavesThePositionAndTheChipTurnsOff() async {
    let h = makeHarness()
    let clock = ManualSleepClock()
    let playback = PutioAudioPlaybackSession(sleepTimer: PutioAudioSleepTimer(clock: clock))
    defer { playback.stop() }
    playback.present(h.model)
    await waitUntil { h.model.isPlaying }
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(64)

    playback.sleepTimer.start(.fifteenMinutes)
    clock.advance(by: .seconds(900))
    await waitUntil { h.model.state == .paused(track) }
    await h.pipeline.waitForPendingReports(fileID: track.id)

    XCTAssertEqual(h.engine.events.last, "pause")
    XCTAssertEqual(h.reports.reports.map(\.1), [64])
    XCTAssertFalse(playback.sleepTimer.isRunning)
    XCTAssertNil(playback.sleepTimer.remainingSeconds)
  }

  func testAReceiverTakesOverAtThePositionTheSleepTimerPausesItAndTheHandBackIsPaused() async {
    let h = makeHarness()
    let clock = ManualSleepClock()
    let playback = PutioAudioPlaybackSession(sleepTimer: PutioAudioSleepTimer(clock: clock))
    defer { playback.stop() }
    playback.present(h.model)
    await waitUntil { h.model.isPlaying }
    h.engine.onPositionChanged?(12)
    h.engine.onPositionChanged?(64)

    let receiver = AudioEngineSpy()
    h.model.moveToReceiver(receiver) { id in
      PutioPlaybackSource(
        url: URL(string: "https://cast.example.test/\(id.rawValue).mp3")!, startFromSeconds: 0)
    }
    await waitUntil { h.model.isPlaying && h.model.isOnReceiver }
    XCTAssertEqual(h.engine.events.last, "stop")
    XCTAssertEqual(receiver.events, ["load:430.mp3@64", "play:1.0"])
    receiver.onPositionChanged?(64)
    receiver.onPositionChanged?(80)
    receiver.onPlayingChanged?(false)
    XCTAssertEqual(h.model.state, .paused(track))
    XCTAssertEqual(h.nowPlaying.published.last?.rate, 0)
    receiver.onPlayingChanged?(true)
    XCTAssertEqual(h.model.state, .playing(track))

    playback.sleepTimer.start(.fifteenMinutes)
    clock.advance(by: .seconds(900))
    await waitUntil { h.model.state == .paused(track) }
    XCTAssertEqual(receiver.events.last, "pause")

    h.model.returnFromReceiver()
    await waitUntil { h.model.state == .paused(track) && !h.model.isOnReceiver }
    XCTAssertEqual(receiver.events.last, "stop")
    XCTAssertEqual(h.engine.events.suffix(2), ["stop", "load:430.m4a@80"])
    XCTAssertEqual(h.model.elapsedSeconds, 80)
  }

  func testSleepTimerKeepsRunningWhenAnotherFileOpensAndStopCancelsIt() async {
    let first = makeHarness()
    let second = makeHarness()
    let clock = ManualSleepClock()
    let playback = PutioAudioPlaybackSession(sleepTimer: PutioAudioSleepTimer(clock: clock))
    defer { playback.stop() }
    playback.present(first.model)
    await waitUntil { first.model.isPlaying }
    playback.sleepTimer.start(.thirtyMinutes)
    clock.advance(by: .seconds(600))
    await waitUntil { playback.sleepTimer.remainingSeconds == 1200 }

    playback.present(second.model)
    await waitUntil { second.model.isPlaying }
    XCTAssertEqual(playback.sleepTimer.choice, .thirtyMinutes)
    clock.advance(by: .seconds(1200))
    await waitUntil { second.model.state == .paused(self.track) }

    playback.sleepTimer.start(.fifteenMinutes)
    playback.stop()
    XCTAssertFalse(playback.sleepTimer.isRunning)
    clock.advance(by: .seconds(900))
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(second.engine.events.last, "stop")
  }

  func testSleepTimerFollowsTheQueueAndHoldsAFileThatIsStillLoading() async {
    var pending: CheckedContinuation<Void, Never>?
    let h = makeHarness(resolve: { id in
      if id.rawValue == 431 { await withCheckedContinuation { pending = $0 } }
      return PutioPlaybackSource(
        url: URL(string: "https://media.example.test/\(id.rawValue).m4a")!, startFromSeconds: 0)
    })
    let clock = ManualSleepClock()
    let playback = PutioAudioPlaybackSession(sleepTimer: PutioAudioSleepTimer(clock: clock))
    defer { playback.stop() }
    playback.present(h.model)
    await waitUntil { h.model.isPlaying }
    playback.sleepTimer.start(.fifteenMinutes)
    h.engine.onPositionChanged?(12)

    h.engine.onEnded?()
    await waitUntil { pending != nil }
    clock.advance(by: .seconds(900))
    await waitUntil { !playback.sleepTimer.isRunning }
    pending?.resume()

    let next = PutioAudioTrack(id: successor.id, parentID: .root, title: successor.name)
    await waitUntil { h.model.state == .paused(next) }
    XCTAssertEqual(h.engine.events.last, "load:431.m4a@0")
    h.model.togglePlayPause()
    XCTAssertEqual(h.model.state, .playing(next))
  }

  func testSessionActivationFailureIsARecoverablePlaybackFailure() async {
    let h = makeHarness()
    h.session.activationError = AudioSessionSpy.Failure.activation

    await h.model.start()
    h.engine.onPositionChanged?(12)

    XCTAssertEqual(h.model.state, .failed(track, .playback))
    XCTAssertTrue(h.engine.events.isEmpty)
  }
}

extension AudioSessionSpy {
  fileprivate enum Failure: Error { case activation }
}
