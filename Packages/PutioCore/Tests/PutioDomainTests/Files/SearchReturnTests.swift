import XCTest

@testable import PutioDomain

@MainActor
final class SearchReturnTests: XCTestCase {
  private typealias Page = PutioFileSearchPage

  private static func page(_ ids: [Int], _ cursor: String? = nil) -> Page {
    Page(
      items: ids.map { BrowserTestFixtures.item(id: $0, kind: .folder) },
      nextCursor: cursor, totalCount: 10)
  }

  private let anchor = PutioFileID(rawValue: 2)

  func testInsertionCanPushTheOpenedFolderAcrossAPageBoundary() async {
    var initial = true
    var cursors: [String] = []
    let model = PutioFileSearchModel(
      search: { _, _ in
        defer { initial = false }
        return Self.page(initial ? [1, 2] : [3, 1], "next")
      },
      continueSearch: { cursor in
        cursors.append(cursor)
        return Self.page([1, 2], "more")
      }, debounce: .zero)
    await model.apply(query: "Videos", filter: .folders, revision: 1)
    model.openingFolder(anchor)
    await model.apply(query: "Videos", filter: .folders, revision: 2)
    XCTAssertEqual(model.state, .loaded(Self.page([3, 1, 2], "more")))
    XCTAssertFalse(model.firstPageIDs.contains(anchor))
    XCTAssertEqual(cursors, ["next"])
    XCTAssertEqual(model.resultsRevision, 2)
    await model.apply(query: "Videos", filter: .folders, revision: 3)
    XCTAssertEqual(cursors, ["next"])
  }

  func testMissingFolderStopsAfterOneExtraPageAndLeavesFreshPagingAvailable() async {
    var initial = true
    var cursors: [String] = []
    let model = PutioFileSearchModel(
      search: { _, _ in Self.page(initial ? [1] : [4], "a") },
      continueSearch: { cursor in
        if initial { return Self.page([2]) }
        cursors.append(cursor)
        switch cursor {
        case "a": return Self.page([5], "b")
        case "b": return Self.page([6], "c")
        default: return Self.page([7])
        }
      }, debounce: .zero)
    await model.apply(query: "Videos", revision: 0)
    await model.loadMore()
    initial = false
    model.openingFolder(anchor)
    await model.apply(query: "Videos", revision: 1)
    XCTAssertEqual(cursors, ["a", "b"])
    XCTAssertEqual(model.state, .loaded(Self.page([4, 5, 6], "c")))
    await model.loadMore()
    XCTAssertEqual(model.state, .loaded(Self.page([4, 5, 6, 7])))
  }

  func testFailedContinuationRetainsTheLastCompleteListUntilRetry() async {
    var attempt = 0
    let model = PutioFileSearchModel(
      search: { _, _ in
        attempt += 1
        return Self.page([attempt * 10], "more")
      },
      continueSearch: { _ in
        if attempt == 2 { throw PutioRuntimeError.transient }
        return Self.page([2])
      }, debounce: .zero)
    await model.apply(query: "Videos", revision: 0)
    await model.loadMore()
    model.openingFolder(anchor)
    await model.apply(query: "Videos", revision: 1)
    XCTAssertEqual(model.state, .loaded(Self.page([10, 2])))
    XCTAssertEqual(model.refreshFailure?.kind, .transient)
    XCTAssertEqual(model.resultsRefreshRevision, 0)
    await model.refresh(query: "Videos", revision: 1)
    XCTAssertNil(model.refreshFailure)
    XCTAssertEqual(model.state, .loaded(Self.page([30, 2])))
    XCTAssertEqual(model.resultsRefreshRevision, 1)
  }

  func testCancelledContinuationCannotCommitEvenIfItReturnsAPage() async {
    var attempt = 0
    let model = PutioFileSearchModel(
      search: { _, _ in
        attempt += 1
        return Self.page([attempt * 10], "more")
      },
      continueSearch: { _ in
        if attempt == 2 { withUnsafeCurrentTask { $0?.cancel() } }
        return Self.page([2])
      }, debounce: .zero)
    await model.apply(query: "Videos", revision: 0)
    await model.loadMore()
    model.openingFolder(anchor)
    await Task { await model.apply(query: "Videos", revision: 1) }.value
    XCTAssertEqual(model.state, .loaded(Self.page([10, 2])))
    XCTAssertNil(model.refreshFailure)
    await model.apply(query: "Videos", revision: 1)
    XCTAssertEqual(model.state, .loaded(Self.page([30, 2])))
  }

  func testDifferentQueryOrFilterDoesNotReplayTheOldSearch() async {
    for (query, filter) in [("Notes", PutioFileSearchFilter.folders), ("Videos", .all)] {
      var initial = true
      let model = PutioFileSearchModel(
        search: { _, _ in
          defer { initial = false }
          return Self.page(initial ? [2] : [3], "more")
        },
        continueSearch: { _ in
          XCTFail("A new search restored an old result")
          return Self.page([2])
        }, debounce: .zero)
      await model.apply(query: "Videos", filter: .folders, revision: 0)
      model.openingFolder(anchor)
      await model.apply(query: query, filter: filter, revision: 1)
      XCTAssertEqual(model.state, .loaded(Self.page([3], "more")))
    }
  }
}
