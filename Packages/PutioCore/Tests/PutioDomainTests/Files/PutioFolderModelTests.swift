import XCTest

@testable import PutioDomain

private actor ControlledFolderLoader {
  private struct PendingRequest {
    let folderID: PutioFileID
    let continuation: CheckedContinuation<PutioFolderContents, any Error>
  }

  private var isClosed = false
  private var nextRequest = 0
  private var pending: [Int: PendingRequest] = [:]

  func load(folderID: PutioFileID) async throws -> PutioFolderContents {
    guard !isClosed else { throw CancellationError() }
    let request = nextRequest
    nextRequest += 1
    return try await withCheckedThrowingContinuation { continuation in
      pending[request] = PendingRequest(folderID: folderID, continuation: continuation)
    }
  }

  func waitForRequestCount(_ expected: Int) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while nextRequest < expected {
      guard ContinuousClock.now < deadline else {
        throw FolderTestTimeout(
          description: "Expected \(expected) requests, received \(nextRequest)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  func cancelPending() {
    isClosed = true
    let requests = Array(pending.values)
    pending.removeAll()
    for request in requests { request.continuation.resume(throwing: CancellationError()) }
  }

  func requestCount() -> Int {
    nextRequest
  }

  func folderID(for request: Int) -> PutioFileID {
    guard let pending = pending[request] else {
      preconditionFailure("request \(request) is not pending")
    }
    return pending.folderID
  }

  func succeed(request: Int, with contents: PutioFolderContents) {
    guard let pending = pending.removeValue(forKey: request) else {
      preconditionFailure("request \(request) is not pending")
    }
    pending.continuation.resume(returning: contents)
  }

  func fail(request: Int, with error: Error) {
    guard let pending = pending.removeValue(forKey: request) else {
      preconditionFailure("request \(request) is not pending")
    }
    pending.continuation.resume(throwing: error)
  }
}

private actor LoadStartProbe {
  private var started = false

  func markStarted() {
    started = true
  }

  func waitUntilStarted() async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !started {
      guard ContinuousClock.now < deadline else {
        throw FolderTestTimeout(description: "Operation did not start")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }
}

private actor SuspendedFileMutation {
  private var isClosed = false
  private var started = false
  private var continuation: CheckedContinuation<Void, any Error>?

  func run() async throws {
    guard !isClosed else { throw CancellationError() }
    started = true
    try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func waitUntilStarted() async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !started {
      guard ContinuousClock.now < deadline else {
        throw FolderTestTimeout(description: "Operation did not start")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  func cancelPending() {
    isClosed = true
    fail(with: CancellationError())
  }

  func succeed() {
    continuation?.resume()
    continuation = nil
  }

  func fail(with error: Error) {
    continuation?.resume(throwing: error)
    continuation = nil
  }
}

private actor ControlledBulkMutation {
  private struct PendingRequest {
    let fileID: PutioFileID
    let destinationID: PutioFileID?
    let continuation: CheckedContinuation<Void, any Error>
  }

  private var isClosed = false
  private var nextRequest = 0
  private var pending: [Int: PendingRequest] = [:]

  func run(fileID: PutioFileID, destinationID: PutioFileID? = nil) async throws {
    guard !isClosed else { throw CancellationError() }
    let request = nextRequest
    nextRequest += 1
    try await withCheckedThrowingContinuation { continuation in
      pending[request] = PendingRequest(
        fileID: fileID,
        destinationID: destinationID,
        continuation: continuation
      )
    }
  }

  func waitForRequestCount(_ expected: Int) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while nextRequest < expected {
      guard ContinuousClock.now < deadline else {
        throw FolderTestTimeout(
          description: "Expected \(expected) requests, received \(nextRequest)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  func cancelPending() {
    isClosed = true
    let requests = Array(pending.values)
    pending.removeAll()
    for request in requests { request.continuation.resume(throwing: CancellationError()) }
  }

  func requestCount() -> Int {
    nextRequest
  }

  func fileID(for request: Int) -> PutioFileID {
    guard let pending = pending[request] else {
      preconditionFailure("request \(request) is not pending")
    }
    return pending.fileID
  }

  func destinationID(for request: Int) -> PutioFileID? {
    guard let pending = pending[request] else {
      preconditionFailure("request \(request) is not pending")
    }
    return pending.destinationID
  }

  func succeed(request: Int) {
    guard let pending = pending.removeValue(forKey: request) else {
      preconditionFailure("request \(request) is not pending")
    }
    pending.continuation.resume()
  }

  func fail(request: Int, with error: Error) {
    guard let pending = pending.removeValue(forKey: request) else {
      preconditionFailure("request \(request) is not pending")
    }
    pending.continuation.resume(throwing: error)
  }
}

private struct FolderTestTimeout: Error, CustomStringConvertible {
  let description: String
}

@MainActor
final class PutioFolderModelTests: XCTestCase {
  private func waitForState(_ model: PutioFolderModel, _ expected: PutioFolderLoadState)
    async throws
  {
    let deadline = ContinuousClock.now + .seconds(5)
    while model.state != expected {
      guard ContinuousClock.now < deadline else {
        throw FolderTestTimeout(description: "Expected \(expected), received \(model.state)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  private func waitUntilCreationWaits(_ model: PutioFolderModel) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while model.canCreateFolder {
      guard ContinuousClock.now < deadline else {
        throw FolderTestTimeout(description: "Folder creation never waited for the listing")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  func testMovePickerOffersFoldersFromLaterPages() async {
    // The first page holds no folders, so only its continuation can offer one.
    let video = BrowserTestFixtures.item(id: 1, kind: .video)
    let later = BrowserTestFixtures.item(id: 2, name: "Later Folder", kind: .folder)
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in BrowserTestFixtures.contents(items: [video], hasMore: true) },
      continueLoad: { _ in BrowserTestFixtures.contents(items: [later]) }
    )
    _ = await model.loadIfNeeded()
    let appended = await model.loadMore()

    XCTAssertTrue(appended)
    guard case .loaded(let contents) = model.state else { return XCTFail("Expected contents") }
    XCTAssertEqual(PutioMovePickerPolicy.folders(in: contents), [later])
    XCTAssertFalse(contents.hasMore)
  }

  func testItemCountKeepsTheServerTotalThroughOptimisticAndCommittedActions() async throws {
    let mutation = SuspendedFileMutation()
    let renaming = SuspendedFileMutation()
    addTeardownBlock {
      await mutation.cancelPending()
      await renaming.cancelPending()
    }
    let first = BrowserTestFixtures.item(id: 1)
    let second = BrowserTestFixtures.item(id: 2)
    let firstPage = BrowserTestFixtures.contents(items: [first, second], hasMore: true)
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in
        PutioFolderContents(
          folder: firstPage.folder, items: firstPage.items, nextCursor: "next", totalCount: 3)
      },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await renaming.run() },
        deleteFile: { _ in try await mutation.run() }
      )
    )

    _ = await model.loadIfNeeded()
    guard case .loaded(let paged) = model.state else { return XCTFail("Expected contents") }
    XCTAssertEqual(paged.itemCount, 3)

    let task = Task { await model.delete(first) }
    try await mutation.waitUntilStarted()
    guard case .loaded(let optimistic) = model.state else { return XCTFail("Expected contents") }
    XCTAssertEqual(optimistic.itemCount, 2)
    await mutation.fail(with: PutioRuntimeError.unknown)
    await task.value

    guard case .loaded(let restored) = model.state else { return XCTFail("Expected contents") }
    XCTAssertEqual(restored.itemCount, 3)

    let rename = Task { await model.rename(second, to: "Renamed") }
    try await renaming.waitUntilStarted()
    await renaming.succeed()
    await rename.value
    guard case .loaded(let renamed) = model.state else { return XCTFail("Expected contents") }
    XCTAssertEqual(renamed.items.count, 2)
    XCTAssertEqual(renamed.itemCount, 3)
  }

  func testItemCountIsUnknownWhileAPageIsMissingAndTheServerSentNoTotal() async {
    let contents = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)], hasMore: true)

    XCTAssertNil(contents.itemCount)
  }

  func testContinuationRejectsItsOwnCursorWithoutAppendingRows() async {
    let initial = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)], hasMore: true)
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in initial },
      continueLoad: { cursor in
        PutioFolderContents(
          folder: nil, items: [BrowserTestFixtures.item(id: 2)], nextCursor: cursor)
      },
      initialContents: initial
    )

    let appended = await model.loadMore()

    XCTAssertFalse(appended)
    XCTAssertEqual(model.loadMoreFailure?.kind, .invalidResponse)
    XCTAssertEqual(model.state, .loaded(initial))
  }

  func testContinuationStopsWhenTheServerHandsBackAConsumedCursor() async {
    func page(_ id: Int, cursor: String?) -> PutioFolderContents {
      let base = BrowserTestFixtures.contents(items: [BrowserTestFixtures.item(id: id)])
      return PutioFolderContents(
        folder: base.folder, items: base.items, nextCursor: cursor, sort: nil)
    }
    // A -> B -> A: each response differs from the cursor it answered.
    let pages = ["A": page(2, cursor: "B"), "B": page(3, cursor: "A")]
    var requested: [String] = []
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in page(1, cursor: "A") },
      continueLoad: { cursor in
        requested.append(cursor)
        return try XCTUnwrap(pages[cursor])
      }
    )

    _ = await model.loadIfNeeded()
    let first = await model.loadMore()
    let cycled = await model.loadMore()

    XCTAssertTrue(first)
    XCTAssertFalse(cycled)
    XCTAssertEqual(requested, ["A", "B"])
    XCTAssertEqual(model.loadMoreFailure?.kind, .invalidResponse)
    guard case .loaded(let contents) = model.state else { return XCTFail("Expected contents") }
    XCTAssertEqual(contents.items.map(\.id.rawValue), [1, 2])
    XCTAssertEqual(contents.nextCursor, "B")

    // A fresh listing may page through the same cursors again.
    _ = await model.refresh()
    let restarted = await model.loadMore()
    XCTAssertTrue(restarted)
    XCTAssertEqual(requested, ["A", "B", "A"])
  }

  func testBulkOutcomeRetriesOnlyFailuresStillPresentInTheAuthoritativeFolder() async {
    let stale = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Stale.mkv")
    let current = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Current.mkv")
    let refreshed = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Refreshed.mkv")
    let outcome = PutioBulkFileOutcome(
      action: .delete(.trash),
      succeeded: [],
      failures: [
        PutioBulkFileItemFailure(item: stale, error: .transient, presentation: nil),
        PutioBulkFileItemFailure(item: current, error: .transient, presentation: nil),
      ]
    )

    XCTAssertEqual(outcome.retryableItems(in: [refreshed]), [refreshed])
  }

  func testBulkRetryPreparationRestoresOutcomeWhenReconciliationFails() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Retry.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [item])
    let outcome = PutioBulkFileOutcome(
      action: .delete(.trash),
      succeeded: [],
      failures: [
        PutioBulkFileItemFailure(item: item, error: .transient, presentation: nil)
      ]
    )
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { folderID in try await loader.load(folderID: folderID) },
      initialContents: original
    )

    let preparation = Task { await model.prepareBulkRetry(outcome) }
    try await loader.waitForRequestCount(1)
    await loader.fail(request: 0, with: PutioRuntimeError.transient)

    let result = await preparation.value
    XCTAssertEqual(result, .failed)
    XCTAssertEqual(model.bulkOutcome, outcome)
    XCTAssertEqual(model.state, .loaded(original))
  }

  func testBulkRetryJoinsCompletionRefreshInsteadOfDiscardingItsResult() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Moved.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [item])
    let reconciled = BrowserTestFixtures.contents(folderID: 42, items: [])
    var loadCount = 0
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { folderID in
        loadCount += 1
        guard loadCount == 1 else { throw PutioRuntimeError.rateLimited }
        return try await loader.load(folderID: folderID)
      },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.transient }
      ),
      initialContents: original
    )

    await model.delete([item])
    try await loader.waitForRequestCount(1)
    guard let outcome = model.bulkOutcome else {
      return XCTFail("expected an aggregate bulk outcome")
    }
    let completion = Task { await loader.succeed(request: 0, with: reconciled) }
    let preparation = await model.prepareBulkRetry(outcome)
    await completion.value

    XCTAssertEqual(preparation, .ready([]))
    XCTAssertEqual(loadCount, 1)
    XCTAssertEqual(model.state, .loaded(reconciled))
    XCTAssertNil(model.bulkOutcome)
    XCTAssertNil(model.refreshFailure)
  }

  func testBulkRetrySubmitsOnlyCurrentFailuresAcrossPages() async throws {
    let destination = PutioFolderRoute(id: PutioFileID(rawValue: 91), title: "Season 2")
    for action in [
      PutioBulkFileAction.delete(.trash), .move(destination: destination), .setWatched(true),
    ] {
      let first = BrowserTestFixtures.item(id: 7)
      let success = BrowserTestFixtures.item(id: 8)
      let later = BrowserTestFixtures.item(id: 60)
      let renamed = later.renamed(to: "Updated.mkv")
      let original = [first, success, later]
      var calls: [PutioFileID] = []
      let submit: @MainActor @Sendable (PutioFileID) throws -> Void = { id in
        calls.append(id)
        if calls.count <= original.count, id != success.id { throw PutioRuntimeError.transient }
      }
      let model = PutioFolderModel(
        folderID: .root,
        load: { _ in BrowserTestFixtures.contents(items: [first, success], hasMore: true) },
        continueLoad: { _ in BrowserTestFixtures.contents(items: [renamed]) },
        actions: PutioFileActions(
          createFolder: { _, _ in throw PutioRuntimeError.unknown },
          renameFile: { _, _ in throw PutioRuntimeError.unknown },
          deleteFile: { try submit($0) },
          moveFile: { id, parent in
            XCTAssertEqual(parent, destination.id)
            try submit(id)
          },
          setWatched: { id, watched in
            XCTAssertTrue(watched)
            try submit(id)
          }
        ),
        initialContents: BrowserTestFixtures.contents(items: original)
      )
      func perform(_ items: [PutioFileItem]) async {
        switch action {
        case .delete: await model.delete(items)
        case .move(let folder): await model.move(items, to: folder)
        case .setWatched(let watched): await model.setWatched(items, watched)
        }
      }

      await perform(original)
      let outcome = try XCTUnwrap(model.bulkOutcome)
      model.clearBulkOutcome()
      guard case .ready(let items) = await model.prepareBulkRetry(outcome) else {
        return XCTFail("Expected a retry for \(action)")
      }
      await perform(items)

      XCTAssertEqual(calls, [first.id, success.id, later.id, first.id, later.id])
      XCTAssertEqual(model.bulkOutcome?.succeeded, [first, renamed])
    }
  }

  func testBulkRetryJoinsAnAutomaticPageLoad() async throws {
    let later = BrowserTestFixtures.item(id: 60)
    let firstPage = BrowserTestFixtures.contents(items: [], hasMore: true)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root, load: { _ in firstPage },
      continueLoad: { _ in try await loader.load(folderID: .root) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.transient }
      ),
      initialContents: BrowserTestFixtures.contents(items: [later])
    )

    await model.delete([later])
    let outcome = try XCTUnwrap(model.bulkOutcome)
    model.clearBulkOutcome()
    try await waitForState(model, .loaded(firstPage))
    let automatic = Task { await model.loadMore() }
    try await loader.waitForRequestCount(1)
    let completion = Task { @MainActor in
      await loader.succeed(request: 0, with: BrowserTestFixtures.contents(items: [later]))
    }
    let result = await model.prepareBulkRetry(outcome)
    await completion.value
    let appended = await automatic.value

    XCTAssertTrue(appended)
    XCTAssertEqual(result, .ready([later]))
    XCTAssertNil(model.bulkOutcome)
  }

  func testBulkRetryRecoversAfterPageFailureAndCancellation() async throws {
    let first = BrowserTestFixtures.item(id: 7)
    let later = BrowserTestFixtures.item(id: 60)
    let outcome = PutioBulkFileOutcome(
      action: .delete(.trash), succeeded: [],
      failures: [first, later].map {
        PutioBulkFileItemFailure(item: $0, error: .transient, presentation: nil)
      })
    let page = BrowserTestFixtures.contents(items: [first], hasMore: true)
    var attempts = 0
    var deleted: [PutioFileID] = []
    let model = PutioFolderModel(
      folderID: .root, load: { _ in page },
      continueLoad: { _ in
        attempts += 1
        if attempts == 1 { throw PutioRuntimeError.transient }
        if attempts == 2 { withUnsafeCurrentTask { $0?.cancel() } }
        return BrowserTestFixtures.contents(items: [later])
      },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { deleted.append($0) }
      ),
      initialContents: page
    )

    for _ in 1...2 {
      let result = await Task { await model.prepareBulkRetry(outcome) }.value
      if case .ready(let items) = result { await model.delete(items) }
      XCTAssertEqual(result, .failed)
      XCTAssertEqual(model.bulkOutcome, outcome)
      XCTAssertTrue(deleted.isEmpty)
      model.clearBulkOutcome()
    }
    let result = await model.prepareBulkRetry(outcome)
    XCTAssertEqual(result, .ready([first, later]))
  }

  func testBulkRetryDropsFailuresMissingFromACompleteListing() async throws {
    let kept = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Kept.mkv")
    let gone = BrowserTestFixtures.item(id: 60, parentID: 42, name: "Gone.mkv")
    let outcome = PutioBulkFileOutcome(
      action: .delete(.trash),
      succeeded: [],
      failures: [kept, gone].map {
        PutioBulkFileItemFailure(item: $0, error: .transient, presentation: nil)
      }
    )
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in BrowserTestFixtures.contents(folderID: 42, items: [kept]) },
      initialContents: BrowserTestFixtures.contents(folderID: 42, items: [kept, gone])
    )

    let preparation = await model.prepareBulkRetry(outcome)

    XCTAssertEqual(preparation, .ready([kept]))
  }

  func testMovePickerStatesFollowThePathFromFiles() async {
    let parent = PutioFolderRoute(id: PutioFileID(rawValue: 42), title: "Series")
    let firstFolder = BrowserTestFixtures.item(
      id: 7, parentID: 42, name: "First", kind: .folder)
    let selectedFile = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Episode.mkv")
    let secondFolder = BrowserTestFixtures.item(
      id: 9, parentID: 42, name: "Second", kind: .folder)
    let eligible = BrowserTestFixtures.item(
      id: 10, parentID: 42, name: "Destination", kind: .folder)
    let policy = PutioMovePickerPolicy(items: [firstFolder, selectedFile, secondFolder])
    let route = { (item: PutioFileItem) in PutioFolderRoute(id: item.id, title: item.name) }
    let inside = PutioFolderRoute(id: PutioFileID(rawValue: 11), title: "Inside")

    XCTAssertEqual(
      PutioMovePickerPolicy.folders(
        in: BrowserTestFixtures.contents(
          items: [firstFolder, selectedFile, secondFolder, eligible]
        )
      ),
      [firstFolder, secondFolder, eligible]
    )
    XCTAssertEqual(policy.state(along: []), .available)
    XCTAssertEqual(policy.state(along: [parent]), .currentFolder)
    XCTAssertEqual(policy.state(along: [parent, route(eligible)]), .available)
    XCTAssertEqual(policy.state(along: [parent, route(firstFolder)]), .intoItself)
    XCTAssertEqual(policy.state(along: [parent, route(secondFolder), inside]), .intoItself)
    XCTAssertEqual(
      PutioMovePickerPolicy(items: [selectedFile]).state(along: [parent, route(firstFolder)]),
      .available)
    XCTAssertEqual(PutioMovePickerPolicy(items: []).state(along: []), .currentFolder)
  }

  func testMovePickerRowsMarkTheItemsFolderAndTheMovedFolder() async {
    let series = BrowserTestFixtures.item(id: 42, parentID: 0, name: "Series", kind: .folder)
    let movedFolder = BrowserTestFixtures.item(
      id: 7, parentID: 42, name: "Extras", kind: .folder)
    let episode = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Episode.mkv")
    let other = BrowserTestFixtures.item(id: 9, parentID: 0, name: "Movies", kind: .folder)

    XCTAssertEqual(PutioMovePickerPolicy(items: [episode]).row(for: series), .currentFolder)
    XCTAssertEqual(PutioMovePickerPolicy(items: [episode]).row(for: other), .destination)
    XCTAssertEqual(PutioMovePickerPolicy(items: [movedFolder]).row(for: movedFolder), .movedItem)
    XCTAssertEqual(PutioMovePickerPolicy(items: [movedFolder]).row(for: series), .currentFolder)
    XCTAssertEqual(
      PutioMovePickerPolicy(items: [episode]).row(for: movedFolder), .destination)
  }

  func testInitialLoadRunsOnceAndUsesStableFolderID() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let loaded = BrowserTestFixtures.contents(
      folderID: 42,
      items: [BrowserTestFixtures.item(id: 7, parentID: 42)]
    )
    let model = PutioFolderModel(folderID: PutioFileID(rawValue: 42)) { folderID in
      try await loader.load(folderID: folderID)
    }

    let loadTask = Task { await model.loadIfNeeded() }
    try await loader.waitForRequestCount(1)
    let requestedFolderID = await loader.folderID(for: 0)
    XCTAssertEqual(requestedFolderID, PutioFileID(rawValue: 42))
    await loader.succeed(request: 0, with: loaded)
    await loadTask.value

    XCTAssertEqual(model.state, .loaded(loaded))
    await model.loadIfNeeded()
    let requestCount = await loader.requestCount()
    XCTAssertEqual(requestCount, 1)
  }

  func testFailureThenRetryReturnsToLoadingAndSucceeds() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let recovered = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 9)]
    )
    let model = PutioFolderModel(folderID: .root) { folderID in
      try await loader.load(folderID: folderID)
    }

    let initialTask = Task { await model.loadIfNeeded() }
    try await loader.waitForRequestCount(1)
    await loader.fail(request: 0, with: PutioRuntimeError.transient)
    await initialTask.value

    guard case .failed(let failure) = model.state else {
      return XCTFail("expected failed, got \(model.state)")
    }
    XCTAssertEqual(failure.kind, .transient)

    let retryTask = Task { await model.retry() }
    try await loader.waitForRequestCount(2)
    XCTAssertEqual(model.state, .loading)
    await loader.succeed(request: 1, with: recovered)
    await retryTask.value

    XCTAssertEqual(model.state, .loaded(recovered))
  }

  func testOfflineRetryKeepsTheFailureOnScreenUntilTheFolderLoads() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let recovered = BrowserTestFixtures.contents(items: [BrowserTestFixtures.item(id: 9)])
    let model = PutioFolderModel(folderID: .root) { folderID in
      try await loader.load(folderID: folderID)
    }

    let initialTask = Task { await model.loadIfNeeded() }
    try await loader.waitForRequestCount(1)
    await loader.fail(request: 0, with: PutioFolderLoadError.offline)
    await initialTask.value
    guard case .failed(let offline) = model.state, offline.isOffline else {
      return XCTFail("expected offline, got \(model.state)")
    }

    let stillOffline = Task { await model.retryKeepingFailure() }
    try await loader.waitForRequestCount(2)
    XCTAssertEqual(model.state, .failed(offline))
    await loader.fail(request: 1, with: PutioFolderLoadError.offline)
    let failedAgain = await stillOffline.value
    XCTAssertFalse(failedAgain)
    XCTAssertEqual(model.state, .failed(offline))

    let backOnline = Task { await model.retryKeepingFailure() }
    try await loader.waitForRequestCount(3)
    XCTAssertEqual(model.state, .failed(offline))
    await loader.succeed(request: 2, with: recovered)
    let loaded = await backOnline.value
    XCTAssertTrue(loaded)
    XCTAssertEqual(model.state, .loaded(recovered))
    let afterLoad = await model.retryKeepingFailure()
    XCTAssertFalse(afterLoad)
  }

  func testCancelledRetryKeepsTheFailure() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(folderID: .root) { folderID in
      try await loader.load(folderID: folderID)
    }
    let initialTask = Task { await model.loadIfNeeded() }
    try await loader.waitForRequestCount(1)
    await loader.fail(request: 0, with: PutioFolderLoadError.forbidden)
    await initialTask.value
    guard case .failed(let forbidden) = model.state else {
      return XCTFail("expected failed, got \(model.state)")
    }

    let retry = Task { await model.retry() }
    try await loader.waitForRequestCount(2)
    retry.cancel()
    await loader.fail(request: 1, with: CancellationError())
    await retry.value

    XCTAssertEqual(model.state, .failed(forbidden))
  }

  func testFolderFailuresNameTheirReason() async {
    let expected: [(Error, String, String)] = [
      (PutioRuntimeError.transient, "Couldn’t load this", "Check your connection and try again."),
      (
        PutioRuntimeError.unknown, "Couldn’t load this",
        "put.io couldn’t complete the request. Try again."
      ),
      (
        PutioFolderLoadError.forbidden, "No access",
        "You don’t have access to this folder."
      ),
      (
        PutioRuntimeError.rateLimited, "Couldn’t load this",
        "put.io is receiving too many requests. Try again shortly."
      ),
      (
        PutioFolderLoadError.unavailable, "Couldn’t load this",
        "put.io is temporarily unavailable. Try again."
      ),
      (
        PutioFolderLoadError.offline, "put.io is out of reach",
        "Your connection dropped, or we did. Retrying on its own."
      ),
    ]
    for (error, title, message) in expected {
      let presentation = PutioBrowserErrorPresentation(error: error)
      XCTAssertEqual(presentation?.title, title, "\(error)")
      XCTAssertEqual(presentation?.message, message, "\(error)")
      XCTAssertEqual(presentation?.isOffline, error as? PutioFolderLoadError == .offline)
      XCTAssertEqual(
        presentation?.canRetry,
        error as? PutioFolderLoadError != .offline && error as? PutioFolderLoadError != .forbidden,
        "\(error)")
    }
  }

  func testInitialSessionFailureNeverBecomesAnInlineBrowserError() async {
    let model = PutioFolderModel(folderID: .root) { _ in
      throw PutioRuntimeError.authenticationRequired
    }

    await model.loadIfNeeded()

    XCTAssertEqual(model.state, .loading)
    XCTAssertNil(model.refreshFailure)
    XCTAssertNil(
      PutioBrowserErrorPresentation(error: PutioRuntimeError.authenticationRequired)
    )
    XCTAssertNil(PutioBrowserErrorPresentation(error: PutioRuntimeError.sessionExpired))
  }

  func testActiveCancellationErrorBecomesARecoverableFailure() async {
    let model = PutioFolderModel(folderID: .root) { _ in
      throw CancellationError()
    }

    await model.loadIfNeeded()

    guard case .failed(let failure) = model.state else {
      return XCTFail("expected failed, got \(model.state)")
    }
    XCTAssertEqual(failure.kind, .unknown)
  }

  func testLifecycleCancellationAllowsInitialLoadToRunAgain() async throws {
    let probe = LoadStartProbe()
    let loaded = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)]
    )
    var attempts = 0
    let model = PutioFolderModel(folderID: .root) { _ in
      attempts += 1
      if attempts == 1 {
        await probe.markStarted()
        try await Task.sleep(for: .seconds(60))
      }
      return loaded
    }

    let initialTask = Task { await model.loadIfNeeded() }
    try await probe.waitUntilStarted()
    initialTask.cancel()
    await initialTask.value
    await model.loadIfNeeded()

    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(model.state, .loaded(loaded))
  }

  func testReentryDuringCancelledInitialLoadUnwindRestartsTheLoad() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let loaded = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 3)]
    )
    let model = PutioFolderModel(folderID: .root) { folderID in
      try await loader.load(folderID: folderID)
    }

    let firstVisit = Task { await model.loadIfNeeded() }
    try await loader.waitForRequestCount(1)
    firstVisit.cancel()

    // The next visit starts before the cancelled attempt finishes unwinding.
    let secondVisit = Task { await model.loadIfNeeded() }
    try await loader.waitForRequestCount(2)
    await loader.succeed(request: 1, with: loaded)
    await secondVisit.value
    XCTAssertEqual(model.state, .loaded(loaded))

    // The late unwind of the superseded attempt must not clobber the result.
    await loader.fail(request: 0, with: CancellationError())
    await firstVisit.value
    XCTAssertEqual(model.state, .loaded(loaded))
  }

  func testRefreshPreservesRowsAndSurfacesRecoverableFailure() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let original = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)]
    )
    let refreshed = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 2)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      initialContents: original
    )

    let failedRefresh = Task { await model.refresh() }
    try await loader.waitForRequestCount(1)
    XCTAssertEqual(model.state, .loaded(original))
    await loader.fail(request: 0, with: PutioRuntimeError.rateLimited)
    let failedRefreshSucceeded = await failedRefresh.value
    XCTAssertFalse(failedRefreshSucceeded)

    XCTAssertEqual(model.state, .loaded(original))
    XCTAssertEqual(model.refreshFailure?.kind, .rateLimited)

    let successfulRefresh = Task { await model.refresh() }
    try await loader.waitForRequestCount(2)
    XCTAssertEqual(model.state, .loaded(original))
    XCTAssertNil(model.refreshFailure)
    await loader.succeed(request: 1, with: refreshed)
    let successfulRefreshSucceeded = await successfulRefresh.value
    XCTAssertTrue(successfulRefreshSucceeded)

    XCTAssertEqual(model.state, .loaded(refreshed))
    XCTAssertNil(model.refreshFailure)
  }

  func testMissingFolderRefreshHidesStaleChildrenAndRetryCanRecover() async {
    let original = BrowserTestFixtures.contents(
      folderID: 42, items: [BrowserTestFixtures.item(id: 1, parentID: 42)], hasMore: true)
    let recovered = BrowserTestFixtures.contents(folderID: 42, items: [])
    var missing = true
    var continuationCalls = 0
    var deleteCalls = 0
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in
        if missing { throw PutioRuntimeError.notFound }
        return recovered
      },
      continueLoad: { _ in
        continuationCalls += 1
        return original
      },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in }, deleteFile: { _ in deleteCalls += 1 }),
      initialContents: original)
    XCTAssertTrue(model.canLoadMore)
    XCTAssertTrue(model.canStartAction)
    let refreshed = await model.refresh()
    XCTAssertFalse(refreshed)
    guard case .failed(let failure) = model.state else {
      return XCTFail("A removed folder must not retain actionable stale children")
    }
    XCTAssertEqual(failure.kind, .notFound)
    XCTAssertNil(model.refreshFailure)
    XCTAssertNil(model.nextCursor)
    XCTAssertFalse(model.canLoadMore)
    XCTAssertFalse(model.canStartAction)
    await model.loadMore()
    await model.delete(original.items[0])
    XCTAssertEqual(continuationCalls, 0)
    XCTAssertEqual(deleteCalls, 0)
    missing = false
    await model.retry()
    XCTAssertEqual(model.state, .loaded(recovered))
    XCTAssertTrue(model.canStartAction)
  }

  func testPlaybackRefreshSequencesAreIndependentPerFolder() async {
    let firstFolder = PutioFileID(rawValue: 42)
    let secondFolder = PutioFileID(rawValue: 7)
    let requests = PutioFolderRefreshRequests()
    let owner = UUID()
    requests.register(folderID: firstFolder, owner: owner)
    requests.register(folderID: secondFolder, owner: owner)

    requests.request(folderID: firstFolder)
    let firstSequence = requests.sequence(for: firstFolder, owner: owner)
    requests.request(folderID: secondFolder)

    XCTAssertEqual(requests.sequence(for: firstFolder, owner: owner), firstSequence)
    XCTAssertEqual(
      requests.sequence(for: secondFolder, owner: owner),
      PutioFolderRefreshRequests.Sequence(folder: 1, allFolders: 0)
    )

    requests.request(folderID: firstFolder)
    XCTAssertEqual(
      requests.sequence(for: firstFolder, owner: owner),
      PutioFolderRefreshRequests.Sequence(folder: 2, allFolders: 0)
    )

    requests.requestAllLoadedFolders()
    XCTAssertEqual(
      requests.sequence(for: secondFolder, owner: owner),
      PutioFolderRefreshRequests.Sequence(folder: 1, allFolders: 1)
    )
  }

  func testFailedFolderActionsRefreshTheStartingScreenToo() async throws {
    let folder = PutioFileID(rawValue: 42)
    let other = PutioFileID(rawValue: 7)
    let requests = PutioFolderRefreshRequests()
    let starter = UUID()
    let search = UUID()
    requests.register(folderID: folder, owner: starter)
    requests.register(folderID: folder, owner: search)
    requests.register(folderID: other, owner: search)
    let failure = try XCTUnwrap(
      PutioFileActionFailure(
        action: .delete(fileID: PutioFileID(rawValue: 9), name: "Episode.mkv"),
        error: PutioRuntimeError.transient))
    let actions: [PutioFileAction] = [
      .delete(fileID: PutioFileID(rawValue: 9), name: "Episode.mkv"),
      .setWatched(
        fileID: PutioFileID(rawValue: 9), parentID: folder, name: "Episode.mkv", watched: true),
    ]

    for action in actions {
      requests.requestRefreshes(after: .succeeded(action), in: folder, owner: starter)
      XCTAssertNil(
        requests.sequence(for: folder, owner: starter),
        "a committed \(action) already shows on the screen that started it")
      XCTAssertNotNil(requests.sequence(for: folder, owner: search))
      if let pending = requests.sequence(for: folder, owner: search) {
        requests.markConsumed(pending, for: folder, owner: search)
      }

      requests.requestRefreshes(after: .failed(action, failure), in: folder, owner: starter)
      guard let pending = requests.sequence(for: folder, owner: starter) else {
        return XCTFail("a failed \(action) may have landed, so its own screen must refresh")
      }
      requests.markConsumed(pending, for: folder, owner: starter)
    }
    XCTAssertNotNil(
      requests.sequence(for: other, owner: search), "a delete still reaches every loaded folder")

    let rename = PutioFileAction.rename(
      fileID: PutioFileID(rawValue: 9), oldName: "Episode.mkv", newName: "Taken.mkv")
    requests.requestRefreshes(after: .failed(rename, failure), in: folder, owner: starter)
    XCTAssertNil(
      requests.sequence(for: folder, owner: starter),
      "a refused rename leaves its screen as it was and must not reload it")
  }

  func testSettledActionsRequestRefreshesAfterTheirScreenCloses() async throws {
    let folder = PutioFileID(rawValue: 42)
    let parent = PutioFileID.root
    let item = BrowserTestFixtures.item(id: 9, parentID: 42, name: "Episode.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [item])
    let requests = PutioFolderRefreshRequests()
    let search = UUID()
    let parentScreen = UUID()
    requests.register(folderID: folder, owner: search)
    requests.register(folderID: parent, owner: parentScreen)

    for deleting in [true, false] {
      let mutation = SuspendedFileMutation()
      addTeardownBlock { await mutation.cancelPending() }
      var registration: PutioFolderRefreshRegistration? = PutioFolderRefreshRegistration(
        folderID: folder, requests: requests)
      registration?.activate()
      let model = PutioFolderModel(
        folderID: folder,
        load: { _ in original },
        actions: PutioFileActions(
          createFolder: { _, _ in throw PutioRuntimeError.unknown },
          renameFile: { _, _ in throw PutioRuntimeError.unknown },
          deleteFile: { _ in try await mutation.run() },
          setWatched: { _, _ in try await mutation.run() }
        ),
        initialContents: original,
        refreshRegistration: registration
      )
      let task = Task {
        deleting ? await model.delete(item) : await model.setWatched(item, true)
      }
      try await mutation.waitUntilStarted()
      let before = requests.sequence(for: folder, owner: search)

      registration = nil
      await mutation.succeed()
      _ = await task.value

      let after = try XCTUnwrap(
        requests.sequence(for: folder, owner: search),
        "a settled action must reach other screens of its folder after its own closed")
      XCTAssertNotEqual(after, before)
      requests.markConsumed(after, for: folder, owner: search)
    }
    XCTAssertNotNil(
      requests.sequence(for: parent, owner: parentScreen),
      "a delete must reach every loaded folder after its screen closed")
  }

  func testSettledBulkActionsRequestRefreshesAfterTheirScreenCloses() async throws {
    enum Bulk: CaseIterable { case delete, move, watch }
    let folder = PutioFileID(rawValue: 42)
    let parent = PutioFileID.root
    let destination = PutioFolderRoute(id: PutioFileID(rawValue: 91), title: "Season 2")
    let first = BrowserTestFixtures.item(id: 7, parentID: 42, name: "First.mkv")
    let second = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Second.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [first, second])
    let requests = PutioFolderRefreshRequests()
    let search = UUID()
    let parentScreen = UUID()
    let destinationScreen = UUID()
    let movedScreen = UUID()
    requests.register(folderID: folder, owner: search)
    requests.register(folderID: parent, owner: parentScreen)
    requests.register(folderID: destination.id, owner: destinationScreen)
    requests.register(folderID: first.id, owner: movedScreen)

    for bulk in Bulk.allCases {
      let mutation = SuspendedFileMutation()
      addTeardownBlock { await mutation.cancelPending() }
      var registration: PutioFolderRefreshRegistration? = PutioFolderRefreshRegistration(
        folderID: folder, requests: requests)
      registration?.activate()
      let model = PutioFolderModel(
        folderID: folder,
        load: { _ in original },
        actions: PutioFileActions(
          createFolder: { _, _ in throw PutioRuntimeError.unknown },
          renameFile: { _, _ in throw PutioRuntimeError.unknown },
          deleteFile: { _ in throw PutioRuntimeError.unknown },
          deleteFiles: { _, _ in
            try await mutation.run()
            return [:]
          },
          moveFiles: { _, _ in
            try await mutation.run()
            return [:]
          },
          setWatched: { fileID, _ in
            if fileID == first.id { try await mutation.run() }
          }
        ),
        initialContents: original,
        refreshRegistration: registration
      )
      let task = Task {
        switch bulk {
        case .delete: await model.delete([first, second])
        case .move: await model.move([first, second], to: destination)
        case .watch: await model.setWatched([first, second], true)
        }
      }
      try await mutation.waitUntilStarted()
      let before = requests.sequence(for: folder, owner: search)

      registration = nil
      await mutation.succeed()
      _ = await task.value

      let after = try XCTUnwrap(
        requests.sequence(for: folder, owner: search),
        "a settled \(bulk) must reach other screens of its folder after its own closed")
      XCTAssertNotEqual(after, before)
      requests.markConsumed(after, for: folder, owner: search)
      let others = [
        (parent, parentScreen), (destination.id, destinationScreen), (first.id, movedScreen),
      ]
      let reached = others.filter { requests.sequence(for: $0.0, owner: $0.1) != nil }
      switch bulk {
      case .delete:
        XCTAssertEqual(
          reached.map(\.1), others.map(\.1),
          "a bulk delete must reach every loaded folder after its screen closed")
      case .move:
        XCTAssertEqual(
          reached.map(\.1), [destinationScreen, movedScreen],
          "a bulk move must reach its destination and moved folders after its screen closed")
      case .watch:
        XCTAssertTrue(reached.isEmpty)
      }
      for (folderID, owner) in others {
        if let sequence = requests.sequence(for: folderID, owner: owner) {
          requests.markConsumed(sequence, for: folderID, owner: owner)
        }
      }
    }
  }

  func testConsumedRefreshRequestsStopRefreshingOnLaterAppearances() async {
    let folder = PutioFileID(rawValue: 42)
    let other = PutioFileID(rawValue: 7)
    let requests = PutioFolderRefreshRequests()
    let owner = UUID()
    requests.register(folderID: folder, owner: owner)
    requests.register(folderID: other, owner: owner)

    requests.requestAllLoadedFolders()
    guard let broadcast = requests.sequence(for: folder, owner: owner) else {
      return XCTFail("the broadcast should reach every folder")
    }
    XCTAssertEqual(broadcast, PutioFolderRefreshRequests.Sequence(folder: 0, allFolders: 1))

    requests.markConsumed(broadcast, for: folder, owner: owner)
    XCTAssertNil(
      requests.sequence(for: folder, owner: owner), "a consumed broadcast does not refresh again")
    XCTAssertNotNil(
      requests.sequence(for: other, owner: owner), "other folders still see the broadcast")

    requests.request(folderID: folder)
    XCTAssertEqual(
      requests.sequence(for: folder, owner: owner),
      PutioFolderRefreshRequests.Sequence(folder: 1, allFolders: 1),
      "a newer targeted request reopens the folder"
    )
  }

  func testBroadcastRefreshReachesOnlyFoldersRegisteredBeforeIt() async {
    let existing = PutioFileID(rawValue: 42)
    let openedLater = PutioFileID(rawValue: 7)
    let requests = PutioFolderRefreshRequests()
    let owner = UUID()
    requests.register(folderID: existing, owner: owner)

    requests.requestAllLoadedFolders()
    requests.register(folderID: openedLater, owner: owner)

    XCTAssertEqual(
      requests.sequence(for: existing, owner: owner),
      PutioFolderRefreshRequests.Sequence(folder: 0, allFolders: 1)
    )
    XCTAssertNil(
      requests.sequence(for: openedLater, owner: owner),
      "a folder opened after the broadcast loads fresh data and owes no refresh")
    XCTAssertNil(
      requests.sequence(for: PutioFileID(rawValue: 99), owner: owner),
      "an unregistered folder is not pending either")

    requests.requestAllLoadedFolders()
    XCTAssertEqual(
      requests.sequence(for: openedLater, owner: owner),
      PutioFolderRefreshRequests.Sequence(folder: 0, allFolders: 2),
      "a later broadcast reaches it"
    )
  }

  func testInitialLoadReportsWhetherItRan() async {
    let loaded = BrowserTestFixtures.contents(items: [BrowserTestFixtures.item(id: 1)])
    let model = PutioFolderModel(folderID: .root) { _ in loaded }

    let first = await model.loadIfNeeded()
    XCTAssertTrue(first)
    XCTAssertTrue(model.isLoaded)

    let second = await model.loadIfNeeded()
    XCTAssertFalse(second, "an already loaded folder does not reload")
  }

  func testUnregisteringAFolderDropsItsPendingState() async {
    let folder = PutioFileID(rawValue: 42)
    let requests = PutioFolderRefreshRequests()
    let owner = UUID()
    requests.register(folderID: folder, owner: owner)
    requests.requestAllLoadedFolders()
    requests.request(folderID: folder)
    XCTAssertNotNil(requests.sequence(for: folder, owner: owner))

    requests.unregister(folderID: folder, owner: owner)
    XCTAssertNil(requests.sequence(for: folder, owner: owner), "a popped screen owes nothing")

    requests.register(folderID: folder, owner: owner)
    XCTAssertNil(
      requests.sequence(for: folder, owner: owner),
      "re-registering starts from the current baseline")
  }

  func testBroadcastExclusionPreservesOwnersPendingRefreshAndReachesOtherFolders() async throws {
    let source = PutioFileID(rawValue: 42)
    let descendant = PutioFileID(rawValue: 43)
    let requests = PutioFolderRefreshRequests()
    let files = UUID()
    let search = UUID()
    let nested = UUID()
    requests.register(folderID: source, owner: files)
    requests.register(folderID: source, owner: search)
    requests.register(folderID: descendant, owner: nested)
    requests.requestAllLoadedFolders(excludingOwner: files)
    XCTAssertNil(requests.sequence(for: source, owner: files))
    XCTAssertNotNil(requests.sequence(for: source, owner: search))
    XCTAssertNotNil(requests.sequence(for: descendant, owner: nested))

    requests.request(folderID: source)
    requests.requestAllLoadedFolders()
    let earlier = try XCTUnwrap(requests.sequence(for: source, owner: files))
    requests.requestAllLoadedFolders(excludingOwner: files)
    XCTAssertEqual(requests.sequence(for: source, owner: files), earlier)
    XCTAssertNotEqual(requests.sequence(for: source, owner: search), earlier)
    requests.markConsumed(earlier, for: source, owner: files)
    XCTAssertNil(requests.sequence(for: source, owner: files))
    XCTAssertNotNil(requests.sequence(for: source, owner: search))
    let newOwner = UUID()
    requests.register(folderID: descendant, owner: newOwner)
    XCTAssertNil(requests.sequence(for: descendant, owner: newOwner))
  }

  func testMutationNotificationExcludesItsScreenWithoutConsumingEarlierRefresh() async throws {
    let folder = PutioFileID(rawValue: 42)
    let requests = PutioFolderRefreshRequests()
    let files = UUID()
    let search = UUID()
    requests.register(folderID: folder, owner: files)
    requests.register(folderID: folder, owner: search)
    requests.request(folderID: folder, excludingOwner: files)
    XCTAssertNil(requests.sequence(for: folder, owner: files))
    XCTAssertNotNil(requests.sequence(for: folder, owner: search))

    requests.request(folderID: folder)
    requests.requestAllLoadedFolders()
    let earlier = try XCTUnwrap(requests.sequence(for: folder, owner: files))
    requests.request(folderID: folder, excludingOwner: files)
    XCTAssertEqual(requests.sequence(for: folder, owner: files), earlier)
    XCTAssertNotEqual(requests.sequence(for: folder, owner: search), earlier)
    requests.markConsumed(earlier, for: folder, owner: files)
    XCTAssertNil(requests.sequence(for: folder, owner: files))
    XCTAssertNotNil(requests.sequence(for: folder, owner: search))
  }

  func testFilesAndSearchConsumeSameFolderRefreshIndependently() async throws {
    let folder = PutioFileID(rawValue: 42)
    let requests = PutioFolderRefreshRequests()
    let files = UUID()
    let search = UUID()
    requests.register(folderID: folder, owner: files)
    requests.register(folderID: folder, owner: search)

    requests.request(folderID: folder)
    let targeted = try XCTUnwrap(requests.sequence(for: folder, owner: files))
    requests.markConsumed(targeted, for: folder, owner: files)
    XCTAssertNil(requests.sequence(for: folder, owner: files))
    XCTAssertEqual(requests.sequence(for: folder, owner: search), targeted)
    requests.markConsumed(targeted, for: folder, owner: search)

    requests.requestAllLoadedFolders()
    let broadcast = try XCTUnwrap(requests.sequence(for: folder, owner: search))
    requests.markConsumed(broadcast, for: folder, owner: search)
    XCTAssertNil(requests.sequence(for: folder, owner: search))
    XCTAssertEqual(requests.sequence(for: folder, owner: files), broadcast)

    requests.unregister(folderID: folder, owner: search)
    XCTAssertEqual(requests.sequence(for: folder, owner: files), broadcast)
    requests.markConsumed(broadcast, for: folder, owner: files)
    requests.request(folderID: folder)
    XCTAssertNotNil(requests.sequence(for: folder, owner: files))
    XCTAssertNil(requests.sequence(for: folder, owner: search))
  }

  func testNewScreenOfAlreadyMountedFolderStartsAtCurrentRefreshBaseline() async throws {
    let folder = PutioFileID(rawValue: 42)
    let requests = PutioFolderRefreshRequests()
    let files = UUID()
    let search = UUID()
    requests.register(folderID: folder, owner: files)
    requests.request(folderID: folder)
    requests.requestAllLoadedFolders()
    let pending = try XCTUnwrap(requests.sequence(for: folder, owner: files))

    requests.register(folderID: folder, owner: search)
    XCTAssertNil(requests.sequence(for: folder, owner: search))
    requests.register(folderID: folder, owner: files)
    XCTAssertEqual(requests.sequence(for: folder, owner: files), pending)

    requests.request(folderID: folder)
    XCTAssertNotNil(requests.sequence(for: folder, owner: search))
    requests.unregister(folderID: folder, owner: files)
    XCTAssertNotNil(requests.sequence(for: folder, owner: search))
  }

  func testALateUnregisterFromAnOldScreenDoesNotEvictItsReplacement() async {
    let folder = PutioFileID(rawValue: 42)
    let requests = PutioFolderRefreshRequests()
    let old = UUID()
    let new = UUID()
    requests.register(folderID: folder, owner: old)
    requests.register(folderID: folder, owner: new)
    requests.requestAllLoadedFolders()

    requests.unregister(folderID: folder, owner: old)
    XCTAssertNotNil(
      requests.sequence(for: folder, owner: new), "the new screen keeps its pending refresh")

    requests.unregister(folderID: folder, owner: new)
    XCTAssertNil(requests.sequence(for: folder, owner: new))
  }

  func testRegistrationTokenUnregistersWhenReleased() async throws {
    let folder = PutioFileID(rawValue: 42)
    let requests = PutioFolderRefreshRequests()
    var token: PutioFolderRefreshRegistration? = PutioFolderRefreshRegistration(
      folderID: folder, requests: requests)
    // A throwaway instance that was never activated must not touch anything.
    _ = PutioFolderRefreshRegistration(folderID: folder, requests: requests)
    let owner = try XCTUnwrap(token).owner
    token?.activate()
    requests.requestAllLoadedFolders()
    XCTAssertNotNil(requests.sequence(for: folder, owner: owner))

    token = nil
    let released = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in requests.sequence(for: folder, owner: owner) == nil },
      object: nil)
    await fulfillment(of: [released], timeout: 5)
    XCTAssertNil(
      requests.sequence(for: folder, owner: owner), "releasing the token unregisters the folder")
  }

  func testRestoredFileReconciliationTargetsKnownFolderOrEveryLoadedFolder() async {
    let destination = PutioFileID(rawValue: 42)
    let otherFolder = PutioFileID(rawValue: 7)
    let requests = PutioFolderRefreshRequests()
    let owner = UUID()
    requests.register(folderID: destination, owner: owner)
    requests.register(folderID: otherFolder, owner: owner)

    PutioRestoredFileReconciliation.apply(destinationID: destination, to: requests)
    XCTAssertEqual(
      requests.sequence(for: destination, owner: owner),
      PutioFolderRefreshRequests.Sequence(folder: 1, allFolders: 0)
    )
    XCTAssertNil(
      requests.sequence(for: otherFolder, owner: owner), "a known destination refreshes only itself"
    )

    PutioRestoredFileReconciliation.apply(destinationID: nil, to: requests)
    XCTAssertEqual(
      requests.sequence(for: otherFolder, owner: owner),
      PutioFolderRefreshRequests.Sequence(folder: 0, allFolders: 1),
      "an unknown destination refreshes every loaded folder"
    )
  }

  func testRefreshSessionExpiryPreservesRowsWithoutAnInlineBrowserError() async {
    let original = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in throw PutioRuntimeError.sessionExpired },
      initialContents: original
    )

    await model.refresh()

    XCTAssertEqual(model.state, .loaded(original))
    XCTAssertNil(model.refreshFailure)
  }

  func testRefreshCancellationRestoresPriorContent() async throws {
    let probe = LoadStartProbe()
    let original = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in
        await probe.markStarted()
        try await Task.sleep(for: .seconds(60))
        return BrowserTestFixtures.contents(items: [])
      },
      initialContents: original
    )

    let refreshTask = Task { await model.refresh() }
    try await probe.waitUntilStarted()
    refreshTask.cancel()
    let refreshSucceeded = await refreshTask.value
    XCTAssertFalse(refreshSucceeded)

    XCTAssertEqual(model.state, .loaded(original))
    XCTAssertNil(model.refreshFailure)
  }

  func testLaterGenerationDropsStaleSuccessAndError() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let original = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)]
    )
    let newest = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 2)]
    )
    let newestAgain = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 3)]
    )
    let stale = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 999)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      initialContents: original
    )

    let first = Task { await model.refresh() }
    try await loader.waitForRequestCount(1)
    let second = Task { await model.refresh() }
    try await loader.waitForRequestCount(2)
    await loader.succeed(request: 1, with: newest)
    _ = await second.value
    await loader.succeed(request: 0, with: stale)
    _ = await first.value
    XCTAssertEqual(model.state, .loaded(newest))

    let third = Task { await model.refresh() }
    try await loader.waitForRequestCount(3)
    let fourth = Task { await model.refresh() }
    try await loader.waitForRequestCount(4)
    await loader.succeed(request: 3, with: newestAgain)
    _ = await fourth.value
    await loader.fail(request: 2, with: PutioRuntimeError.transient)
    _ = await third.value

    XCTAssertEqual(model.state, .loaded(newestAgain))
    XCTAssertNil(model.refreshFailure)
  }

  func testLaterGenerationDropsStaleCancellation() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let original = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)]
    )
    let newest = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 2)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      initialContents: original
    )

    let stale = Task { await model.refresh() }
    try await loader.waitForRequestCount(1)
    let current = Task { await model.refresh() }
    try await loader.waitForRequestCount(2)
    await loader.succeed(request: 1, with: newest)
    _ = await current.value
    await loader.fail(request: 0, with: CancellationError())
    _ = await stale.value

    XCTAssertEqual(model.state, .loaded(newest))
    XCTAssertNil(model.refreshFailure)
  }

  func testCreateFolderAppendsTheServerOwnedIdentity() async throws {
    let original = BrowserTestFixtures.contents(items: [])
    let created = BrowserTestFixtures.item(
      id: 91,
      parentID: 42,
      name: "Season 2",
      kind: .folder
    )
    let reconciled = BrowserTestFixtures.contents(folderID: 42, items: [created])
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { name, parentID in
          XCTAssertEqual(name, "Season 2")
          XCTAssertEqual(parentID, PutioFileID(rawValue: 42))
          return created
        },
        renameFile: { _, _ in XCTFail("rename should not run") },
        deleteFile: { _ in XCTFail("delete should not run") }
      ),
      initialContents: original
    )

    await model.createFolder(name: "  Season 2  ")

    guard case .loaded(let contents) = model.state else {
      return XCTFail("expected loaded, got \(model.state)")
    }
    XCTAssertEqual(contents.items, [created])
    XCTAssertEqual(model.actionOutcome, .succeeded(.createFolder(name: "Season 2")))
    // The server owns ordering, so the folder reloads behind the optimistic row.
    try await loader.waitForRequestCount(1)
    await loader.succeed(request: 0, with: reconciled)
    try await waitForState(model, .loaded(reconciled))
  }

  func testCreateFolderWhileLoadingJoinsTheListingInFlight() async throws {
    let created = BrowserTestFixtures.item(id: 91, parentID: 42, name: "Season 2", kind: .folder)
    let listing = BrowserTestFixtures.contents(folderID: 42, items: [])
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in created },
        renameFile: { _, _ in XCTFail("rename should not run") },
        deleteFile: { _ in XCTFail("delete should not run") }
      )
    )

    let viewLoad = Task { await model.loadIfNeeded() }
    try await loader.waitForRequestCount(1)
    XCTAssertTrue(model.canCreateFolder)
    XCTAssertFalse(model.canStartAction)
    let creation = Task { await model.createFolder(name: "Season 2") }
    try await waitUntilCreationWaits(model)
    await model.createFolder(name: "Season 3")
    let requestsWhileWaiting = await loader.requestCount()
    await loader.succeed(request: 0, with: listing)
    let viewLoaded = await viewLoad.value
    guard viewLoaded, requestsWhileWaiting == 1 else {
      await loader.cancelPending()
      return XCTFail("creation replaced the view's listing request")
    }
    await creation.value

    XCTAssertEqual(model.actionOutcome, .succeeded(.createFolder(name: "Season 2")))
  }

  func testCreateFolderWhileLoadingLeavesAFailedListingToTheFolder() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in
          XCTFail("create should not run")
          throw PutioRuntimeError.unknown
        },
        renameFile: { _, _ in XCTFail("rename should not run") },
        deleteFile: { _ in XCTFail("delete should not run") }
      )
    )

    let viewLoad = Task { await model.loadIfNeeded() }
    try await loader.waitForRequestCount(1)
    let creation = Task { await model.createFolder(name: "Season 2") }
    try await waitUntilCreationWaits(model)
    let requestsWhileWaiting = await loader.requestCount()
    await loader.fail(request: 0, with: PutioRuntimeError.transient)
    _ = await viewLoad.value
    guard requestsWhileWaiting == 1, case .failed = model.state else {
      await loader.cancelPending()
      return XCTFail("creation replaced the view's listing request")
    }
    await creation.value

    XCTAssertNil(model.actionOutcome)
    XCTAssertFalse(model.canCreateFolder)
  }

  func testCreateFolderIsUnavailableWhenTheListingFailed() async {
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in throw PutioRuntimeError.transient },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      )
    )

    await model.loadIfNeeded()

    XCTAssertFalse(model.canCreateFolder)
  }

  func testFileActionsBecomeAvailableOnlyAfterTheFolderLoads() async {
    let contents = BrowserTestFixtures.contents(items: [])
    let actions = PutioFileActions(
      createFolder: { _, _ in throw PutioRuntimeError.unknown },
      renameFile: { _, _ in throw PutioRuntimeError.unknown },
      deleteFile: { _ in throw PutioRuntimeError.unknown }
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in contents },
      actions: actions
    )
    let failedModel = PutioFolderModel(
      folderID: .root,
      load: { _ in throw PutioRuntimeError.transient },
      actions: actions
    )

    XCTAssertFalse(model.canStartAction)
    XCTAssertFalse(failedModel.canStartAction)
    await model.loadIfNeeded()
    await failedModel.loadIfNeeded()
    XCTAssertTrue(model.canStartAction)
    XCTAssertFalse(failedModel.canStartAction)
  }

  func testRenameIsOptimisticAndRollsBackWithRecoverableFailure() async throws {
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Original.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await mutation.run() },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: original
    )

    let task = Task { await model.rename(item, to: "Renamed.mkv") }
    try await mutation.waitUntilStarted()
    XCTAssertFalse(model.canStartAction)
    guard case .loaded(let optimistic) = model.state else {
      return XCTFail("expected loaded, got \(model.state)")
    }
    XCTAssertEqual(optimistic.items.first?.name, "Renamed.mkv")

    await mutation.fail(with: PutioRuntimeError.transient)
    await task.value

    XCTAssertEqual(model.state, .loaded(original))
    guard case .failed(let action, let failure) = model.actionOutcome else {
      return XCTFail("expected failed action, got \(String(describing: model.actionOutcome))")
    }
    XCTAssertEqual(
      action,
      .rename(fileID: item.id, oldName: "Original.mkv", newName: "Renamed.mkv")
    )
    XCTAssertEqual(failure.title, "Couldn’t rename item")
    XCTAssertTrue(model.canStartAction)
  }

  func testMarkWatchedIsOptimisticAndRollsBackWithRecoverableFailure() async throws {
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Episode.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        setWatched: { _, _ in try await mutation.run() }
      ),
      initialContents: original
    )

    let task = Task { await model.setWatched(item, true) }
    try await mutation.waitUntilStarted()
    XCTAssertFalse(model.canStartAction)
    guard case .loaded(let optimistic) = model.state else {
      return XCTFail("expected loaded, got \(model.state)")
    }
    XCTAssertEqual(optimistic.items.first?.isWatched, true, "the eye must follow at once")

    await mutation.fail(with: PutioRuntimeError.transient)
    let committed = await task.value

    XCTAssertFalse(committed, "a rolled-back action did not commit")
    XCTAssertEqual(model.state, .loaded(original))
    guard case .failed(let action, let failure) = model.actionOutcome else {
      return XCTFail("expected failed action, got \(String(describing: model.actionOutcome))")
    }
    XCTAssertEqual(
      action, .setWatched(fileID: item.id, parentID: .root, name: "Episode.mkv", watched: true))
    XCTAssertEqual(failure.title, "Couldn’t update played status")
    XCTAssertTrue(model.canStartAction)
  }

  func testBulkWatchedSkipsWatchedVideosAndRollsBackOnlyRefusedOnes() async throws {
    let watched = BrowserTestFixtures.item(id: 7, resumePositionSeconds: 1)
    let accepted = BrowserTestFixtures.item(id: 8)
    let refused = BrowserTestFixtures.item(id: 9)
    let original = BrowserTestFixtures.contents(items: [watched, accepted, refused])
    var calls: [String] = []
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in throw PutioRuntimeError.transient },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        setWatched: { fileID, isWatched in
          calls.append("\(fileID.rawValue) \(isWatched)")
          if fileID == refused.id { throw PutioRuntimeError.transient }
        }
      ),
      initialContents: original
    )

    await model.setWatched([watched, accepted, refused], true)

    XCTAssertEqual(calls, ["8 true", "9 true"], "a played file needs no request")
    try await waitForState(
      model,
      .loaded(
        BrowserTestFixtures.contents(items: [
          watched, BrowserTestFixtures.item(id: 8, resumePositionSeconds: 1), refused,
        ])))
    XCTAssertEqual(model.bulkOutcome?.action, .setWatched(true))
    XCTAssertEqual(model.bulkOutcome?.succeeded, [accepted])
    XCTAssertEqual(model.bulkOutcome?.failures.map(\.item), [refused])
  }

  func testBulkWatchedReportsSuccessWhenEveryVideoAlreadyMatches() async {
    let watched = BrowserTestFixtures.item(id: 7, resumePositionSeconds: 1)
    let original = BrowserTestFixtures.contents(items: [watched])
    var calls = 0
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        setWatched: { _, _ in calls += 1 }
      ),
      initialContents: original
    )

    await model.setWatched([watched], true)

    XCTAssertEqual(calls, 0)
    XCTAssertEqual(
      model.bulkOutcome,
      PutioBulkFileOutcome(action: .setWatched(true), succeeded: [watched], failures: []))
  }

  func testBulkPlayedIgnoresSelectionsWithAnythingButMedia() async {
    let video = BrowserTestFixtures.item(id: 7)
    let audio = BrowserTestFixtures.item(id: 8, kind: .other("pdf"))
    let original = BrowserTestFixtures.contents(items: [video, audio])
    var calls = 0
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        setWatched: { _, _ in calls += 1 }
      ),
      initialContents: original
    )

    await model.setWatched([video, audio], true)

    XCTAssertEqual(calls, 0)
    XCTAssertNil(model.bulkOutcome)
    XCTAssertEqual(model.state, .loaded(original))
  }

  func testPlayedStateChangesOnlyMediaWhoseStateDiffers() async {
    let watched = BrowserTestFixtures.item(id: 7, resumePositionSeconds: 1)
    let unwatched = BrowserTestFixtures.item(id: 8)
    let audio = BrowserTestFixtures.item(id: 9, kind: .other("pdf"))
    let folder = BrowserTestFixtures.item(id: 10, kind: .folder)
    let original = BrowserTestFixtures.contents(items: [watched, unwatched, audio, folder])
    var calls: [String] = []
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        setWatched: { fileID, isWatched in calls.append("\(fileID.rawValue) \(isWatched)") }
      ),
      initialContents: original
    )

    let noOp = await model.setWatched(watched, true)
    XCTAssertFalse(noOp, "an action that never started did not commit")
    await model.setWatched(unwatched, false)
    await model.setWatched(audio, true)
    await model.setWatched(folder, true)
    XCTAssertEqual(calls, [], "no request when the state already matches or is not media")
    XCTAssertNil(model.actionOutcome)

    let committed = await model.setWatched(watched, false)
    XCTAssertTrue(committed)
    XCTAssertEqual(calls, ["7 false"])
    XCTAssertEqual(
      model.actionOutcome,
      .succeeded(
        .setWatched(fileID: watched.id, parentID: .root, name: watched.name, watched: false)))
  }

  func testMutationSupersedesAnInFlightRefresh() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Original.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let stale = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 99, name: "Stale.mkv")]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await mutation.run() },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: original
    )

    let refresh = Task { await model.refresh() }
    try await loader.waitForRequestCount(1)
    let rename = Task { await model.rename(item, to: "Renamed.mkv") }
    try await mutation.waitUntilStarted()

    await loader.succeed(request: 0, with: stale)
    _ = await refresh.value
    guard case .loaded(let optimistic) = model.state else {
      return XCTFail("expected loaded, got \(model.state)")
    }
    XCTAssertEqual(optimistic.items.first?.name, "Renamed.mkv")

    await mutation.succeed()
    await rename.value
    XCTAssertEqual(model.state, .loaded(optimistic))
  }

  func testRenameUsesTheLatestLoadedItemSnapshot() async {
    let staleEditorItem = BrowserTestFixtures.item(
      id: 7,
      name: "Original.mkv",
      sizeBytes: 1_024,
      resumePositionSeconds: 0
    )
    let latestItem = BrowserTestFixtures.item(
      id: 7,
      name: "Server Original.mkv",
      sizeBytes: 8_192,
      resumePositionSeconds: 137
    )
    let latestContents = BrowserTestFixtures.contents(items: [latestItem])
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in BrowserTestFixtures.contents(items: [latestItem.renamed(to: "Renamed.mkv")]) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { fileID, name in
          XCTAssertEqual(fileID, latestItem.id)
          XCTAssertEqual(name, "Renamed.mkv")
        },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: latestContents
    )

    await model.rename(staleEditorItem, to: "Renamed.mkv")

    guard case .loaded(let renamedContents) = model.state else {
      return XCTFail("expected loaded, got \(model.state)")
    }
    guard let renamedItem = renamedContents.items.first else {
      return XCTFail("renamed item is missing")
    }
    XCTAssertEqual(renamedItem.id, latestItem.id)
    XCTAssertEqual(renamedItem.parentID, latestItem.parentID)
    XCTAssertEqual(renamedItem.name, "Renamed.mkv")
    XCTAssertEqual(renamedItem.kind, latestItem.kind)
    XCTAssertEqual(renamedItem.sizeBytes, latestItem.sizeBytes)
    XCTAssertEqual(renamedItem.createdAt, latestItem.createdAt)
    XCTAssertEqual(renamedItem.updatedAt, latestItem.updatedAt)
    XCTAssertEqual(renamedItem.resumePositionSeconds, latestItem.resumePositionSeconds)
    XCTAssertEqual(
      model.actionOutcome,
      .succeeded(
        .rename(
          fileID: latestItem.id,
          oldName: "Server Original.mkv",
          newName: "Renamed.mkv"
        )
      )
    )
  }

  func testRefreshRequestedDuringMutationRunsAfterItSettles() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Original.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let refreshed = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 7, name: "Renamed.mkv", sizeBytes: 8_192)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await mutation.run() },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: original
    )

    let rename = Task { await model.rename(item, to: "Renamed.mkv") }
    try await mutation.waitUntilStarted()
    await model.refresh()
    let queuedRequestCount = await loader.requestCount()
    XCTAssertEqual(queuedRequestCount, 0)

    await mutation.succeed()
    try await loader.waitForRequestCount(1)
    let refreshedFolderID = await loader.folderID(for: 0)
    XCTAssertEqual(refreshedFolderID, .root)
    await loader.succeed(request: 0, with: refreshed)
    await rename.value
    try await waitForState(model, .loaded(refreshed))

    XCTAssertEqual(model.state, .loaded(refreshed))
    XCTAssertEqual(
      model.actionOutcome,
      .succeeded(.rename(fileID: item.id, oldName: "Original.mkv", newName: "Renamed.mkv"))
    )
  }

  func testRefreshWhenIdleReportsTheRefreshQueuedBehindAMutation() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Original.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let refreshed = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 7, name: "Server.mkv", sizeBytes: 8_192)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await mutation.run() },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: original
    )

    let rename = Task { await model.rename(item, to: "Renamed.mkv") }
    try await mutation.waitUntilStarted()
    // A pending folder request lands mid-mutation and waits for the refresh
    // that the settling mutation queues, instead of reporting false.
    let pending = Task { await model.refreshWhenIdle() }
    await mutation.succeed()
    try await loader.waitForRequestCount(1)
    await loader.succeed(request: 0, with: refreshed)
    await rename.value

    let served = await pending.value
    XCTAssertTrue(served, "the queued refresh served the pending request")
    XCTAssertEqual(model.state, .loaded(refreshed))
    let requests = await loader.requestCount()
    XCTAssertEqual(requests, 1, "no second refresh for the same request")
  }

  func testQueuedRefreshRunsAfterCallerCancellation() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Original.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let refreshed = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 7, name: "Server.mkv", sizeBytes: 8_192)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await mutation.run() },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: original
    )

    let rename = Task { await model.rename(item, to: "Renamed.mkv") }
    try await mutation.waitUntilStarted()
    await model.refresh()
    rename.cancel()
    await mutation.succeed()
    try await loader.waitForRequestCount(1)
    await loader.succeed(request: 0, with: refreshed)
    await rename.value
    try await waitForState(model, .loaded(refreshed))

    XCTAssertEqual(model.state, .loaded(refreshed))
    XCTAssertNil(model.activeAction)
    XCTAssertEqual(
      model.actionOutcome,
      .succeeded(.rename(fileID: item.id, oldName: "Original.mkv", newName: "Renamed.mkv"))
    )
  }

  func testQueuedRefreshesCoalesceAfterMutationFailure() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Original.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let refreshed = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 7, name: "Server.mkv", sizeBytes: 8_192)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await mutation.run() },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: original
    )

    let rename = Task { await model.rename(item, to: "Renamed.mkv") }
    try await mutation.waitUntilStarted()
    await model.refresh()
    await model.refresh()
    let queuedRequestCount = await loader.requestCount()
    XCTAssertEqual(queuedRequestCount, 0)

    await mutation.fail(with: PutioRuntimeError.transient)
    try await loader.waitForRequestCount(1)
    await loader.succeed(request: 0, with: refreshed)
    await rename.value
    try await waitForState(model, .loaded(refreshed))

    let finalRequestCount = await loader.requestCount()
    XCTAssertEqual(finalRequestCount, 1)
    XCTAssertEqual(model.state, .loaded(refreshed))
    guard case .failed(let action, let failure) = model.actionOutcome else {
      return XCTFail("expected failed action, got \(String(describing: model.actionOutcome))")
    }
    XCTAssertEqual(
      action,
      .rename(fileID: item.id, oldName: "Original.mkv", newName: "Renamed.mkv")
    )
    XCTAssertEqual(failure.title, "Couldn’t rename item")
  }

  func testUnresolvedPreferencesPreventSingleAndBulkDeleteWithoutOptimisticRemoval() async {
    let item = BrowserTestFixtures.item(id: 7, name: "Episode.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    var preferencesConfirmed = false
    var deletions = 0
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in deletions += 1 },
        trashEnabled: { preferencesConfirmed ? true : nil }
      ), initialContents: original)
    XCTAssertFalse(model.canDelete)
    await model.delete(item)
    await model.delete([item])
    XCTAssertEqual(deletions, 0)
    XCTAssertEqual(model.state, .loaded(original))
    preferencesConfirmed = true
    XCTAssertTrue(model.canDelete)
    await model.delete(item)
    XCTAssertEqual(deletions, 1)
  }

  func testDeleteFailureTitleDoesNotPromiseTrashDisposition() async {
    let item = BrowserTestFixtures.item(id: 7, name: "Episode.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.transient }
      ),
      initialContents: original
    )

    await model.delete(item)

    guard case .failed(_, let failure) = model.actionOutcome else {
      return XCTFail("expected failed action, got \(String(describing: model.actionOutcome))")
    }
    XCTAssertEqual(failure.title, "Couldn’t remove item")
    XCTAssertEqual(model.state, .loaded(original))
  }

  func testDeleteIsOptimisticAndSettlesAfterServerSuccess() async throws {
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Episode.mkv")
    let survivor = BrowserTestFixtures.item(id: 8)
    let original = BrowserTestFixtures.contents(items: [item, survivor])
    let reconciled = BrowserTestFixtures.contents(items: [survivor])
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in reconciled },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in try await mutation.run() }
      ),
      initialContents: original
    )

    let task = Task { await model.delete(item) }
    try await mutation.waitUntilStarted()
    guard case .loaded(let optimistic) = model.state else {
      return XCTFail("expected loaded, got \(model.state)")
    }
    XCTAssertEqual(optimistic.items, [survivor])

    await mutation.succeed()
    await task.value

    XCTAssertEqual(model.state, .loaded(optimistic))
    try await waitForState(model, .loaded(reconciled))
    XCTAssertEqual(
      model.actionOutcome,
      .succeeded(.delete(fileID: item.id, name: "Episode.mkv"))
    )
  }

  func testUndoPutsTheTrashedRowBackInPlaceAndRemovesItIfRefused() async throws {
    let first = BrowserTestFixtures.item(id: 6)
    let trashed = BrowserTestFixtures.item(id: 7, name: "Episode.mkv")
    let last = BrowserTestFixtures.item(id: 8)
    let original = BrowserTestFixtures.contents(items: [first, trashed, last])
    let afterTrash = BrowserTestFixtures.contents(items: [first, last])
    let recorder = TrashRecorder()
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in recorder.refuseRestore || recorder.restores.isEmpty ? afterTrash : original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in },
        restoreFiles: { ids in
          if recorder.refuseRestore { throw PutioRuntimeError.notFound }
          recorder.restores.append(ids)
        }
      ),
      initialContents: original
    )

    await model.delete(trashed)
    try await waitForState(model, .loaded(afterTrash))
    let restored = await model.restore(trashed)

    XCTAssertTrue(restored)
    XCTAssertEqual(recorder.restores, [[trashed.id]])
    guard case .loaded(let contents) = model.state else {
      return XCTFail("expected loaded, got \(model.state)")
    }
    XCTAssertEqual(contents.items.map(\.id), [first.id, trashed.id, last.id])

    recorder.refuseRestore = true
    await model.delete(trashed)
    try await waitForState(model, .loaded(afterTrash))
    let refused = await model.restore(trashed)

    XCTAssertFalse(refused)
    XCTAssertEqual(model.state, .loaded(afterTrash))
    guard case .failed(.restore(let fileIDs), let failure) = model.actionOutcome else {
      return XCTFail("expected failed restore, got \(String(describing: model.actionOutcome))")
    }
    XCTAssertEqual(fileIDs, [trashed.id])
    XCTAssertEqual(failure.title, "Couldn’t restore item")
  }

  func testUndoAfterBulkTrashRestoresEveryRowInPlaceInOneRequest() async throws {
    let items = (1...5).map { BrowserTestFixtures.item(id: $0, name: "\($0).mkv") }
    let trashed = [items[3], items[0], items[2]]
    let original = BrowserTestFixtures.contents(items: items)
    let afterTrash = BrowserTestFixtures.contents(items: [items[1], items[4]])
    let recorder = TrashRecorder()
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in recorder.restores.isEmpty ? afterTrash : original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in },
        restoreFiles: { ids in recorder.restores.append(ids) }
      ),
      initialContents: original
    )

    await model.delete(trashed)
    XCTAssertEqual(model.bulkOutcome?.succeeded, trashed)
    try await waitForState(model, .loaded(afterTrash))
    model.clearBulkOutcome()

    let restored = await model.restore(trashed)

    XCTAssertTrue(restored)
    XCTAssertEqual(recorder.restores, [[items[3].id, items[0].id, items[2].id]])
    guard case .loaded(let contents) = model.state else {
      return XCTFail("expected loaded, got \(model.state)")
    }
    XCTAssertEqual(contents.items.map(\.id), items.map(\.id))
  }

  func testRefusedTrashMoveRollsBackAsTrashLimitAndPermanentDeleteSkipsTrash() async {
    let item = BrowserTestFixtures.item(id: 7, name: "Big Folder")
    let original = BrowserTestFixtures.contents(items: [item])
    let recorder = TrashRecorder()
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in BrowserTestFixtures.contents(items: []) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioTrashChildrenLimit() },
        deleteFilePermanently: { id in recorder.permanent.append(id) }
      ),
      initialContents: original
    )

    let trashed = await model.delete(item)

    XCTAssertFalse(trashed)
    XCTAssertEqual(model.state, .loaded(original))
    guard case .failed(.delete(_, _, false), let failure) = model.actionOutcome else {
      return XCTFail("expected failed Trash move, got \(String(describing: model.actionOutcome))")
    }
    XCTAssertTrue(failure.isTrashLimit)

    let deleted = await model.delete(item, intent: .permanentAfterTrashLimit)

    XCTAssertTrue(deleted)
    XCTAssertEqual(recorder.permanent, [item.id])
    XCTAssertEqual(
      model.actionOutcome,
      .succeeded(.delete(fileID: item.id, name: "Big Folder", permanently: true)))
  }

  func testMoveUsesTheLatestItemAndOptimisticallyRemovesIt() async throws {
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let staleItem = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Old Name.mkv")
    let currentItem = BrowserTestFixtures.item(
      id: 7,
      parentID: 42,
      name: "Episode.mkv",
      sizeBytes: 8_192,
      resumePositionSeconds: 137
    )
    let survivor = BrowserTestFixtures.item(id: 8, parentID: 42)
    let original = BrowserTestFixtures.contents(folderID: 42, items: [currentItem, survivor])
    let destination = PutioFolderRoute(id: PutioFileID(rawValue: 91), title: "Season 2")
    let expectedAction = PutioFileAction.move(
      fileID: currentItem.id,
      name: currentItem.name,
      sourceParentID: currentItem.parentID,
      destinationID: destination.id,
      destinationName: destination.title
    )
    let optimistic = PutioFolderContents(
      folder: original.folder,
      items: [survivor],
      nextCursor: original.nextCursor
    )
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in optimistic },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        moveFile: { fileID, parentID in
          XCTAssertEqual(fileID, currentItem.id)
          XCTAssertEqual(parentID, destination.id)
          try await mutation.run()
        }
      ),
      initialContents: original
    )

    let task = Task { await model.move(staleItem, to: destination) }
    try await mutation.waitUntilStarted()

    XCTAssertEqual(model.state, .loaded(optimistic))
    XCTAssertEqual(model.activeAction, expectedAction)

    await mutation.succeed()
    await task.value

    XCTAssertEqual(model.state, .loaded(optimistic))
    XCTAssertEqual(model.actionOutcome, .succeeded(expectedAction))
    try await waitForState(model, .loaded(optimistic))
  }

  func testMoveFailureRestoresTheExactPriorContents() async {
    let item = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Episode.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [item], hasMore: true)
    let destination = PutioFolderRoute(id: PutioFileID(rawValue: 91), title: "Season 2")
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        moveFile: { _, _ in throw PutioRuntimeError.transient }
      ),
      initialContents: original
    )

    await model.move(item, to: destination)

    XCTAssertEqual(model.state, .loaded(original))
    guard case .failed(let action, let failure) = model.actionOutcome else {
      return XCTFail("expected failed move, got \(String(describing: model.actionOutcome))")
    }
    XCTAssertEqual(
      action,
      .move(
        fileID: item.id,
        name: item.name,
        sourceParentID: item.parentID,
        destinationID: destination.id,
        destinationName: destination.title
      )
    )
    XCTAssertEqual(failure.title, "Couldn’t move item")
  }

  func testMoveRejectsTheCurrentParentAndTheSourceFolder() async {
    let item = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Folder", kind: .folder)
    let original = BrowserTestFixtures.contents(folderID: 42, items: [item])
    var moveCount = 0
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        moveFile: { _, _ in moveCount += 1 }
      ),
      initialContents: original
    )

    await model.move(item, to: PutioFolderRoute(id: item.parentID, title: "Current"))
    await model.move(item, to: PutioFolderRoute(id: item.id, title: item.name))

    XCTAssertEqual(moveCount, 0)
    XCTAssertEqual(model.state, .loaded(original))
    XCTAssertNil(model.activeAction)
    XCTAssertNil(model.actionOutcome)
  }

  func testBulkDeleteReportsProgressAndRestoresOnlyTheFailedLatestSnapshot() async throws {
    let mutations = ControlledBulkMutation()
    addTeardownBlock { await mutations.cancelPending() }
    let leading = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Leading.mkv")
    let failed = BrowserTestFixtures.item(
      id: 8,
      parentID: 42,
      name: "Server Failed.mkv",
      sizeBytes: 8_192,
      resumePositionSeconds: 137
    )
    let middle = BrowserTestFixtures.item(id: 9, parentID: 42, name: "Middle.mkv")
    let succeeded = BrowserTestFixtures.item(id: 10, parentID: 42, name: "Server Success.mkv")
    let trailing = BrowserTestFixtures.item(id: 11, parentID: 42, name: "Trailing.mkv")
    let original = BrowserTestFixtures.contents(
      folderID: 42,
      items: [leading, failed, middle, succeeded, trailing],
      hasMore: true
    )
    let reconciled = BrowserTestFixtures.contents(
      folderID: 42,
      items: [leading, failed, middle, trailing],
      hasMore: true
    )
    let staleFailed = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Stale Failed")
    let staleSucceeded = BrowserTestFixtures.item(id: 10, parentID: 42, name: "Stale Success")
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in reconciled },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { fileID in try await mutations.run(fileID: fileID) },
        batchSize: 1
      ),
      initialContents: original
    )

    let task = Task { await model.delete([staleFailed, staleSucceeded]) }
    try await mutations.waitForRequestCount(1)

    let firstRequestedID = await mutations.fileID(for: 0)
    XCTAssertEqual(firstRequestedID, failed.id)
    XCTAssertEqual(
      model.state,
      .loaded(
        BrowserTestFixtures.contents(
          folderID: 42,
          items: [leading, middle, trailing],
          hasMore: true
        )
      )
    )
    XCTAssertEqual(
      model.bulkProgress,
      PutioBulkFileProgress(
        action: .delete(.trash),
        completedCount: 0,
        totalCount: 2,
        currentItem: failed
      )
    )
    XCTAssertFalse(model.canStartAction)

    await mutations.fail(request: 0, with: PutioRuntimeError.transient)
    try await mutations.waitForRequestCount(2)

    let secondRequestedID = await mutations.fileID(for: 1)
    XCTAssertEqual(secondRequestedID, succeeded.id)
    XCTAssertEqual(model.state, .loaded(reconciled), "only the failed item is restored")
    XCTAssertEqual(
      model.bulkProgress,
      PutioBulkFileProgress(
        action: .delete(.trash),
        completedCount: 1,
        totalCount: 2,
        currentItem: succeeded
      )
    )

    await mutations.succeed(request: 1)
    await task.value
    try await waitForState(model, .loaded(reconciled))

    guard let outcome = model.bulkOutcome else {
      return XCTFail("expected an aggregate bulk outcome")
    }
    XCTAssertEqual(outcome.action, .delete(.trash))
    XCTAssertEqual(outcome.succeeded, [succeeded])
    XCTAssertEqual(outcome.completedCount, 2)
    XCTAssertEqual(outcome.failures.count, 1)
    XCTAssertEqual(outcome.failures[0].item, failed)
    XCTAssertEqual(outcome.failures[0].error, .transient)
    XCTAssertEqual(outcome.failures[0].presentation?.title, "Couldn’t remove item")
    XCTAssertEqual(model.state, .loaded(reconciled))
    XCTAssertNil(model.activeBulkAction)
    XCTAssertNil(model.bulkProgress)
    XCTAssertTrue(model.canStartAction)
  }

  func testBulkDeleteStopsAfterRateLimitAndDefersRemainingItemsForRetry() async throws {
    let mutations = ControlledBulkMutation()
    addTeardownBlock { await mutations.cancelPending() }
    let first = BrowserTestFixtures.item(id: 7, parentID: 42, name: "First.mkv")
    let second = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Second.mkv")
    let third = BrowserTestFixtures.item(id: 9, parentID: 42, name: "Third.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [first, second, third])
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { fileID in try await mutations.run(fileID: fileID) },
        batchSize: 1
      ),
      initialContents: original
    )

    let task = Task { await model.delete([first, second, third]) }
    try await mutations.waitForRequestCount(1)
    await mutations.fail(request: 0, with: PutioRuntimeError.rateLimited)
    await task.value

    let requestCount = await mutations.requestCount()
    XCTAssertEqual(requestCount, 1)
    XCTAssertEqual(model.state, .loaded(original))
    XCTAssertEqual(model.bulkOutcome?.succeeded, [])
    XCTAssertEqual(model.bulkOutcome?.failures.map(\.item), [first, second, third])
    XCTAssertEqual(
      model.bulkOutcome?.failures.map(\.error), [.rateLimited, .rateLimited, .rateLimited])
    XCTAssertNil(model.activeBulkAction)
    XCTAssertNil(model.bulkProgress)
    XCTAssertTrue(model.canStartAction)
  }

  func testBulkMoveUsesEveryPerItemBoundaryAndSurvivesCallerCancellation() async throws {
    let mutations = ControlledBulkMutation()
    addTeardownBlock { await mutations.cancelPending() }
    let first = BrowserTestFixtures.item(id: 7, parentID: 42, name: "First.mkv")
    let second = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Second.mkv")
    let survivor = BrowserTestFixtures.item(id: 9, parentID: 42, name: "Survivor.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [first, second, survivor])
    let reconciled = BrowserTestFixtures.contents(folderID: 42, items: [second, survivor])
    let destination = PutioFolderRoute(id: PutioFileID(rawValue: 91), title: "Season 2")
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in reconciled },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        moveFile: { fileID, destinationID in
          try await mutations.run(fileID: fileID, destinationID: destinationID)
        }
      ),
      initialContents: original
    )

    let caller = Task { await model.move([first, second], to: destination) }
    try await mutations.waitForRequestCount(1)
    caller.cancel()
    let rejoined = expectation(description: "replacement caller joined the bulk operation")
    let rejoin = Task {
      rejoined.fulfill()
      await model.waitForActiveAction()
    }
    await fulfillment(of: [rejoined], timeout: 2)

    XCTAssertEqual(
      model.state,
      .loaded(BrowserTestFixtures.contents(folderID: 42, items: [survivor]))
    )
    let firstDestinationID = await mutations.destinationID(for: 0)
    XCTAssertEqual(firstDestinationID, destination.id)
    await mutations.succeed(request: 0)
    try await mutations.waitForRequestCount(2)
    let secondRequestedID = await mutations.fileID(for: 1)
    let secondDestinationID = await mutations.destinationID(for: 1)
    XCTAssertEqual(secondRequestedID, second.id)
    XCTAssertEqual(secondDestinationID, destination.id)
    await mutations.fail(request: 1, with: PutioRuntimeError.notFound)
    await rejoin.value
    await caller.value
    try await waitForState(model, .loaded(reconciled))

    XCTAssertEqual(model.state, .loaded(reconciled))
    XCTAssertEqual(model.bulkOutcome?.succeeded, [first])
    XCTAssertEqual(model.bulkOutcome?.failures.map(\.item), [second])
    XCTAssertEqual(model.bulkOutcome?.failures.map(\.error), [.notFound])
  }

  func testBulkMoveReconcilesAnAppliedMutationReportedAsFailure() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutations = ControlledBulkMutation()
    addTeardownBlock { await mutations.cancelPending() }
    let moved = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Moved.mkv")
    let survivor = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Survivor.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [moved, survivor])
    let reconciled = BrowserTestFixtures.contents(folderID: 42, items: [survivor])
    let destination = PutioFolderRoute(id: PutioFileID(rawValue: 91), title: "Season 2")
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        moveFile: { fileID, destinationID in
          try await mutations.run(fileID: fileID, destinationID: destinationID)
        }
      ),
      initialContents: original
    )

    let bulk = Task { await model.move([moved], to: destination) }
    try await mutations.waitForRequestCount(1)
    let requestedDestinationID = await mutations.destinationID(for: 0)
    XCTAssertEqual(requestedDestinationID, destination.id)
    await mutations.fail(request: 0, with: PutioRuntimeError.transient)
    await bulk.value

    XCTAssertEqual(model.state, .loaded(original))
    try await loader.waitForRequestCount(1)
    let refreshedFolderID = await loader.folderID(for: 0)
    XCTAssertEqual(refreshedFolderID, PutioFileID(rawValue: 42))
    await loader.succeed(request: 0, with: reconciled)
    try await waitForState(model, .loaded(reconciled))

    guard let outcome = model.bulkOutcome else {
      return XCTFail("expected an aggregate bulk outcome")
    }
    XCTAssertEqual(outcome.succeeded, [])
    XCTAssertEqual(outcome.failures.map(\.item), [moved])
    XCTAssertEqual(outcome.failures.map(\.error), [.transient])
    XCTAssertEqual(outcome.retryableItems(in: reconciled.items), [])
    XCTAssertEqual(model.state, .loaded(reconciled))
  }

  func testBulkDeleteSendsBatchedRequestsAndFailsOnlyTheRejectedBatch() async throws {
    let items = (7...9).map { BrowserTestFixtures.item(id: $0, parentID: 42, name: "\($0).mkv") }
    let original = BrowserTestFixtures.contents(folderID: 42, items: items)
    var batches: [[PutioFileID]] = []
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in XCTFail("bulk delete must not fall back to per-item requests") },
        deleteFiles: { fileIDs, _ in
          batches.append(fileIDs)
          if batches.count == 1 { throw PutioRuntimeError.transient }
          return [:]
        },
        batchSize: 2
      ),
      initialContents: original
    )

    await model.delete(items)

    XCTAssertEqual(batches, [[7, 8], [9]].map { $0.map(PutioFileID.init(rawValue:)) })
    XCTAssertEqual(model.bulkOutcome?.succeeded, [items[2]])
    XCTAssertEqual(model.bulkOutcome?.failures.map(\.item), [items[0], items[1]])
    XCTAssertEqual(model.bulkOutcome?.failures.map(\.error), [.transient, .transient])
    XCTAssertEqual(
      model.bulkOutcome?.retryableItems(in: original.items), [items[0], items[1]],
      "a retry must resend only the failed batch")
  }

  func testBulkMoveMapsPerItemFailuresFromOneRequest() async throws {
    let first = BrowserTestFixtures.item(id: 7, parentID: 42, name: "First.mkv")
    let second = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Second.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [first, second])
    let destination = PutioFolderRoute(id: PutioFileID(rawValue: 91), title: "Season 2")
    var requests: [([PutioFileID], PutioFileID)] = []
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        moveFile: { _, _ in XCTFail("bulk move must not fall back to per-item requests") },
        moveFiles: { fileIDs, parentID in
          requests.append((fileIDs, parentID))
          return [second.id: PutioRuntimeError.notFound]
        }
      ),
      initialContents: original
    )

    await model.move([first, second], to: destination)

    XCTAssertEqual(requests.map(\.0), [[first.id, second.id]])
    XCTAssertEqual(requests.map(\.1), [destination.id])
    XCTAssertEqual(model.bulkOutcome?.succeeded, [first])
    XCTAssertEqual(model.bulkOutcome?.failures.map(\.item), [second])
    XCTAssertEqual(model.bulkOutcome?.failures.map(\.error), [.notFound])
    XCTAssertEqual(model.bulkOutcome?.failures.first?.presentation?.title, "Couldn’t move item")
  }

  func testRateLimitedBatchDefersEveryLaterBatch() async throws {
    let items = (7...9).map { BrowserTestFixtures.item(id: $0, parentID: 42, name: "\($0).mkv") }
    let original = BrowserTestFixtures.contents(folderID: 42, items: items)
    var batchCount = 0
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        deleteFiles: { _, _ in
          batchCount += 1
          throw PutioRuntimeError.rateLimited
        },
        batchSize: 2
      ),
      initialContents: original
    )

    await model.delete(items)

    XCTAssertEqual(batchCount, 1)
    XCTAssertEqual(model.bulkOutcome?.failures.map(\.item), items)
    XCTAssertEqual(
      model.bulkOutcome?.failures.map(\.error), [.rateLimited, .rateLimited, .rateLimited])
    XCTAssertEqual(model.state, .loaded(original))
  }

  func testSharedSelectionsRejectOwnerActionsAfterRefreshAndRetry() async throws {
    let owned = BrowserTestFixtures.item(id: 7)
    let destination = PutioFolderRoute(id: PutioFileID(rawValue: 91), title: "Season 2")
    for root in [false, true] {
      let previous = BrowserTestFixtures.item(id: 8)
      let shared = PutioFileItem(
        id: previous.id, parentID: .root, name: previous.name, kind: root ? .folder : .video,
        sizeBytes: 1, createdAt: .distantPast, updatedAt: .distantPast,
        resumePositionSeconds: 0, isShared: !root, isSharedRoot: root)
      let current = BrowserTestFixtures.contents(items: [owned, shared])
      var requests: [PutioFileID] = []
      let model = PutioFolderModel(
        folderID: .root, load: { _ in current },
        actions: PutioFileActions(
          createFolder: { _, _ in throw PutioRuntimeError.unknown },
          renameFile: { _, _ in throw PutioRuntimeError.unknown },
          deleteFile: { requests.append($0) },
          moveFile: { id, _ in requests.append(id) },
          setWatched: { id, _ in requests.append(id) }
        ),
        initialContents: BrowserTestFixtures.contents(items: [owned, previous])
      )
      await model.refresh()
      await model.delete(previous)
      await model.move(previous, to: destination)
      for items in [[previous], [owned, previous]] {
        await model.move(items, to: destination)
        await model.delete(items)
        await model.setWatched(items, true)
        for action in [
          PutioBulkFileAction.delete(.trash), .move(destination: destination), .setWatched(true),
        ] {
          let outcome = PutioBulkFileOutcome(
            action: action, succeeded: [],
            failures: items.map {
              PutioBulkFileItemFailure(item: $0, error: .transient, presentation: nil)
            })
          let result = await model.prepareBulkRetry(outcome)
          XCTAssertEqual(result, .failed)
          XCTAssertEqual(model.bulkOutcome, outcome)
          model.clearBulkOutcome()
        }
      }
      XCTAssertTrue(requests.isEmpty)
      XCTAssertEqual(model.state, .loaded(current))
    }
  }

  func testBulkActionsRejectEmptyStaleDuplicateAndInvalidMoveSelections() async {
    let folder = BrowserTestFixtures.item(id: 7, parentID: 42, name: "Folder", kind: .folder)
    let file = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Episode.mkv")
    let stale = BrowserTestFixtures.item(id: 99, parentID: 42, name: "Gone.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [folder, file])
    var operationCount = 0
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in operationCount += 1 },
        moveFile: { _, _ in operationCount += 1 }
      ),
      initialContents: original
    )

    await model.delete([])
    await model.delete([stale])
    await model.delete([file, file])
    await model.move([file], to: PutioFolderRoute(id: file.parentID, title: "Current"))
    await model.move([folder, file], to: PutioFolderRoute(id: folder.id, title: folder.name))

    XCTAssertEqual(operationCount, 0)
    XCTAssertEqual(model.state, .loaded(original))
    XCTAssertNil(model.activeBulkAction)
    XCTAssertNil(model.bulkProgress)
    XCTAssertNil(model.bulkOutcome)
  }

  func testBulkMutationKeepsAllMutationsExclusive() async throws {
    let mutations = ControlledBulkMutation()
    addTeardownBlock { await mutations.cancelPending() }
    let first = BrowserTestFixtures.item(id: 7, parentID: 42, name: "First.mkv")
    let second = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Second.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [first, second])
    var renameCount = 0
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in renameCount += 1 },
        deleteFile: { fileID in try await mutations.run(fileID: fileID) }
      ),
      initialContents: original
    )

    let bulk = Task { await model.delete([first, second]) }
    try await mutations.waitForRequestCount(1)
    await model.rename(second, to: "Renamed.mkv")
    await model.delete(second)
    await model.delete([second])

    XCTAssertEqual(renameCount, 0)
    let blockedRequestCount = await mutations.requestCount()
    XCTAssertEqual(blockedRequestCount, 1)
    await mutations.succeed(request: 0)
    try await mutations.waitForRequestCount(2)
    await mutations.succeed(request: 1)
    await bulk.value
  }

  func testBulkRefreshRequestsCoalesceAfterTheEntireOperation() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutations = ControlledBulkMutation()
    addTeardownBlock { await mutations.cancelPending() }
    let first = BrowserTestFixtures.item(id: 7, parentID: 42, name: "First.mkv")
    let second = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Second.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [first, second])
    let stale = BrowserTestFixtures.contents(
      folderID: 42,
      items: [BrowserTestFixtures.item(id: 99, parentID: 42, name: "Stale.mkv")]
    )
    let refreshed = BrowserTestFixtures.contents(folderID: 42, items: [])
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { fileID in try await mutations.run(fileID: fileID) }
      ),
      initialContents: original
    )

    let staleRefresh = Task { await model.refresh() }
    try await loader.waitForRequestCount(1)
    let bulk = Task { await model.delete([first, second]) }
    try await mutations.waitForRequestCount(1)
    await loader.succeed(request: 0, with: stale)
    _ = await staleRefresh.value
    await model.refresh()
    await model.refresh()
    let queuedRequestCount = await loader.requestCount()
    XCTAssertEqual(queuedRequestCount, 1)

    await mutations.succeed(request: 0)
    try await mutations.waitForRequestCount(2)
    let midOperationRequestCount = await loader.requestCount()
    XCTAssertEqual(midOperationRequestCount, 1)
    await mutations.succeed(request: 1)
    await bulk.value
    try await loader.waitForRequestCount(2)
    await loader.succeed(request: 1, with: refreshed)
    try await waitForState(model, .loaded(refreshed))

    XCTAssertEqual(model.state, .loaded(refreshed))
    let finalRequestCount = await loader.requestCount()
    XCTAssertEqual(finalRequestCount, 2)
  }

  func testBulkCompletionRefreshesTheSourceFolder() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutations = ControlledBulkMutation()
    addTeardownBlock { await mutations.cancelPending() }
    let first = BrowserTestFixtures.item(id: 7, parentID: 42, name: "First.mkv")
    let second = BrowserTestFixtures.item(id: 8, parentID: 42, name: "Second.mkv")
    let original = BrowserTestFixtures.contents(folderID: 42, items: [first, second])
    let reconciled = BrowserTestFixtures.contents(
      folderID: 42,
      items: [BrowserTestFixtures.item(id: 9, parentID: 42, name: "Server Added.mkv")]
    )
    let model = PutioFolderModel(
      folderID: PutioFileID(rawValue: 42),
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { fileID in try await mutations.run(fileID: fileID) }
      ),
      initialContents: original
    )

    let bulk = Task { await model.delete([first, second]) }
    try await mutations.waitForRequestCount(1)
    await mutations.succeed(request: 0)
    try await mutations.waitForRequestCount(2)
    await mutations.succeed(request: 1)
    await bulk.value

    try await loader.waitForRequestCount(1)
    let refreshedFolderID = await loader.folderID(for: 0)
    XCTAssertEqual(refreshedFolderID, PutioFileID(rawValue: 42))
    await loader.succeed(request: 0, with: reconciled)
    try await waitForState(model, .loaded(reconciled))

    XCTAssertEqual(model.state, .loaded(reconciled))
    XCTAssertEqual(model.bulkOutcome?.succeeded, [first, second])
    let requestCount = await loader.requestCount()
    XCTAssertEqual(requestCount, 1)
  }

  func testMutationOutlivesACancelledCallerAndSettlesTheServerOutcome() async throws {
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Original.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let renamed = BrowserTestFixtures.contents(items: [item.renamed(to: "Renamed.mkv")])
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in renamed },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await mutation.run() },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: original
    )

    let caller = Task { await model.rename(item, to: "Renamed.mkv") }
    try await mutation.waitUntilStarted()
    caller.cancel()
    XCTAssertEqual(
      model.activeAction,
      .rename(fileID: item.id, oldName: "Original.mkv", newName: "Renamed.mkv")
    )

    await mutation.succeed()
    await model.waitForActiveAction()
    await caller.value

    guard case .loaded(let contents) = model.state else {
      return XCTFail("expected loaded, got \(model.state)")
    }
    XCTAssertEqual(contents.items.first?.name, "Renamed.mkv")
    XCTAssertNil(model.activeAction)
    XCTAssertEqual(
      model.actionOutcome,
      .succeeded(.rename(fileID: item.id, oldName: "Original.mkv", newName: "Renamed.mkv"))
    )
  }

  func testMutationRefetchesARefreshItSuperseded() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Original.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let stale = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 99, name: "Stale.mkv")]
    )
    let refreshed = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 7, name: "Renamed.mkv", sizeBytes: 8_192)]
    )
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await mutation.run() },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: original
    )

    let refresh = Task { await model.refresh() }
    try await loader.waitForRequestCount(1)
    let rename = Task { await model.rename(item, to: "Renamed.mkv") }
    try await mutation.waitUntilStarted()
    await loader.succeed(request: 0, with: stale)
    _ = await refresh.value

    await mutation.succeed()
    await rename.value
    try await loader.waitForRequestCount(2)
    await loader.succeed(request: 1, with: refreshed)
    try await waitForState(model, .loaded(refreshed))

    XCTAssertEqual(model.state, .loaded(refreshed))
    XCTAssertNil(model.activeAction)
  }

  func testQueuedRefreshDoesNotExtendTheMutationCall() async throws {
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Original.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in try await mutation.run() },
        deleteFile: { _ in throw PutioRuntimeError.unknown }
      ),
      initialContents: original
    )

    let rename = Task { await model.rename(item, to: "Renamed.mkv") }
    try await mutation.waitUntilStarted()
    await model.refresh()
    await mutation.succeed()

    // The mutation call returns while the queued refresh is still pending.
    await rename.value
    try await loader.waitForRequestCount(1)
    XCTAssertNil(model.activeAction)
    XCTAssertEqual(
      model.actionOutcome,
      .succeeded(.rename(fileID: item.id, oldName: "Original.mkv", newName: "Renamed.mkv"))
    )
    await loader.succeed(request: 0, with: original)
  }

  func testTransportCancellationRestoresTheExactPriorContents() async throws {
    let mutation = SuspendedFileMutation()
    addTeardownBlock { await mutation.cancelPending() }
    let item = BrowserTestFixtures.item(id: 7, name: "Episode.mkv")
    let original = BrowserTestFixtures.contents(items: [item])
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in try await mutation.run() }
      ),
      initialContents: original
    )

    let task = Task { await model.delete(item) }
    try await mutation.waitUntilStarted()
    await mutation.fail(with: CancellationError())
    await task.value

    XCTAssertEqual(model.state, .loaded(original))
    XCTAssertNil(model.actionOutcome)
    XCTAssertNil(model.activeAction)
  }

  // MARK: Continuation

  func testLoadMoreAppendsThePageAndAdoptsItsCursor() async throws {
    let first = BrowserTestFixtures.item(id: 1)
    let second = BrowserTestFixtures.item(id: 2)
    let initial = BrowserTestFixtures.contents(items: [first], hasMore: true)
    let page = PutioFolderContents(folder: nil, items: [second, first], nextCursor: nil)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in initial },
      continueLoad: { cursor in
        XCTAssertEqual(cursor, "next")
        return try await loader.load(folderID: .root)
      },
      initialContents: initial
    )
    XCTAssertTrue(model.canLoadMore)

    let task = Task { await model.loadMore() }
    try await loader.waitForRequestCount(1)
    XCTAssertTrue(model.isLoadingMore)
    XCTAssertFalse(model.canLoadMore)
    await loader.succeed(request: 0, with: page)
    let appended = await task.value

    XCTAssertTrue(appended)
    XCTAssertFalse(model.isLoadingMore)
    XCTAssertEqual(
      model.state,
      .loaded(BrowserTestFixtures.contents(items: [first, second], hasMore: false))
    )
    XCTAssertFalse(model.canLoadMore)
  }

  /// A refresh after a mutation keeps only the first page, so screens need
  /// to know which rows survive it.
  func testFirstPageIDsFollowFullLoadsAndIgnoreAppendedPages() async {
    let first = BrowserTestFixtures.item(id: 1)
    let second = BrowserTestFixtures.item(id: 2)
    let third = BrowserTestFixtures.item(id: 3)
    var loads = 0
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in
        loads += 1
        return BrowserTestFixtures.contents(
          items: loads == 1 ? [first] : [first, third], hasMore: true)
      },
      continueLoad: { _ in PutioFolderContents(folder: nil, items: [second], nextCursor: nil) }
    )

    await model.loadIfNeeded()
    XCTAssertEqual(model.firstPageIDs, [first.id])
    await model.loadMore()
    XCTAssertEqual(model.firstPageIDs, [first.id], "an appended page is not the first page")
    await model.refresh()
    XCTAssertEqual(model.firstPageIDs, [first.id, third.id])
  }

  func testLoadMoreWithoutAContinuationLoaderIsInert() async {
    let initial = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)], hasMore: true)
    let model = PutioFolderModel(folderID: .root, load: { _ in initial }, initialContents: initial)

    XCTAssertFalse(model.canLoadMore)
    let appended = await model.loadMore()
    XCTAssertFalse(appended)
    XCTAssertEqual(model.state, .loaded(initial))
  }

  func testLoadMoreFailureKeepsRowsAndSurfacesARetryableError() async throws {
    let initial = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)], hasMore: true)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in initial },
      continueLoad: { _ in try await loader.load(folderID: .root) },
      initialContents: initial
    )

    let task = Task { await model.loadMore() }
    try await loader.waitForRequestCount(1)
    await loader.fail(request: 0, with: PutioRuntimeError.transient)
    let appended = await task.value

    XCTAssertFalse(appended)
    XCTAssertEqual(model.state, .loaded(initial))
    XCTAssertEqual(model.loadMoreFailure?.title, "Couldn’t load this")
    XCTAssertTrue(model.canLoadMore)
  }

  func testContinuationCannotStartWhileARefreshIsInFlight() async throws {
    let first = BrowserTestFixtures.item(id: 1)
    let initial = BrowserTestFixtures.contents(items: [first], hasMore: true)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      continueLoad: { _ in
        XCTFail("continuation must wait for the refresh")
        throw PutioRuntimeError.unknown
      },
      initialContents: initial
    )

    let refresh = Task { await model.refresh() }
    try await loader.waitForRequestCount(1)
    XCTAssertFalse(model.canLoadMore)
    let appended = await model.loadMore()
    XCTAssertFalse(appended)
    await loader.succeed(request: 0, with: initial)
    _ = await refresh.value

    XCTAssertTrue(model.canLoadMore)
  }

  func testRefreshSupersedesAnInFlightContinuation() async throws {
    let first = BrowserTestFixtures.item(id: 1)
    let initial = BrowserTestFixtures.contents(items: [first], hasMore: true)
    let refreshed = BrowserTestFixtures.contents(items: [first], hasMore: false)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in refreshed },
      continueLoad: { _ in try await loader.load(folderID: .root) },
      initialContents: initial
    )

    let loadMore = Task { await model.loadMore() }
    try await loader.waitForRequestCount(1)
    let refreshedOK = await model.refresh()
    XCTAssertTrue(refreshedOK)
    XCTAssertFalse(model.isLoadingMore)
    await loader.succeed(
      request: 0,
      with: PutioFolderContents(folder: nil, items: [BrowserTestFixtures.item(id: 9)])
    )
    let appended = await loadMore.value

    XCTAssertFalse(appended)
    XCTAssertEqual(model.state, .loaded(refreshed))
  }

  func testCommittedMutationDropsTheCursorAndReloadsTheFolder() async throws {
    let item = BrowserTestFixtures.item(id: 1)
    let survivor = BrowserTestFixtures.item(id: 2)
    let initial = BrowserTestFixtures.contents(items: [item, survivor], hasMore: true)
    let reloaded = BrowserTestFixtures.contents(items: [survivor], hasMore: true)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      continueLoad: { _ in
        XCTFail("the stale cursor must not be continued")
        throw PutioRuntimeError.unknown
      },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in }
      ),
      initialContents: initial
    )

    await model.delete(item)

    XCTAssertEqual(model.state, .loaded(BrowserTestFixtures.contents(items: [survivor])))
    XCTAssertFalse(model.canLoadMore)
    try await loader.waitForRequestCount(1)
    await loader.succeed(request: 0, with: reloaded)
    try await waitForState(model, .loaded(reloaded))
    XCTAssertTrue(model.canLoadMore)
  }

  func testSupersededContinuationRestartsThroughANewKey() async throws {
    let first = BrowserTestFixtures.item(id: 1)
    let initial = BrowserTestFixtures.contents(items: [first], hasMore: true)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in initial },
      continueLoad: { _ in try await loader.load(folderID: .root) },
      initialContents: initial
    )
    let keyBefore = model.continuationKey

    let loadMore = Task { await model.loadMore() }
    try await loader.waitForRequestCount(1)
    _ = await model.refresh()
    await loader.succeed(request: 0, with: PutioFolderContents(folder: nil, items: []))
    _ = await loadMore.value

    XCTAssertEqual(model.nextCursor, keyBefore.cursor, "the refreshed page kept the cursor")
    XCTAssertNotEqual(model.continuationKey, keyBefore, "the view task must start again")
    XCTAssertTrue(model.canLoadMore)
  }

  func testCancelledContinuationRestartsAfterAnEarlyReappearance() async throws {
    let initial = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)], hasMore: true)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in initial },
      continueLoad: { _ in try await loader.load(folderID: .root) },
      initialContents: initial
    )
    let keyBefore = model.continuationKey

    let cancelled = Task { await model.loadMore() }
    try await loader.waitForRequestCount(1)
    cancelled.cancel()
    // The reappeared row's task runs before the cancelled request unwinds.
    let early = await model.loadMore()
    XCTAssertFalse(early)
    await loader.fail(request: 0, with: CancellationError())
    _ = await cancelled.value

    XCTAssertFalse(model.isLoadingMore)
    XCTAssertNil(model.loadMoreFailure)
    XCTAssertNotEqual(model.continuationKey, keyBefore, "the view task must start again")
    let restarted = Task { await model.loadMore() }
    try await loader.waitForRequestCount(2)
    await loader.succeed(
      request: 1, with: PutioFolderContents(folder: nil, items: [BrowserTestFixtures.item(id: 2)]))
    let appended = await restarted.value
    XCTAssertTrue(appended)
  }

  func testAStaleRefreshSettlingLateDoesNotRekeyTheContinuation() async throws {
    let first = BrowserTestFixtures.item(id: 1)
    let initial = BrowserTestFixtures.contents(items: [first], hasMore: true)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      continueLoad: { _ in try await loader.load(folderID: .root) },
      initialContents: initial
    )

    let staleRefresh = Task { await model.refresh() }
    try await loader.waitForRequestCount(1)
    let currentRefresh = Task { await model.refresh() }
    try await loader.waitForRequestCount(2)
    await loader.succeed(request: 1, with: initial)
    _ = await currentRefresh.value
    let keyAfterCurrent = model.continuationKey

    let loadMore = Task { await model.loadMore() }
    try await loader.waitForRequestCount(3)
    XCTAssertTrue(model.isLoadingMore)
    await loader.succeed(request: 0, with: initial)
    _ = await staleRefresh.value

    XCTAssertEqual(model.continuationKey, keyAfterCurrent, "a stale load must not rekey")
    XCTAssertTrue(model.isLoadingMore, "the valid continuation keeps running")
    await loader.succeed(
      request: 2, with: PutioFolderContents(folder: nil, items: [BrowserTestFixtures.item(id: 2)]))
    let appended = await loadMore.value
    XCTAssertTrue(appended)
  }

  // MARK: Sort

  func testSetSortPersistsThenReloadsAndReportsTheAction() async throws {
    let small = BrowserTestFixtures.item(id: 1, sizeBytes: 100)
    let large = BrowserTestFixtures.item(id: 2, sizeBytes: 300)
    let medium = BrowserTestFixtures.item(id: 3, sizeBytes: 200)
    let original = BrowserTestFixtures.contents(
      items: [small, large, medium], sort: .nameAscending)
    let sorted = BrowserTestFixtures.contents(items: [large, medium, small], sort: .sizeDescending)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let sortRequests = ControlledBulkMutation()
    addTeardownBlock { await sortRequests.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        setSort: { folderID, sort in
          XCTAssertEqual(sort, .sizeDescending)
          try await sortRequests.run(fileID: folderID)
        }
      ),
      initialContents: original
    )
    XCTAssertEqual(model.sort, .nameAscending)

    let task = Task { await model.setSort(.sizeDescending) }
    try await sortRequests.waitForRequestCount(1)
    XCTAssertEqual(model.activeAction, .sort(folderID: .root, sort: .sizeDescending))
    XCTAssertFalse(model.canStartAction)
    XCTAssertTrue(model.isUpdatingSortOrder)
    await sortRequests.succeed(request: 0)
    try await loader.waitForRequestCount(1)
    XCTAssertNil(model.activeAction)
    XCTAssertEqual(model.sort, .sizeDescending)
    XCTAssertTrue(model.isUpdatingSortOrder, "the old rows showed before the new order arrived")
    await loader.succeed(request: 0, with: sorted)
    await task.value

    XCTAssertFalse(model.isUpdatingSortOrder)
    XCTAssertEqual(model.state, .loaded(sorted))
    XCTAssertEqual(
      model.actionOutcome, .succeeded(.sort(folderID: .root, sort: .sizeDescending)))
    XCTAssertNil(model.refreshFailure)
  }

  func testCommittedSortSurvivesAFailedReloadAsARefreshFailure() async throws {
    let item = BrowserTestFixtures.item(id: 1)
    let original = BrowserTestFixtures.contents(items: [item], sort: .nameAscending)
    let loader = ControlledFolderLoader()
    addTeardownBlock { await loader.cancelPending() }
    let model = PutioFolderModel(
      folderID: .root,
      load: { folderID in try await loader.load(folderID: folderID) },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        setSort: { _, _ in }
      ),
      initialContents: original
    )

    let task = Task { await model.setSort(.sizeDescending) }
    try await loader.waitForRequestCount(1)
    await loader.fail(request: 0, with: PutioRuntimeError.transient)
    await task.value

    XCTAssertEqual(
      model.actionOutcome, .succeeded(.sort(folderID: .root, sort: .sizeDescending)))
    XCTAssertEqual(model.sort, .sizeDescending)
    XCTAssertEqual(
      model.state, .loaded(BrowserTestFixtures.contents(items: [item], sort: .sizeDescending)))
    XCTAssertEqual(model.refreshFailure?.title, "Couldn’t load this")
  }

  func testSetSortToTheCurrentValueIsANoOp() async {
    let original = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)], sort: .dateAddedDescending)
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in original },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        setSort: { _, _ in XCTFail("no request expected") }
      ),
      initialContents: original
    )

    await model.setSort(.dateAddedDescending)

    XCTAssertNil(model.activeAction)
    XCTAssertNil(model.actionOutcome)
  }

  func testSetSortFailureKeepsTheCurrentOrder() async {
    let original = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1)], sort: .nameAscending)
    let model = PutioFolderModel(
      folderID: .root,
      load: { _ in
        XCTFail("a failed sort must not reload")
        return original
      },
      actions: PutioFileActions(
        createFolder: { _, _ in throw PutioRuntimeError.unknown },
        renameFile: { _, _ in throw PutioRuntimeError.unknown },
        deleteFile: { _ in throw PutioRuntimeError.unknown },
        setSort: { _, _ in throw PutioRuntimeError.transient }
      ),
      initialContents: original
    )

    await model.setSort(.typeAscending)

    XCTAssertFalse(model.isUpdatingSortOrder)
    XCTAssertEqual(model.state, .loaded(original))
    XCTAssertEqual(model.sort, .nameAscending)
    guard case .failed(let action, let failure) = model.actionOutcome else {
      return XCTFail("expected a failed sort outcome")
    }
    XCTAssertEqual(action, .sort(folderID: .root, sort: .typeAscending))
    XCTAssertEqual(failure.title, "Couldn’t change sorting")
  }
}

@MainActor
private final class TrashRecorder {
  var restores: [[PutioFileID]] = []
  var refuseRestore = false
  var permanent: [PutioFileID] = []
}
