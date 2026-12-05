import PutioCore
import XCTest

@testable import Putio

@MainActor
final class FilesBrowserSeededAPIIntegrationTests: XCTestCase {
  override func setUp() {
    super.setUp()
    HarnessSeededAPI.delaysResponses = false
    HarnessSeededAPI.resetPlaybackPositions()
    HarnessSeededAPI.resetVideoConversion()
    HarnessSeededAPI.resetFileActions()
  }

  override func tearDown() {
    HarnessSeededAPI.delaysResponses = true
    super.tearDown()
  }

  func testSeededUnsupportedDeepLinkReturnsPDFMetadataThroughTheSDK() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()
    let file = try await runtime.getFile(fileID: PutioFileID(rawValue: 413))
    XCTAssertEqual(file.kind, .pdf)
    XCTAssertEqual(file.parentID, .root)
  }

  func testSeededHistoryOpensAuthoritativeFolderAndVideoMetadata() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()
    let events = try await runtime.listHistory()
    let folderEvent = try XCTUnwrap(events.items.first { $0.id == 810 })
    let videoEvent = try XCTUnwrap(events.items.first { $0.id == 809 })
    let folder = try await runtime.getFile(fileID: XCTUnwrap(folderEvent.fileID))
    let video = try await runtime.getFile(fileID: XCTUnwrap(videoEvent.fileID))
    XCTAssertEqual(folder.kind, .folder)
    XCTAssertEqual(video.kind, .video)
    XCTAssertEqual(video.parentID, folder.id)
    XCTAssertNotNil(PutioBrowserItemPresentation(item: video).fileRoute?.videoPlaybackRoute)
    let missingEvent = try XCTUnwrap(events.items.first { $0.id == 808 })
    do {
      _ = try await runtime.getFile(fileID: XCTUnwrap(missingEvent.fileID))
      XCTFail("expected missing event file to remain unavailable")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .notFound)
    }
  }

  func testSeededTrashSupportsListRestoreDeleteAndEmpty() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()

    let initialPage = try await runtime.listTrash()
    XCTAssertEqual(initialPage.items.map(\.id.rawValue), [419, 420])
    let cursor = try XCTUnwrap(initialPage.nextCursor)

    do {
      _ = try await runtime.listTrash()
      XCTFail("expected the first Trash refresh to fail")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .transient)
    }
    let refreshedPage = try await runtime.listTrash()
    XCTAssertEqual(refreshedPage.items, initialPage.items)

    let continuedPage = try await runtime.listTrash(cursor: cursor)
    XCTAssertEqual(continuedPage.items.map(\.id.rawValue), [421])
    XCTAssertNil(continuedPage.nextCursor)

    let restored = try await runtime.restoreTrashItem(fileID: PutioFileID(rawValue: 419))
    XCTAssertEqual(restored, .restored(destinationID: .root))
    do {
      try await runtime.permanentlyDeleteTrashItem(fileID: PutioFileID(rawValue: 420))
      XCTFail("expected the first permanent-delete fixture request to fail")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .transient)
    }
    try await runtime.permanentlyDeleteTrashItem(fileID: PutioFileID(rawValue: 420))
    let pageAfterDeletingPrefix = try await runtime.listTrash(cursor: cursor)
    XCTAssertEqual(pageAfterDeletingPrefix.items.map(\.id.rawValue), [421])
    try await runtime.emptyTrash()

    do {
      _ = try await runtime.listTrash()
      XCTFail("expected the first empty Trash refresh to fail")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .transient)
    }
    let emptyPage = try await runtime.listTrash()
    XCTAssertTrue(emptyPage.items.isEmpty)
  }

  func testRootFolderAndNestedFileFlow() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()

    guard case .signedIn = runtime.session.state else {
      return XCTFail("expected seeded session to restore")
    }

    let folderID = PutioFileID(rawValue: 410)
    let fileID = PutioFileID(rawValue: 411)
    let root = try await runtime.listFiles(parentID: .root)
    let folder = try XCTUnwrap(root.items.first { $0.id == folderID })
    let folderRoute = try XCTUnwrap(
      PutioBrowserItemPresentation(item: folder).folderRoute
    )
    let nested = try await runtime.listFiles(parentID: folderRoute.id)
    let file = try XCTUnwrap(nested.items.first { $0.id == fileID })
    let fileRoute = try XCTUnwrap(
      PutioBrowserItemPresentation(item: file).fileRoute
    )

    XCTAssertEqual(root.folder?.id, .root)
    XCTAssertEqual(
      root.items.map(\.id),
      [
        folderID, PutioFileID(rawValue: 412),
        PutioFileID(rawValue: HarnessSeededAPI.imageFileID),
        PutioFileID(rawValue: HarnessSeededAPI.archiveFileID),
        PutioFileID(rawValue: HarnessSeededAPI.audioTrackFileID),
        PutioFileID(rawValue: HarnessSeededAPI.audioSuccessorFileID),
        PutioFileID(rawValue: 413),
      ]
    )
    XCTAssertEqual(root.sort, .nameAscending)
    XCTAssertEqual(root.nextCursor, HarnessSeededAPI.rootContinuationCursor)
    XCTAssertNil(nested.nextCursor)
    XCTAssertEqual(folderRoute.id, folderID)
    XCTAssertEqual(nested.folder?.id, folderID)
    XCTAssertEqual(
      nested.items.map(\.id), [fileID, PutioFileID(rawValue: HarnessSeededAPI.seasonFolderID)])
    XCTAssertEqual(nested.itemCount, 2)
    XCTAssertEqual(fileRoute.id, fileID)
    XCTAssertEqual(fileRoute.item.parentID, folderID)
    XCTAssertEqual(fileRoute.item.kind, .video)
  }

  func testSeededSearchRemovesDeletedFolderAndItsContinuation() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()
    let initial = try await runtime.searchFiles(query: "harness")
    XCTAssertEqual(initial.items.map(\.id.rawValue), [410])
    let cursor = try XCTUnwrap(initial.nextCursor)

    try await runtime.deleteFile(fileID: PutioFileID(rawValue: 410))

    for query in ["harness", "retry"] {
      let refreshed = try await runtime.searchFiles(query: query)
      XCTAssertTrue(refreshed.items.isEmpty)
      XCTAssertNil(refreshed.nextCursor)
    }
    let continued = try await runtime.continueFileSearch(cursor: cursor)
    XCTAssertTrue(continued.items.isEmpty)
    XCTAssertNil(continued.nextCursor)
  }

  func testSeededRootContinuesOncePerCursorAndPersistsSort() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()

    let root = try await runtime.listFiles(parentID: .root)
    let cursor = try XCTUnwrap(root.nextCursor)
    let page = try await runtime.continueFiles(cursor: cursor)
    XCTAssertEqual(
      page.items.map(\.id), [PutioFileID(rawValue: HarnessSeededAPI.rootContinuationFileID)])
    XCTAssertEqual(page.items.first?.kind, .other("ARCHIVE"))
    XCTAssertNil(page.nextCursor)
    do {
      _ = try await runtime.continueFiles(cursor: "stale")
      XCTFail("expected an unknown cursor to be rejected")
    } catch {
      XCTAssertNotNil(error as? PutioRuntimeError)
    }

    try await runtime.setFolderSort(folderID: .root, sort: .nameDescending)
    let sorted = try await runtime.listFiles(parentID: .root)
    XCTAssertEqual(sorted.sort, .nameDescending)
    XCTAssertEqual(sorted.items.map(\.id), root.items.reversed().map(\.id))
  }

  func testSeededConversionTransitionsNestedVideoToPlayback() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()

    let root = try await runtime.listFiles(parentID: .root)
    let nested = try await runtime.listFiles(parentID: PutioFileID(rawValue: 410))
    let videos = (root.items + nested.items).filter { $0.kind == .video }

    let initialResolution = try await runtime.resolveVideoPlaybackSource(
      fileID: PutioFileID(rawValue: 411)
    )
    XCTAssertEqual(initialResolution, .conversionRequired)
    do {
      try await runtime.startVideoConversion(fileID: PutioFileID(rawValue: 411))
      XCTFail("expected the first seeded conversion request to fail")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .transient)
    }
    try await runtime.startVideoConversion(fileID: PutioFileID(rawValue: 411))
    let queued = try await runtime.videoConversionStatus(fileID: PutioFileID(rawValue: 411))
    let converting = try await runtime.videoConversionStatus(fileID: PutioFileID(rawValue: 411))
    let completed = try await runtime.videoConversionStatus(fileID: PutioFileID(rawValue: 411))
    XCTAssertEqual(queued, .queued)
    guard case .converting(let progress) = converting else {
      return XCTFail("expected converting status, got \(converting)")
    }
    XCTAssertEqual(progress, 0.35, accuracy: 0.001)
    XCTAssertEqual(completed, .completed)

    var sources: [Int: PutioPlaybackSource] = [:]
    for video in videos {
      guard case .ready(let source) = try await runtime.resolveVideoPlaybackSource(fileID: video.id)
      else { return XCTFail("expected seeded video \(video.id.rawValue) to be ready") }
      sources[video.id.rawValue] = source
    }

    XCTAssertEqual(Set(sources.keys), [411, 412])
    XCTAssertEqual(sources[411]?.url.path, "/v2/files/411/hls/media.m3u8")
    XCTAssertEqual(sources[411]?.startFromSeconds, 90)
    XCTAssertEqual(sources[412]?.url.path, "/v2/files/412/hls/media.m3u8")
    XCTAssertEqual(sources[412]?.startFromSeconds, 520)
  }

  func testSeededPlaybackPositionRoundTripsThroughPlaybackAndFolderFixtures() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()
    for rawFileID in [411, 412] {
      let fileID = PutioFileID(rawValue: rawFileID)
      if rawFileID == 411 {
        try await completeSeededConversion(runtime: runtime, fileID: fileID)
      }
      try await runtime.reportPlaybackPosition(fileID: fileID, seconds: 137)
      let resolution = try await runtime.resolveVideoPlaybackSource(fileID: fileID)

      guard case .ready(let source) = resolution else {
        return XCTFail("expected seeded video \(rawFileID) to remain ready after reporting")
      }
      XCTAssertEqual(source.startFromSeconds, 137)

      let parentID = PutioFileID(rawValue: rawFileID == 411 ? 410 : 0)
      let refreshed = try await runtime.listFiles(parentID: parentID)
      let refreshedFile = try XCTUnwrap(refreshed.items.first { $0.id == fileID })
      XCTAssertEqual(refreshedFile.resumePositionSeconds, 137)
      XCTAssertFalse(refreshedFile.isWatched)

      try await runtime.reportPlaybackPosition(fileID: fileID, seconds: 1)
      let played = try await runtime.listFiles(parentID: parentID)
      let playedFile = try XCTUnwrap(played.items.first { $0.id == fileID })
      XCTAssertEqual(playedFile.resumePositionSeconds, 1)
      XCTAssertTrue(playedFile.isWatched)

      try await runtime.reportPlaybackPosition(fileID: fileID, seconds: 0)
      let reset = try await runtime.listFiles(parentID: parentID)
      let resetFile = try XCTUnwrap(reset.items.first { $0.id == fileID })
      XCTAssertEqual(resetFile.resumePositionSeconds, 0)
      XCTAssertFalse(resetFile.isWatched)
    }
  }

  func testSeededNextVideoPreservesSuccessorIdentityAndResumePosition() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()

    let loadedNextVideo = try await runtime.findNextVideo(after: PutioFileID(rawValue: 412))
    let nextVideo = try XCTUnwrap(loadedNextVideo)
    XCTAssertEqual(nextVideo.id, PutioFileID(rawValue: 414))
    XCTAssertEqual(nextVideo.parentID, .root)
    XCTAssertEqual(nextVideo.name, "Tears of Steel (2012) 2.mkv")

    guard
      case .ready(let source) = try await runtime.resolveVideoPlaybackSource(
        fileID: nextVideo.id
      )
    else {
      return XCTFail("expected the seeded successor to resolve")
    }
    XCTAssertEqual(source.startFromSeconds, 37)
    let finalSuccessor = try await runtime.findNextVideo(after: nextVideo.id)
    XCTAssertNil(finalSuccessor)
  }

  func testSeededAudioResolvesStreamAndFolderNeighboursThroughTheSDK() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()
    let track = PutioFileID(rawValue: HarnessSeededAPI.audioTrackFileID)

    let source = try await runtime.resolveAudioPlaybackSource(fileID: track)
    XCTAssertTrue(source.url.path.hasSuffix("/files/\(track.rawValue)/stream"))
    XCTAssertEqual(source.startFromSeconds, 0)

    let first = try await runtime.audioNeighbours(of: track, in: .root)
    XCTAssertNil(first.previous)
    let next = try XCTUnwrap(first.next)
    XCTAssertEqual(next.id, PutioFileID(rawValue: HarnessSeededAPI.audioSuccessorFileID))
    XCTAssertEqual(next.parentID, .root)
    XCTAssertEqual(first.folderName, "Your Files")
    let last = try await runtime.audioNeighbours(of: next.id, in: .root)
    XCTAssertEqual(last.previous?.id, track)
    XCTAssertNil(last.next)

    do {
      _ = try await runtime.resolveAudioPlaybackSource(fileID: PutioFileID(rawValue: 412))
      XCTFail("expected the video file to be rejected for audio playback")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .unknown)
    }
  }

  func testSeededFileActionsCreateRenameRetryAndDelete() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()

    let created = try await runtime.createFolder(name: "Watch Later", parentID: .root)
    XCTAssertEqual(created.id, PutioFileID(rawValue: 415))
    XCTAssertEqual(created.name, "Watch Later")
    XCTAssertEqual(created.kind, .folder)
    var root = try await runtime.listFiles(parentID: .root)
    XCTAssertEqual(root.items.first { $0.id == created.id }?.name, "Watch Later")

    do {
      try await runtime.renameFile(fileID: created.id, name: "Weekend")
      XCTFail("expected the first seeded rename to fail")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .transient)
    }
    root = try await runtime.listFiles(parentID: .root)
    XCTAssertEqual(root.items.first { $0.id == created.id }?.name, "Watch Later")

    try await runtime.renameFile(fileID: created.id, name: "Weekend")
    root = try await runtime.listFiles(parentID: .root)
    XCTAssertEqual(root.items.first { $0.id == created.id }?.name, "Weekend")

    let harnessFolderID = PutioFileID(rawValue: 410)
    try await runtime.moveFile(fileID: created.id, to: harnessFolderID)
    root = try await runtime.listFiles(parentID: .root)
    var nested = try await runtime.listFiles(parentID: harnessFolderID)
    XCTAssertFalse(root.items.contains { $0.id == created.id })
    XCTAssertEqual(nested.items.first { $0.id == created.id }?.name, "Weekend")

    try await runtime.moveFile(fileID: created.id, to: .root)
    root = try await runtime.listFiles(parentID: .root)
    nested = try await runtime.listFiles(parentID: harnessFolderID)
    XCTAssertEqual(root.items.first { $0.id == created.id }?.name, "Weekend")
    XCTAssertFalse(nested.items.contains { $0.id == created.id })

    try await runtime.deleteFile(fileID: created.id)
    root = try await runtime.listFiles(parentID: .root)
    XCTAssertFalse(root.items.contains { $0.id == created.id })
  }

  func testSeededFileActionsMoveMultipleCreatedFoldersThroughPerItemRequests() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()

    var created = [PutioFileItem]()
    for name in ["First", "Second", "Third"] {
      created.append(try await runtime.createFolder(name: name, parentID: .root))
    }
    XCTAssertEqual(created.map(\.id.rawValue), [415, 416, 417])

    let destinationID = PutioFileID(rawValue: 410)
    for folder in created {
      try await runtime.moveFile(fileID: folder.id, to: destinationID)
    }

    let root = try await runtime.listFiles(parentID: .root)
    let destination = try await runtime.listFiles(parentID: destinationID)
    XCTAssertTrue(Set(root.items.map(\.id)).isDisjoint(with: created.map(\.id)))
    XCTAssertEqual(
      destination.items.filter { created.map(\.id).contains($0.id) }.map(\.name),
      ["First", "Second", "Third"]
    )
  }

  func testSeededFileActionsDeleteMultipleCreatedFoldersAndRetryOneFailure() async throws {
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()

    let first = try await runtime.createFolder(name: "First", parentID: .root)
    let retry = try await runtime.createFolder(name: "Retry", parentID: .root)
    let third = try await runtime.createFolder(name: "Third", parentID: .root)
    XCTAssertEqual(
      [first.id.rawValue, retry.id.rawValue, third.id.rawValue],
      [415, HarnessSeededAPI.bulkDeleteFailureFolderID, 417]
    )

    try await runtime.deleteFile(fileID: first.id)
    do {
      try await runtime.deleteFile(fileID: retry.id)
      XCTFail("expected the first delete of the second created folder to fail")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .transient)
    }
    try await runtime.deleteFile(fileID: third.id)

    var root = try await runtime.listFiles(parentID: .root)
    XCTAssertEqual(root.items.filter { $0.id.rawValue >= 415 }.map(\.id), [retry.id])

    try await runtime.deleteFile(fileID: retry.id)
    root = try await runtime.listFiles(parentID: .root)
    XCTAssertFalse(root.items.contains { $0.id == retry.id })
  }

  func testCancellingSeededRenameDoesNotWaitForDelayedFixture() async throws {
    HarnessSeededAPI.delaysResponses = true
    let runtime = PutioRuntimeFactory.make(scenario: .signedIn)
    await runtime.session.restore()
    let created = try await runtime.createFolder(name: "Watch Later", parentID: .root)
    let clock = ContinuousClock()
    let startedAt = clock.now
    let rename = Task {
      try await runtime.renameFile(fileID: created.id, name: "Weekend")
    }

    try await Task.sleep(for: .milliseconds(100))
    rename.cancel()

    do {
      try await rename.value
      XCTFail("expected the delayed rename to be cancelled")
    } catch {
      XCTAssertTrue(error is CancellationError, "unexpected cancellation error: \(error)")
    }
    XCTAssertLessThan(startedAt.duration(to: clock.now), .seconds(2))
  }

  func testCancelledHarnessDeliverySuppressesItsCallbacks() {
    let gate = HarnessResponseDeliveryGate()
    let generation = gate.begin()
    var callbackCount = 0

    gate.cancel()
    gate.deliver(generation: generation) {
      callbackCount += 1
    }

    XCTAssertEqual(callbackCount, 0)
  }

  private func completeSeededConversion(runtime: PutioRuntime, fileID: PutioFileID) async throws {
    do {
      try await runtime.startVideoConversion(fileID: fileID)
      XCTFail("expected the first seeded conversion request to fail")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .transient)
    }
    try await runtime.startVideoConversion(fileID: fileID)
    _ = try await runtime.videoConversionStatus(fileID: fileID)
    _ = try await runtime.videoConversionStatus(fileID: fileID)
    let completed = try await runtime.videoConversionStatus(fileID: fileID)
    XCTAssertEqual(completed, .completed)
  }

  func testHarnessSignInPersistsForRestoreAndSignOutClearsTheSession() async throws {
    let tokenStore = PutioKeychainTokenStore(service: PutioRuntimeFactory.harnessKeychainService)
    try tokenStore.clear()
    defer { try? tokenStore.clear() }
    let signOutIntent = PutioRuntimeFactory.harnessSignOutIntentStore
    signOutIntent.setPending(false)
    defer { signOutIntent.setPending(false) }
    // A real login on the same install survives harness sign-in and sign-out.
    let loginStore = PutioKeychainTokenStore()
    let savedLogin = try loginStore.read()
    try loginStore.write("real-login-token")
    defer {
      if let savedLogin { try? loginStore.write(savedLogin) } else { try? loginStore.clear() }
    }

    let signingInRuntime = PutioRuntimeFactory.make(scenario: .filesBrowser)
    await signingInRuntime.session.restore()
    XCTAssertEqual(signingInRuntime.session.state, .signedOut(nil))

    let request = try signingInRuntime.session.beginSignIn()
    let callback = try PutioRuntimeFactory.runtimeProofCallback(for: request)
    await signingInRuntime.session.completeSignIn(callbackURL: callback)
    guard case .signedIn = signingInRuntime.session.state else {
      return XCTFail("deterministic callback did not sign in")
    }

    let restoredRuntime = PutioRuntimeFactory.make(scenario: .filesBrowser)
    await restoredRuntime.session.restore()
    guard case .signedIn = restoredRuntime.session.state else {
      return XCTFail("persisted harness session did not restore")
    }

    await restoredRuntime.session.signOut()
    XCTAssertEqual(restoredRuntime.session.state, .signedOut(.userSignedOut))
    XCTAssertFalse(restoredRuntime.session.isSignOutCleanupPending)

    let signedOutRuntime = PutioRuntimeFactory.make(scenario: .filesBrowser)
    await signedOutRuntime.session.restore()
    XCTAssertEqual(signedOutRuntime.session.state, .signedOut(nil))
    XCTAssertEqual(try loginStore.read(), "real-login-token")
  }
}
