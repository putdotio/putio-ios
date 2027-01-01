import Foundation
import XCTest

@testable import Putio
@testable import PutioCore
@testable import PutioDomain

@MainActor
final class DeepLinkTests: XCTestCase {
  func testDevelopmentBuildLeavesPublicLinksToTheStoreApp() throws {
    let types = try XCTUnwrap(
      Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
    let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    XCTAssertTrue(schemes.contains("putio-dev"))
    XCTAssertFalse(schemes.contains("putio"))
    XCTAssertEqual(PutioDeepLink.parse(try XCTUnwrap(URL(string: "putio-dev://history"))), .history)
    XCTAssertNil(PutioDeepLink.parse(try XCTUnwrap(URL(string: "putio-dev://auth"))))
  }

  func testVLCReturnOnlyAcceptsThisAppsFilePaths() throws {
    let scheme = try XCTUnwrap(PutioVLCHandoff.returnScheme)
    XCTAssertEqual(scheme, "io.put.dev.ios.vlc")
    XCTAssertEqual(
      PutioDeepLink.parse(try XCTUnwrap(URL(string: "\(scheme):///files/0"))), .file(.root))
    for value in [
      "io.put.putio.vlc:///files/410", "\(scheme):///account", "\(scheme)://files/410",
      "\(scheme):///link?code=ab12cd",
    ] {
      XCTAssertNil(PutioDeepLink.parse(try XCTUnwrap(URL(string: value))))
    }
  }

  func testLegacyPathFormsAndOwnedHTTPSHosts() throws {
    for value in [
      "putio:///files/410", "putio://files/410", "putio://put.io/files/410",
      "https://put.io/files/410", "https://app.put.io/files/410",
    ] {
      XCTAssertEqual(
        PutioDeepLink.parse(try XCTUnwrap(URL(string: value))), .file(.init(rawValue: 410)))
    }
    XCTAssertEqual(PutioDeepLink.parse(try url("/files/0")), .file(.root))
    XCTAssertEqual(PutioDeepLink.parse(try url("/history")), .history)
    XCTAssertEqual(PutioDeepLink.parse(try url("/settings")), .account)
    XCTAssertEqual(PutioDeepLink.parse(try url("/account")), .account)
    XCTAssertEqual(PutioDeepLink.parse(try url("/downloads")), .downloads(nil))
    XCTAssertEqual(
      PutioDeepLink.parse(try url("/downloads/412")), .downloads(.init(rawValue: 412)))
    XCTAssertEqual(PutioDeepLink.parse(try url("/link")), .linkDevice(code: nil))
  }

  func testHostFormTreatsTheHostAsTheFirstRouteSegment() throws {
    for (value, link) in [
      ("putio://files/1", PutioDeepLink.file(.init(rawValue: 1))),
      ("putio://downloads", .downloads(nil)),
      ("putio://downloads/5", .downloads(.init(rawValue: 5))),
      ("putio://history", .history), ("putio://HISTORY", .history),
      ("putio://account", .account), ("putio://settings", .account),
      ("putio://link?code=ab12cd", .linkDevice(code: "AB12CD")),
      ("putio://files", .unavailable), ("putio://files/1#synthetic", .unavailable),
      ("putio://unknown", .unavailable),
    ] {
      XCTAssertEqual(PutioDeepLink.parse(try XCTUnwrap(URL(string: value))), link, value)
    }
  }

  func testLinkPrefillsOnlyASingleNormalizedCode() throws {
    XCTAssertEqual(
      PutioDeepLink.parse(try url("/link?code=ab12cd")), .linkDevice(code: "AB12CD"))
    XCTAssertEqual(
      PutioDeepLink.parse(try XCTUnwrap(URL(string: "https://put.io/link?code=%20ab12cd%20"))),
      .linkDevice(code: "AB12CD"))
    XCTAssertEqual(PutioDeepLink.parse(try url("/link?code=")), .linkDevice(code: nil))
    for path in [
      "/link?code=AB12CD&next=/files", "/link?code=AB12CD&code=ZZZZZZ", "/link?next=/files",
      "/link?code=AB12CD#synthetic",
    ] {
      XCTAssertEqual(PutioDeepLink.parse(try url(path)), .unavailable, path)
    }
  }

  func testWebLinkWithACodeResolvesToTheDestinationThePutioSchemeDoes() async throws {
    let scheme = signedInModel()
    scheme.receive(try XCTUnwrap(URL(string: "putio://link?code=ab12cd")))
    await scheme.resolve(historyEnabled: true) { _ in throw PutioRuntimeError.unknown }
    XCTAssertEqual(scheme.destination, .linkDevice(code: "AB12CD"))
    for value in ["https://put.io/link?code=ab12cd", "https://app.put.io/link?code=ab12cd"] {
      let web = signedInModel()
      web.receive(try XCTUnwrap(URL(string: value)))
      await web.resolve(historyEnabled: true) { _ in throw PutioRuntimeError.unknown }
      XCTAssertEqual(web.destination, scheme.destination, value)
    }
  }

  func testForeignHostsAndAuthenticationCallbacksAreNotConsumed() throws {
    for value in [
      "https://evilput.io/files/1", "https://put.io.invalid/files/1", "http://put.io/files/1",
      "other:///files/1", "putio://auth#access_token=synthetic&state=synthetic",
      "putio://auth", "putio://AUTH/files/1",
    ] {
      XCTAssertNil(PutioDeepLink.parse(try XCTUnwrap(URL(string: value))))
    }
  }

  func testMalformedOrDeferredOwnedRoutesHaveAnExplicitOutcome() throws {
    for path in [
      "/files", "/files/-1", "/files/+1", "/files/1/extra", "/files/999999999999999999999999",
      "/files/1?oauth_token=synthetic", "/files/1#synthetic", "/files/%31", "/files//1",
      "/downloads/", "/downloads/abc", "/downloads/-1", "/downloads/1/extra",
      "/downloads/1?code=synthetic", "/link/1", "/history/1?code=synthetic", "/history/1",
    ] {
      XCTAssertEqual(PutioDeepLink.parse(try url(path)), .unavailable, path)
    }
    XCTAssertEqual(
      PutioDeepLink.parse(try XCTUnwrap(URL(string: "https://user:synthetic@put.io/files/1"))),
      .unavailable)
    XCTAssertEqual(
      PutioDeepLink.parse(try XCTUnwrap(URL(string: "https://put.io:8443/files/1"))), .unavailable)
  }

  func testColdSignedOutIntentResolvesAfterSignInWithoutAnEarlyRequest() async throws {
    let model = PutioDeepLinkModel()
    model.receive(try url("/files/10"))
    model.updateSession(.signedOut(nil))
    var calls = 0
    let load: @MainActor @Sendable (PutioFileID) async throws -> PutioFileItem = { id in
      calls += 1
      return BrowserTestFixtures.item(id: id.rawValue, kind: .folder)
    }
    await model.resolve(historyEnabled: true, file: load)
    XCTAssertEqual(calls, 0)
    model.updateSession(.authenticating)
    model.updateSession(.signedIn(account()))
    await model.resolve(historyEnabled: true, file: load)
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(model.destination, .files([folder(10)], file: nil))
    XCTAssertNil(model.pending)
    model.consumeDestination()
    await model.resolve(historyEnabled: true, file: load)
    XCTAssertEqual(calls, 1)
  }

  func testWarmRootAndStaticRoutesDoNotFetchFileMetadata() async throws {
    let model = signedInModel()
    for (path, destination) in [
      ("/files/0", PutioDeepLinkDestination.files([], file: nil)),
      ("/history", .history), ("/account", .account), ("/downloads", .downloads(nil)),
      ("/downloads/412", .downloads(.init(rawValue: 412))), ("/link", .linkDevice(code: nil)),
      ("/link?code=ab12cd", .linkDevice(code: "AB12CD")),
    ] {
      model.receive(try url(path))
      await model.resolve(historyEnabled: true) { _ in
        XCTFail("static route fetched metadata")
        throw PutioRuntimeError.unknown
      }
      XCTAssertEqual(model.destination, destination)
    }
  }

  func testSignedOutLinkDeviceIntentWaitsForSignIn() async throws {
    let model = PutioDeepLinkModel()
    model.updateSession(.signedOut(nil))
    model.receive(try url("/link"))
    await model.resolve(historyEnabled: true) { _ in throw PutioRuntimeError.unknown }
    XCTAssertNil(model.destination)
    XCTAssertEqual(model.pending, .linkDevice(code: nil))
    model.updateSession(.signedIn(account()))
    await model.resolve(historyEnabled: true) { _ in throw PutioRuntimeError.unknown }
    XCTAssertEqual(model.destination, .linkDevice(code: nil))
  }

  func testDownloadsLinkPlaysOnlyAFinishedQueuedItem() {
    let queue = [
      offlineItem(1, stage: .completed, localPath: "done.movpkg"),
      offlineItem(2, stage: .downloading(progress: 0.5), localPath: "partial.movpkg"),
      offlineItem(3, stage: .completed, localPath: nil),
    ]
    let lookup: (PutioFileID) -> PutioOfflineItem? = { id in queue.first { $0.id == id } }
    XCTAssertEqual(
      PutioDeepLinkDestination.playableDownload(.init(rawValue: 1), in: lookup)?.id.rawValue, 1)
    for id in [2, 3, 4] {
      XCTAssertNil(
        PutioDeepLinkDestination.playableDownload(.init(rawValue: id), in: lookup), "\(id)")
    }
    XCTAssertNil(PutioDeepLinkDestination.playableDownload(nil, in: lookup))
  }

  func testVideoBuildsAuthoritativeAncestorPath() async throws {
    let model = signedInModel()
    model.receive(try url("/files/30"))
    let video = BrowserTestFixtures.item(id: 30, parentID: 20)
    await model.resolve(historyEnabled: true) { id in
      switch id.rawValue {
      case 30: video
      case 20: BrowserTestFixtures.item(id: 20, parentID: 10, kind: .folder)
      default: BrowserTestFixtures.item(id: 10, kind: .folder)
      }
    }
    XCTAssertEqual(
      model.destination, .files([folder(10), folder(20)], file: PutioFileRoute(item: video)))
  }

  func testDeepFolderPathPreservesEveryAncestor() async throws {
    let model = signedInModel()
    model.receive(try url("/files/100"))
    var requestedIDs: [Int] = []
    await model.resolve(historyEnabled: true) { id in
      requestedIDs.append(id.rawValue)
      return BrowserTestFixtures.item(
        id: id.rawValue, parentID: id.rawValue - 1, kind: .folder)
    }
    XCTAssertEqual(requestedIDs, Array((1...100).reversed()))
    XCTAssertEqual(model.destination, .files((1...100).map(folder), file: nil))
    XCTAssertNil(model.failure)
  }

  func testSharedFolderPathNamesTheFriendWhoSharedIt() async throws {
    let model = signedInModel()
    model.receive(try url("/files/3"))
    let folders = [
      PutioFileItem(
        id: PutioFileID(rawValue: 1), parentID: .root, name: "Items shared with you",
        kind: .folder, sizeBytes: 0, createdAt: .distantPast, updatedAt: .distantPast,
        resumePositionSeconds: 0, isShared: true, isSharedRoot: true),
      PutioFileItem(
        id: PutioFileID(rawValue: 2), parentID: PutioFileID(rawValue: 1), name: "deniz",
        kind: .folder, sizeBytes: 0, createdAt: .distantPast, updatedAt: .distantPast,
        resumePositionSeconds: 0, isShared: true),
      PutioFileItem(
        id: PutioFileID(rawValue: 3), parentID: PutioFileID(rawValue: 2), name: "Holiday",
        kind: .folder, sizeBytes: 0, createdAt: .distantPast, updatedAt: .distantPast,
        resumePositionSeconds: 0, isShared: true),
    ]
    await model.resolve(historyEnabled: true) { id in folders[id.rawValue - 1] }
    guard case .files(let path, file: nil) = model.destination else {
      return XCTFail("no folder path: \(String(describing: model.destination))")
    }
    XCTAssertEqual(path.map(\.sharedBy), [nil, "deniz", "deniz"])
  }

  func testModelOwnedResolutionSurvivesTheCallersCancellation() async throws {
    let model = signedInModel()
    model.receive(try url("/files/10"))
    let started = expectation(description: "resolve started")
    let release = expectation(description: "release")
    let caller = Task { @MainActor in
      model.startResolving(historyEnabled: true) { _ in
        started.fulfill()
        await self.fulfillment(of: [release], timeout: 5)
        return BrowserTestFixtures.item(id: 10, kind: .folder)
      }
      do {
        try await Task.sleep(for: .seconds(10))
        XCTFail("caller was not cancelled while resolution was pending")
      } catch {
        XCTAssertTrue(error is CancellationError)
      }
    }
    defer {
      caller.cancel()
      model.cancel()
    }
    await fulfillment(of: [started], timeout: 2)
    caller.cancel()
    await caller.value
    release.fulfill()
    let resolved = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in model.destination != nil }, object: nil)
    await fulfillment(of: [resolved], timeout: 2)
    XCTAssertEqual(model.destination, .files([folder(10)], file: nil))
  }

  func testCancelStopsAnOwnedResolution() async throws {
    let model = signedInModel()
    model.receive(try url("/files/10"))
    let started = expectation(description: "resolve started")
    let cancelled = expectation(description: "metadata request observed cancellation")
    defer { model.cancel() }
    model.startResolving(historyEnabled: true) { _ in
      started.fulfill()
      do {
        try await Task.sleep(for: .seconds(10))
        XCTFail("metadata request was not cancelled")
      } catch is CancellationError {
        cancelled.fulfill()
        throw CancellationError()
      }
      return BrowserTestFixtures.item(id: 10, kind: .folder)
    }
    await fulfillment(of: [started], timeout: 2)
    model.cancel()
    XCTAssertNil(model.pending)
    XCTAssertFalse(model.presentsStatus)
    await fulfillment(of: [cancelled], timeout: 2)
    XCTAssertNil(model.destination)
  }

  func testMissingFileRetryAndNonMediaFilesRouteToTheirScreens() async throws {
    let model = signedInModel()
    model.receive(try url("/files/10"))
    await model.resolve(historyEnabled: true) { _ in throw PutioRuntimeError.notFound }
    XCTAssertEqual(model.failure, .missingFile)
    model.retry()
    await model.resolve(historyEnabled: true) { _ in BrowserTestFixtures.item(id: 10, kind: .folder)
    }
    XCTAssertEqual(model.destination, .files([folder(10)], file: nil))
    model.consumeDestination()
    model.receive(try url("/files/20"))
    let document = BrowserTestFixtures.item(id: 20, parentID: 10, kind: .pdf)
    await model.resolve(historyEnabled: true) { id in
      id.rawValue == 20 ? document : BrowserTestFixtures.item(id: 10, kind: .folder)
    }
    XCTAssertEqual(model.destination, .files([folder(10)], file: PutioFileRoute(item: document)))
    model.consumeDestination()
    model.receive(try url("/files/21"))
    let archive = BrowserTestFixtures.item(id: 21, kind: .other("ARCHIVE"))
    await model.resolve(historyEnabled: true) { _ in archive }
    XCTAssertEqual(model.destination, .files([], file: PutioFileRoute(item: archive)))
    XCTAssertEqual(PutioFileRoute(item: archive).openAction, .unsupported(.init(item: archive)))
    model.cancel()
    XCTAssertFalse(model.presentsStatus)
  }

  func testDisabledHistoryCannotSelectAnAbsentTab() async throws {
    let model = signedInModel()
    model.receive(try url("/history"))
    await model.resolve(historyEnabled: false) { _ in throw PutioRuntimeError.unknown }
    XCTAssertEqual(model.failure, .historyDisabled)
    XCTAssertNil(model.destination)
  }

  func testCyclesAndMismatchedMetadataFailWithoutNavigation() async throws {
    for mismatch in [false, true] {
      let model = signedInModel()
      model.receive(try url("/files/10"))
      await model.resolve(historyEnabled: true) { _ in
        BrowserTestFixtures.item(id: mismatch ? 11 : 10, parentID: 10, kind: .folder)
      }
      XCTAssertEqual(model.failure, .invalidResponse)
      XCTAssertNil(model.destination)
    }
  }

  func testNewLinkSupersedesLateLookup() async throws {
    let model = signedInModel()
    let pending = PendingDeepLinkFile()
    defer { pending.finish() }
    model.receive(try url("/files/10"))
    let task = Task { await model.resolve(historyEnabled: true) { _ in try await pending.load() } }
    try await pending.waitForRequest()
    model.receive(try url("/account"))
    await model.resolve(historyEnabled: true) { _ in throw PutioRuntimeError.unknown }
    pending.finish()
    await task.value
    XCTAssertEqual(model.destination, .account)
    XCTAssertFalse(model.isLoading)
  }

  func testSignOutOrAccountSwitchRejectsLateLookupAndClearsIntent() async throws {
    for nextState in [PutioSessionState.signingOut, .signedIn(account(id: 2))] {
      let model = signedInModel()
      let pending = PendingDeepLinkFile()
      defer { pending.finish() }
      model.receive(try url("/files/10"))
      let task = Task {
        await model.resolve(historyEnabled: true) { _ in try await pending.load() }
      }
      try await pending.waitForRequest()
      model.updateSession(nextState)
      pending.finish()
      await task.value
      model.updateSession(.signedIn(account(id: 2)))
      XCTAssertNil(model.destination)
      XCTAssertNil(model.pending)
      XCTAssertFalse(model.isLoading)
    }
  }

  func testLinksDuringSignOutAreIgnoredAndSignedOutLinksWaitAgain() throws {
    do {
      let model = signedInModel()
      model.updateSession(.signingOut)
      model.receive(try url("/files/10"))
      XCTAssertNil(model.pending)
      XCTAssertFalse(model.presentsStatus)
      model.updateSession(.signedOut(.userSignedOut))
      model.updateSession(.signedIn(account(id: 2)))
      XCTAssertNil(model.pending, "a link from sign-out reached the next account")

      model.updateSession(.signedOut(.userSignedOut))
      model.receive(try url("/files/10"))
      XCTAssertEqual(model.pending, .file(.init(rawValue: 10)))
    }
  }

  private func signedInModel() -> PutioDeepLinkModel {
    let model = PutioDeepLinkModel()
    model.updateSession(.signedIn(account()))
    return model
  }

  private func url(_ path: String) throws -> URL {
    try XCTUnwrap(URL(string: "putio://put.io\(path)"))
  }

  private func folder(_ id: Int) -> PutioFolderRoute {
    PutioFolderRoute(id: PutioFileID(rawValue: id), title: "File \(id)")
  }

  private func offlineItem(
    _ id: Int, stage: PutioOfflineItem.Stage, localPath: String?
  ) -> PutioOfflineItem {
    PutioOfflineItem(
      id: PutioFileID(rawValue: id), parentID: .root, name: "Download \(id)", kind: .video,
      createdAt: .now, stage: stage, localPath: localPath, storedBytes: 0,
      storedAudioTracks: [], storedSubtitleTracks: [],
      resumePositionSeconds: 0, pendingPositionSeconds: nil, estimatedBytes: 0)
  }

  private func account(id: Int = 1) -> PutioAccountSnapshot {
    PutioAccountSnapshot(
      id: id, username: "Fixture", email: "fixture@example.invalid", suggestNextVideo: false,
      rememberVideoTime: true, defaultSort: nil, historyEnabled: true, trashEnabled: true,
      storage: .init(availableBytes: 1, totalBytes: 1, usedBytes: 0))
  }
}

@MainActor
private final class PendingDeepLinkFile {
  private var isClosed = false
  private var continuation: CheckedContinuation<PutioFileItem, any Error>?

  func load() async throws -> PutioFileItem {
    guard !isClosed else { throw CancellationError() }
    return try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func waitForRequest() async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while continuation == nil {
      guard ContinuousClock.now < deadline else {
        throw NSError(domain: "DeepLinkTests", code: 1)
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  func finish() {
    isClosed = true
    continuation?.resume(returning: BrowserTestFixtures.item(id: 10, kind: .folder))
    continuation = nil
  }
}
