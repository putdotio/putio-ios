import Foundation
import XCTest

@testable import PutioDomain

@MainActor
private final class PlaybackResolverStub {
  private(set) var requestedIDs: [PutioFileID] = []
  var results: [Result<PutioPlaybackResolution, PutioRuntimeError>]

  init(_ results: [Result<PutioPlaybackResolution, PutioRuntimeError>]) {
    self.results = results
  }

  func resolve(_ fileID: PutioFileID) async throws -> PutioPlaybackResolution {
    requestedIDs.append(fileID)
    guard !results.isEmpty else {
      throw PutioRuntimeError.unknown
    }
    return try results.removeFirst().get()
  }
}

@MainActor
private final class CancellationPlaybackResolver {
  let started = XCTestExpectation(description: "CancellationPlaybackResolver suspended")
  private(set) var attempts = 0
  let source: PutioPlaybackSource

  init(source: PutioPlaybackSource) {
    self.source = source
  }

  func resolve(_: PutioFileID) async throws -> PutioPlaybackResolution {
    attempts += 1
    if attempts == 1 {
      started.fulfill()
      try await Task.sleep(for: .seconds(60))
    }
    return .ready(source)
  }
}

@MainActor
private final class VideoConversionStub {
  private(set) var startRequests: [PutioFileID] = []
  private(set) var statusRequests: [PutioFileID] = []
  private(set) var sleepDurations: [Duration] = []
  var startResults: [Result<Void, PutioRuntimeError>]
  var statusResults: [Result<PutioVideoConversionStatus, PutioRuntimeError>]

  init(
    startResults: [Result<Void, PutioRuntimeError>] = [.success(())],
    statusResults: [Result<PutioVideoConversionStatus, PutioRuntimeError>]
  ) {
    self.startResults = startResults
    self.statusResults = statusResults
  }

  func start(_ fileID: PutioFileID) async throws {
    startRequests.append(fileID)
    guard !startResults.isEmpty else { throw PutioRuntimeError.unknown }
    try startResults.removeFirst().get()
  }

  func status(_ fileID: PutioFileID) async throws -> PutioVideoConversionStatus {
    statusRequests.append(fileID)
    guard !statusResults.isEmpty else { throw PutioRuntimeError.unknown }
    return try statusResults.removeFirst().get()
  }

  func sleep(for duration: Duration) async throws {
    sleepDurations.append(duration)
    await Task.yield()
  }
}

@MainActor
private final class SuspendedConversionStatus {
  let started = XCTestExpectation(description: "SuspendedConversionStatus suspended")
  private(set) var startRequests: [PutioFileID] = []
  private(set) var requests = 0

  func start(_ fileID: PutioFileID) async throws {
    startRequests.append(fileID)
  }

  func load(_: PutioFileID) async throws -> PutioVideoConversionStatus {
    requests += 1
    if requests == 1 {
      started.fulfill()
      try await Task.sleep(for: .seconds(60))
    }
    return .completed
  }
}

@MainActor
private final class SuspendedConversionStart {
  let started = XCTestExpectation(description: "SuspendedConversionStart suspended")
  private(set) var requests = 0

  func start(_: PutioFileID) async throws {
    requests += 1
    started.fulfill()
    try await Task.sleep(for: .seconds(60))
  }
}

@MainActor
private final class HeldConversionStatus {
  let held = XCTestExpectation(description: "HeldConversionStatus holds the first load")
  private var continuation: CheckedContinuation<PutioVideoConversionStatus, Never>?

  func load(_: PutioFileID) async throws -> PutioVideoConversionStatus {
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      held.fulfill()
    }
  }

  func release(_ status: PutioVideoConversionStatus) {
    continuation?.resume(returning: status)
    continuation = nil
  }
}

@MainActor
private final class ConversionCancelRecorder {
  var requests: [PutioFileID] = []
  var order: [String] = []
}

@MainActor
private final class HeldConversionStart {
  let held = XCTestExpectation(description: "HeldConversionStart holds the start")
  var onFinish: () -> Void = {}
  private var continuation: CheckedContinuation<Void, Never>?

  func start(_: PutioFileID) async throws {
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      held.fulfill()
    }
    onFinish()
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }
}

@MainActor
private final class HeldConvertedResolve {
  let held = XCTestExpectation(description: "HeldConvertedResolve holds the converted source")
  private var resolutions = 0
  private var continuation: CheckedContinuation<PutioPlaybackResolution, Never>?

  func resolve(_: PutioFileID) async throws -> PutioPlaybackResolution {
    resolutions += 1
    guard resolutions > 1 else { return .conversionRequired }
    return await withCheckedContinuation { continuation in
      self.continuation = continuation
      held.fulfill()
    }
  }

  func release(_ resolution: PutioPlaybackResolution) {
    continuation?.resume(returning: resolution)
    continuation = nil
  }
}

@MainActor
final class PutioVideoPlaybackModelTests: XCTestCase {
  private let fileID = PutioFileID(rawValue: 411)

  func testPlayOnlineKeepsRetryOnTheStreamAfterARefusal() async throws {
    for original in [false, true] {
      let local = PutioPlaybackSource(
        url: URL(fileURLWithPath: original ? "/offline/movie.mkv" : "/offline/movie.movpkg"),
        startFromSeconds: 0, original: original ? PutioOriginalPlayback(player: .engine) : nil)
      let resolver = PlaybackResolverStub([
        .failure(.transient), .success(.ready(playbackSource())),
      ])
      let model = PutioVideoPlaybackModel(
        fileID: fileID, initialResolution: .ready(local), resolve: resolver.resolve)
      await model.loadIfNeeded()
      await model.playerFailed(.playback, heldSeconds: 37)
      await model.playOnline()
      XCTAssertFalse(model.failedSourceIsStored)
      let failure = try XCTUnwrap(PutioVideoPlaybackFailure.resolving(PutioRuntimeError.transient))
      XCTAssertEqual(model.state, .failed(failure))
      await model.retry()
      XCTAssertEqual(model.state, .ready(playbackSource().resuming(at: 37)))
      XCTAssertEqual(resolver.requestedIDs, [fileID, fileID])
    }
  }

  func testDownloadedRetriesNeverResolveAStreamEvenForExpiredAccess() async {
    for original in [false, true] {
      let local = PutioPlaybackSource(
        url: URL(fileURLWithPath: original ? "/offline/movie.mkv" : "/offline/movie.movpkg"),
        startFromSeconds: 0, original: original ? PutioOriginalPlayback(player: .engine) : nil)
      let resolver = PlaybackResolverStub([.success(.ready(playbackSource()))])
      let model = PutioVideoPlaybackModel(
        fileID: fileID, initialResolution: .ready(local), resolveConverted: resolver.resolve,
        resolve: resolver.resolve)
      await model.loadIfNeeded()
      for fault in [PutioVideoPlayerFault.playback, .connectionLost, .accessExpired] {
        await model.playerFailed(fault, heldSeconds: 37, beforeFirstFrame: true)
        XCTAssertTrue(model.failedSourceIsStored)
        await model.retry()
        XCTAssertEqual(model.state, .ready(local.resuming(at: 37)))
        XCTAssertTrue(resolver.requestedIDs.isEmpty)
      }
    }
  }

  func testReadySourceResolvesWithoutConversion() async {
    let source = playbackSource()
    let readyResolver = PlaybackResolverStub([.success(.ready(source))])
    let readyModel = PutioVideoPlaybackModel(fileID: fileID) {
      try await readyResolver.resolve($0)
    }

    await readyModel.loadIfNeeded()

    XCTAssertEqual(readyModel.state, .ready(source))
    XCTAssertEqual(readyResolver.requestedIDs, [fileID])

  }

  func testSuccessorRouteFromALocalSourceStartsAtItsSavedPositionWithoutResolving() async {
    let local = PutioPlaybackSource(
      url: URL(fileURLWithPath: "/offline/episode-2.mp4"), startFromSeconds: 12)
    let route = PutioVideoRoute(
      nextVideo: PutioPlayableNextVideo(
        video: PutioNextVideo(
          id: PutioFileID(rawValue: 412), parentID: PutioFileID(rawValue: 410),
          name: "Episode 2.mp4"),
        initialResolution: .ready(local)))
    let resolver = PlaybackResolverStub([])
    let model = PutioVideoPlaybackModel(
      fileID: route.id,
      initialResolution: route.initialResolution,
      resolve: { try await resolver.resolve($0) }
    )

    await model.loadIfNeeded()

    XCTAssertEqual(route.id, PutioFileID(rawValue: 412))
    XCTAssertEqual(route.parentID, PutioFileID(rawValue: 410))
    XCTAssertEqual(model.state, .ready(local))
    XCTAssertTrue(resolver.requestedIDs.isEmpty)
  }

  func testPreparedConversionResolutionIsConsumedBeforeFinalResolution() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([.success(.ready(source))])
    let conversion = VideoConversionStub(statusResults: [.success(.completed)])
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      initialResolution: .conversionRequired,
      conversionPollInterval: .milliseconds(10),
      startConversion: { try await conversion.start($0) },
      loadConversionStatus: { try await conversion.status($0) },
      sleep: { try await conversion.sleep(for: $0) },
      resolve: { try await resolver.resolve($0) }
    )

    await model.loadIfNeeded()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(resolver.requestedIDs, [fileID])
  }

  func testConversionLifecycleResolvesTheEventualPlaybackSource() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    // The resolve miss after COMPLETED re-checks the conversion once.
    let conversion = VideoConversionStub(statusResults: [
      .success(.queued),
      .success(.converting(progress: 0.35)),
      .success(.completed),
      .success(.completed),
    ])
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      conversionPollInterval: .milliseconds(10),
      startConversion: { try await conversion.start($0) },
      loadConversionStatus: { try await conversion.status($0) },
      sleep: { try await conversion.sleep(for: $0) },
      resolve: { try await resolver.resolve($0) }
    )

    await model.loadIfNeeded()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(conversion.startRequests, [fileID])
    XCTAssertEqual(conversion.statusRequests, [fileID, fileID, fileID, fileID])
    XCTAssertEqual(resolver.requestedIDs, [fileID, fileID, fileID])
    XCTAssertEqual(conversion.sleepDurations.count, 3)
  }

  func testStartFailureRetriesTheConversionRequest() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    let conversion = VideoConversionStub(
      startResults: [.failure(.transient), .success(())],
      statusResults: [.success(.completed)]
    )
    let model = conversionModel(resolver: resolver, conversion: conversion)

    await model.loadIfNeeded()
    XCTAssertEqual(conversionFailure(from: model)?.kind, .transient)

    await model.retry()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(conversion.startRequests, [fileID, fileID])
  }

  func testQueuedStateWaitsForConversionStartAcceptance() async {
    let resolver = PlaybackResolverStub([.success(.conversionRequired)])
    let suspendedStart = SuspendedConversionStart()
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      startConversion: { try await suspendedStart.start($0) },
      loadConversionStatus: { _ in .queued },
      resolve: { try await resolver.resolve($0) }
    )

    let loadTask = Task { await model.loadIfNeeded() }
    defer { loadTask.cancel() }
    await fulfillment(of: [suspendedStart.started], timeout: 2)
    guard suspendedStart.requests > 0 else { return }

    XCTAssertEqual(model.state, .conversionRequired)
    loadTask.cancel()
    await loadTask.value
    XCTAssertEqual(model.state, .conversionRequired)
  }

  func testPollFailureRetriesStatusWithoutStartingAgain() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    let conversion = VideoConversionStub(statusResults: [
      .failure(.transient),
      .success(.completed),
    ])
    let model = conversionModel(resolver: resolver, conversion: conversion)

    await model.loadIfNeeded()
    XCTAssertEqual(
      conversionFailure(from: model),
      PutioVideoPlaybackFailure(
        kind: .conversionStatus, title: "Can’t check conversion status",
        message: "Check your connection and try again."))

    await model.retry()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(conversion.startRequests, [fileID])
    XCTAssertEqual(conversion.statusRequests, [fileID, fileID])
  }

  func testUnavailableRightAfterTheStartWaitsAndThenCannotConvert() async {
    let resolver = PlaybackResolverStub([.success(.conversionRequired)])
    let conversion = VideoConversionStub(statusResults: [
      .success(.unavailable),
      .success(.unavailable),
    ])
    let model = conversionModel(resolver: resolver, conversion: conversion)

    await model.loadIfNeeded()

    XCTAssertEqual(
      conversionFailure(from: model),
      PutioVideoPlaybackFailure(
        kind: .conversionUnavailable, title: "Can’t play this file",
        message: "This video can’t be converted."))
    XCTAssertEqual(conversion.startRequests, [fileID])
    XCTAssertEqual(conversion.statusRequests, [fileID, fileID])
  }

  func testRateLimitedStatusReadKeepsItsOwnReason() async {
    let resolver = PlaybackResolverStub([.success(.conversionRequired)])
    let conversion = VideoConversionStub(statusResults: [.failure(.rateLimited)])
    let model = conversionModel(resolver: resolver, conversion: conversion)

    await model.loadIfNeeded()

    XCTAssertEqual(
      conversionFailure(from: model),
      PutioVideoPlaybackFailure(
        kind: .rateLimited, title: "Couldn’t convert video",
        message: "put.io is receiving too many requests. Try again shortly."))
  }

  func testLostStatusReadAfterCompletionAsksToCheckAgain() async {
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.conversionRequired),
    ])
    let conversion = VideoConversionStub(statusResults: [
      .success(.completed),
      .failure(.transient),
    ])
    let model = conversionModel(resolver: resolver, conversion: conversion)

    await model.loadIfNeeded()

    XCTAssertEqual(conversionFailure(from: model)?.kind, .conversionStatus)
  }

  func testConversionStatusIsReadEveryFiveSecondsByDefault() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    let conversion = VideoConversionStub(statusResults: [.success(.queued), .success(.completed)])
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      startConversion: { try await conversion.start($0) },
      loadConversionStatus: { try await conversion.status($0) },
      sleep: { try await conversion.sleep(for: $0) },
      resolve: { try await resolver.resolve($0) }
    )

    await model.loadIfNeeded()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(conversion.sleepDurations, [.seconds(5)])
  }

  func testTerminalConversionFailureRestartsConversionOnRetry() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    let conversion = VideoConversionStub(
      startResults: [.success(()), .success(())],
      statusResults: [.success(.failed), .success(.completed)]
    )
    let model = conversionModel(resolver: resolver, conversion: conversion)

    await model.loadIfNeeded()
    XCTAssertEqual(conversionFailure(from: model), .conversion)

    await model.retry()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(conversion.startRequests, [fileID, fileID])
  }

  func testCancellationAfterAcceptedStartResumesByPollingNotRestarting() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    let suspendedStatus = SuspendedConversionStatus()
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      startConversion: { try await suspendedStatus.start($0) },
      loadConversionStatus: { try await suspendedStatus.load($0) },
      resolve: { try await resolver.resolve($0) }
    )

    // Cancel while the first status poll is suspended: the start already
    // committed, so the retry must not POST a second conversion.
    let loadTask = Task { await model.loadIfNeeded() }
    defer { loadTask.cancel() }
    await fulfillment(of: [suspendedStatus.started], timeout: 2)
    guard suspendedStatus.requests > 0 else { return }
    loadTask.cancel()
    await loadTask.value

    await model.retry()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(suspendedStatus.startRequests, [fileID])
  }

  func testCompletedConversionThatFlipsToErrorFailsInsteadOfSpinning() async {
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.conversionRequired),
      .success(.conversionRequired),
    ])
    let conversion = VideoConversionStub(statusResults: [
      .success(.completed),
      .success(.completed),
      .success(.failed),
    ])
    let model = conversionModel(resolver: resolver, conversion: conversion)

    await model.loadIfNeeded()

    XCTAssertEqual(conversionFailure(from: model), .conversion)
    XCTAssertEqual(conversion.statusRequests.count, 3)
    XCTAssertEqual(resolver.requestedIDs.count, 3)
  }

  func testCompletedConversionThatNeverResolvesGivesUpAfterBoundedAttempts() async {
    let attempts = PutioVideoPlaybackModel.maximumConvertedSourceAttempts
    let resolver = PlaybackResolverStub(
      Array(repeating: .success(.conversionRequired), count: attempts + 1))
    let conversion = VideoConversionStub(
      statusResults: Array(repeating: .success(.completed), count: attempts + 1))
    let model = conversionModel(resolver: resolver, conversion: conversion)

    await model.loadIfNeeded()

    XCTAssertEqual(conversionFailure(from: model), .conversion)
    XCTAssertEqual(resolver.requestedIDs.count, attempts + 1)
  }

  func testCompletedConversionThatRegressesToConvertingResumesPolling() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    let conversion = VideoConversionStub(statusResults: [
      .success(.completed),
      .success(.converting(progress: 0.9)),
      .success(.completed),
    ])
    let model = conversionModel(resolver: resolver, conversion: conversion)

    await model.loadIfNeeded()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(conversion.startRequests, [fileID])
  }

  func testConversionPollingCancelsWithoutPresentingAnError() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    let suspendedStatus = SuspendedConversionStatus()
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      startConversion: { try await suspendedStatus.start($0) },
      loadConversionStatus: { try await suspendedStatus.load($0) },
      resolve: { try await resolver.resolve($0) }
    )

    let loadTask = Task { await model.loadIfNeeded() }
    defer { loadTask.cancel() }
    await fulfillment(of: [suspendedStatus.started], timeout: 2)
    guard suspendedStatus.requests > 0 else { return }
    loadTask.cancel()
    await loadTask.value

    XCTAssertEqual(model.state, .conversionQueued)

    await model.loadIfNeeded()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(suspendedStatus.startRequests, [fileID])
    XCTAssertEqual(suspendedStatus.requests, 2)
  }

  func testCancelConversionStopsWatchingAndDropsTheConversion() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    let status = HeldConversionStatus()
    let cancelled = ConversionCancelRecorder()
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      startConversion: { _ in },
      loadConversionStatus: { try await status.load($0) },
      cancelConversion: { cancelled.requests.append($0) },
      resolve: { try await resolver.resolve($0) }
    )

    let loadTask = Task { await model.loadIfNeeded() }
    await fulfillment(of: [status.held], timeout: 2)

    let didCancel = await model.cancelConversion()
    status.release(.completed)
    await loadTask.value

    XCTAssertTrue(didCancel)
    XCTAssertTrue(model.cancelsConversion)
    XCTAssertEqual(cancelled.requests, [fileID])
    XCTAssertEqual(model.state, .conversionQueued, "a cancelled conversion never plays")
    XCTAssertEqual(resolver.requestedIDs, [fileID])
  }

  func testCancelDuringTheStartWaitsForItBeforeDroppingTheConversion() async {
    let resolver = PlaybackResolverStub([.success(.conversionRequired)])
    let start = HeldConversionStart()
    let calls = ConversionCancelRecorder()
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      startConversion: { try await start.start($0) },
      loadConversionStatus: { _ in .queued },
      cancelConversion: { _ in calls.order.append("cancel") },
      resolve: { try await resolver.resolve($0) }
    )
    start.onFinish = { calls.order.append("start") }

    let loadTask = Task { await model.loadIfNeeded() }
    await fulfillment(of: [start.held], timeout: 2)
    XCTAssertEqual(model.state, .conversionRequired)

    let cancelTask = Task { await model.cancelConversion() }
    await Task.yield()
    XCTAssertEqual(calls.order, [], "the cancel waits for the start")
    start.release()
    let didCancel = await cancelTask.value
    await loadTask.value

    XCTAssertTrue(didCancel)
    XCTAssertEqual(calls.order, ["start", "cancel"])
    XCTAssertEqual(model.state, .conversionRequired, "a cancelled start is never watched")
  }

  func testFailedCancelKeepsTheConversionAndRetryWatchesItAgain() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired),
      .success(.ready(source)),
    ])
    let suspendedStatus = SuspendedConversionStatus()
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      startConversion: { try await suspendedStatus.start($0) },
      loadConversionStatus: { try await suspendedStatus.load($0) },
      cancelConversion: { _ in throw PutioRuntimeError.transient },
      resolve: { try await resolver.resolve($0) }
    )

    let loadTask = Task { await model.loadIfNeeded() }
    defer { loadTask.cancel() }
    await fulfillment(of: [suspendedStatus.started], timeout: 2)

    let didCancel = await model.cancelConversion()
    XCTAssertFalse(didCancel)
    XCTAssertFalse(model.cancelsConversion)

    await model.retry()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(suspendedStatus.startRequests, [fileID], "the retry watches, never restarts")
  }

  func testCancelConversionOutsideTheConversionDoesNothing() async {
    let source = playbackSource()
    let cancelled = ConversionCancelRecorder()
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      cancelConversion: { cancelled.requests.append($0) },
      resolve: { _ in .ready(source) }
    )
    await model.loadIfNeeded()

    let didCancel = await model.cancelConversion()

    XCTAssertFalse(didCancel)
    XCTAssertTrue(cancelled.requests.isEmpty)
    XCTAssertEqual(model.state, .ready(source))
  }

  func testCompletedConversionCannotBeCancelled() async {
    let source = playbackSource()
    let resolver = HeldConvertedResolve()
    let cancelled = ConversionCancelRecorder()
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      startConversion: { _ in },
      loadConversionStatus: { _ in .completed },
      cancelConversion: { cancelled.requests.append($0) },
      resolve: { try await resolver.resolve($0) }
    )

    let loadTask = Task { await model.loadIfNeeded() }
    await fulfillment(of: [resolver.held], timeout: 2)
    XCTAssertEqual(model.state, .conversionCompleted)
    XCTAssertFalse(model.state.canCancelConversion)

    let didCancel = await model.cancelConversion()
    resolver.release(.ready(source))
    await loadTask.value

    XCTAssertFalse(didCancel)
    XCTAssertTrue(cancelled.requests.isEmpty, "a finished MP4 is never deleted")
    XCTAssertEqual(model.state, .ready(source))
  }

  func testBackDuringACancelLeavesOnce() async {
    let start = HeldConversionStart()
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      startConversion: { try await start.start($0) },
      loadConversionStatus: { _ in .queued },
      cancelConversion: { _ in },
      resolve: { _ in .conversionRequired }
    )

    let loadTask = Task { await model.loadIfNeeded() }
    await fulfillment(of: [start.held], timeout: 2)
    let cancelTask = Task { await model.cancelConversion() }
    await Task.yield()

    XCTAssertTrue(model.leave(), "Back leaves")
    start.release()
    let didCancel = await cancelTask.value
    await loadTask.value

    XCTAssertTrue(didCancel)
    XCTAssertFalse(model.leave(), "the finished cancel does not leave again")
  }

  func testResolutionFailureIsTypedAndRetryCanRecover() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([
      .failure(.transient),
      .success(.ready(source)),
    ])
    let model = PutioVideoPlaybackModel(fileID: fileID) {
      try await resolver.resolve($0)
    }

    await model.loadIfNeeded()

    guard case .failed(let failure) = model.state else {
      return XCTFail("expected typed failure")
    }
    XCTAssertEqual(failure.kind, .transient)
    XCTAssertEqual(failure.title, "Couldn’t open video")

    await model.retry()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(resolver.requestedIDs, [fileID, fileID])
  }

  func testEveryResolutionFailureMapsToStableRecoveryCopy() async throws {
    let cases: [(Error, PutioVideoPlaybackFailure)] = [
      (
        PutioRuntimeError.notFound,
        PutioVideoPlaybackFailure(
          kind: .notFound,
          title: "Video not found",
          message: "It may have been moved or deleted."
        )
      ),
      (
        PutioRuntimeError.rateLimited,
        PutioVideoPlaybackFailure(
          kind: .rateLimited,
          title: "Couldn’t open video",
          message: "put.io is receiving too many requests. Try again shortly."
        )
      ),
      (
        PutioRuntimeError.transient,
        PutioVideoPlaybackFailure(
          kind: .transient,
          title: "Couldn’t open video",
          message: "Check your connection and try again."
        )
      ),
      (
        PutioRuntimeError.invalidResponse,
        PutioVideoPlaybackFailure(
          kind: .invalidResponse,
          title: "Couldn’t open video",
          message: "put.io returned an invalid response. Try again."
        )
      ),
      (
        PutioRuntimeError.unknown,
        PutioVideoPlaybackFailure(
          kind: .unknown,
          title: "Couldn’t open video",
          message: "put.io couldn’t prepare this video. Try again."
        )
      ),
      (
        NSError(domain: "PutioVideoPlaybackModelTests", code: 1),
        PutioVideoPlaybackFailure(
          kind: .unknown,
          title: "Couldn’t open video",
          message: "put.io couldn’t prepare this video. Try again."
        )
      ),
    ]

    for (error, expected) in cases {
      XCTAssertEqual(try XCTUnwrap(PutioVideoPlaybackFailure.resolving(error)), expected)
    }
  }

  func testCancellationCanRetryWithoutBecomingAnError() async {
    let source = playbackSource()
    let resolver = CancellationPlaybackResolver(source: source)
    let model = PutioVideoPlaybackModel(fileID: fileID) {
      try await resolver.resolve($0)
    }

    let loadTask = Task { await model.loadIfNeeded() }
    defer { loadTask.cancel() }
    await fulfillment(of: [resolver.started], timeout: 2)
    guard resolver.attempts > 0 else { return }
    loadTask.cancel()
    await loadTask.value

    XCTAssertEqual(model.state, .loading)

    await model.loadIfNeeded()

    XCTAssertEqual(model.state, .ready(source))
    XCTAssertEqual(resolver.attempts, 2)
  }

  func testActiveCancellationErrorBecomesARecoverableFailure() async {
    let model = PutioVideoPlaybackModel(fileID: fileID) { _ in
      throw CancellationError()
    }

    await model.loadIfNeeded()

    guard case .failed(let failure) = model.state else {
      return XCTFail("expected recoverable failure, got \(model.state)")
    }
    XCTAssertEqual(failure.kind, .unknown)
  }

  func testPlayerFailureBecomesRecoverableAndIgnoresNonReadyStates() async {
    let source = playbackSource()
    let resolver = PlaybackResolverStub([.success(.ready(source))])
    let model = PutioVideoPlaybackModel(fileID: fileID) {
      try await resolver.resolve($0)
    }

    model.playerFailed()
    XCTAssertEqual(model.state, .loading)

    await model.loadIfNeeded()
    model.playerFailed()

    XCTAssertEqual(model.state, .failed(.playback))
  }

  func testPlayerFailureKeepsItsTransportFault() async {
    let resolver = PlaybackResolverStub([.success(.ready(playbackSource()))])
    let model = PutioVideoPlaybackModel(fileID: fileID) {
      try await resolver.resolve($0)
    }

    await model.loadIfNeeded()
    model.playerFailed(.connectionLost)

    XCTAssertEqual(model.state, .failed(.connectionLost))
  }

  func testAnExpiredStreamRefetchesOnceWithoutAnErrorAndResumesWhereItStopped() async {
    let saved = playbackSource()
    var statesAtResolve: [PutioVideoPlaybackState] = []
    var model: PutioVideoPlaybackModel?
    let resolver = PlaybackResolverStub([.success(.ready(saved)), .success(.ready(saved))])
    model = PutioVideoPlaybackModel(fileID: fileID) {
      if let model { statesAtResolve.append(model.state) }
      return try await resolver.resolve($0)
    }
    guard let model else { return XCTFail("model was not created") }

    await model.loadIfNeeded()
    await model.playerFailed(.accessExpired, heldSeconds: 214)

    XCTAssertEqual(resolver.requestedIDs.count, 2)
    XCTAssertEqual(statesAtResolve.last, .ready(saved), "the refetch showed a loading state")
    XCTAssertEqual(
      model.state,
      .ready(PutioPlaybackSource(url: saved.url, startFromSeconds: 214, resumesAfterFailure: true)))
    XCTAssertEqual(model.playerAttempt, 2, "the refetched source kept the failed player")
  }

  func testASecondExpiryShowsTheExpiredStateAndTryAgainResumesThere() async {
    let saved = playbackSource()
    let resolver = PlaybackResolverStub(Array(repeating: .success(.ready(saved)), count: 4))
    let model = PutioVideoPlaybackModel(fileID: fileID) { try await resolver.resolve($0) }

    await model.loadIfNeeded()
    await model.playerFailed(.accessExpired, heldSeconds: 214)
    await model.playerFailed(.accessExpired, heldSeconds: 214)

    XCTAssertEqual(model.state, .failed(.accessExpired))
    XCTAssertEqual(resolver.requestedIDs.count, 2, "the expired state refetched again")

    await model.retry()
    XCTAssertEqual(
      model.state,
      .ready(PutioPlaybackSource(url: saved.url, startFromSeconds: 214, resumesAfterFailure: true)))

    await model.playerFailed(.accessExpired, heldSeconds: 250)
    XCTAssertEqual(
      model.state,
      .ready(PutioPlaybackSource(url: saved.url, startFromSeconds: 250, resumesAfterFailure: true)),
      "Try again did not give the next expiry its own silent refetch")
  }

  func testAnExpiryAfterTheRefetchedSourcePlayedGetsItsOwnSilentRefetch() async {
    let saved = playbackSource()
    let resolver = PlaybackResolverStub(Array(repeating: .success(.ready(saved)), count: 3))
    let model = PutioVideoPlaybackModel(fileID: fileID) { try await resolver.resolve($0) }

    await model.loadIfNeeded()
    await model.playerFailed(.accessExpired, heldSeconds: 214)
    model.playerReady()
    await model.playerFailed(.accessExpired, heldSeconds: 3_600)

    XCTAssertEqual(resolver.requestedIDs.count, 3)
    XCTAssertEqual(
      model.state,
      .ready(
        PutioPlaybackSource(url: saved.url, startFromSeconds: 3_600, resumesAfterFailure: true)))
  }

  func testASessionFailureDuringTheSilentRefetchLeavesNoFrozenPlayer() async {
    let resolver = PlaybackResolverStub([
      .success(.ready(playbackSource())), .failure(.sessionExpired),
    ])
    let model = PutioVideoPlaybackModel(fileID: fileID) { try await resolver.resolve($0) }

    await model.loadIfNeeded()
    await model.playerFailed(.accessExpired, heldSeconds: 214)

    XCTAssertEqual(model.state, .failed(.accessExpired))
  }

  func testALostConnectionShowsItsStateAndTryAgainResumesThere() async {
    let saved = playbackSource()
    let resolver = PlaybackResolverStub([.success(.ready(saved)), .success(.ready(saved))])
    let model = PutioVideoPlaybackModel(fileID: fileID) { try await resolver.resolve($0) }

    await model.loadIfNeeded()
    await model.playerFailed(.connectionLost, heldSeconds: 333)

    XCTAssertEqual(model.state, .failed(.connectionLost))
    XCTAssertEqual(resolver.requestedIDs.count, 1)

    await model.retry()
    XCTAssertEqual(
      model.state,
      .ready(PutioPlaybackSource(url: saved.url, startFromSeconds: 333, resumesAfterFailure: true)))
  }

  func testPlayerErrorsReadAsExpiredAccessLostConnectionOrPlayback() async {
    let forbidden = NSError(
      domain: NSURLErrorDomain, code: -1102,
      userInfo: [
        NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12660)
      ])
    let refused = NSError(
      domain: NSURLErrorDomain, code: -1004,
      userInfo: [
        NSUnderlyingErrorKey: NSError(domain: "kCFErrorDomainCFNetwork", code: -1004)
      ])
    let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
    let missing = NSError(domain: "CoreMediaErrorDomain", code: -12938)
    let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)

    XCTAssertEqual(PutioVideoPlayerFault(error: forbidden), .accessExpired)
    XCTAssertEqual(PutioVideoPlayerFault(error: refused), .connectionLost)
    XCTAssertEqual(PutioVideoPlayerFault(error: offline), .connectionLost)
    XCTAssertEqual(PutioVideoPlayerFault(error: missing), .playback)
    XCTAssertEqual(PutioVideoPlayerFault(error: cancelled), .playback)
    XCTAssertEqual(PutioVideoPlayerFault(error: nil), .playback)
  }

  func testTheStartIsChosenOnceAndARetryKeepsItUntilTheServerMoves() async {
    let saved = playbackSource()
    let moved = PutioPlaybackSource(url: saved.url, startFromSeconds: 12)
    let restarted = PutioPlaybackSource(url: saved.url, startFromSeconds: 0)
    let resolver = PlaybackResolverStub([
      .success(.conversionRequired), .success(.ready(saved)), .success(.ready(saved)),
      .success(.ready(moved)),
    ])
    let conversion = VideoConversionStub(statusResults: [.success(.completed)])
    var asked: [Bool] = []
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      conversionPollInterval: .milliseconds(10),
      startConversion: { try await conversion.start($0) },
      loadConversionStatus: { try await conversion.status($0) },
      sleep: { try await conversion.sleep(for: $0) },
      chooseStart: { source, afterConversion in
        asked.append(afterConversion)
        return PutioVideoStart.source(source, startingWith: .startOver)
      },
      resolve: { try await resolver.resolve($0) }
    )

    await model.loadIfNeeded()
    XCTAssertEqual(asked, [true])
    XCTAssertEqual(model.state, .ready(restarted))

    model.playerFailed()
    await model.retry()
    XCTAssertEqual(asked, [true], "a retry must not ask again")
    XCTAssertEqual(model.state, .ready(restarted), "a retry dropped Start over")

    model.playerFailed()
    await model.retry()
    XCTAssertEqual(model.state, .ready(moved), "a newer saved position lost to the old choice")
  }

  func testARetryResumesWhereAStalledStreamStopped() async {
    let saved = playbackSource()
    let restarted = PutioPlaybackSource(url: saved.url, startFromSeconds: 0)
    let resolver = PlaybackResolverStub([.success(.ready(saved)), .success(.ready(saved))])
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      chooseStart: { source, _ in PutioVideoStart.source(source, startingWith: .startOver) },
      resolve: { try await resolver.resolve($0) }
    )

    await model.loadIfNeeded()
    XCTAssertEqual(model.state, .ready(restarted))

    await model.retry(resumingAt: 734)
    XCTAssertEqual(model.state, .ready(saved.resuming(at: 734)))
  }

  func testAVideoThatNeedsConversionAsksWhereToStartExactlyOnce() async {
    let saved = playbackSource()
    let route = PutioVideoRoute(id: fileID, parentID: PutioFileID(rawValue: 1), title: "Movie.mkv")
    let startPoint = PutioVideoStartPoint(
      savedSeconds: saved.startFromSeconds, durationSeconds: 5400, needsConversion: true)
    let cases:
      [(method: PutioPlaybackMethod, converts: Bool, choice: PutioVideoResumePrompt.Choice)] = [
        (.directPlay, true, .resume),
        (.directPlay, true, .startOver),
        (.standard, false, .resume),
        (.standard, false, .startOver),
        (.standard, true, .startOver),
      ]
    for (method, converts, choice) in cases {
      let label = "\(method) converts: \(converts) \(choice)"
      var asked: [Int] = []
      let opening = PutioVideoStart.opening(
        route, from: startPoint, method: method, remembersPosition: true, rule: .default)
      let shown: PutioVideoRoute
      switch opening {
      case .show(let route):
        shown = route
      case .ask(let positionSeconds):
        asked.append(positionSeconds)
        shown = route.starting(with: choice)
      }
      let resolver = PlaybackResolverStub(
        (converts ? [.success(.conversionRequired)] : []) + [.success(.ready(saved))])
      let conversion = VideoConversionStub(statusResults: [.success(.completed)])
      let model = PutioVideoPlaybackModel(
        fileID: fileID,
        conversionPollInterval: .milliseconds(10),
        startConversion: { try await conversion.start($0) },
        loadConversionStatus: { try await conversion.status($0) },
        sleep: { try await conversion.sleep(for: $0) },
        chooseStart: PutioVideoStart.choice(
          for: shown.start, remembersPosition: true, rule: .default,
          durationSeconds: { _ in 5400 },
          ask: { position, _ in
            asked.append(position)
            return choice
          }),
        resolve: { try await resolver.resolve($0) }
      )

      await model.loadIfNeeded()

      XCTAssertEqual(asked, [saved.startFromSeconds], label)
      XCTAssertEqual(
        model.state, .ready(PutioVideoStart.source(saved, startingWith: choice)), label)
    }
  }

  func testAConvertedVideoHandsOffOnlyWhenTheReceiverConnectedDuringTheWait() async {
    enum Choice { case startOver, savedPosition, resumeAtSavedSecond }
    let cases: [(atOpen: Int?, afterWait: Int, choice: Choice, handedOff: [Int?])] = [
      (nil, 1, .startOver, [0]),
      (nil, 1, .savedPosition, [nil]),
      (nil, 1, .resumeAtSavedSecond, [90]),
      (1, 1, .startOver, []),
      (1, 2, .savedPosition, [nil]),
    ]
    for (atOpen, afterWait, choice, expected) in cases {
      let saved = playbackSource()
      let resolver = PlaybackResolverStub([.success(.conversionRequired), .success(.ready(saved))])
      let conversion = VideoConversionStub(statusResults: [.success(.completed)])
      var connection = atOpen
      var handedOff: [Int?] = []
      let model = PutioVideoPlaybackModel(
        fileID: fileID,
        conversionPollInterval: .milliseconds(10),
        startConversion: { try await conversion.start($0) },
        loadConversionStatus: { try await conversion.status($0) },
        sleep: { try await conversion.sleep(for: $0) },
        chooseStart: { source, _ in
          switch choice {
          case .startOver: PutioVideoStart.source(source, startingWith: .startOver)
          case .savedPosition: source
          case .resumeAtSavedSecond:
            PutioPlaybackSource(
              url: source.url, startFromSeconds: source.startFromSeconds,
              resumesAfterFailure: true)
          }
        },
        handOffConverted: PutioVideoConvertedHandOff(
          connection: { connection },
          handOff: { startOverride, _ in
            handedOff.append(startOverride)
            return true
          }),
        resolve: { fileID in
          connection = afterWait
          return try await resolver.resolve(fileID)
        }
      )

      await model.loadIfNeeded()
      XCTAssertEqual(handedOff, expected)
      if expected.isEmpty {
        XCTAssertEqual(
          model.state, .ready(PutioPlaybackSource(url: saved.url, startFromSeconds: 0)),
          "a receiver connected before the wait took the video")
      } else {
        XCTAssertEqual(model.state, .conversionCompleted)
      }
    }
  }

  func testAReceiverConnectedWhilePreparingTakesAVideoThatNeedsNoConversion() async {
    var connection: Int?
    var handedOff: [Int?] = []
    let model = noConversionModel(connection: { connection }, handedOff: { handedOff.append($0) })

    await model.loadIfNeeded()
    connection = 1
    model.receiverConnected(preparing: false, playingAtSeconds: nil)
    XCTAssertEqual(handedOff, [], "a paused video left the phone")
    connection = 2
    model.receiverConnected(preparing: true, playingAtSeconds: nil)
    XCTAssertEqual(handedOff, [0], "a preparing video stayed on the phone")
  }

  func testAReceiverConnectedWhileResolvingTakesAVideoThatNeedsNoConversion() async {
    var connection: Int?
    var handedOff: [Int?] = []
    let model = noConversionModel(
      connection: { connection }, handedOff: { handedOff.append($0) },
      resolving: { connection = 1 })

    await model.loadIfNeeded()
    XCTAssertEqual(handedOff, [0], "a resolving video stayed on the phone")
    XCTAssertEqual(model.state, .loading)
  }

  func testAReceiverConnectedWhileAReloadPreparesLeavesTheVideoOnThePhone() async {
    var connection: Int?
    var handedOff: [Int?] = []
    let model = noConversionModel(connection: { connection }, handedOff: { handedOff.append($0) })

    await model.loadIfNeeded()
    model.playbackStarted()
    connection = 1
    model.receiverConnected(preparing: true, playingAtSeconds: nil)
    XCTAssertEqual(handedOff, [], "a reload cast the first start instead of the playing position")
  }

  func testARetryLeavesTheVideoOffAReceiverConnectedWhilePaused() async {
    var connection: Int?
    var handedOff: [Int?] = []
    let model = noConversionModel(
      connection: { connection }, handedOff: { handedOff.append($0) }, attempts: 2)

    await model.loadIfNeeded()
    model.playbackStarted()
    connection = 1
    model.receiverConnected(preparing: false, playingAtSeconds: nil)
    model.playerFailed()
    await model.retry()
    XCTAssertEqual(handedOff, [], "a retry cast to a receiver the video stayed off")
    XCTAssertEqual(
      model.state, .ready(PutioPlaybackSource(url: playbackSource().url, startFromSeconds: 0)))
  }

  func testAReadySourceOffersItsStartWithoutConversion() async {
    let saved = playbackSource()
    let resolver = PlaybackResolverStub([.success(.ready(saved))])
    var asked: [Bool] = []
    let model = PutioVideoPlaybackModel(
      fileID: fileID,
      chooseStart: { source, afterConversion in
        asked.append(afterConversion)
        return source
      },
      resolve: { try await resolver.resolve($0) }
    )

    await model.loadIfNeeded()
    XCTAssertEqual(asked, [false])
    XCTAssertEqual(model.state, .ready(saved))
  }

  func testSessionFailuresRemainOwnedByTheSessionRoot() async {
    XCTAssertNil(PutioVideoPlaybackFailure.resolving(PutioRuntimeError.authenticationRequired))
    XCTAssertNil(PutioVideoPlaybackFailure.resolving(PutioRuntimeError.sessionExpired))
  }

  private func noConversionModel(
    connection: @escaping @MainActor @Sendable () -> Int?,
    handedOff: @escaping @MainActor @Sendable (Int?) -> Void,
    resolving: @escaping @MainActor @Sendable () -> Void = {},
    attempts: Int = 1
  ) -> PutioVideoPlaybackModel {
    let resolver = PlaybackResolverStub(
      Array(repeating: .success(.ready(playbackSource())), count: attempts))
    return PutioVideoPlaybackModel(
      fileID: fileID,
      chooseStart: { source, _ in PutioVideoStart.source(source, startingWith: .startOver) },
      handOffConverted: PutioVideoConvertedHandOff(
        connection: connection,
        handOff: { startOverride, _ in
          handedOff(startOverride)
          return true
        }),
      resolve: { fileID in
        resolving()
        return try await resolver.resolve(fileID)
      }
    )
  }

  private func playbackSource() -> PutioPlaybackSource {
    PutioPlaybackSource(
      url: URL(string: "https://media.example.test/video.m3u8?oauth_token=secret")!,
      startFromSeconds: 90
    )
  }

  private func conversionModel(
    resolver: PlaybackResolverStub,
    conversion: VideoConversionStub
  ) -> PutioVideoPlaybackModel {
    PutioVideoPlaybackModel(
      fileID: fileID,
      conversionPollInterval: .milliseconds(10),
      startConversion: { try await conversion.start($0) },
      loadConversionStatus: { try await conversion.status($0) },
      sleep: { try await conversion.sleep(for: $0) },
      resolve: { try await resolver.resolve($0) }
    )
  }

  private func conversionFailure(
    from model: PutioVideoPlaybackModel
  ) -> PutioVideoPlaybackFailure? {
    guard case .failed(let failure) = model.state else {
      XCTFail("expected conversion failure, got \(model.state)")
      return nil
    }
    return failure
  }
}
