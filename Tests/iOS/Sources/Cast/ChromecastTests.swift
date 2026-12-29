import Foundation
import PutioCore
import Testing
import UIKit
import XCTest

@testable import Putio

@MainActor
private final class CastControllerStub: PutioCastControlling {
  var connection: PutioCastConnection = .connected(deviceName: "Living Room")
  var discovery = PutioCastDiscovery()
  var approximatePositionSeconds: Double?
  var onConnectionChanged: ((PutioCastConnection) -> Void)?
  var onDiscoveryChanged: ((PutioCastDiscovery) -> Void)?
  var onMediaStatusChanged: ((PutioCastMediaStatus?) -> Void)?
  var onMediaResumed: ((PutioFileID) -> Void)?
  private(set) var loads: [(media: PutioCastMedia, startSeconds: Int, activeTrackIDs: [Int])] =
    []
  private(set) var trackSwitches: [[Int]] = []
  private(set) var statusRefreshes = 0
  var trackSwitchFailure: PutioCastControllerError?
  var holdsTrackSwitches = false
  private var trackSwitchGates: [CheckedContinuation<Void, Never>] = []
  private(set) var commands: [String] = []
  var loadResults: [Result<Void, PutioCastControllerError>] = []
  var loadGate: CheckedContinuation<Void, Never>?
  var holdsLoad = false
  private(set) var completedLoads = 0
  var commandFailure: PutioCastControllerError?
  var reportsSessionEnd = true

  func startDiscovery() { commands.append("discover") }
  func connect(toDevice id: PutioCastDevice.ID) { commands.append("connect:\(id)") }

  func load(_ media: PutioCastMedia, startSeconds: Int, autoplay: Bool, activeTrackIDs: [Int])
    async throws
  {
    defer { completedLoads += 1 }
    loads.append((media, startSeconds, activeTrackIDs))
    if holdsLoad {
      await withCheckedContinuation { loadGate = $0 }
    }
    if !loadResults.isEmpty { try loadResults.removeFirst().get() }
  }

  func play() async throws { try send("play") }
  func pause() async throws { try send("pause") }
  func seek(toSeconds seconds: Double) async throws { try send("seek:\(Int(seconds))") }
  func stop() async throws { commands.append("stop") }
  func refreshStatus() { statusRefreshes += 1 }

  func setActiveTrackIDs(_ ids: [Int]) async throws {
    trackSwitches.append(ids)
    if holdsTrackSwitches {
      await withCheckedContinuation { trackSwitchGates.append($0) }
    }
    if let trackSwitchFailure { throw trackSwitchFailure }
  }

  func releaseTrackSwitches() {
    let gates = trackSwitchGates
    trackSwitchGates = []
    for gate in gates { gate.resume() }
  }

  private func send(_ command: String) throws {
    commands.append(command)
    if let commandFailure { throw commandFailure }
  }

  func releaseLoad() {
    let gate = loadGate
    loadGate = nil
    gate?.resume()
  }

  func endSession() {
    commands.append("end")
    guard reportsSessionEnd else { return }
    connection = .disconnected
    onConnectionChanged?(.disconnected)
  }

  func connect(_ connection: PutioCastConnection) {
    self.connection = connection
    onConnectionChanged?(connection)
  }

  func report(_ status: PutioCastMediaStatus?) {
    onMediaStatusChanged?(status)
  }
}

@MainActor
private final class StallClock {
  private(set) var requested: [Duration] = []
  private var pending: [CheckedContinuation<Void, Never>] = []

  func sleep(_ duration: Duration) async throws {
    requested.append(duration)
    await withCheckedContinuation { pending.append($0) }
  }

  func advance() async {
    for _ in 0..<20 { await Task.yield() }
    guard !pending.isEmpty else { return XCTFail("no timer is waiting") }
    pending.removeFirst().resume()
    for _ in 0..<20 { await Task.yield() }
  }
}

@MainActor
private final class SaveTicks {
  private var callbacks: [@MainActor @Sendable () -> Void] = []
  private(set) var intervals: [Duration] = []

  func schedule(
    _ interval: Duration, _ callback: @escaping @MainActor @Sendable () -> Void
  ) -> any PutioPositionReportSchedule {
    intervals.append(interval)
    callbacks.append(callback)
    return Tick()
  }

  func fire() {
    for callback in callbacks { callback() }
  }

  private final class Tick: PutioPositionReportSchedule {
    func invalidate() {}
  }
}

@MainActor
struct CastLifecycleTests {
  enum Ending: CaseIterable {
    case idle, missing, otherIdle, disconnect
  }

  @Test(arguments: Ending.allCases, [false, true])
  fileprivate func endingDiscardsQueuedControls(ending: Ending, loading: Bool) async throws {
    let controller = CastControllerStub()
    controller.holdsLoad = loading
    controller.reportsSessionEnd = false
    let fileID = PutioFileID(rawValue: 412)
    let media = PutioCastMedia(
      id: fileID, parentID: .root, title: "Movie",
      url: try #require(URL(string: "https://example.com/movie.m3u8")), artworkURL: nil,
      durationSeconds: 900, startFromSeconds: 0)
    let model = PutioCastModel(
      controller: controller, resolve: { _ in .ready(media) }, startConversion: { _ in },
      loadConversionStatus: { _ in .completed })
    defer {
      controller.connect(.disconnected)
      controller.releaseLoad()
    }
    model.cast(
      PutioVideoRoute(id: fileID, parentID: .root, title: "Movie"),
      saves: PutioCastPositionSaves(
        remembersPosition: false, pipeline: PutioPlaybackPositionPipeline(),
        report: { _, _ in }))
    let deadline = ContinuousClock.now + .seconds(2)
    while controller.loads.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(controller.loads.count == 1)
    controller.report(
      PutioCastMediaStatus(
        fileID: fileID, playerState: .playing, positionSeconds: 30, durationSeconds: 900))
    let pause = try #require(model.togglePlayback())
    let seek = try #require(model.seek(toSeconds: 45))
    switch ending {
    case .idle, .otherIdle:
      controller.report(
        PutioCastMediaStatus(
          fileID: ending == .idle ? fileID : PutioFileID(rawValue: 414),
          playerState: .idle, positionSeconds: 0, durationSeconds: 900))
    case .missing:
      controller.report(nil)
    case .disconnect:
      model.disconnect()
    }
    #expect(model.media == nil)
    #expect(model.status == nil)
    #expect(model.activity == .idle)
    #expect(!model.hasSession)
    if ending == .disconnect {
      #expect(!model.isConnected)
    } else {
      #expect(model.isConnected)
    }
    controller.releaseLoad()
    await pause.value
    await seek.value
    #expect(controller.commands == (ending == .disconnect ? ["end"] : []))
    #expect(model.media == nil)
    #expect(model.activity == .idle)
  }
}

@MainActor
final class ChromecastTests: XCTestCase {
  private var controllers: [CastControllerStub] = []

  override func tearDown() async throws {
    for controller in controllers {
      controller.connect(.disconnected)
      controller.releaseLoad()
    }
    controllers = []
  }

  private let route = PutioVideoRoute(
    id: PutioFileID(rawValue: 412), parentID: .root, title: "Movie.mkv")

  private func media(id: Int = 412, start: Int = 589) -> PutioCastMedia {
    PutioCastMedia(
      id: PutioFileID(rawValue: id), parentID: .root, title: "Movie.mkv",
      url: URL(string: "https://api.put.io/v2/files/\(id)/hls/media.m3u8?oauth_token=secret")!,
      artworkURL: nil, durationSeconds: 5400, startFromSeconds: start)
  }

  private func status(
    id: Int = 412, _ state: PutioCastPlayerState, position: Double = 600
  ) -> PutioCastMediaStatus {
    PutioCastMediaStatus(
      fileID: PutioFileID(rawValue: id), playerState: state, positionSeconds: position,
      durationSeconds: 5400)
  }

  private func makeModel(
    controller: CastControllerStub,
    resolutions: [Result<PutioCastResolution, PutioRuntimeError>],
    conversionStatuses: [PutioVideoConversionStatus] = [],
    subtitleMemory: PutioSubtitleMemory? = nil,
    waitSleep: @escaping PutioVideoWaitSleep = { _ in try await Task.sleep(for: .seconds(3_600)) }
  ) -> (PutioCastModel, Box) {
    controllers.append(controller)
    let box = Box(resolutions: resolutions, conversionStatuses: conversionStatuses)
    let ticks = box.ticks
    let model = PutioCastModel(
      controller: controller,
      conversionPollInterval: .milliseconds(5),
      resolve: { id in
        box.resolveRequests.append(id)
        guard !box.resolutions.isEmpty else { throw PutioRuntimeError.unknown }
        return try box.resolutions.removeFirst().get()
      },
      startConversion: { _ in box.conversionStarts += 1 },
      loadConversionStatus: { _ in
        guard !box.conversionStatuses.isEmpty else { return .completed }
        return box.conversionStatuses.removeFirst()
      },
      subtitleMemory: subtitleMemory,
      waitSleep: waitSleep,
      schedulePositionSaves: { ticks.schedule($0, $1) })
    return (model, box)
  }

  @MainActor
  final class Box {
    var resolutions: [Result<PutioCastResolution, PutioRuntimeError>]
    var conversionStatuses: [PutioVideoConversionStatus]
    var resolveRequests: [PutioFileID] = []
    var conversionStarts = 0
    var reports: [(PutioFileID, Int)] = []
    var remembersPosition = true
    let pipeline = PutioPlaybackPositionPipeline()
    fileprivate let ticks = SaveTicks()

    init(
      resolutions: [Result<PutioCastResolution, PutioRuntimeError>],
      conversionStatuses: [PutioVideoConversionStatus]
    ) {
      self.resolutions = resolutions
      self.conversionStatuses = conversionStatuses
    }

    var saves: PutioCastPositionSaves {
      PutioCastPositionSaves(
        remembersPosition: remembersPosition, pipeline: pipeline,
        report: { [weak self] id, seconds in self?.reports.append((id, seconds)) })
    }
  }

  /// XCTAssert autoclosures cannot await, so waits assert through this helper.
  private func expect(
    _ condition: @escaping @MainActor () -> Bool, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let met = try await waitUntil(condition)
    XCTAssertTrue(met, message, file: file, line: line)
    guard met else { throw WaitTimeout() }
  }

  private struct WaitTimeout: Error {}

  private func waitUntil(
    _ condition: @escaping @MainActor () -> Bool, timeout: Duration = .seconds(2)
  )
    async throws -> Bool
  {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if condition() { return true }
      try await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }

  private func castPlaying(
    _ model: PutioCastModel, _ controller: CastControllerStub, _ box: Box,
    position: Double = 600
  ) async throws {
    model.cast(route, saves: box.saves)
    try await expect({ model.media != nil && model.activity == .idle })
    controller.report(status(.playing, position: position))
  }

  func testCastLoadsTheHLSStreamFromTheSavedPositionThroughLoadingToPlaying() async throws {
    let controller = CastControllerStub()
    let expected = media()
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(expected))])
    XCTAssertTrue(model.isConnected)
    XCTAssertNil(model.phase)
    model.cast(route, saves: box.saves)
    XCTAssertEqual(model.castingRoute, route)
    XCTAssertEqual(model.phase, .loading)
    try await expect({ model.activity == .idle && model.media != nil })
    XCTAssertEqual(box.resolveRequests, [route.id])
    XCTAssertEqual(controller.loads.count, 1)
    XCTAssertEqual(controller.loads.first?.media.url.path, "/v2/files/412/hls/media.m3u8")
    XCTAssertEqual(controller.loads.first?.startSeconds, 589)
    XCTAssertEqual(model.phase, .loading, "loaded but not yet reported by the receiver")
    controller.report(status(.loading))
    XCTAssertEqual(model.phase, .loading, "the receiver is still loading the stream")
    controller.report(status(.playing))
    XCTAssertEqual(model.phase, .playing)
    XCTAssertTrue(model.isPlaying)
  }

  func testARelaunchMidCastBringsBackTheCastAndItsPositionSaves() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(media(start: 0)))])
    controller.onMediaResumed?(route.id)
    controller.report(status(.playing, position: 700))
    XCTAssertNil(model.castingRoute, "a resumed cast showed before the shell could save")

    model.resumesSessions(saving: box.saves)
    let fileID = route.id
    try await expect({ model.castingRoute?.id == fileID && model.media != nil })
    XCTAssertEqual(box.resolveRequests, [route.id])
    XCTAssertTrue(controller.loads.isEmpty, "a resumed cast reloaded the receiver")
    XCTAssertEqual(controller.statusRefreshes, 1, "the resumed cast never asked for status")
    XCTAssertEqual(model.currentTitle, "Movie.mkv")

    controller.report(status(.playing, position: 700))
    XCTAssertEqual(model.phase, .playing)
    box.ticks.fire()
    try await expect({ box.reports.map(\.1) == [700] }, "the resumed cast saves no position")
    await model.togglePlayback()?.value
    XCTAssertEqual(controller.commands.last, "pause")
    controller.approximatePositionSeconds = 900
    await model.seek(toSeconds: 900)?.value
    XCTAssertEqual(controller.commands.last, "seek:900")
    model.stopCasting()
    XCTAssertNil(model.castingRoute)
    try await expect({ controller.commands.last == "stop" })
  }

  func testAResumedCastThatFailsToResolveTriesAgainInTheForeground() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller,
      resolutions: [.failure(.transient), .success(.ready(media(start: 0)))])
    model.resumesSessions(saving: box.saves)
    controller.onMediaResumed?(route.id)
    try await expect({ box.resolveRequests.count == 1 })
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertNil(model.castingRoute)

    NotificationCenter.default.post(
      name: UIApplication.willEnterForegroundNotification, object: nil)
    let fileID = route.id
    try await expect({ model.castingRoute?.id == fileID }, "the resumed cast never came back")
    XCTAssertEqual(box.resolveRequests, [route.id, route.id])
  }

  func testAResumedCastIsDroppedWhenTheConnectionEndsFirst() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(media()))])
    controller.onMediaResumed?(route.id)
    controller.connect(.disconnected)
    model.resumesSessions(saving: box.saves)
    controller.connect(.connected(deviceName: "Living Room"))
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertNil(model.castingRoute)
    XCTAssertTrue(box.resolveRequests.isEmpty)
  }

  func testCastWaitsForThePhonesPendingSaveBeforeResolving() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(media()))])
    let save = PendingSave()
    box.pipeline.enqueue(fileID: route.id, position: 120) { _, _ in
      await withCheckedContinuation { save.continuation = $0 }
    }
    model.cast(route, saves: box.saves)
    try await expect({ save.continuation != nil })
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertTrue(box.resolveRequests.isEmpty, "resolved before the local save landed")
    save.continuation?.resume()
    try await expect({ box.resolveRequests == [self.route.id] })
  }

  @MainActor
  private final class PendingSave {
    var continuation: CheckedContinuation<Void, Never>?
  }

  func testConversionGateConvertsThenReResolvesAndFailureIsRetryable() async throws {
    let controller = CastControllerStub()
    let expected = media()
    let (model, box) = makeModel(
      controller: controller,
      resolutions: [.success(.conversionRequired), .success(.ready(expected))],
      conversionStatuses: [.queued, .converting(progress: 0.5), .completed])
    model.cast(route, saves: box.saves)
    try await expect({ model.media == expected })
    XCTAssertEqual(box.conversionStarts, 1)
    XCTAssertEqual(box.resolveRequests.count, 2)
    XCTAssertEqual(controller.loads.count, 1)

    let failing = CastControllerStub()
    let (failed, failedBox) = makeModel(
      controller: failing,
      resolutions: [
        .success(.conversionRequired), .success(.conversionRequired), .success(.ready(expected)),
      ],
      conversionStatuses: [.failed])
    failed.cast(route, saves: failedBox.saves)
    try await expect({ failed.phase == .failed(canRetry: true) })
    XCTAssertNil(failed.media)
    XCTAssertTrue(failing.loads.isEmpty)
    failedBox.conversionStatuses = [.completed]
    failed.retry()
    try await expect({ failed.media == expected })
    XCTAssertEqual(failedBox.conversionStarts, 2)
  }

  func testReceiverLoadFailureShowsTheFailedLayoutAndTryAgainLoads() async throws {
    let controller = CastControllerStub()
    controller.loadResults = [.failure(PutioCastControllerError(failure: .receiver)), .success(())]
    let expected = media()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(expected)), .success(.ready(expected))])
    model.cast(route, saves: box.saves)
    try await expect({ model.phase == .failed(canRetry: true) })
    XCTAssertNil(model.media)
    XCTAssertEqual(model.castingRoute, route, "the failed layout stays on the casting route")
    model.retry()
    XCTAssertEqual(model.phase, .loading)
    try await expect({ model.media == expected && model.activity == .idle })
    XCTAssertEqual(controller.loads.count, 2)

    let notFound = CastControllerStub()
    let (missing, missingBox) = makeModel(controller: notFound, resolutions: [.failure(.notFound)])
    missing.cast(route, saves: missingBox.saves)
    try await expect({ missing.phase == .failed(canRetry: false) })

    let expired = CastControllerStub()
    let (signedOut, expiredBox) = makeModel(
      controller: expired, resolutions: [.failure(.sessionExpired)])
    signedOut.cast(route, saves: expiredBox.saves)
    try await expect({ signedOut.activity == .idle && !signedOut.hasSession })
  }

  func testNewerCastWinsOverAStaleLoadAndSessionEndClearsEverything() async throws {
    let controller = CastControllerStub()
    controller.holdsLoad = true
    let first = media(id: 412)
    let second = media(id: 414)
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(first)), .success(.ready(second))])
    model.cast(route, saves: box.saves)
    try await expect({ controller.loads.count == 1 })
    controller.holdsLoad = false
    model.cast(
      PutioVideoRoute(id: PutioFileID(rawValue: 414), parentID: .root, title: "Next"),
      saves: box.saves)
    try await expect({ controller.loads.count == 2 })
    controller.releaseLoad()
    try await expect({ controller.completedLoads == 2 && model.media == second })
    XCTAssertEqual(model.media, second, "the stale load must not overwrite the newer cast")
    controller.report(status(id: 414, .playing))
    XCTAssertEqual(model.status?.fileID, PutioFileID(rawValue: 414))
    controller.report(status(id: 412, .playing))
    XCTAssertEqual(
      model.status?.fileID, PutioFileID(rawValue: 414), "another file's status is ignored")

    controller.connect(.disconnected)
    XCTAssertNil(model.media)
    XCTAssertNil(model.status)
    XCTAssertEqual(model.activity, .idle)
    XCTAssertFalse(model.hasSession)
    XCTAssertTrue(model.showsCastButton)
    controller.connect(.unavailable)
    XCTAssertFalse(model.showsCastButton)
    model.cast(route, saves: box.saves)
    XCTAssertEqual(model.activity, .idle, "casting while disconnected is a no-op")
  }

  func testCastButtonExplainsLocalNetworkInsteadOfOpeningThePicker() {
    let controller = CastControllerStub()
    controller.connection = .disconnected
    let (model, _) = makeModel(controller: controller, resolutions: [])
    model.castButtonTapped()
    XCTAssertTrue(model.presentsPicker)
    XCTAssertEqual(controller.commands, ["discover"])
    XCTAssertFalse(model.presentsLocalNetworkAlert)
    model.presentsPicker = false

    controller.connect(.localNetworkDenied)
    XCTAssertTrue(model.showsCastButton, "Local Network off hid the Cast button")
    model.castButtonTapped()
    XCTAssertFalse(model.presentsPicker, "Local Network off opened the picker")
    XCTAssertEqual(controller.commands, ["discover"], "Local Network off searched anyway")
    XCTAssertTrue(model.presentsLocalNetworkAlert)

    controller.connect(.unavailable)
    XCTAssertFalse(model.showsCastButton)
  }

  func testPickerListsDiscoveryAndChoosingADeviceClosesItAndConnects() {
    let controller = CastControllerStub()
    controller.connection = .disconnected
    let (model, _) = makeModel(controller: controller, resolutions: [])
    let tv = PutioCastDevice(
      id: "tv", name: "Living Room TV", model: "Chromecast with Google TV", kind: .tv,
      audioOnly: false, isSelected: false)
    let speaker = PutioCastDevice(
      id: "speaker", name: "Kitchen speaker", model: nil, kind: .speaker, audioOnly: true,
      isSelected: true)
    let found = PutioCastDiscovery(devices: [tv, speaker], isSearching: true)
    controller.onDiscoveryChanged?(found)
    XCTAssertEqual(model.discovery, found)

    model.castButtonTapped()
    model.choose(tv)
    XCTAssertFalse(model.presentsPicker, "choosing a device kept the picker open")
    XCTAssertEqual(controller.commands, ["discover", "connect:tv"])

    model.castButtonTapped()
    model.choose(speaker)
    XCTAssertFalse(model.presentsPicker)
    XCTAssertEqual(
      controller.commands, ["discover", "connect:tv", "discover"],
      "choosing the connected device reconnected it")
  }

  func testTransportSkipsTenSecondsAndClampsToTheMedia() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(media()))])
    model.togglePlayback()
    model.skip(by: 10)
    model.cast(route, saves: box.saves)
    try await expect({ model.media != nil })
    XCTAssertTrue(controller.commands.isEmpty, "controls need a receiver status")
    controller.report(status(.playing, position: 600))
    model.togglePlayback()
    try await expect({ controller.commands == ["pause"] })
    controller.report(status(.paused, position: 600))
    model.togglePlayback()
    try await expect({ controller.commands.last == "play" })
    controller.approximatePositionSeconds = 604
    model.skip(by: PutioVideoTimeline.skipInterval)
    try await expect({ controller.commands.last == "seek:614" })
    model.skip(by: -PutioVideoTimeline.skipInterval)
    try await expect({ controller.commands.last == "seek:594" })
    model.seek(toSeconds: -5)
    try await expect({ controller.commands.last == "seek:0" })
    model.seek(toSeconds: 9_000)
    try await expect({ controller.commands.last == "seek:5400" })
  }

  func testStopHandsBackTheReceiverPositionAndKeepsTheDevice() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(media()))])
    try await castPlaying(model, controller, box, position: 700)
    controller.approximatePositionSeconds = 702.6
    model.stopCasting()
    XCTAssertEqual(model.handback, PutioCastHandback(route: route, seconds: 702))
    XCTAssertNil(model.castingRoute)
    XCTAssertTrue(model.isConnected)
    try await expect({ controller.commands.last == "stop" })
    try await expect({ box.reports.map(\.1) == [702] }, "stop saves the receiver's position")
    model.clearHandback()
    XCTAssertNil(model.handback)
  }

  func testStopFromTheFailedLayoutHandsBackWithoutAPosition() async throws {
    let controller = CastControllerStub()
    controller.loadResults = [.failure(PutioCastControllerError(failure: .receiver))]
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(media()))])
    model.cast(route, saves: box.saves)
    try await expect({ model.phase == .failed(canRetry: true) })
    model.stopCasting()
    XCTAssertEqual(model.handback, PutioCastHandback(route: route, seconds: nil))
    XCTAssertFalse(controller.commands.contains("stop"), "nothing was loaded to stop")
  }

  func testEachNewReceiverConnectionGetsItsOwnIDAndARenameKeepsIt() {
    let controller = CastControllerStub()
    let (model, _) = makeModel(controller: controller, resolutions: [])
    let atOpen = model.connectionID
    XCTAssertNotNil(atOpen)

    controller.connect(.connected(deviceName: "Living Room TV"))
    XCTAssertEqual(model.connectionID, atOpen, "a renamed receiver is the same connection")

    controller.connect(.disconnected)
    XCTAssertNil(model.connectionID)
    controller.connect(.connecting(deviceName: "Bedroom"))
    XCTAssertNil(model.connectionID)
    controller.connect(.connected(deviceName: "Bedroom"))
    XCTAssertNotNil(model.connectionID)
    XCTAssertNotEqual(model.connectionID, atOpen, "a switched receiver is a new connection")
  }

  func testAnAudioOnlyReceiverGetsNoVideo() async throws {
    let controller = CastControllerStub()
    controller.connection = .connected(deviceName: "Kitchen speaker", audioOnly: true)
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(media()))])
    XCTAssertTrue(model.isConnected, "audio still casts to the speaker")
    XCTAssertFalse(model.castsVideo)
    XCTAssertNil(model.connectionID, "the player hands no video to the speaker")

    model.cast(route, saves: box.saves)
    for _ in 0..<20 { await Task.yield() }
    XCTAssertNil(model.castingRoute)
    XCTAssertTrue(box.resolveRequests.isEmpty, "the speaker cast resolved a video")
    XCTAssertTrue(controller.loads.isEmpty, "the speaker got a video load")
  }

  func testLosingTheConnectionHandsBackAndDisconnectEndsTheSession() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(media())), .success(.ready(media()))])
    try await castPlaying(model, controller, box, position: 650)
    controller.connect(.disconnected)
    XCTAssertEqual(model.handback?.seconds, 650)

    controller.connect(.connected(deviceName: "Living Room"))
    try await castPlaying(model, controller, box, position: 660)
    XCTAssertNil(model.handback, "a new cast clears the old hand-back")
    model.disconnect()
    XCTAssertEqual(model.handback?.seconds, 660)
    XCTAssertEqual(controller.commands.last, "end")
  }

  func testQueuedControlsAreDiscardedWhenAnotherCastStarts() async throws {
    let controller = CastControllerStub()
    let first = media()
    let second = media(id: 414)
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(first)), .success(.ready(second))])
    model.cast(route, saves: box.saves)
    try await expect({ model.media == first && model.activity == .idle })

    controller.report(status(.playing))
    let pause = try XCTUnwrap(model.togglePlayback())
    controller.report(status(.paused))
    let play = try XCTUnwrap(model.togglePlayback())
    let seek = try XCTUnwrap(model.seek(toSeconds: 30))
    // No suspension before replacement: every control still belongs to the old cast.
    model.cast(PutioVideoRoute(id: second.id, parentID: .root, title: "Next"), saves: box.saves)

    await pause.value
    await play.value
    await seek.value
    XCTAssertTrue(controller.commands.isEmpty, "queued controls must not reach the next cast")

    try await expect({ model.media == second && model.activity == .idle })
    controller.report(status(id: 414, .playing))
    await model.togglePlayback()?.value
    controller.report(status(id: 414, .paused))
    await model.togglePlayback()?.value
    await model.seek(toSeconds: 45)?.value
    XCTAssertEqual(controller.commands, ["pause", "play", "seek:45"])
  }

  func testControlFailureShowsTheFailedLayoutAndReceiverStatusRecovers() async throws {
    let controller = CastControllerStub()
    let expected = media()
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(expected))])
    model.cast(route, saves: box.saves)
    try await expect({ model.media == expected })

    let actions: [(String, () -> Void)] = [
      ("pause", { model.togglePlayback() }),
      ("seek:30", { model.seek(toSeconds: 30) }),
    ]
    for (command, action) in actions {
      controller.report(status(.playing))
      controller.commandFailure = PutioCastControllerError(failure: .receiver)
      action()
      try await expect(
        { model.phase == .failed(canRetry: true) && controller.commands.last == command },
        command)
      XCTAssertEqual(model.media, expected)
      XCTAssertTrue(model.isConnected)

      controller.commandFailure = nil
      controller.report(status(.paused))
      XCTAssertEqual(model.phase, .playing)
      model.togglePlayback()
      try await expect({ controller.commands.last == "play" })
    }
  }

  func testAReceiverStuckBufferingShowsTheFailedLayoutAndTryAgainResumesThere() async throws {
    let controller = CastControllerStub()
    let expected = media()
    let clock = StallClock()
    let (model, box) = makeModel(
      controller: controller,
      resolutions: [.success(.ready(expected)), .success(.ready(expected))],
      waitSleep: { try await clock.sleep($0) })
    try await castPlaying(model, controller, box)
    controller.report(status(.buffering, position: 1_200))
    XCTAssertEqual(model.phase, .playing)
    await clock.advance()
    XCTAssertEqual(model.phase, .playing, "buffering under thirty seconds is not a stall")
    await clock.advance()
    XCTAssertEqual(clock.requested.reduce(.zero, +), .seconds(30))
    XCTAssertEqual(model.phase, .failed(canRetry: true))
    controller.report(status(.buffering, position: 1_200))
    XCTAssertEqual(model.phase, .failed(canRetry: true), "a frozen receiver stays stalled")
    model.retry()
    try await expect({ controller.loads.count == 2 && model.activity == .idle })
    XCTAssertEqual(controller.loads.last?.startSeconds, 1_200)
    controller.report(status(.buffering, position: 1_200))
    await clock.advance()
    await clock.advance()
    XCTAssertEqual(model.phase, .failed(canRetry: true), "a stuck retry stalls again")
    controller.report(status(.playing, position: 1_200))
    XCTAssertEqual(model.phase, .playing)
  }

  func testAReceiverErrorShowsTheFailedLayoutAndTryAgainResumesThere() async throws {
    let controller = CastControllerStub()
    let expected = media()
    let (model, box) = makeModel(
      controller: controller,
      resolutions: [.success(.ready(expected)), .success(.ready(expected))])
    try await castPlaying(model, controller, box, position: 1_200)
    controller.report(status(.failed, position: 0))
    XCTAssertTrue(model.hasSession, "a receiver error keeps the cast layout")
    XCTAssertEqual(model.phase, .failed(canRetry: true))
    XCTAssertNil(model.handback)
    try await expect({ box.reports.map(\.1) == [1_200] }, "the last played position is saved")
    model.retry()
    try await expect({ controller.loads.count == 2 && model.activity == .idle })
    XCTAssertEqual(controller.loads.last?.startSeconds, 1_200)
  }

  func testReceiverPositionSavesEveryTenSecondsAndOnPauseAndSeek() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(media()))])
    try await castPlaying(model, controller, box, position: 589.9)
    XCTAssertEqual(box.ticks.intervals, [PutioVideoPositionReporter.interval])
    XCTAssertEqual(PutioVideoPositionReporter.interval, .seconds(10))
    box.ticks.fire()
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertTrue(box.reports.isEmpty, "the start position is not saved again")

    controller.report(status(.playing, position: 599.4))
    box.ticks.fire()
    try await expect({ box.reports.map(\.1) == [599] })
    XCTAssertEqual(model.reportedPosition?.seconds, 599)
    box.ticks.fire()
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(box.reports.count, 1, "an unchanged position is not repeated")

    controller.report(status(.paused, position: 604))
    try await expect({ box.reports.map(\.1) == [599, 604] }, "pause saves at once")

    controller.approximatePositionSeconds = 640
    await model.seek(toSeconds: 640)?.value
    try await expect({ box.reports.map(\.1) == [599, 604, 640] }, "seek saves at once")
  }

  func testPlayingToTheEndSavesThePlayedMark() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(media()))])
    try await castPlaying(model, controller, box, position: 5_399.5)
    controller.report(status(.idle, position: 0))
    try await expect({ box.reports.map(\.1) == [1] })
    XCTAssertFalse(model.hasSession)
    XCTAssertNil(model.handback, "an ended video is not handed back")
  }

  func testHandoffKeepsTheCurrentPositionWhenResumeIsOff() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(media()))])
    box.remembersPosition = false

    model.cast(route, saves: box.saves, startingAt: 701)
    try await expect({ model.activity == .idle && model.media != nil })

    XCTAssertEqual(controller.loads.first?.startSeconds, 701)
  }

  func testAnAccountThatForgetsPositionsStartsAtZeroAndSavesNothing() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(controller: controller, resolutions: [.success(.ready(media()))])
    box.remembersPosition = false
    try await castPlaying(model, controller, box, position: 601)
    XCTAssertEqual(controller.loads.first?.startSeconds, 0)
    box.ticks.fire()
    controller.report(status(.paused, position: 700))
    model.stopCasting()
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertTrue(box.reports.isEmpty)
    XCTAssertNil(model.reportedPosition)
    XCTAssertEqual(model.handback?.seconds, 700, "the phone still continues from the receiver")
  }

  func testReceiverIDComesFromTheBundleWithAPublicFallback() {
    XCTAssertEqual(PutioCastReceiver.appID(bundle: Bundle(for: ChromecastTests.self)), "CC1AD845")
    XCTAssertEqual(PutioCastReceiver.appID(bundle: .main), "CC1AD845")
    XCTAssertTrue(PutioCastReceiver.isValid("ABCD1234"))
    for bad in ["$(PUTIO_CHROMECAST_RECEIVER_APP_ID)", "abcd1234", "ABCD123", "ABCD123G", ""] {
      XCTAssertFalse(PutioCastReceiver.isValid(bad), bad)
    }
  }

  func testTheSwitchPicksThePutioReceiverAndBothAreDiscoverable() throws {
    XCTAssertEqual(PutioCastReceiver.appID(usesPutioReceiver: false), "CC1AD845")
    XCTAssertEqual(PutioCastReceiver.appID(usesPutioReceiver: true), "E3A4ADFA")
    let services = try XCTUnwrap(
      Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String])
    XCTAssertTrue(services.contains("_CC1AD845._googlecast._tcp"))
    XCTAssertTrue(services.contains("_E3A4ADFA._googlecast._tcp"))

    let defaults = try XCTUnwrap(UserDefaults(suiteName: "ChromecastTests.receiver"))
    defaults.removePersistentDomain(forName: "ChromecastTests.receiver")
    XCTAssertFalse(PutioCastReceiver.rememberedChoice(in: defaults))
    PutioCastReceiver.remember(usesPutioReceiver: true, in: defaults)
    XCTAssertTrue(PutioCastReceiver.rememberedChoice(in: defaults))
    defaults.removePersistentDomain(forName: "ChromecastTests.receiver")
  }

  func testThePutioReceiverGetsTheFileAndTokenOnlyInCustomData() throws {
    let video = PutioCastMedia(
      id: PutioFileID(rawValue: 42), parentID: PutioFileID(rawValue: 0), title: "Episode",
      url: URL(string: "https://api.put.io/v2/files/42/hls/media.m3u8?oauth_token=secret")!,
      artworkURL: nil, durationSeconds: 600, startFromSeconds: 90, downloadToken: "secret")
    let load = try XCTUnwrap(
      PutioGoogleCastController.putioReceiverLoad(
        for: video, startSeconds: 90, onPutioReceiver: true))
    let json = try JSONSerialization.data(withJSONObject: load, options: .sortedKeys)
    XCTAssertEqual(
      String(decoding: json, as: UTF8.self),
      #"{"fileId":42,"method":"hls","position":90,"token":"secret"}"#)
    XCTAssertFalse(String(describing: video).contains("secret"))
    XCTAssertFalse(String(reflecting: video).contains("secret"))

    XCTAssertNil(
      PutioGoogleCastController.putioReceiverLoad(
        for: video, startSeconds: 90, onPutioReceiver: false))
    let audio = PutioCastMedia(
      id: PutioFileID(rawValue: 7), parentID: PutioFileID(rawValue: 0), title: "Song",
      url: URL(string: "https://api.put.io/v2/files/7/stream?oauth_token=secret")!,
      artworkURL: nil, durationSeconds: 60, startFromSeconds: 0,
      kind: .audio(contentType: "audio/mpeg"), downloadToken: "secret")
    XCTAssertNil(
      PutioGoogleCastController.putioReceiverLoad(
        for: audio, startSeconds: 0, onPutioReceiver: true))
  }

  private func subtitledMedia(englishIsDefault: Bool = true) -> PutioCastMedia {
    PutioCastMedia(
      id: PutioFileID(rawValue: 412), parentID: .root, title: "Movie.mkv",
      url: URL(string: "https://api.put.io/v2/files/412/hls/media.m3u8?oauth_token=secret")!,
      artworkURL: nil, durationSeconds: 5400, startFromSeconds: 589,
      subtitleRenditions: [
        PutioSubtitleRendition(name: "English", languageTag: "en", isDefault: englishIsDefault),
        PutioSubtitleRendition(name: "Turkish", languageTag: "tr"),
      ])
  }

  private let english = 1_000
  private let turkish = 1_001
  private var receiverText: [PutioCastTextTrack] {
    [
      PutioCastTextTrack(id: english, languageCode: "en", name: "English"),
      PutioCastTextTrack(id: turkish, languageCode: "tr", name: "Turkish"),
    ]
  }
  private let receiverAudio = [
    PutioCastAudioTrack(id: 1, languageCode: "en", name: nil),
    PutioCastAudioTrack(id: 2, languageCode: "tr", name: nil),
  ]

  private func trackStatus(_ active: [Int], audio: [PutioCastAudioTrack]? = nil)
    -> PutioCastMediaStatus
  {
    PutioCastMediaStatus(
      fileID: route.id, playerState: .playing, positionSeconds: 600, durationSeconds: 5400,
      audioTracks: audio ?? receiverAudio, textTracks: receiverText, activeTrackIDs: active)
  }

  private func memory() throws -> PutioSubtitleMemory {
    let suite = "cast-tracks-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
    return PutioSubtitleMemory(defaults: defaults)
  }

  func testTheFirstStatusWithManifestSubtitlesStartsTheRememberedOrDefaultTrack() async throws {
    let cases: [(PutioSubtitleTrack?, Bool, [[Int]])] = [
      (nil, true, [[1, english]]),
      (nil, false, []),
      (PutioSubtitleTrack(id: 0, title: "Turkish", languageTag: "tr"), true, [[1, turkish]]),
    ]
    for (remembered, englishIsDefault, expected) in cases {
      let subtitleMemory = try memory()
      if let remembered { subtitleMemory.remember(remembered) }
      let controller = CastControllerStub()
      let (model, box) = makeModel(
        controller: controller,
        resolutions: [.success(.ready(subtitledMedia(englishIsDefault: englishIsDefault)))],
        subtitleMemory: subtitleMemory)
      model.cast(route, saves: box.saves)
      try await expect({ controller.loads.count == 1 && model.activity == .idle })
      XCTAssertEqual(controller.loads[0].activeTrackIDs, [], "the receiver has no tracks yet")
      controller.report(
        PutioCastMediaStatus(
          fileID: route.id, playerState: .loading, positionSeconds: 0, durationSeconds: 5400))
      XCTAssertEqual(controller.trackSwitches, [], "picked before the manifest loaded")

      controller.report(trackStatus([1]))
      try await expect({ controller.trackSwitches.count == expected.count })
      controller.report(trackStatus(expected.last ?? [1]))
      controller.report(trackStatus(expected.last ?? [1]))
      XCTAssertEqual(controller.trackSwitches, expected, "\(String(describing: remembered))")
    }
  }

  func testWithoutTheMasterPlaylistTheReceiversOwnPickStays() async throws {
    let controller = CastControllerStub()
    let unnamed = subtitledMedia()
    let (model, box) = makeModel(
      controller: controller,
      resolutions: [
        .success(
          .ready(
            PutioCastMedia(
              id: unnamed.id, parentID: unnamed.parentID, title: unnamed.title, url: unnamed.url,
              artworkURL: nil, durationSeconds: unnamed.durationSeconds,
              startFromSeconds: unnamed.startFromSeconds)))
      ],
      subtitleMemory: try memory())
    model.cast(route, saves: box.saves)
    try await expect({ controller.loads.count == 1 && model.activity == .idle })
    controller.report(trackStatus([1, turkish]))
    controller.report(trackStatus([1, turkish]))

    XCTAssertEqual(controller.trackSwitches, [], "an unknown default turned subtitles off")
    XCTAssertEqual(model.selectedSubtitle, turkish)
  }

  func testAHandOffKeepsTheAudioAndSubtitlePickedOnThePhone() async throws {
    let cases: [(PutioRememberedSubtitle, switches: [[Int]])] = [
      (.off, [[2]]),
      (.language("tr"), [[1, turkish], [2, turkish]]),
    ]
    for (subtitle, switches) in cases {
      let controller = CastControllerStub()
      let (model, box) = makeModel(
        controller: controller, resolutions: [.success(.ready(subtitledMedia()))],
        subtitleMemory: try memory())
      model.cast(
        route, saves: box.saves, startingAt: 600,
        tracks: PutioVideoTrackChoice(audioLanguage: "tr", subtitle: subtitle))
      try await expect({ controller.loads.count == 1 && model.activity == .idle })
      XCTAssertEqual(controller.loads[0].activeTrackIDs, [], "\(subtitle)")

      controller.report(trackStatus([1]))
      try await expect({ controller.trackSwitches.count == switches.count })
      controller.report(trackStatus(switches.last ?? []))
      controller.report(trackStatus(switches.last ?? []))
      XCTAssertEqual(controller.trackSwitches, switches, "\(subtitle)")
      XCTAssertEqual(model.selectedAudio, 2)
    }
  }

  func testTryAgainAfterAStallKeepsTheHandedOffTracks() async throws {
    for carriedBeforeStall in [false, true] {
      let controller = CastControllerStub()
      let clock = StallClock()
      let (model, box) = makeModel(
        controller: controller,
        resolutions: [.success(.ready(subtitledMedia())), .success(.ready(subtitledMedia()))],
        subtitleMemory: try memory(), waitSleep: { try await clock.sleep($0) })
      model.cast(
        route, saves: box.saves, startingAt: 600,
        tracks: PutioVideoTrackChoice(audioLanguage: "tr", subtitle: .off))
      try await expect({ controller.loads.count == 1 && model.activity == .idle })
      if carriedBeforeStall {
        controller.report(trackStatus([1]))
        try await expect({ controller.trackSwitches.count == 1 })
      }
      controller.report(
        PutioCastMediaStatus(
          fileID: route.id, playerState: .buffering, positionSeconds: 600, durationSeconds: 5400,
          audioTracks: carriedBeforeStall ? receiverAudio : [],
          activeTrackIDs: carriedBeforeStall ? [2] : []))
      await clock.advance()
      await clock.advance()
      XCTAssertEqual(model.phase, .failed(canRetry: true))

      model.retry()
      try await expect({ controller.loads.count == 2 && model.activity == .idle })
      XCTAssertEqual(controller.loads[1].activeTrackIDs, [], "\(carriedBeforeStall)")
      let switches = controller.trackSwitches.count
      controller.report(trackStatus([1]))
      try await expect({ controller.trackSwitches.count == switches + 1 })
      XCTAssertEqual(controller.trackSwitches.last, [2], "\(carriedBeforeStall)")
    }
  }

  func testChipsFollowTheReceiversActiveTracksAndListManifestSubtitles() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(subtitledMedia()))])
    model.cast(route, saves: box.saves)
    try await expect({ model.media != nil && model.activity == .idle })
    controller.report(trackStatus([1, english]))
    controller.report(trackStatus([2, turkish]))
    let chips = model.chipTracks
    XCTAssertTrue(chips.enabled)
    XCTAssertEqual(chips.audioTracks.map(\.title), ["English", "Turkish"])
    XCTAssertEqual(chips.selectedAudioTitle, "Turkish")
    XCTAssertEqual(chips.selectedSubtitleTitle, "Turkish")
    XCTAssertEqual(chips.subtitleMenu.rows.map(\.track.id), [english, turkish])
    XCTAssertEqual(chips.subtitleMenu.rows.map(\.title), ["English", "Turkish"])
    XCTAssertEqual(controller.trackSwitches, [], "the default was already showing")

    controller.report(trackStatus([1]))
    XCTAssertEqual(model.chipTracks.selectedSubtitleTitle, "Off")
    XCTAssertEqual(model.chipTracks.selectedAudio, 1)
  }

  func testSwitchingSendsTheAudioAndTextTrackIDsAndOffSendsNoTextTrack() async throws {
    let subtitleMemory = try memory()
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(subtitledMedia()))],
      subtitleMemory: subtitleMemory)
    model.cast(route, saves: box.saves)
    try await expect({ model.media != nil && model.activity == .idle })
    controller.report(trackStatus([1, english]))

    await model.pickSubtitle(turkish)?.value
    controller.report(trackStatus([1, turkish]))
    await model.selectAudio(2)?.value
    controller.report(trackStatus([2, turkish]))
    await model.pickSubtitle(nil)?.value
    controller.report(trackStatus([2]))
    await model.pickSubtitle(english)?.value
    controller.report(trackStatus([2, 7, english]))
    XCTAssertNil(model.pickSubtitle(english), "choosing the shown subtitle sent a switch")
    await model.pickSubtitle(nil)?.value

    XCTAssertEqual(
      controller.trackSwitches, [[1, turkish], [2, turkish], [2], [2, english], [2, 7]])
    XCTAssertEqual(subtitleMemory.remembered, .off)
    XCTAssertNil(model.selectAudio(2), "choosing the playing track sent a switch")
    XCTAssertNil(model.toast)
  }

  func testAFailedSwitchKeepsThePreviousTrackAndSaysSo() async throws {
    let subtitleMemory = try memory()
    subtitleMemory.remember(PutioSubtitleTrack(id: 0, title: "English", languageTag: "eng"))
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(subtitledMedia()))],
      subtitleMemory: subtitleMemory)
    model.cast(route, saves: box.saves)
    try await expect({ model.media != nil && model.activity == .idle })
    controller.report(trackStatus([1, english]))
    controller.trackSwitchFailure = PutioCastControllerError(failure: .receiver)

    let switching = model.pickSubtitle(turkish)
    XCTAssertEqual(model.selectedSubtitle, turkish, "the menu did not show the choice at once")
    await switching?.value
    XCTAssertEqual(model.selectedSubtitle, english)
    XCTAssertEqual(model.toast?.text, "Couldn’t load subtitles")
    XCTAssertEqual(subtitleMemory.remembered, .language("eng"))
    XCTAssertEqual(model.phase, .playing, "a failed switch failed the cast")

    model.toast = nil
    await model.selectAudio(2)?.value
    XCTAssertEqual(model.selectedAudio, 1)
    XCTAssertEqual(model.toast?.text, "Couldn’t switch audio track")
  }

  func testASubtitleChoiceIsRememberedWhenAnAudioSwitchOverlapsIt() async throws {
    let subtitleMemory = try memory()
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(subtitledMedia()))],
      subtitleMemory: subtitleMemory)
    model.cast(route, saves: box.saves)
    try await expect({ model.media != nil && model.activity == .idle })
    controller.report(trackStatus([1, english]))
    controller.holdsTrackSwitches = true

    let subtitle = model.pickSubtitle(turkish)
    let audio = model.selectAudio(2)
    try await expect({ controller.trackSwitches.count == 2 })
    controller.releaseTrackSwitches()
    await subtitle?.value
    await audio?.value

    XCTAssertEqual(controller.trackSwitches, [[1, turkish], [2, turkish]])
    XCTAssertEqual(subtitleMemory.remembered, .language("tr"))
  }

  func testATrackSwitchQueuedBeforeTheReceiverMovesOnIsNotSent() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(subtitledMedia()))])
    model.cast(route, saves: box.saves)
    try await expect({ model.media != nil && model.activity == .idle })
    controller.report(trackStatus([1, english]))

    let switching = model.pickSubtitle(turkish)
    controller.report(nil)
    await switching?.value

    XCTAssertEqual(controller.trackSwitches, [], "the old choice reached the next media")
  }

  func testReturningToTheForegroundRereadsTheReceiversTracks() async throws {
    let controller = CastControllerStub()
    let (model, box) = makeModel(
      controller: controller, resolutions: [.success(.ready(subtitledMedia()))])
    NotificationCenter.default.post(
      name: UIApplication.willEnterForegroundNotification, object: nil)
    XCTAssertEqual(controller.statusRefreshes, 0, "refreshed with nothing cast")
    model.cast(route, saves: box.saves)
    try await expect({ model.media != nil && model.activity == .idle })
    NotificationCenter.default.post(
      name: UIApplication.willEnterForegroundNotification, object: nil)
    XCTAssertEqual(controller.statusRefreshes, 1)
  }
}
