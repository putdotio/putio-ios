import XCTest

@testable import PutioDomain

@MainActor
final class SearchCopyTests: XCTestCase {
  func testNothingMatchesNamesTheWholeTerm() async {
    let long = "  paper satellites the complete directors commentary edition \n"
    let nothing = PutioSearchResultPresentation.nothingMatches(long)
    XCTAssertEqual(nothing.copy.title, "Nothing matches")
    XCTAssertEqual(nothing.term, "paper satellites the complete directors commentary edition")
    XCTAssertEqual(
      nothing.copy.message,
      "No files or folders named \(PutioSearchResultPresentation.termMark). Try fewer words.")
  }

  func testIOSSearchStatesKeepTheirBoardCopy() async throws {
    XCTAssertEqual(PutioSearchResultPresentation.start.title, "Find your files")
    XCTAssertNil(PutioSearchResultPresentation.start.kaomoji)
    let failure = try XCTUnwrap(
      PutioBrowserErrorPresentation(error: PutioRuntimeError.transient))
    XCTAssertEqual(PutioSearchResultPresentation.failed(failure).title, "Couldn’t search")
    XCTAssertEqual(PutioSearchResultPresentation.nothingMatches("x").copy.kaomoji, .shrug)
  }

  func testOfflineSearchAsksForARetry() async throws {
    let failure = try XCTUnwrap(
      PutioBrowserErrorPresentation(error: PutioFolderLoadError.offline))
    XCTAssertEqual(
      PutioSearchResultPresentation.failed(failure).message,
      "Check your connection and try again.")
  }

  func testRecentSearchesAndPinnedCopy() async {
    XCTAssertEqual(
      PutioRecentSearchesCopy.remove("northbound"), "Remove northbound from recent searches")
    XCTAssertEqual(PutioPinnedCopy.location("Movies"), "in Movies")
    XCTAssertEqual(PutioHomeCopy.itemCount(1), "1 item")
    XCTAssertEqual(PutioHomeCopy.itemCount(6), "6 items")
  }
}
