import Foundation
import XCTest

@testable import PutioDomain

@MainActor
private final class SuspendedTrashRefresh {
  private let initialPage: PutioTrashPage
  private var continuation: CheckedContinuation<PutioTrashPage, any Error>?
  private(set) var requestCount = 0

  init(initialPage: PutioTrashPage) {
    self.initialPage = initialPage
  }

  func load(cursor _: String?) async throws -> PutioTrashPage {
    requestCount += 1
    if requestCount == 1 { return initialPage }
    return try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func resume(with page: PutioTrashPage) {
    continuation?.resume(returning: page)
    continuation = nil
  }

  func fail(with error: any Error) {
    continuation?.resume(throwing: error)
    continuation = nil
  }
}

@MainActor
private final class SuspendedStorageRefresh {
  private var continuation: CheckedContinuation<Bool, Never>?
  private(set) var requestCount = 0
  private(set) var isStale = false

  func markStale() { isStale = true }

  func refresh() async -> Bool {
    requestCount += 1
    let refreshed = await withCheckedContinuation { continuation = $0 }
    if refreshed { isStale = false }
    return refreshed
  }

  func resume(with refreshed: Bool) {
    continuation?.resume(returning: refreshed)
    continuation = nil
  }
}

@MainActor
private final class ControlledTrashLoader {
  private var pending: [Int: CheckedContinuation<PutioTrashPage, any Error>] = [:]
  private(set) var requestCount = 0
  var honorsCancellation = false

  func load(cursor _: String?) async throws -> PutioTrashPage {
    let request = requestCount
    requestCount += 1
    guard honorsCancellation else {
      return try await withCheckedThrowingContinuation { pending[request] = $0 }
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { pending[request] = $0 }
    } onCancel: {
      Task { @MainActor in self.fail(request: request, with: CancellationError()) }
    }
  }

  func succeed(request: Int, with page: PutioTrashPage) {
    pending.removeValue(forKey: request)?.resume(returning: page)
  }

  func fail(request: Int, with error: any Error) {
    pending.removeValue(forKey: request)?.resume(throwing: error)
  }
}

@MainActor
private final class GatedTrashDelete {
  private var continuation: CheckedContinuation<PutioTrashMutationResult, any Error>?
  private(set) var requestCount = 0

  func permanentlyDelete(fileID _: PutioFileID) async throws -> PutioTrashMutationResult {
    requestCount += 1
    return try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func resume(with result: PutioTrashMutationResult) {
    continuation?.resume(returning: result)
    continuation = nil
  }

  func fail(with error: any Error) {
    continuation?.resume(throwing: error)
    continuation = nil
  }
}

@MainActor
private final class GatedTrashRestore {
  private var continuation: CheckedContinuation<PutioTrashRestoreResult, any Error>?
  private(set) var requestCount = 0

  func restore(fileID _: PutioFileID) async throws -> PutioTrashRestoreResult {
    requestCount += 1
    return try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func resume(with result: PutioTrashRestoreResult) {
    continuation?.resume(returning: result)
    continuation = nil
  }

  func fail(with error: any Error) {
    continuation?.resume(throwing: error)
    continuation = nil
  }
}

extension PutioTrashMutationResult {
  fileprivate static let refreshed = PutioTrashMutationResult(storageRefreshed: true)
  fileprivate static let storageStale = PutioTrashMutationResult(storageRefreshed: false)
}

@MainActor
private final class TrashActionsStub {
  var pages: [Result<PutioTrashPage, PutioRuntimeError>]
  var restoreResults: [Result<PutioTrashRestoreResult, PutioRuntimeError>]
  var deleteResults: [Result<PutioTrashMutationResult, PutioRuntimeError>]
  var emptyResults: [Result<PutioTrashMutationResult, PutioRuntimeError>]
  var storageRefreshResults: [Bool]
  private(set) var isStorageStale = false
  private(set) var loadedCursors: [String?] = []
  private(set) var restoredIDs: [PutioFileID] = []
  private(set) var deletedIDs: [PutioFileID] = []
  private(set) var restoredBatches: [[PutioFileID]] = []
  private(set) var deletedBatches: [[PutioFileID]] = []
  private(set) var restoreAllRequests: [(cursor: String?, fileIDs: [PutioFileID])] = []
  var batchFailure: PutioRuntimeError?
  /// When set, only this 1-based batch request fails with `batchFailure`.
  var failingBatch: Int?
  var refusals: [PutioFileID: any Error] = [:]
  private(set) var emptyRequests = 0
  private(set) var storageRefreshRequests = 0
  private(set) var reportedSizes: [Int64] = []

  init(
    pages: [Result<PutioTrashPage, PutioRuntimeError>],
    restoreResults: [Result<PutioTrashRestoreResult, PutioRuntimeError>] = [],
    deleteResults: [Result<PutioTrashMutationResult, PutioRuntimeError>] = [],
    emptyResults: [Result<PutioTrashMutationResult, PutioRuntimeError>] = [],
    storageRefreshResults: [Bool] = []
  ) {
    self.pages = pages
    self.restoreResults = restoreResults
    self.deleteResults = deleteResults
    self.emptyResults = emptyResults
    self.storageRefreshResults = storageRefreshResults
  }

  func load(cursor: String?) async throws -> PutioTrashPage {
    loadedCursors.append(cursor)
    guard !pages.isEmpty else { throw PutioRuntimeError.unknown }
    return try pages.removeFirst().get()
  }

  func restore(fileID: PutioFileID) async throws -> PutioTrashRestoreResult {
    restoredIDs.append(fileID)
    guard !restoreResults.isEmpty else { throw PutioRuntimeError.unknown }
    return try restoreResults.removeFirst().get()
  }

  func permanentlyDelete(fileID: PutioFileID) async throws -> PutioTrashMutationResult {
    deletedIDs.append(fileID)
    guard !deleteResults.isEmpty else { throw PutioRuntimeError.unknown }
    return record(try deleteResults.removeFirst().get())
  }

  func restoreItems(fileIDs: [PutioFileID]) async throws {
    restoredBatches.append(fileIDs)
    if let refusal = fileIDs.lazy.compactMap({ self.refusals[$0] }).first { throw refusal }
    if let batchFailure, failingBatch.map({ $0 == restoredBatches.count }) ?? true {
      throw batchFailure
    }
  }

  func permanentlyDeleteItems(fileIDs: [PutioFileID]) async throws -> PutioTrashMutationResult {
    deletedBatches.append(fileIDs)
    if let refusal = fileIDs.lazy.compactMap({ self.refusals[$0] }).first { throw refusal }
    if let batchFailure, failingBatch.map({ $0 == deletedBatches.count }) ?? true {
      throw batchFailure
    }
    return record(.refreshed)
  }

  func restoreAll(cursor: String?, fileIDs: [PutioFileID]) async throws {
    restoreAllRequests.append((cursor, fileIDs))
    if let batchFailure { throw batchFailure }
  }

  func empty() async throws -> PutioTrashMutationResult {
    emptyRequests += 1
    guard !emptyResults.isEmpty else { throw PutioRuntimeError.unknown }
    return record(try emptyResults.removeFirst().get())
  }

  func reportSize(_ bytes: Int64) {
    reportedSizes.append(bytes)
  }

  func refreshStorage() async -> Bool {
    storageRefreshRequests += 1
    let refreshed = storageRefreshResults.isEmpty ? true : storageRefreshResults.removeFirst()
    if refreshed { isStorageStale = false }
    return refreshed
  }

  // Mirrors PutioSessionStore: a committed mutation marks storage stale until
  // any later refresh succeeds.
  private func record(_ result: PutioTrashMutationResult) -> PutioTrashMutationResult {
    isStorageStale = !result.storageRefreshed
    return result
  }
}

@MainActor
final class TrashManagementTests: XCTestCase {
  func testInitialLoadAndContinuationDeduplicateItems() async {
    let first = trashItem(id: 91, name: "First.mkv")
    let second = trashItem(id: 92, name: "Second.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [first], cursor: "next", totalCount: 2)),
        .success(page(items: [first, second], totalCount: 2)),
      ]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.loadMore()

    XCTAssertEqual(model.page?.items, [first, second])
    XCTAssertNil(model.page?.nextCursor)
    XCTAssertEqual(stub.loadedCursors, [nil, "next"])
  }

  func testTheTrashSizeComesFromTheFirstPageAfterMoreLoads() async {
    let first = trashItem(id: 91, name: "First.mkv")
    let second = trashItem(id: 92, name: "Second.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [first], cursor: "next", totalCount: 2, sizeBytes: 4_096)),
        .success(page(items: [second], sizeBytes: 0)),
      ]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.loadMore()

    XCTAssertEqual(model.page?.items, [first, second])
    XCTAssertEqual(model.page?.sizeBytes, 4_096)
  }

  func testRestoreRemovesTrashItemAndReturnsAuthoritativeDestination() async {
    let trashedItem = trashItem(id: 91, name: "Restored.mkv", parentID: 5)
    var destinations: [PutioFileID?] = []
    let stub = TrashActionsStub(
      pages: [.success(page(items: [trashedItem], totalCount: 1))],
      restoreResults: [.success(.restored(destinationID: PutioFileID(rawValue: 7)))]
    )
    let model = model(stub) { destinations.append($0) }

    await model.loadIfNeeded()
    await model.restore(trashedItem)

    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(stub.restoredIDs, [trashedItem.id])
    XCTAssertEqual(destinations, [PutioFileID(rawValue: 7)])
    XCTAssertEqual(model.mutationOutcome, .restored(trashedItem))
  }

  func testSelectedRowsRestoreInOneRequestAndLeaveTheRest() async {
    let first = trashItem(id: 91, name: "First.mkv")
    let kept = trashItem(id: 92, name: "Kept.mkv")
    let third = trashItem(id: 93, name: "Third.mkv")
    var destinations: [PutioFileID?] = []
    let stub = TrashActionsStub(pages: [.success(page(items: [first, kept, third]))])
    let model = model(stub) { destinations.append($0) }

    await model.loadIfNeeded()
    await model.restore([first, third])

    XCTAssertEqual(stub.restoredBatches, [[first.id, third.id]])
    XCTAssertEqual(stub.restoredIDs, [], "a selection must not restore row by row")
    XCTAssertEqual(model.page?.items, [kept])
    XCTAssertEqual(destinations, [nil])
    XCTAssertEqual(model.mutationOutcome, .restoredItems([first, third]))
  }

  func testSelectedRowsDeletePermanentlyInOneRequest() async {
    let first = trashItem(id: 91, name: "First.mkv")
    let second = trashItem(id: 92, name: "Second.mkv")
    let stub = TrashActionsStub(pages: [.success(page(items: [first, second]))])
    let model = model(stub)

    await model.loadIfNeeded()
    stub.batchFailure = .transient
    await model.permanentlyDelete([first, second])

    XCTAssertEqual(model.page?.items, [first, second], "a failed batch keeps every row")
    guard case .failed(.permanentlyDeleteItems([first, second]), _) = model.mutationOutcome else {
      return XCTFail("expected a batch deletion failure")
    }

    stub.batchFailure = nil
    await model.permanentlyDelete([first, second])

    XCTAssertEqual(stub.deletedBatches, [[first.id, second.id], [first.id, second.id]])
    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(model.mutationOutcome, .permanentlyDeletedItems([first, second]))
  }

  func testSelectedRowsGoOutInBatchesAndOnlyUnsentRowsStayForRetry() async {
    let items = (91...95).map { trashItem(id: $0, name: "\($0).mkv") }
    let ids = items.map(\.id)
    let stub = TrashActionsStub(pages: [.success(page(items: items))])
    let model = model(stub, batchSize: 2)

    await model.loadIfNeeded()
    stub.batchFailure = .transient
    stub.failingBatch = 2
    await model.restore(items)

    XCTAssertEqual(stub.restoredBatches, [Array(ids[0..<2]), Array(ids[2..<4])])
    XCTAssertEqual(model.page?.items, Array(items[2...]), "only the committed batch leaves")
    guard case .failed(.restoreItems(let failed), _) = model.mutationOutcome else {
      return XCTFail("expected a batch restore failure")
    }
    XCTAssertEqual(failed, Array(items[2...]), "the retry covers only rows still in Trash")

    stub.batchFailure = nil
    await model.permanentlyDelete(failed)

    XCTAssertEqual(stub.deletedBatches, [Array(ids[2..<4]), [ids[4]]])
    XCTAssertEqual(model.page?.items, [])
  }

  func testARefusedRowGoesOutAloneAndOnlyItStays() async {
    let items = [91, 92, 93].map { trashItem(id: $0, name: "\($0).mkv", sizeBytes: Int64($0)) }
    let ids = items.map(\.id)
    let stub = TrashActionsStub(pages: [.success(page(items: items, totalCount: 3))])
    let model = model(stub)

    await model.loadIfNeeded()
    stub.refusals = [ids[2]: PutioRuntimeError.unknown]
    await model.restore(items)

    XCTAssertEqual(stub.restoredBatches, [ids, [ids[0]], [ids[1]], [ids[2]]])
    XCTAssertEqual(model.page?.items, [items[2]])
    XCTAssertEqual(model.page?.sizeBytes, 93)
    XCTAssertEqual(model.page?.totalCount, 1)
    guard case .failed(.restoreItems(let failed), let failure) = model.mutationOutcome else {
      return XCTFail("expected a partial restore failure")
    }
    XCTAssertEqual(failed, [items[2]])
    XCTAssertFalse(failure.isStillMovingToTrash)

    stub.refusals = [:]
    await model.restore(failed)

    XCTAssertEqual(stub.restoredBatches.last, [ids[2]])
    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(model.mutationOutcome, .restoredItems([items[2]]))
  }

  func testARefusedDeleteKeepsOnlyTheRefusedRowAndDropsOneAlreadyGone() async {
    let items = [91, 92, 93].map { trashItem(id: $0, name: "\($0).mkv") }
    let ids = items.map(\.id)
    let stub = TrashActionsStub(pages: [.success(page(items: items))])
    let model = model(stub)

    await model.loadIfNeeded()
    stub.refusals = [ids[0]: PutioRuntimeError.unknown, ids[2]: PutioRuntimeError.notFound]
    await model.permanentlyDelete(items)

    XCTAssertEqual(stub.deletedBatches, [ids, [ids[0]], [ids[1]], [ids[2]]])
    XCTAssertEqual(model.page?.items, [items[0]])
    guard case .failed(.permanentlyDeleteItems([items[0]]), _) = model.mutationOutcome else {
      return XCTFail("expected only the refused row to fail")
    }
  }

  func testATransientFailureWhileSendingRowsAloneStopsTheRun() async {
    let items = [91, 92, 93].map { trashItem(id: $0, name: "\($0).mkv") }
    let ids = items.map(\.id)
    let stub = TrashActionsStub(pages: [.success(page(items: items))])
    let model = model(stub)

    await model.loadIfNeeded()
    stub.refusals = [ids[0]: PutioRuntimeError.unknown, ids[1]: PutioRuntimeError.transient]
    await model.restore(items)

    XCTAssertEqual(stub.restoredBatches, [ids, [ids[0]], [ids[1]]])
    XCTAssertEqual(model.page?.items, items)
    guard case .failed(.restoreItems(let failed), _) = model.mutationOutcome else {
      return XCTFail("expected the run to stop")
    }
    XCTAssertEqual(Set(failed), Set(items))
  }

  func testARowStillMovingToTrashNamesTheSelectedRestoreFailure() async {
    let items = [91, 92].map { trashItem(id: $0, name: "\($0).mkv") }
    let stub = TrashActionsStub(pages: [.success(page(items: items))])
    let model = model(stub)

    await model.loadIfNeeded()
    stub.refusals = [items[1].id: PutioTrashStillMoving()]
    await model.restore(items)

    XCTAssertEqual(model.page?.items, [items[1]])
    guard case .failed(.restoreItems([items[1]]), let failure) = model.mutationOutcome else {
      return XCTFail("expected the still-moving row to fail")
    }
    XCTAssertTrue(failure.isStillMovingToTrash)
  }

  func testAFailedPageKeepsRowsAndTryAgainSendsTheSameCursor() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let stub = TrashActionsStub(pages: [
      .success(page(items: [a, b], cursor: "c2", totalCount: 3)),
      .failure(.transient),
      .success(page(items: [c], totalCount: 3)),
    ])
    let model = model(stub)

    await model.loadIfNeeded()
    await model.loadMore()

    XCTAssertNotNil(model.paginationFailure)
    XCTAssertEqual(model.page?.items, [a, b])
    XCTAssertEqual(model.page?.nextCursor, "c2")

    await model.loadMore()

    XCTAssertEqual(stub.loadedCursors, [nil, "c2", "c2"])
    XCTAssertNil(model.paginationFailure)
    XCTAssertEqual(model.page?.items, [a, b, c])
    XCTAssertNil(model.page?.nextCursor)
  }

  func testRefreshClearsAPageFailureAndStartsFromTheFirstPage() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let refreshed = page(items: [a, b], cursor: "c3", totalCount: 3)
    let stub = TrashActionsStub(pages: [
      .success(page(items: [a], cursor: "c2", totalCount: 3)),
      .failure(.transient),
      .success(refreshed),
    ])
    let model = model(stub)

    await model.loadIfNeeded()
    await model.loadMore()
    XCTAssertNotNil(model.paginationFailure)

    await model.refresh()

    XCTAssertEqual(stub.loadedCursors, [nil, "c2", nil])
    XCTAssertNil(model.paginationFailure)
    XCTAssertEqual(model.page, refreshed)
  }

  func testRowsStayMutableWhileAPageLoads() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let loader = ControlledTrashLoader()
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in .restored(destinationID: PutioFileID(rawValue: 7)) },
        permanentlyDelete: { _ in throw PutioRuntimeError.unknown },
        empty: { .refreshed }
      )
    )

    let firstLoad = Task { await model.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: page(items: [a, b], cursor: "c2", totalCount: 3))
    await firstLoad.value

    let more = Task { await model.loadMore() }
    await waitUntil("the continuation request") { loader.requestCount == 2 }
    XCTAssertTrue(model.canMutate, "loaded rows stay usable while a page loads")

    let restore = Task { await model.restore(a) }
    await waitUntil("the post-restore first page") { loader.requestCount == 3 }
    loader.succeed(request: 2, with: page(items: [b], cursor: "c3", totalCount: 2))
    await restore.value
    XCTAssertEqual(model.mutationOutcome, .restored(a))
    XCTAssertEqual(model.page?.items, [b])

    loader.succeed(request: 1, with: page(items: [a, c], totalCount: 3))
    await waitUntil("the repair from the first page") { loader.requestCount == 4 }
    loader.succeed(request: 3, with: page(items: [b, c], totalCount: 2))
    await more.value

    XCTAssertEqual(model.page?.items, [b, c], "the stale continuation must not resurrect A")
    XCTAssertNil(model.page?.nextCursor)
  }

  func testACallerThatGoesAwayDoesNotCancelThePage() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let loader = ControlledTrashLoader()
    loader.honorsCancellation = true
    let model = heldModel(loader, reconciliation: PutioTrashReconciliation())
    await loadFirstPage(model, loader, page(items: [a], cursor: "c2", totalCount: 2))
    let epoch = model.pageRequestEpoch

    let scrolledAway = Task { await model.loadMore() }
    await waitUntil("the continuation request") { loader.requestCount == 2 }
    scrolledAway.cancel()
    for _ in 0..<10 { await Task.yield() }
    loader.succeed(request: 1, with: page(items: [b], totalCount: 2))
    await scrolledAway.value

    XCTAssertEqual(model.page?.items, [a, b])
    XCTAssertEqual(model.pageRequestEpoch, epoch)
  }

  func testLeavingTheScreenCancelsThePageAndChangesTheRequestEpoch() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let loader = ControlledTrashLoader()
    loader.honorsCancellation = true
    let model = heldModel(loader, reconciliation: PutioTrashReconciliation())
    await loadFirstPage(model, loader, page(items: [a], cursor: "c2", totalCount: 2))
    let epoch = model.pageRequestEpoch

    let more = Task { await model.loadMore() }
    await waitUntil("the continuation request") { loader.requestCount == 2 }
    model.abandonListing()
    await waitUntil("the cancelled page") { model.pageRequestEpoch != epoch }
    more.cancel()
    await more.value

    XCTAssertNil(model.paginationFailure)
    XCTAssertEqual(model.page?.nextCursor, "c2")
  }

  func testACancellationNobodyAskedForIsAPageFailure() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let loader = ControlledTrashLoader()
    let model = heldModel(loader, reconciliation: PutioTrashReconciliation())
    await loadFirstPage(model, loader, page(items: [a], cursor: "c2", totalCount: 2))
    let epoch = model.pageRequestEpoch

    let more = Task { await model.loadMore() }
    await waitUntil("the continuation request") { loader.requestCount == 2 }
    loader.fail(request: 1, with: CancellationError())
    await more.value

    XCTAssertEqual(model.pageRequestEpoch, epoch, "the footer must not ask again")
    XCTAssertNotNil(model.paginationFailure)
    XCTAssertEqual(model.page?.nextCursor, "c2")
  }

  func testRefreshSupersedesAPageInFlight() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let loader = ControlledTrashLoader()
    loader.honorsCancellation = true
    let model = heldModel(loader, reconciliation: PutioTrashReconciliation())
    await loadFirstPage(model, loader, page(items: [a], cursor: "c2", totalCount: 2))

    let more = Task { await model.loadMore() }
    await waitUntil("the continuation request") { loader.requestCount == 2 }
    let refresh = Task { await model.refresh() }
    await waitUntil("the refreshed first page") { loader.requestCount == 3 }
    loader.succeed(request: 2, with: page(items: [a, b], cursor: "c3", totalCount: 3))
    await refresh.value
    more.cancel()
    await more.value

    XCTAssertEqual(model.page?.items, [a, b])
    XCTAssertEqual(model.page?.nextCursor, "c3")
    XCTAssertNil(model.paginationFailure)
  }

  private func loadFirstPage(
    _ model: PutioTrashModel, _ loader: ControlledTrashLoader, _ first: PutioTrashPage
  ) async {
    let firstLoad = Task { await model.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: first)
    await firstLoad.value
  }

  func testRestoreAllCoversPagesNeverLoaded() async {
    let loaded = trashItem(id: 91, name: "Loaded.mkv")
    var destinations: [PutioFileID?] = []
    let stub = TrashActionsStub(
      pages: [.success(page(items: [loaded], cursor: "next", totalCount: 5))])
    let model = model(stub) { destinations.append($0) }

    await model.loadIfNeeded()
    await model.restoreAll()

    XCTAssertEqual(stub.restoreAllRequests.map(\.cursor), ["next"])
    XCTAssertEqual(stub.restoredBatches, [], "restoring only the loaded rows misses later pages")
    XCTAssertFalse(model.hasContents)
    XCTAssertEqual(destinations, [nil])
    XCTAssertEqual(model.mutationOutcome, .restoredAll)
  }

  func testRestoreAllOfACompleteListingSendsEveryLoadedRow() async {
    let first = trashItem(id: 91, name: "First.mkv")
    let second = trashItem(id: 92, name: "Second.mkv")
    let stub = TrashActionsStub(pages: [.success(page(items: [first, second], totalCount: 2))])
    let model = model(stub)

    await model.loadIfNeeded()
    stub.batchFailure = .rateLimited
    await model.restoreAll()
    XCTAssertEqual(model.page?.items, [first, second], "a failed restore keeps every row")
    guard case .failed(.restoreAll, _) = model.mutationOutcome else {
      return XCTFail("expected a restore-all failure")
    }

    stub.batchFailure = nil
    await model.restoreAll()

    XCTAssertEqual(stub.restoreAllRequests.last?.cursor, .some(nil))
    XCTAssertEqual(stub.restoreAllRequests.last?.fileIDs, [first.id, second.id])
    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(model.mutationOutcome, .restoredAll)
  }

  func testRestoreWithUnknownDestinationStillRemovesItemAndRequestsGlobalRefresh() async {
    let item = trashItem(id: 91, name: "Restored.mkv")
    var destinations: [PutioFileID?] = []
    let stub = TrashActionsStub(
      pages: [.success(page(items: [item], totalCount: 1))],
      restoreResults: [.success(.restoredDestinationUnknown)]
    )
    let model = model(stub) { destinations.append($0) }

    await model.loadIfNeeded()
    await model.restore(item)

    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(destinations, [nil])
    XCTAssertEqual(model.mutationOutcome, .restored(item))
  }

  func testRestoreFailurePreservesItemAndDoesNotRequestBrowserRefresh() async {
    let item = trashItem(id: 91, name: "Keep.mkv")
    var destinations: [PutioFileID?] = []
    let stub = TrashActionsStub(
      pages: [.success(page(items: [item], totalCount: 1))],
      restoreResults: [.failure(.transient)]
    )
    let model = model(stub) { destinations.append($0) }

    await model.loadIfNeeded()
    await model.restore(item)

    XCTAssertEqual(model.page?.items, [item])
    XCTAssertTrue(destinations.isEmpty)
    guard case .failed(.restore(let failedItem), _) = model.mutationOutcome else {
      return XCTFail("expected restore failure")
    }
    XCTAssertEqual(failedItem, item)
  }

  func testPermanentDeleteFailurePreservesItemAndCanBeRetried() async {
    let item = trashItem(id: 91, name: "Keep.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [item], totalCount: 1))],
      deleteResults: [.failure(.transient), .success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(item)

    XCTAssertEqual(model.page?.items, [item])
    guard case .failed(.permanentlyDelete(let failedItem), let failure) = model.mutationOutcome
    else { return XCTFail("expected permanent-delete failure") }
    XCTAssertEqual(failedItem, item)
    XCTAssertEqual(failure.title, "Could not permanently delete item")

    await model.permanentlyDelete(item)

    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(stub.deletedIDs, [item.id, item.id])
    XCTAssertEqual(model.mutationOutcome, .permanentlyDeleted(item))
  }

  func testAPermanentDeleteDropsTheTrashSizeByTheItemsSize() async {
    let deleted = trashItem(id: 91, name: "The Glass Orchard.mkv", sizeBytes: 8_700_000_000)
    let other = trashItem(id: 92, name: "notes.txt", kind: .text, sizeBytes: 2_000)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [deleted, other], totalCount: 2, sizeBytes: 8_700_002_000))],
      deleteResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(deleted)

    XCTAssertEqual(model.page?.items, [other])
    XCTAssertEqual(model.page?.sizeBytes, 2_000)
    XCTAssertEqual(model.mutationOutcome, .permanentlyDeleted(deleted))
  }

  func testTheReportedTrashSizeFollowsEveryRestoreDeleteAndEmpty() async {
    let gib: Int64 = 1_073_741_824
    let restored = trashItem(id: 91, name: "Deleted Scenes", kind: .folder, sizeBytes: gib)
    let deleted = trashItem(id: 92, name: "Old Drafts", kind: .folder, sizeBytes: gib)
    let emptied = trashItem(id: 93, name: "Rough Cuts", kind: .folder, sizeBytes: gib)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [restored, deleted, emptied], totalCount: 3))],
      restoreResults: [.success(.restoredDestinationUnknown)],
      deleteResults: [.success(.refreshed)],
      emptyResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    XCTAssertEqual(stub.reportedSizes.last, 3 * gib)
    await model.restore(restored)
    XCTAssertEqual(stub.reportedSizes.last, 2 * gib)
    await model.permanentlyDelete(deleted)
    XCTAssertEqual(stub.reportedSizes.last, gib)
    await model.empty()
    XCTAssertEqual(stub.reportedSizes.last, 0)
  }

  func testRestoringAllOfAPagedTrashReportsAnEmptyTrash() async {
    let loaded = trashItem(id: 91, name: "Loaded.mkv", sizeBytes: 2_048)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [loaded], cursor: "next", totalCount: 5, sizeBytes: 9_000))])
    let model = model(stub)

    await model.loadIfNeeded()
    XCTAssertEqual(stub.reportedSizes.last, 9_000)
    await model.restoreAll()

    XCTAssertEqual(stub.reportedSizes.last, 0)
  }

  func testARestoreInFlightReportsTheShownSizeAndAFailureReportsTheRowBack() async {
    let fixture = await gatedRestoreModel()
    let rows = fixture.rows
    let gate = fixture.gate
    let stub = fixture.stub
    let model = fixture.model
    XCTAssertEqual(stub.reportedSizes.last, 6_144)

    let restore = Task { await model.restore(rows[1]) }
    await waitUntil("the restore request") { gate.requestCount == 1 }

    XCTAssertEqual(model.shownPage?.items, [rows[0], rows[2]])
    XCTAssertEqual(model.shownPage?.totalCount, 2)
    XCTAssertEqual(model.shownPage?.sizeBytes, 4_096)
    XCTAssertEqual(stub.reportedSizes.last, 4_096)

    gate.fail(with: PutioRuntimeError.transient)
    await restore.value

    XCTAssertEqual(model.shownPage?.items, rows)
    XCTAssertEqual(stub.reportedSizes.last, 6_144)
  }

  func testRefreshSerializesMutationAndCannotResurrectRemovedRows() async {
    let item = trashItem(id: 91, name: "Keep.pdf", kind: .pdf)
    let refreshedItem = trashItem(id: 92, name: "Refreshed.pdf", kind: .pdf)
    let initialPage = page(items: [item], totalCount: 1)
    let refreshedPage = page(items: [refreshedItem], totalCount: 1)
    let loader = SuspendedTrashRefresh(initialPage: initialPage)
    var deletedIDs: [PutioFileID] = []
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: {
          deletedIDs.append($0)
          return .refreshed
        },
        empty: { .refreshed }
      )
    )

    await model.loadIfNeeded()
    let refresh = Task { await model.refresh() }
    await waitUntil("the suspended refresh started") { loader.requestCount >= 2 }

    XCTAssertTrue(model.isRefreshing)
    XCTAssertFalse(model.canMutate)
    await model.permanentlyDelete(item)
    XCTAssertTrue(deletedIDs.isEmpty)
    XCTAssertEqual(model.page, initialPage)

    loader.resume(with: refreshedPage)
    await refresh.value

    XCTAssertFalse(model.isRefreshing)
    XCTAssertEqual(model.page, refreshedPage)
  }

  func testRefreshFailureRetainsLoadedPageAndRetryClearsFailure() async {
    for items in [[], [trashItem(id: 91, name: "Keep.pdf", kind: .pdf)]] {
      let original = page(
        items: items, cursor: items.isEmpty ? nil : "next", totalCount: items.isEmpty ? 0 : 2)
      let replacement = page(items: [trashItem(id: 92, name: "New.pdf")], totalCount: 1)
      let stub = TrashActionsStub(pages: [
        .success(original), .failure(.transient), .success(replacement),
      ])
      let model = model(stub)

      await model.loadIfNeeded()
      await model.refresh()

      XCTAssertEqual(model.page, original)
      XCTAssertEqual(model.refreshFailure?.title, "Could not refresh Trash")
      XCTAssertTrue(model.canMutate)

      await model.refresh()

      XCTAssertEqual(model.page, replacement)
      XCTAssertNil(model.refreshFailure)
    }
  }

  func testRemovingWithPendingContinuationReloadsInsteadOfReusingTheCursor() async {
    let item = trashItem(id: 91, name: "First.pdf", kind: .pdf)
    let second = trashItem(id: 92, name: "Second.pdf", kind: .pdf)
    let reloaded = page(items: [second], cursor: "fresh", totalCount: 1)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [item], cursor: "next", totalCount: 2)), .success(reloaded)],
      deleteResults: [.success(.refreshed)],
      emptyResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(item)

    XCTAssertEqual(stub.loadedCursors, [nil, nil], "the pre-mutation cursor must not be replayed")
    XCTAssertEqual(model.page, reloaded)
    XCTAssertEqual(model.mutationOutcome, .permanentlyDeleted(item))

    await model.empty()

    XCTAssertEqual(stub.emptyRequests, 1)
    XCTAssertEqual(model.page, page(items: [], totalCount: 0, sizeBytes: 0))
    XCTAssertEqual(model.mutationOutcome, .emptied())
  }

  func testEmptyTrashIncludesItemsBeyondAnEmptyVisiblePage() async {
    let stub = TrashActionsStub(
      pages: [.success(page(items: [], cursor: "next", totalCount: 1))],
      emptyResults: [.success(.refreshed)]
    )
    let model = model(stub)
    await model.loadIfNeeded()

    XCTAssertTrue(model.hasContents)
    await model.empty()

    XCTAssertEqual(stub.emptyRequests, 1)
    XCTAssertNil(model.page?.nextCursor)
    XCTAssertFalse(model.hasContents)
    await model.empty()
    XCTAssertEqual(stub.emptyRequests, 1, "an already emptied Trash needs no second request")
  }

  func testEmptyTrashRequiresSuccessfulMutationBeforeClearingItems() async {
    let item = trashItem(id: 91, name: "Last.mkv")
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [item], cursor: "next", totalCount: 2)),
        .failure(.transient), .failure(.transient),
      ],
      emptyResults: [.failure(.rateLimited), .success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.refresh()
    await model.loadMore()
    XCTAssertNotNil(model.refreshFailure)
    XCTAssertNotNil(model.paginationFailure)
    await model.empty()

    XCTAssertEqual(model.page?.items, [item])
    guard case .failed(.empty, let failure) = model.mutationOutcome else {
      return XCTFail("expected empty-Trash failure")
    }
    XCTAssertEqual(failure.message, "put.io is receiving too many requests. Try again shortly.")

    await model.empty()

    XCTAssertEqual(model.page, page(items: [], totalCount: 0, sizeBytes: 0))
    XCTAssertEqual(stub.emptyRequests, 2)
    XCTAssertEqual(model.mutationOutcome, .emptied())
    XCTAssertNil(model.refreshFailure)
    XCTAssertNil(model.paginationFailure)
  }

  func testStaleStorageAfterDeletionIsReportedAndRetriedOnRefresh() async {
    let item = trashItem(id: 91, name: "Keep.pdf", kind: .pdf)
    let remaining = page(items: [], totalCount: 0)
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [item], totalCount: 1)), .success(remaining), .success(remaining),
      ],
      deleteResults: [.success(.storageStale)],
      storageRefreshResults: [false, true]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(item)

    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(model.mutationOutcome, .permanentlyDeleted(item, storageRefreshed: false))
    XCTAssertTrue(model.isStorageStale)

    await model.refresh()
    XCTAssertEqual(stub.storageRefreshRequests, 1)
    XCTAssertTrue(model.isStorageStale, "a failed storage retry stays pending")

    await model.refresh()
    XCTAssertEqual(stub.storageRefreshRequests, 2)
    XCTAssertFalse(model.isStorageStale)

    await model.refresh()
    XCTAssertEqual(stub.storageRefreshRequests, 2, "refresh stops retrying once storage is current")
  }

  func testReentryDuringCancelledInitialLoadRestartsTheLoad() async {
    let loader = ControlledTrashLoader()
    let loaded = page(items: [trashItem(id: 91, name: "A.pdf", kind: .pdf)], totalCount: 1)
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed }
      )
    )

    let firstVisit = Task { await model.loadIfNeeded() }
    await waitUntil("the first load started") { loader.requestCount >= 1 }
    firstVisit.cancel()

    // The next visit starts before the cancelled attempt finishes unwinding.
    let secondVisit = Task { await model.loadIfNeeded() }
    await waitUntil("the second load started") { loader.requestCount >= 2 }
    loader.succeed(request: 1, with: loaded)
    await secondVisit.value
    XCTAssertEqual(model.state, .loaded(loaded))

    loader.fail(request: 0, with: CancellationError())
    await firstVisit.value
    XCTAssertEqual(model.state, .loaded(loaded), "the late unwind must not clobber the result")
    XCTAssertFalse(model.isRefreshing)
    XCTAssertTrue(model.canMutate)
  }

  func testTombstonesSurviveUntilACompleteListingConfirmsTheRemoval() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [a], cursor: "n1", totalCount: 3)),
        .success(page(items: [b], cursor: "n2", totalCount: 3)),
        // Fresh first page after deleting b, then a lagging continuation.
        .success(page(items: [a], cursor: "f1", totalCount: 2)),
        .success(page(items: [b, c], totalCount: 2)),
        // A lagging full refresh still lists b.
        .success(page(items: [a, b, c], totalCount: 3)),
        .success(page(items: [a, c], totalCount: 2)),
        .success(page(items: [a, b, c], totalCount: 3)),
      ],
      deleteResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.loadMore()
    XCTAssertEqual(model.page?.items, [a, b])

    await model.permanentlyDelete(b)
    XCTAssertEqual(model.page?.items, [a])
    XCTAssertEqual(model.page?.nextCursor, "f1")

    await model.loadMore()
    XCTAssertEqual(model.page?.items, [a, c], "a lagging continuation cannot resurrect b")
    XCTAssertEqual(model.page?.totalCount, 2, "aggregates are the server's, not row counts")

    await model.refresh()
    XCTAssertEqual(model.page?.items, [a, c], "a lagging refresh cannot resurrect b either")

    await model.refresh()
    XCTAssertEqual(model.page?.items, [a, c])

    await model.refresh()
    XCTAssertEqual(model.page?.items, [a, b, c], "a confirmed removal no longer hides b")
    XCTAssertEqual(stub.loadedCursors, [nil, "n1", nil, "f1", nil, nil, nil])
  }

  func testEmptyingTombstonesUnloadedItemsAgainstALaggingRefresh() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    // Never loaded before emptying, but trashed before it.
    let unloaded = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    // Trashed after emptying: a genuinely new item that must show up.
    let later = trashItem(
      id: 93, name: "C.pdf", kind: .pdf, deletedAt: Date(timeIntervalSince1970: 1_756_723_201))
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [a], cursor: "n1", totalCount: 2)),
        .success(page(items: [a, unloaded], totalCount: 2)),
        .success(page(items: [later], totalCount: 1)),
        .success(page(items: [later], totalCount: 1)),
      ],
      emptyResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.empty()
    XCTAssertEqual(model.page?.items, [])

    await model.refresh()
    XCTAssertEqual(model.page?.items, [], "a lagging refresh cannot resurrect unloaded rows")

    await model.refresh()
    XCTAssertEqual(model.page?.items, [], "the second listing still counts as lag")

    await model.refresh()
    XCTAssertEqual(model.page?.items, [later], "items trashed after emptying appear once trusted")
  }

  func testTombstonesSurviveReopeningTrashAndReleaseARetrashedGeneration() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let bAgain = trashItem(
      id: 92, name: "B.pdf", kind: .pdf, deletedAt: Date(timeIntervalSince1970: 1_756_809_600))
    let shared = PutioTrashReconciliation()
    let first = TrashActionsStub(
      pages: [.success(page(items: [a, b], totalCount: 2))],
      deleteResults: [.success(.refreshed)]
    )
    let firstVisit = model(first, reconciliation: shared)
    await firstVisit.loadIfNeeded()
    await firstVisit.permanentlyDelete(b)
    XCTAssertEqual(firstVisit.page?.items, [a])

    // Pop and reopen: a new model, the same reconciliation state.
    let second = TrashActionsStub(pages: [
      .success(page(items: [a, b], totalCount: 2)),
      .success(page(items: [a, bAgain], totalCount: 2)),
    ])
    let secondVisit = model(second, reconciliation: shared)
    await secondVisit.loadIfNeeded()
    XCTAssertEqual(secondVisit.page?.items, [a], "a lagging listing cannot resurrect b")

    await secondVisit.refresh()
    XCTAssertEqual(
      secondVisit.page?.items, [a, bAgain], "the same file trashed again is a new generation")
  }

  func testRestoreCancelledDuringDestinationLookupStillReconciles() async {
    let item = trashItem(id: 91, name: "Restored.mkv")
    var destinations: [PutioFileID?] = []
    let stub = TrashActionsStub(
      pages: [.success(page(items: [item], totalCount: 1))],
      restoreResults: [.success(.restoredLookupCancelled)]
    )
    let model = model(stub) { destinations.append($0) }

    await model.loadIfNeeded()
    await model.restore(item)

    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(destinations, [nil], "a committed restore still refreshes the browser")
    XCTAssertEqual(model.mutationOutcome, .restored(item))
  }

  func testRestoreCancelledBeforeCommitLeavesTheItemAlone() async {
    let item = trashItem(id: 91, name: "Restored.mkv")
    var destinations: [PutioFileID?] = []
    let shared = PutioTrashReconciliation()
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { _ in self.page(items: [item], totalCount: 1) },
        restore: { _ in throw CancellationError() },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed }
      ),
      reconciliation: shared
    ) { destinations.append($0) }

    await model.loadIfNeeded()
    await model.restore(item)

    XCTAssertEqual(model.page?.items, [item], "an uncommitted restore removes nothing")
    XCTAssertTrue(destinations.isEmpty)
    XCTAssertNil(model.mutationOutcome)
    XCTAssertFalse(shared.isRemoved(item), "no tombstone for an uncommitted restore")
  }

  func testRestoreNotifiesTheBrowserBeforeRepairingPagination() async {
    let item = trashItem(id: 91, name: "Restored.mkv")
    let loader = SuspendedTrashRefresh(
      initialPage: page(items: [item], cursor: "next", totalCount: 2))
    var destinations: [PutioFileID?] = []
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in .restored(destinationID: PutioFileID(rawValue: 7)) },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed }
      )
    ) { destinations.append($0) }

    await model.loadIfNeeded()
    let restore = Task { await model.restore(item) }
    await waitUntil("the browser refresh while the pagination repair runs") {
      loader.requestCount >= 2 && !destinations.isEmpty
    }

    XCTAssertEqual(destinations, [PutioFileID(rawValue: 7)], "browser refresh is not blocked")
    loader.fail(with: PutioRuntimeError.transient)
    await restore.value
    XCTAssertEqual(model.mutationOutcome, .restored(item))
  }

  func testACompleteListingThatOmitsTheItemReleasesItsTombstone() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [a, b], totalCount: 2)),
        // A complete two-page listing without b.
        .success(page(items: [a], cursor: "n1", totalCount: 1)),
        .success(page(items: [], totalCount: 1)),
        // Released, so the next listing is trusted at once.
        .success(page(items: [a, b], totalCount: 2)),
      ],
      deleteResults: [.success(.refreshed)]
    )
    let model = model(stub, reconciliation: shared)

    await model.loadIfNeeded()
    await model.permanentlyDelete(b)
    await model.refresh()
    XCTAssertTrue(shared.isRemoved(b), "an incomplete listing settles nothing")

    await model.loadMore()
    XCTAssertEqual(model.page?.items, [a])
    XCTAssertFalse(shared.isRemoved(b), "the omitting listing released the tombstone")

    await model.refresh()
    XCTAssertEqual(model.page?.items, [a, b])
    XCTAssertEqual(stub.loadedCursors, [nil, nil, "n1", nil])
  }

  func testTombstonesReleaseAfterTheServerConsistentlyReportsTheItem() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [a, b], totalCount: 2)),
        .success(page(items: [a, b], totalCount: 2)),
        .success(page(items: [a, b], totalCount: 2)),
        .success(page(items: [a, b], totalCount: 2)),
      ],
      deleteResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(b)
    XCTAssertEqual(model.page?.items, [a])

    await model.refresh()
    XCTAssertEqual(model.page?.items, [a], "first consistent listing is still treated as lag")
    await model.refresh()
    XCTAssertEqual(model.page?.items, [a], "second listing releases the tombstone afterwards")
    await model.refresh()
    XCTAssertEqual(model.page?.items, [a, b], "the server is trusted; nothing hides forever")
  }

  func testEmptyingCutoffReleasesAfterConsistentListings() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    // Same second as the emptied rows: indistinguishable by timestamp.
    let sameSecond = trashItem(id: 95, name: "New.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [a], totalCount: 1)),
        .success(page(items: [sameSecond], totalCount: 1)),
        .success(page(items: [sameSecond], totalCount: 1)),
        .success(page(items: [sameSecond], totalCount: 1)),
      ],
      emptyResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.empty()

    await model.refresh()
    XCTAssertEqual(model.page?.items, [])
    await model.refresh()
    XCTAssertEqual(model.page?.items, [])
    await model.refresh()
    XCTAssertEqual(model.page?.items, [sameSecond], "a same-second new item is not hidden forever")
  }

  func testEmptyingAFilteredFirstPageStillProtectsUnloadedRows() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let unloaded = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [a], cursor: "n1", totalCount: 2)),
        // After deleting a, the reload still lists a (lagging) with a cursor:
        // the visible page is empty but Trash is not.
        .success(page(items: [a], cursor: "l1", totalCount: 2)),
        // Lagging post-empty listing.
        .success(page(items: [a, unloaded], totalCount: 2)),
        .success(page(items: [], totalCount: 0)),
      ],
      deleteResults: [.success(.refreshed)],
      emptyResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(a)
    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(model.page?.nextCursor, "l1")

    await model.empty()
    await model.refresh()
    XCTAssertEqual(model.page?.items, [], "filtered rows still bound the emptying cutoff")

    await model.refresh()
    XCTAssertEqual(model.page, page(items: [], totalCount: 0, sizeBytes: 0))
  }

  func testReappearanceSupersedesACancelledRefresh() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let loader = ControlledTrashLoader()
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed }
      )
    )

    let firstAppearance = Task { await model.refreshOnAppear() }
    await waitUntil("the initial load started") { loader.requestCount >= 1 }
    loader.succeed(request: 0, with: page(items: [a], totalCount: 1))
    await firstAppearance.value

    // Leaving the tab cancels the appearance refresh mid-flight.
    let leaving = Task { await model.refreshOnAppear() }
    await waitUntil("the cancelled refresh started") { loader.requestCount >= 2 }
    leaving.cancel()

    // Returning before the cancelled request unwinds must still refresh.
    let returning = Task { await model.refreshOnAppear() }
    await waitUntil("the superseding refresh started") { loader.requestCount >= 3 }
    loader.succeed(request: 2, with: page(items: [a, b], totalCount: 2))
    await returning.value
    XCTAssertEqual(model.page?.items, [a, b])

    loader.fail(request: 1, with: CancellationError())
    await leaving.value
    XCTAssertEqual(model.page?.items, [a, b], "the late unwind must not clobber the result")
    XCTAssertFalse(model.isRefreshing)
  }

  func testCancelledRetryFromFailureRestoresTheFailedState() async {
    let loader = ControlledTrashLoader()
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed }
      )
    )

    let initial = Task { await model.loadIfNeeded() }
    await waitUntil("the initial load started") { loader.requestCount >= 1 }
    loader.fail(request: 0, with: PutioRuntimeError.transient)
    await initial.value
    guard case .failed = model.state else { return XCTFail("expected failed, got \(model.state)") }

    let retry = Task { await model.refresh() }
    await waitUntil("the retry started") { loader.requestCount >= 2 }
    XCTAssertEqual(model.state, .loading)
    retry.cancel()
    loader.fail(request: 1, with: CancellationError())
    await retry.value

    guard case .failed = model.state else {
      return XCTFail("a cancelled retry must not strand the spinner, got \(model.state)")
    }
    XCTAssertFalse(model.isRefreshing)
  }

  func testAnOfflineFirstLoadShowsTheOfflineStateAndItsRetryKeepsIt() async {
    let loader = ControlledTrashLoader()
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed }
      )
    )

    let initial = Task { await model.loadIfNeeded() }
    await waitUntil("the initial load started") { loader.requestCount >= 1 }
    loader.fail(request: 0, with: PutioFolderLoadError.offline)
    await initial.value
    guard case .failed(let failure) = model.state else {
      return XCTFail("expected failed, got \(model.state)")
    }
    XCTAssertTrue(failure.isOffline)
    XCTAssertEqual(failure.title, "put.io is out of reach")
    XCTAssertEqual(failure.message, "Your connection dropped, or we did. Retrying on its own.")

    let retry = Task { await model.retryKeepingFailure() }
    await waitUntil("the retry started") { loader.requestCount >= 2 }
    XCTAssertEqual(model.state, .failed(failure))
    let item = trashItem(id: 91, name: "Back.mkv")
    loader.succeed(request: 1, with: page(items: [item]))
    await retry.value

    XCTAssertEqual(model.page?.items, [item])
  }

  func testTryAgainDuringAnOfflineRetryStartsItsOwnLoad() async {
    let loader = ControlledTrashLoader()
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed }
      )
    )

    let initial = Task { await model.loadIfNeeded() }
    await waitUntil("the initial load started") { loader.requestCount >= 1 }
    loader.fail(request: 0, with: PutioFolderLoadError.offline)
    await initial.value
    let background = Task { await model.retryKeepingFailure() }
    await waitUntil("the background retry started") { loader.requestCount >= 2 }

    let tryAgain = Task { await model.retryFailedLoad() }
    await waitUntil("Try again started its own load") { loader.requestCount >= 3 }
    let item = trashItem(id: 92, name: "Again.mkv")
    loader.succeed(request: 2, with: page(items: [item]))
    await tryAgain.value
    loader.fail(request: 1, with: PutioFolderLoadError.offline)
    await background.value

    XCTAssertEqual(model.page?.items, [item])
  }

  func testAnOfflineRetryThatFindsTheSessionExpiredLeavesTheOfflineState() async {
    let loader = ControlledTrashLoader()
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed }
      )
    )

    let initial = Task { await model.loadIfNeeded() }
    await waitUntil("the initial load started") { loader.requestCount >= 1 }
    loader.fail(request: 0, with: PutioFolderLoadError.offline)
    await initial.value
    let retry = Task { await model.retryKeepingFailure() }
    await waitUntil("the retry started") { loader.requestCount >= 2 }
    loader.fail(request: 1, with: PutioRuntimeError.sessionExpired)
    await retry.value

    XCTAssertEqual(model.state, .loading)
  }

  func testAFailedFirstLoadUsesTheSharedErrorCopy() async {
    let model = model(TrashActionsStub(pages: [.failure(.transient)]))

    await model.loadIfNeeded()

    guard case .failed(let failure) = model.state else {
      return XCTFail("expected failed, got \(model.state)")
    }
    XCTAssertFalse(failure.isOffline)
    XCTAssertEqual(failure.title, "Couldn’t load this")
    XCTAssertEqual(failure.message, "Check your connection and try again.")
  }

  func testConcurrentListingsFromTwoScreensDoNotMergeIntoOneCompleteListing() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    // Screen one: delete a; its reload lags and still lists a, with more pages.
    let one = TrashActionsStub(
      pages: [
        .success(page(items: [a, b], cursor: "n1", totalCount: 2)),
        .success(page(items: [a], cursor: "r1", totalCount: 1)),
        .success(page(items: [b], totalCount: 1)),
      ],
      deleteResults: [.success(.refreshed)]
    )
    let first = model(one, reconciliation: shared)
    await first.loadIfNeeded()
    await first.permanentlyDelete(a)
    XCTAssertEqual(first.page?.items, [])

    // Screen two starts a fresh listing whose first page omits a and is
    // not complete yet.
    let two = TrashActionsStub(pages: [
      .success(page(items: [b], cursor: "x1", totalCount: 2))
    ])
    let second = model(two, reconciliation: shared)
    await second.loadIfNeeded()
    XCTAssertEqual(second.page?.items, [b])

    // Screen one's continuation completes screen one's listing, which did
    // report a on its first page. With a shared accumulator that listing
    // would have been judged by screen two's pages and released a early.
    await first.loadMore()
    XCTAssertTrue(shared.isRemoved(a), "a was reported once in its own listing; still tombstoned")
    XCTAssertEqual(first.page?.items, [b])
  }

  func testReappearanceSupersedesARefreshParkedInTheStorageRetry() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let gate = SuspendedStorageRefresh()
    var loads = 0
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { _ in
          loads += 1
          return self.page(items: loads == 1 ? [a] : [a, b], totalCount: loads)
        },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed },
        refreshStorage: { await gate.refresh() },
        isStorageStale: { gate.isStale }
      )
    )

    await model.refreshOnAppear()
    XCTAssertEqual(model.page?.items, [a])
    gate.markStale()

    // Leaving the tab cancels this appearance while it waits on storage.
    let leaving = Task { await model.refreshOnAppear() }
    await waitUntil("the storage retry started") { gate.requestCount >= 1 }
    leaving.cancel()

    // Returning must still list Trash once storage settles.
    let returning = Task { await model.refreshOnAppear() }
    await Task.yield()
    gate.resume(with: true)
    await returning.value
    await leaving.value
    XCTAssertEqual(model.page?.items, [a, b], "the superseding appearance listed Trash")
    XCTAssertFalse(model.isRefreshing)
    XCTAssertFalse(model.isRefreshingStorage)
  }

  func testAbandonedListingsDoNotAccumulate() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let stub = TrashActionsStub(pages: [
      .success(page(items: [a], cursor: "n1", totalCount: 2)),
      .success(page(items: [a], cursor: "n2", totalCount: 2)),
      .success(page(items: [a], cursor: "n3", totalCount: 2)),
    ])
    let model = model(stub, reconciliation: shared)

    await model.loadIfNeeded()
    await model.refresh()
    await model.refresh()
    model.abandonListing()

    XCTAssertEqual(shared.pendingListingCount, 0, "superseded and abandoned listings are dropped")
  }

  func testAContinuationOfAnAbandonedListingCannotSettleTombstones() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [a, b], cursor: "n1", totalCount: 2)),
        // Reload after delete lags and keeps a, with a continuation.
        .success(page(items: [a], cursor: "r1", totalCount: 2)),
        // The continuation that finishes after the screen was left.
        .success(page(items: [b], totalCount: 2)),
      ],
      deleteResults: [.success(.refreshed)]
    )
    let model = model(stub, reconciliation: shared)

    await model.loadIfNeeded()
    await model.permanentlyDelete(a)
    model.abandonListing()

    await model.loadMore()
    XCTAssertEqual(model.page?.items, [b])
    XCTAssertTrue(shared.isRemoved(a), "an orphaned last page is not a complete listing")
    XCTAssertEqual(shared.pendingListingCount, 0)
  }

  func testAListingStartedBeforeEmptyingCannotSettleTheCutoff() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let stub = TrashActionsStub(
      pages: [
        // Screen B starts a walk that is still open when A empties.
        .success(page(items: [a, b], cursor: "b1", totalCount: 3)),
        .success(page(items: [a, b, c], totalCount: 3)),
        // B's continuation lands after the empty and completes its walk.
        .success(page(items: [c], totalCount: 3)),
        // Two lagging post-empty listings from A.
        .success(page(items: [a, b, c], totalCount: 3)),
        .success(page(items: [a, b, c], totalCount: 3)),
      ],
      emptyResults: [.success(.refreshed)]
    )
    let screenB = model(stub, reconciliation: shared)
    let screenA = model(stub, reconciliation: shared)

    await screenB.loadIfNeeded()
    await screenA.loadIfNeeded()
    await screenA.empty()

    await screenB.loadMore()
    XCTAssertEqual(screenB.page?.items, [], "the emptied rows already shown are pruned too")
    XCTAssertEqual(shared.pendingListingCount, 0)
    XCTAssertTrue(
      shared.isEmptyingPending, "a pre-empty walk does not count as a consistent listing")

    await screenA.refresh()
    XCTAssertEqual(screenA.page?.items, [])
    await screenA.refresh()
    XCTAssertEqual(screenA.page?.items, [], "the cutoff needs two listings started after the empty")
  }

  func testAReopenedScreenDropsRowsAnotherScreenRemovesLater() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let gate = GatedTrashDelete()
    let first = TrashActionsStub(pages: [.success(page(items: [a, b], totalCount: 2))])
    let popped = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await first.load(cursor: $0) },
        restore: { try await first.restore(fileID: $0) },
        permanentlyDelete: { try await gate.permanentlyDelete(fileID: $0) },
        empty: { try await first.empty() },
        refreshStorage: { await first.refreshStorage() },
        isStorageStale: { first.isStorageStale }
      ),
      reconciliation: shared
    )
    await popped.loadIfNeeded()
    // The delete is in flight when the screen is popped and reopened.
    let deletion = Task { await popped.permanentlyDelete(b) }
    await waitUntil("the delete to be in flight") { gate.requestCount == 1 }

    let second = TrashActionsStub(pages: [.success(page(items: [a, b], totalCount: 2))])
    let reopened = model(second, reconciliation: shared)
    await reopened.loadIfNeeded()
    XCTAssertEqual(reopened.page?.items, [a, b], "nothing is committed yet")
    let versionBefore = reopened.reconciliationVersion

    gate.resume(with: .refreshed)
    await deletion.value
    XCTAssertNotEqual(reopened.reconciliationVersion, versionBefore)
    await reopened.applyReconciliation()
    XCTAssertEqual(reopened.page?.items, [a], "the reopened screen drops the committed row")
    XCTAssertEqual(reopened.page?.totalCount, 1)
  }

  /// A model whose listing requests are held open so another screen can
  /// commit a mutation while this one is suspended.
  private func heldModel(
    _ loader: ControlledTrashLoader,
    reconciliation: PutioTrashReconciliation,
    deleteResults: [Result<PutioTrashMutationResult, PutioRuntimeError>] = []
  ) -> PutioTrashModel {
    let stub = TrashActionsStub(pages: [], deleteResults: deleteResults)
    return PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await loader.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { try await stub.permanentlyDelete(fileID: $0) },
        empty: { .refreshed }
      ),
      reconciliation: reconciliation
    )
  }

  func testPaginationAppendsOntoThePageAnotherScreenPrunedMeanwhile() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let loader = ControlledTrashLoader()
    let held = heldModel(loader, reconciliation: shared)
    let other = model(
      TrashActionsStub(
        pages: [.success(page(items: [a, b, c], totalCount: 3))],
        deleteResults: [.success(.refreshed)]),
      reconciliation: shared)

    let firstLoad = Task { await held.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: page(items: [a, b], cursor: "n1", totalCount: 3))
    await firstLoad.value

    let more = Task { await held.loadMore() }
    await waitUntil("the continuation request") { loader.requestCount == 2 }
    await other.loadIfNeeded()
    await other.permanentlyDelete(b)
    await held.applyReconciliation()
    XCTAssertEqual(held.page?.items, [a])

    // The continuation predates the mutation: its response is discarded and
    // the page is reloaded from the start instead.
    loader.succeed(request: 1, with: page(items: [c], totalCount: 3))
    await waitUntil("the first-page reload") { loader.requestCount == 3 }
    loader.succeed(request: 2, with: page(items: [a, c], totalCount: 2))
    await more.value
    XCTAssertEqual(held.page?.items, [a, c], "the stale continuation must not be merged")
  }

  func testAFailedRefreshKeepsThePageAnotherScreenPrunedMeanwhile() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let loader = ControlledTrashLoader()
    let held = heldModel(loader, reconciliation: shared)
    let other = model(
      TrashActionsStub(
        pages: [.success(page(items: [a, b], totalCount: 2))],
        deleteResults: [.success(.refreshed)]),
      reconciliation: shared)

    let firstLoad = Task { await held.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: page(items: [a, b], totalCount: 2))
    await firstLoad.value

    let refresh = Task { await held.refresh() }
    await waitUntil("the refresh request") { loader.requestCount == 2 }
    await other.loadIfNeeded()
    await other.permanentlyDelete(b)
    await held.applyReconciliation()
    XCTAssertEqual(held.page?.items, [a])

    loader.fail(request: 1, with: PutioRuntimeError.transient)
    await refresh.value
    XCTAssertEqual(held.page?.items, [a], "the failure path must not restore b")
    XCTAssertNotNil(held.refreshFailure)
  }

  func testAFailedMutationRepairKeepsRowsAnotherScreenRemovedMeanwhile() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let loader = ControlledTrashLoader()
    let held = heldModel(loader, reconciliation: shared, deleteResults: [.success(.refreshed)])
    let other = model(
      TrashActionsStub(
        pages: [.success(page(items: [a, b, c], totalCount: 3))],
        deleteResults: [.success(.refreshed)]),
      reconciliation: shared)

    let firstLoad = Task { await held.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: page(items: [a, b, c], cursor: "n1", totalCount: 3))
    await firstLoad.value

    // Deleting a with a cursor pending triggers a first-page repair request.
    let deletion = Task { await held.permanentlyDelete(a) }
    await waitUntil("the repair request") { loader.requestCount == 2 }
    await other.loadIfNeeded()
    await other.permanentlyDelete(b)
    await held.applyReconciliation()
    XCTAssertEqual(held.page?.items, [c])

    loader.fail(request: 1, with: PutioRuntimeError.transient)
    // The other screen's mutation queued a reload; it runs once the delete
    // settles and fails too, so the fallback page is what stays visible.
    await waitUntil("the queued reload") { loader.requestCount == 3 }
    loader.fail(request: 2, with: PutioRuntimeError.transient)
    await deletion.value
    XCTAssertEqual(held.page?.items, [c], "the repair fallback must not restore b")
    XCTAssertNil(held.page?.nextCursor)
    XCTAssertNotNil(held.refreshFailure)
  }

  func testAFirstPageRequestedBeforeEmptyingCannotSettleTheCutoff() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let loader = ControlledTrashLoader()
    let held = heldModel(loader, reconciliation: shared)
    let other = model(
      TrashActionsStub(
        pages: [
          .success(page(items: [a], totalCount: 1)),
          // Two lagging post-empty listings.
          .success(page(items: [a], totalCount: 1)),
          .success(page(items: [a], totalCount: 1)),
        ],
        emptyResults: [.success(.refreshed)]),
      reconciliation: shared)

    let firstLoad = Task { await held.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: page(items: [a], totalCount: 1))
    await firstLoad.value

    let refresh = Task { await held.refresh() }
    await waitUntil("the refresh request") { loader.requestCount == 2 }
    await other.loadIfNeeded()
    await other.empty()
    // The pre-empty response lands after the emptying.
    loader.succeed(request: 1, with: page(items: [a], totalCount: 1))
    await refresh.value
    XCTAssertEqual(held.page?.items, [], "the stale response is still filtered")
    XCTAssertTrue(shared.isEmptyingPending, "a pre-empty request cannot count as a listing")

    await other.refresh()
    XCTAssertEqual(other.page?.items, [])
    await other.refresh()
    XCTAssertEqual(other.page?.items, [], "the cutoff still needs two post-empty listings")
  }

  func testACrossScreenEmptyingNormalizesAPaginatedPage() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let paginated = model(
      TrashActionsStub(pages: [
        .success(page(items: [a], cursor: "n1", totalCount: 5)),
        .success(page(items: [], totalCount: 0)),
      ]),
      reconciliation: shared)
    let other = model(
      TrashActionsStub(
        pages: [.success(page(items: [a], totalCount: 5))], emptyResults: [.success(.refreshed)]),
      reconciliation: shared)

    await paginated.loadIfNeeded()
    await other.loadIfNeeded()
    await other.empty()
    await paginated.applyReconciliation()

    XCTAssertEqual(
      paginated.page, page(items: [], totalCount: 0, sizeBytes: 0),
      "no rows, no cursor, and zero aggregates after another screen emptied")
    XCTAssertNil(paginated.refreshFailure)
    XCTAssertNil(paginated.paginationFailure)
  }

  func testACrossScreenRemovalRepairsAPaginatedPageFromTheStart() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let paginatedStub = TrashActionsStub(pages: [
      .success(page(items: [a, b], cursor: "n1", totalCount: 3)),
      .failure(.transient),
      // The repair after another screen deleted b lists what remains.
      .success(page(items: [a, c], totalCount: 2)),
    ])
    let paginated = model(paginatedStub, reconciliation: shared)
    let other = model(
      TrashActionsStub(
        pages: [.success(page(items: [a, b, c], totalCount: 3))],
        deleteResults: [.success(.refreshed)]),
      reconciliation: shared)

    await paginated.loadIfNeeded()
    await paginated.loadMore()
    XCTAssertNotNil(paginated.paginationFailure)

    await other.loadIfNeeded()
    await other.permanentlyDelete(b)
    await paginated.applyReconciliation()

    XCTAssertEqual(paginated.page?.items, [a, c], "the stale cursor is not walked; c is recovered")
    XCTAssertNil(paginated.page?.nextCursor)
    XCTAssertNil(paginated.paginationFailure, "a retry bound to the dropped cursor is cleared")
    XCTAssertEqual(paginatedStub.loadedCursors, [nil, "n1", nil])
  }

  func testARepairReloadRequestedBeforeEmptyingCannotSettleTheCutoff() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let loader = ControlledTrashLoader()
    let held = heldModel(loader, reconciliation: shared, deleteResults: [.success(.refreshed)])
    let other = model(
      TrashActionsStub(
        pages: [
          .success(page(items: [a, b], totalCount: 2)),
          .success(page(items: [b], totalCount: 1)),
          .success(page(items: [b], totalCount: 1)),
        ],
        emptyResults: [.success(.refreshed)]),
      reconciliation: shared)

    let firstLoad = Task { await held.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: page(items: [a, b], cursor: "n1", totalCount: 2))
    await firstLoad.value

    let deletion = Task { await held.permanentlyDelete(a) }
    await waitUntil("the repair request") { loader.requestCount == 2 }
    await other.loadIfNeeded()
    await other.empty()
    loader.succeed(request: 1, with: page(items: [b], totalCount: 1))
    await deletion.value
    XCTAssertEqual(held.page?.items, [])
    XCTAssertTrue(shared.isEmptyingPending, "a pre-empty repair response is not a listing")

    await other.refresh()
    await other.refresh()
    XCTAssertEqual(other.page?.items, [], "the cutoff still needs two post-empty listings")
  }

  func testASuccessfulRepairReloadClearsEarlierListFailures() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [a, b], cursor: "n1", totalCount: 2)),
        .failure(.transient),
        .success(page(items: [b], totalCount: 1)),
      ],
      deleteResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.loadMore()
    XCTAssertNotNil(model.paginationFailure)

    await model.permanentlyDelete(a)
    XCTAssertEqual(model.page?.items, [b])
    XCTAssertNil(model.paginationFailure, "a fresh listing supersedes the stale error")
    XCTAssertNil(model.refreshFailure)
  }

  func testACancelledAppearanceStopsWaitingForAnotherStorageRefresh() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let storage = SuspendedStorageRefresh()
    storage.markStale()
    let stub = TrashActionsStub(pages: [
      .success(page(items: [a], totalCount: 1)),
      .success(page(items: [a], totalCount: 1)),
      .success(page(items: [a], totalCount: 1)),
    ])
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await stub.load(cursor: $0) },
        restore: { try await stub.restore(fileID: $0) },
        permanentlyDelete: { try await stub.permanentlyDelete(fileID: $0) },
        empty: { try await stub.empty() },
        refreshStorage: { await storage.refresh() },
        isStorageStale: { storage.isStale }
      ))

    let owner = Task { await model.refreshOnAppear() }
    await waitUntil("the storage refresh to start") { storage.requestCount == 1 }
    let waiter = Task { await model.refresh() }
    await Task.yield()
    waiter.cancel()
    var settled = false
    let observer = Task {
      await waiter.value
      settled = true
    }
    await waitUntil("the cancelled waiter to return without the refresh completing") { settled }
    storage.resume(with: true)
    await owner.value
    await observer.value
  }

  func testACancelledAppearanceParkedBehindTheStorageRetryReturnsBeforeItSettles() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let storage = SuspendedStorageRefresh()
    storage.markStale()
    let stub = TrashActionsStub(pages: [.success(page(items: [a], totalCount: 1))])
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await stub.load(cursor: $0) },
        restore: { try await stub.restore(fileID: $0) },
        permanentlyDelete: { try await stub.permanentlyDelete(fileID: $0) },
        empty: { try await stub.empty() },
        refreshStorage: { await storage.refresh() },
        isStorageStale: { storage.isStale }
      ))

    let owner = Task { await model.refreshOnAppear() }
    await waitUntil("the storage refresh to start") { storage.requestCount == 1 }
    // A superseding appearance parks behind the owner's storage retry.
    var settled = false
    let waiter = Task {
      await model.refreshOnAppear()
      settled = true
    }
    for _ in 0..<20 { await Task.yield() }
    XCTAssertFalse(settled, "the appearance waits for the storage retry")
    waiter.cancel()
    await waitUntil("the cancelled appearance to return before storage settles") { settled }
    XCTAssertTrue(model.isRefreshingStorage)
    XCTAssertEqual(storage.requestCount, 1)

    storage.resume(with: true)
    await owner.value
    XCTAssertFalse(model.isRefreshingStorage)
  }

  func testANewerAppearanceReleasesOneParkedBehindTheStorageRetry() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let storage = SuspendedStorageRefresh()
    storage.markStale()
    let stub = TrashActionsStub(pages: [.success(page(items: [a], totalCount: 1))])
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await stub.load(cursor: $0) },
        restore: { try await stub.restore(fileID: $0) },
        permanentlyDelete: { try await stub.permanentlyDelete(fileID: $0) },
        empty: { try await stub.empty() },
        refreshStorage: { await storage.refresh() },
        isStorageStale: { storage.isStale }
      ))

    let owner = Task { await model.refreshOnAppear() }
    await waitUntil("the storage refresh to start") { storage.requestCount == 1 }
    var supersededSettled = false
    let superseded = Task {
      await model.refreshOnAppear()
      supersededSettled = true
    }
    for _ in 0..<20 { await Task.yield() }
    XCTAssertFalse(supersededSettled)
    let latest = Task { await model.refreshOnAppear() }
    await waitUntil("the superseded appearance to return before storage settles") {
      supersededSettled
    }
    XCTAssertTrue(stub.loadedCursors.isEmpty, "nothing lists Trash before storage settles")

    storage.resume(with: true)
    await latest.value
    await owner.value
    await superseded.value
    XCTAssertEqual(stub.loadedCursors, [nil], "only the latest appearance lists Trash")
    XCTAssertEqual(model.page?.items, [a])
    XCTAssertEqual(storage.requestCount, 1)
    XCTAssertFalse(model.isRefreshing)
  }

  func testARepairReloadAfterThePopDoesNotLeaveAListingOpen() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let loader = ControlledTrashLoader()
    let held = heldModel(loader, reconciliation: shared, deleteResults: [.success(.refreshed)])

    let firstLoad = Task { await held.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: page(items: [a, b], cursor: "n1", totalCount: 2))
    await firstLoad.value

    let deletion = Task { await held.permanentlyDelete(a) }
    await waitUntil("the repair request") { loader.requestCount == 2 }
    // The user pops the screen while the repair is in flight.
    held.abandonListing()
    XCTAssertEqual(shared.pendingListingCount, 0)

    loader.succeed(request: 1, with: page(items: [b], cursor: "n2", totalCount: 1))
    await deletion.value
    XCTAssertEqual(held.page?.items, [b])
    XCTAssertEqual(
      shared.pendingListingCount, 0, "a listing opened after the pop is abandoned at once")
  }

  func testAMultiPageLaggingListingStillSettlesTheEmptyingCutoff() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let later = trashItem(id: 94, name: "Later.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [a], totalCount: 3)),
        // Two lagging post-empty listings, each three pages long.
        .success(page(items: [a], cursor: "p1", totalCount: 3)),
        .success(page(items: [b], cursor: "p2", totalCount: 3)),
        .success(page(items: [c], totalCount: 3)),
        .success(page(items: [a], cursor: "q1", totalCount: 3)),
        .success(page(items: [b], cursor: "q2", totalCount: 3)),
        .success(page(items: [c], totalCount: 3)),
        .success(page(items: [later], totalCount: 1)),
      ],
      emptyResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.empty()

    for _ in 0..<2 {
      await model.refresh()
      XCTAssertEqual(model.page?.items, [])
      XCTAssertNotNil(model.page?.nextCursor, "the lagging listing must remain walkable")
      await model.loadMore()
      await model.loadMore()
      XCTAssertEqual(model.page?.items, [])
    }
    await model.refresh()
    XCTAssertEqual(model.page?.items, [later], "two complete walks release the cutoff")
  }

  func testACrossScreenRepairIsQueuedWhileAMutationIsRunning() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let gate = GatedTrashDelete()
    let busyStub = TrashActionsStub(pages: [
      .success(page(items: [a, b], cursor: "n1", totalCount: 3)),
      // The queued repair once the mutation settles.
      .success(page(items: [b, c], totalCount: 2)),
    ])
    let busy = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await busyStub.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { try await gate.permanentlyDelete(fileID: $0) },
        empty: { .refreshed }
      ),
      reconciliation: shared
    )
    let other = model(
      TrashActionsStub(
        pages: [.success(page(items: [a, b, c], totalCount: 3))],
        deleteResults: [.success(.refreshed)]),
      reconciliation: shared)

    await busy.loadIfNeeded()
    let deletion = Task { await busy.permanentlyDelete(a) }
    await waitUntil("the delete to be in flight") { gate.requestCount == 1 }

    await other.loadIfNeeded()
    await other.permanentlyDelete(c)
    await busy.applyReconciliation()
    XCTAssertEqual(busy.page?.items, [a, b], "the busy model prunes but cannot reload yet")
    XCTAssertEqual(busyStub.loadedCursors, [nil])

    // The delete fails, so its own repair never runs; the queued one must.
    gate.fail(with: PutioRuntimeError.transient)
    await deletion.value
    XCTAssertEqual(busyStub.loadedCursors, [nil, nil], "the repair ran once the mutation settled")
    XCTAssertEqual(busy.page?.items, [b], "the fresh page is pruned of the other screen's delete")
    XCTAssertNil(busy.page?.nextCursor)
  }

  func testAFirstPageCursorObtainedAcrossAMutationIsRepaired() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let loader = ControlledTrashLoader()
    let held = heldModel(loader, reconciliation: shared)
    let other = model(
      TrashActionsStub(
        pages: [.success(page(items: [a, b, c], totalCount: 3))],
        deleteResults: [.success(.refreshed)]),
      reconciliation: shared)

    let firstLoad = Task { await held.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    await other.loadIfNeeded()
    await other.permanentlyDelete(b)
    // The reconciliation callback finds the model refreshing and cannot run.
    await held.applyReconciliation()
    // The pre-mutation response arrives with a pre-mutation cursor.
    loader.succeed(request: 0, with: page(items: [a, b], cursor: "n1", totalCount: 3))
    await waitUntil("the repair reload") { loader.requestCount == 2 }
    loader.succeed(request: 1, with: page(items: [a, c], totalCount: 2))
    await firstLoad.value

    XCTAssertEqual(held.page?.items, [a, c], "the stale cursor was replaced by a fresh listing")
    XCTAssertNil(held.page?.nextCursor)
  }

  func testAFailedRepairAfterAStaleContinuationDoesNotRestoreTheCursor() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let loader = ControlledTrashLoader()
    let held = heldModel(loader, reconciliation: shared)
    let other = model(
      TrashActionsStub(
        pages: [.success(page(items: [a, b, c], totalCount: 3))],
        deleteResults: [.success(.refreshed)]),
      reconciliation: shared)

    let firstLoad = Task { await held.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: page(items: [a], cursor: "n1", totalCount: 3))
    await firstLoad.value

    let more = Task { await held.loadMore() }
    await waitUntil("the continuation request") { loader.requestCount == 2 }
    await other.loadIfNeeded()
    await other.permanentlyDelete(b)
    loader.succeed(request: 1, with: page(items: [b, c], totalCount: 3))
    await waitUntil("the repair reload") { loader.requestCount == 3 }
    loader.fail(request: 2, with: PutioRuntimeError.transient)
    await more.value

    XCTAssertEqual(held.page?.items, [a])
    XCTAssertNil(held.page?.nextCursor, "a failed repair must not hand the stale cursor back")
    XCTAssertNotNil(held.refreshFailure)
    XCTAssertEqual(shared.pendingListingCount, 0)
    // Load More has nothing to walk; pull to refresh recovers.
    await held.loadMore()
    XCTAssertEqual(loader.requestCount, 3)
  }

  func testAFirstPageRequestedBeforeARemovalCannotReleaseItsTombstone() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let loader = ControlledTrashLoader()
    let held = heldModel(loader, reconciliation: shared)
    let other = model(
      TrashActionsStub(
        pages: [
          .success(page(items: [a, b], totalCount: 2)),
          // Lagging post-delete listing.
          .success(page(items: [a, b], totalCount: 2)),
        ],
        deleteResults: [.success(.refreshed)]),
      reconciliation: shared)

    let firstLoad = Task { await held.loadIfNeeded() }
    await waitUntil("the first page request") { loader.requestCount == 1 }
    loader.succeed(request: 0, with: page(items: [a, b], totalCount: 2))
    await firstLoad.value

    let refresh = Task { await held.refresh() }
    await waitUntil("the refresh request") { loader.requestCount == 2 }
    await other.loadIfNeeded()
    await other.permanentlyDelete(b)
    // A pre-delete response that happens to omit b (say, b was on a page the
    // server had not reached) must not confirm the delete.
    loader.succeed(request: 1, with: page(items: [a], totalCount: 1))
    await refresh.value
    XCTAssertEqual(held.page?.items, [a])
    XCTAssertTrue(shared.isRemoved(b), "a pre-mutation listing releases nothing")

    await other.refresh()
    XCTAssertEqual(other.page?.items, [a], "the lagging listing cannot resurrect b")
  }

  func testAnAppearanceRefreshRefusedByABusyMutationRunsOnceItSettles() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let newer = trashItem(id: 95, name: "Newer.pdf", kind: .pdf)
    let gate = GatedTrashDelete()
    let stub = TrashActionsStub(pages: [
      .success(page(items: [a], totalCount: 1)),
      // The reload requested while the delete was running.
      .success(page(items: [newer], totalCount: 1)),
    ])
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await stub.load(cursor: $0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { try await gate.permanentlyDelete(fileID: $0) },
        empty: { .refreshed }
      ))

    await model.refreshOnAppear()
    let deletion = Task { await model.permanentlyDelete(a) }
    await waitUntil("the delete to be in flight") { gate.requestCount == 1 }

    // Tab away and back while the delete is still running.
    model.abandonListing()
    await model.refreshOnAppear()
    XCTAssertEqual(stub.loadedCursors, [nil], "the busy model refuses the reload for now")

    gate.resume(with: .refreshed)
    await deletion.value
    XCTAssertEqual(stub.loadedCursors, [nil, nil], "the appearance reload ran afterwards")
    XCTAssertEqual(model.page?.items, [newer])
  }

  func testAListingStartedBeforeARemovalCannotReleaseItsTombstone() async {
    let a = trashItem(id: 91, name: "A.pdf", kind: .pdf)
    let b = trashItem(id: 92, name: "B.pdf", kind: .pdf)
    let c = trashItem(id: 93, name: "C.pdf", kind: .pdf)
    let shared = PutioTrashReconciliation()
    let walker = model(
      TrashActionsStub(pages: [
        .success(page(items: [a], cursor: "n1", totalCount: 3)),
        // The server already dropped b by the time the continuation runs.
        .success(page(items: [c], totalCount: 2)),
      ]),
      reconciliation: shared)
    let other = model(
      TrashActionsStub(
        pages: [
          .success(page(items: [a, b, c], totalCount: 3)),
          // Lagging listing after the delete.
          .success(page(items: [a, b, c], totalCount: 3)),
        ],
        deleteResults: [.success(.refreshed)]),
      reconciliation: shared)

    await walker.loadIfNeeded()
    await other.loadIfNeeded()
    await other.permanentlyDelete(b)
    await walker.loadMore()

    XCTAssertEqual(walker.page?.items, [a, c])
    XCTAssertTrue(
      shared.isRemoved(b), "a listing that began before the delete cannot confirm it")
    await other.refresh()
    XCTAssertEqual(other.page?.items, [a, c], "the lagging listing cannot resurrect b")
  }

  func testReloadAfterMutationNeverResurrectsTheCommittedItem() async {
    let item = trashItem(id: 91, name: "First.pdf", kind: .pdf)
    let second = trashItem(id: 92, name: "Second.pdf", kind: .pdf)
    let lagging = page(items: [item, second], cursor: "fresh", totalCount: 2, sizeBytes: 4096)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [item], cursor: "next", totalCount: 2)), .success(lagging)],
      deleteResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(item)

    XCTAssertEqual(model.page?.items, [second])
    XCTAssertEqual(model.page?.nextCursor, "fresh")
    XCTAssertEqual(model.page?.totalCount, 2, "server aggregates pass through unchanged")
    XCTAssertEqual(model.page?.sizeBytes, 4096)
  }

  func testRemovingWithPendingContinuationDropsTheCursorWhenReloadFails() async {
    let item = trashItem(id: 91, name: "First.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [item], cursor: "next", totalCount: 2)), .failure(.transient)],
      deleteResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(item)

    XCTAssertEqual(model.page?.items, [])
    XCTAssertNil(model.page?.nextCursor)
    XCTAssertEqual(model.page?.totalCount, 1)
    XCTAssertEqual(model.refreshFailure?.title, "Could not refresh Trash")
    XCTAssertEqual(model.mutationOutcome, .permanentlyDeleted(item))

    await model.loadMore()
    XCTAssertEqual(stub.loadedCursors, [nil, nil], "a dropped cursor cannot be loaded")
  }

  func testRemovingWithoutContinuationDoesNotReload() async {
    let item = trashItem(id: 91, name: "Only.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [item], totalCount: 1))],
      deleteResults: [.success(.refreshed)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(item)

    XCTAssertEqual(stub.loadedCursors, [nil])
    XCTAssertEqual(model.page, page(items: [], totalCount: 0, sizeBytes: 0))
  }

  func testStorageRetryIsVisibleUntilItSucceedsAndLaterRefreshClearsIt() async {
    let first = trashItem(id: 91, name: "First.pdf", kind: .pdf)
    let second = trashItem(id: 92, name: "Second.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [first, second], totalCount: 2))],
      deleteResults: [.success(.storageStale), .success(.refreshed)],
      storageRefreshResults: [false, true]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.permanentlyDelete(first)
    XCTAssertEqual(model.storageFailure?.title, "Storage totals are out of date")

    await model.retryStorageRefresh()
    XCTAssertEqual(stub.storageRefreshRequests, 1)
    XCTAssertNotNil(model.storageFailure, "a failed retry stays visible")

    await model.retryStorageRefresh()
    XCTAssertEqual(stub.storageRefreshRequests, 2)
    XCTAssertNil(model.storageFailure)

    await model.retryStorageRefresh()
    XCTAssertEqual(stub.storageRefreshRequests, 2, "no retry once storage is current")
  }

  func testStorageRetrySerializesAndLocksMutations() async {
    let item = trashItem(id: 91, name: "First.pdf", kind: .pdf)
    let gate = SuspendedStorageRefresh()
    var deletes = 0
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { _ in self.page(items: [item], totalCount: 1) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in
          deletes += 1
          return .refreshed
        },
        empty: { .refreshed },
        refreshStorage: { await gate.refresh() },
        isStorageStale: { gate.isStale }
      )
    )

    await model.loadIfNeeded()
    gate.markStale()
    let first = Task { await model.retryStorageRefresh() }
    await waitUntil("the storage retry started") { gate.requestCount >= 1 }
    XCTAssertTrue(model.isRefreshingStorage)
    XCTAssertFalse(model.canMutate)

    await model.retryStorageRefresh()
    await model.permanentlyDelete(item)
    await model.refresh()
    XCTAssertEqual(gate.requestCount, 1, "overlapping retries must not start new requests")
    XCTAssertEqual(deletes, 0, "mutations wait for the storage retry")

    gate.resume(with: true)
    await first.value
    XCTAssertFalse(model.isRefreshingStorage)
    XCTAssertTrue(model.canMutate)
    XCTAssertNil(model.storageFailure)
  }

  func testEmptyingWithStaleStorageReportsIt() async {
    let item = trashItem(id: 91, name: "Keep.pdf", kind: .pdf)
    let stub = TrashActionsStub(
      pages: [.success(page(items: [item], totalCount: 1))],
      emptyResults: [.success(.storageStale)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.empty()

    XCTAssertEqual(model.page?.items, [])
    XCTAssertEqual(model.mutationOutcome, .emptied(storageRefreshed: false))
    XCTAssertTrue(model.isStorageStale)
  }

  func testCancelledRefreshRetryKeepsTheVisibleFailure() async {
    let item = trashItem(id: 91, name: "Keep.pdf", kind: .pdf)
    let original = page(items: [item], totalCount: 1)
    let loader = SuspendedTrashRefresh(initialPage: original)
    var loads = 0
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { cursor in
          loads += 1
          if loads == 2 { throw PutioRuntimeError.transient }
          return try await loader.load(cursor: cursor)
        },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in .refreshed },
        empty: { .refreshed }
      )
    )

    await model.loadIfNeeded()
    await model.refresh()
    XCTAssertEqual(model.refreshFailure?.title, "Could not refresh Trash")

    let retry = Task { await model.refresh() }
    await waitUntil("the suspended refresh started") { loader.requestCount >= 2 }
    XCTAssertNil(model.refreshFailure, "the in-flight retry hides the failure")
    retry.cancel()
    loader.fail(with: CancellationError())
    await retry.value

    XCTAssertEqual(model.page, original)
    XCTAssertEqual(model.refreshFailure?.title, "Could not refresh Trash")
    XCTAssertTrue(model.canMutate)
  }

  func testRestoreKeepsTheRowListedUntilTheRequestReturns() async {
    let fixture = await gatedRestoreModel()
    let rows = fixture.rows
    let gate = fixture.gate
    let stub = fixture.stub
    let model = fixture.model
    let restore = Task { await model.restore(rows[1]) }
    await waitUntil("the restore request") { gate.requestCount == 1 }

    XCTAssertEqual(model.page?.items, rows)
    XCTAssertEqual(model.activeMutation, .restore(rows[1]))

    gate.resume(with: .restored(destinationID: PutioFileID(rawValue: 7)))
    await restore.value
    XCTAssertEqual(model.page?.items, [rows[0], rows[2]])
    XCTAssertEqual(model.page?.sizeBytes, 4_096)
    XCTAssertEqual(model.page?.totalCount, 2)
    XCTAssertEqual(model.mutationOutcome, .restored(rows[1]))
    XCTAssertEqual(stub.loadedCursors, [nil])
  }

  func testAFailedRestoreKeepsTheRowWhereItWas() async {
    let fixture = await gatedRestoreModel()
    let rows = fixture.rows
    let gate = fixture.gate
    let model = fixture.model
    let restore = Task { await model.restore(rows[1]) }
    await waitUntil("the restore request") { gate.requestCount == 1 }
    gate.fail(with: PutioRuntimeError.transient)
    await restore.value

    XCTAssertEqual(model.page?.items, rows)
    XCTAssertEqual(model.page?.sizeBytes, 6_144)
    XCTAssertEqual(model.page?.totalCount, 3)
    guard case .failed(.restore(let failed), let failure) = model.mutationOutcome else {
      return XCTFail("expected a restore failure")
    }
    XCTAssertEqual(failed, rows[1])
    XCTAssertFalse(failure.isStillMovingToTrash)
  }

  func testARestoreOfAnItemStillMovingToTrashNamesItAndKeepsTheRow() async {
    let fixture = await gatedRestoreModel()
    let rows = fixture.rows
    let gate = fixture.gate
    let model = fixture.model
    let restore = Task { await model.restore(rows[0]) }
    await waitUntil("the restore request") { gate.requestCount == 1 }
    gate.fail(with: PutioTrashStillMoving())
    await restore.value

    XCTAssertEqual(model.page?.items, rows)
    guard case .failed(.restore, let failure) = model.mutationOutcome else {
      return XCTFail("expected a restore failure")
    }
    XCTAssertTrue(failure.isStillMovingToTrash)
    XCTAssertEqual(
      failure.message, "This item is still moving to trash. You can try restoring it later.")
  }

  func testARestoreThatFindsTheItemGoneDropsTheRowWithoutAFailure() async {
    var destinations: [PutioFileID?] = []
    let fixture = await gatedRestoreModel { destinations.append($0) }
    let rows = fixture.rows
    let gate = fixture.gate
    let stub = fixture.stub
    let model = fixture.model
    let restore = Task { await model.restore(rows[1]) }
    await waitUntil("the restore request") { gate.requestCount == 1 }
    gate.fail(with: PutioRuntimeError.notFound)
    await restore.value

    XCTAssertEqual(model.page?.items, [rows[0], rows[2]])
    XCTAssertEqual(stub.loadedCursors, [nil])
    XCTAssertNil(model.mutationOutcome, "a missing item reported a failed restore")
    XCTAssertTrue(destinations.isEmpty)
  }

  func testARestoreKeepsEveryLoadedPageOfACompleteListing() async {
    let first = trashItem(id: 91, name: "A.mkv")
    let restored = trashItem(id: 92, name: "B.mkv")
    let last = trashItem(id: 93, name: "C.mkv")
    let stub = TrashActionsStub(
      pages: [
        .success(page(items: [first], cursor: "n1", totalCount: 3)),
        .success(page(items: [restored, last], totalCount: 3)),
      ],
      restoreResults: [.success(.restoredDestinationUnknown)]
    )
    let model = model(stub)

    await model.loadIfNeeded()
    await model.loadMore()
    await model.restore(restored)

    XCTAssertEqual(stub.loadedCursors, [nil, "n1"], "a restore reloaded a complete listing")
    XCTAssertEqual(model.page?.items, [first, last])
    XCTAssertNil(model.page?.nextCursor)
    XCTAssertNil(model.refreshFailure)
  }

  private struct GatedRestoreFixture {
    let rows: [PutioTrashItem]
    let gate: GatedTrashRestore
    let stub: TrashActionsStub
    let model: PutioTrashModel
  }

  private var rows3: [PutioTrashItem] {
    [
      trashItem(id: 91, name: "A.mkv"), trashItem(id: 92, name: "B.mkv"),
      trashItem(id: 93, name: "C.mkv"),
    ]
  }

  private func gatedRestoreModel(
    onRestored: @escaping PutioTrashDidRestore = { _ in }
  ) async -> GatedRestoreFixture {
    let rows = rows3
    let stub = TrashActionsStub(pages: [.success(page(items: rows, totalCount: 3))])
    let gate = GatedTrashRestore()
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await stub.load(cursor: $0) },
        restore: { try await gate.restore(fileID: $0) },
        permanentlyDelete: { try await stub.permanentlyDelete(fileID: $0) },
        empty: { try await stub.empty() },
        reportSize: { stub.reportSize($0) }
      ),
      onRestored: onRestored
    )
    await model.loadIfNeeded()
    return GatedRestoreFixture(rows: rows, gate: gate, stub: stub, model: model)
  }

  /// Yields until `condition` holds, failing the test instead of hanging the
  /// job when the awaited asynchronous step never starts.
  private func waitUntil(
    _ description: String,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    for _ in 0..<2_000 where !condition() {
      await Task.yield()
    }
    XCTAssertTrue(condition(), "timed out waiting for \(description)", file: file, line: line)
  }

  private func model(
    _ stub: TrashActionsStub,
    batchSize: Int = PutioFileActions.defaultBatchSize,
    reconciliation: PutioTrashReconciliation? = nil,
    onRestored: @escaping PutioTrashDidRestore = { _ in }
  ) -> PutioTrashModel {
    PutioTrashModel(
      actions: PutioTrashActions(
        load: { try await stub.load(cursor: $0) },
        restore: { try await stub.restore(fileID: $0) },
        permanentlyDelete: { try await stub.permanentlyDelete(fileID: $0) },
        restoreItems: { try await stub.restoreItems(fileIDs: $0) },
        permanentlyDeleteItems: { try await stub.permanentlyDeleteItems(fileIDs: $0) },
        restoreAll: { try await stub.restoreAll(cursor: $0, fileIDs: $1) },
        batchSize: batchSize,
        empty: { try await stub.empty() },
        refreshStorage: { await stub.refreshStorage() },
        isStorageStale: { stub.isStorageStale },
        reportSize: { stub.reportSize($0) }
      ),
      reconciliation: reconciliation,
      onRestored: onRestored
    )
  }

  private func page(
    items: [PutioTrashItem],
    cursor: String? = nil,
    totalCount: Int? = nil,
    sizeBytes: Int64? = nil
  ) -> PutioTrashPage {
    PutioTrashPage(
      items: items,
      nextCursor: cursor,
      totalCount: totalCount,
      sizeBytes: sizeBytes ?? items.reduce(0) { $0 + $1.sizeBytes }
    )
  }

  private func trashItem(
    id: Int,
    name: String,
    kind: PutioFileKind = .video,
    parentID: Int = 7,
    sizeBytes: Int64 = 2_048,
    deletedAt: Date = Date(timeIntervalSince1970: 1_756_723_200)
  ) -> PutioTrashItem {
    PutioTrashItem(
      id: PutioFileID(rawValue: id),
      parentID: PutioFileID(rawValue: parentID),
      name: name,
      kind: kind,
      sizeBytes: sizeBytes,
      deletedAt: deletedAt,
      expiresAt: Date(timeIntervalSince1970: 1_759_315_200)
    )
  }

}
