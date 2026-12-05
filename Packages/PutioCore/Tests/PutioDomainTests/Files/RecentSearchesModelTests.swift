import Foundation
import XCTest

@testable import PutioDomain

@MainActor
final class RecentSearchesModelTests: XCTestCase {
  private var stored = PutioRecentSearches(enabled: true, terms: [])
  private var saved: [[String]] = []
  private var loadFails = false
  private var saveFails = false
  private var generation: UInt64 = 1
  private var holdNextLoad: AsyncStream<Void>?

  private func makeModel() -> PutioRecentSearchesModel {
    PutioRecentSearchesModel(
      actions: PutioRecentSearchActions(
        load: { [unowned self] in
          if let hold = holdNextLoad {
            holdNextLoad = nil
            for await _ in hold { break }
          }
          if loadFails { throw PutioRuntimeError.transient }
          return stored
        },
        save: { [unowned self] terms in
          if saveFails { throw PutioRuntimeError.transient }
          stored.terms = terms
          saved.append(terms)
        },
        session: { [unowned self] in generation }))
  }

  func testASixthSearchEvictsTheOldestAndARepeatMovesToTheTop() async {
    let model = makeModel()
    await model.load()

    for query in ["one", "two", "three", "four", "five", "six"] {
      await model.record(query)
    }
    XCTAssertEqual(model.terms, ["six", "five", "four", "three", "two"])

    await model.record("  four ")
    XCTAssertEqual(model.terms, ["four", "six", "five", "three", "two"])
    XCTAssertEqual(stored.terms, model.terms)
  }

  func testAnEmptyQueryIsNotRecorded() async {
    let model = makeModel()
    await model.load()

    await model.record("   ")

    XCTAssertEqual(saved, [])
  }

  func testRemoveAndClearRewriteTheStoredList() async {
    stored.terms = ["low tide", "northbound", "mp3"]
    let model = makeModel()
    await model.load()

    await model.remove("northbound")
    XCTAssertEqual(model.terms, ["low tide", "mp3"])

    await model.clear()
    XCTAssertEqual(model.terms, [])
    XCTAssertEqual(saved, [["low tide", "mp3"], []])
  }

  func testHistoryOffShowsNothingAndRecordsNothing() async {
    stored = PutioRecentSearches(enabled: false, terms: ["northbound"])
    let model = makeModel()
    await model.load()

    await model.record("tide")

    XCTAssertEqual(model.terms, [])
    XCTAssertEqual(saved, [])
  }

  func testAFailedLoadKeepsTheLastLoadedList() async {
    stored.terms = ["northbound"]
    let model = makeModel()
    await model.load()

    loadFails = true
    await model.load()

    XCTAssertEqual(model.terms, ["northbound"])
  }

  func testAFailedWriteKeepsTheListAndReportsIt() async {
    stored.terms = ["northbound", "mp3"]
    let model = makeModel()
    await model.load()

    saveFails = true
    await model.remove("mp3")

    XCTAssertEqual(model.terms, ["northbound", "mp3"])
    XCTAssertNotNil(model.editFailure)
    model.clearEditFailure()
    XCTAssertNil(model.editFailure)
  }

  func testASearchSubmittedOfflineRecordsNothingAndReportsNothing() async {
    stored.terms = ["northbound"]
    let model = makeModel()
    await model.load()

    loadFails = true
    await model.record("tide")
    XCTAssertEqual(model.terms, ["northbound"])
    XCTAssertNil(model.editFailure)

    await model.remove("northbound")
    XCTAssertEqual(model.terms, ["northbound"])
    XCTAssertNotNil(model.editFailure)
  }

  func testAnEditQueuedBeforeAnAccountSwitchNeverTouchesTheNewAccount() async {
    stored.terms = ["northbound"]
    let pause = AsyncStream<Void>.makeStream()
    holdNextLoad = pause.stream
    let model = makeModel()

    let first = Task { await model.record("private query") }
    let second = Task { await model.clear() }
    while holdNextLoad != nil { await Task.yield() }
    generation += 1
    pause.continuation.yield()
    await first.value
    await second.value

    XCTAssertEqual(saved, [])
    XCTAssertEqual(stored.terms, ["northbound"])
  }

  func testAnEditAppliesToWhatAnotherClientStoredSinceTheLoad() async {
    stored.terms = ["northbound"]
    let model = makeModel()
    await model.load()

    stored.terms = ["static bloom", "northbound"]
    await model.record("tide")

    XCTAssertEqual(model.terms, ["tide", "static bloom", "northbound"])
  }

  func testStoredDuplicatesAndBlanksCollapse() async {
    stored.terms = ["a", " ", "b", "a", "c", "d", "e", "f"]
    let model = makeModel()

    await model.load()

    XCTAssertEqual(model.terms, ["a", "b", "c", "d", "e"])
  }
}
