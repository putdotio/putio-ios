import XCTest

final class FilteredSearchJourneyTests: XCTestCase {
  private func search(_ query: String) throws -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--putio-harness-scenario", "files-browser"]
    app.launchEnvironment["PUTIO_HARNESS_MEDIA_BASE_URL"] = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_HARNESS_MEDIA_BASE_URL"])
    app.launch()
    let signIn = app.buttons["auth.sign-in"]
    XCTAssertTrue(signIn.becomesTappable(within: 10))
    signIn.tap()
    XCTAssertTrue(app.buttons["Search"].becomesTappable(within: 10))
    app.buttons["Search"].tap()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.becomesHittable(within: 5))
    field.tap()
    field.typeText(query + "\n")
    return app
  }

  func testShowAllResultsKeepsQuery() throws {
    let app = try search("Movies")
    app.filterMoviesByVideos()
    capture("runtime-search-filtered-empty")

    app.buttons["files.search-show-all"].tap()
    XCTAssertTrue(app.moviesFolder.appears(within: 10))
    XCTAssertEqual(app.searchFields.firstMatch.value as? String, "Movies")
    XCTAssertTrue(app.buttons["files.search-filter.all"].isSelected)
    XCTAssertFalse(app.buttons["files.search-show-all"].exists)
    capture("runtime-search-all-results")
  }

  func testFilterFailureRetriesBeforeOfferingAllResults() throws {
    let app = try search("no-matching-file")
    let nothing = app.staticTexts["Nothing matches"]
    let showAll = app.buttons["files.search-show-all"]
    XCTAssertTrue(nothing.appears(within: 10))
    XCTAssertFalse(showAll.exists)
    app.buttons["files.search-filter.videos"].tap()
    let retry = app.buttons["files.search-retry"]
    XCTAssertTrue(retry.becomesTappable(within: 10))
    XCTAssertFalse(showAll.exists)
    retry.tap()
    XCTAssertTrue(showAll.becomesTappable(within: 10))
    showAll.tap()
    XCTAssertTrue(nothing.appears(within: 10))
    XCTAssertFalse(showAll.exists)
  }

  private func capture(_ name: String) {
    let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    image.name = name
    image.lifetime = .keepAlways
    add(image)
  }
}

extension XCUIApplication {
  fileprivate var moviesFolder: XCUIElement {
    descendants(matching: .any)["files.search-item.498"].firstMatch
  }

  func filterMoviesByVideos() {
    XCTAssertTrue(moviesFolder.appears(within: 10))
    let videos = buttons["files.search-filter.videos"]
    videos.tap()
    let showAll = buttons["files.search-show-all"]
    XCTAssertTrue(showAll.becomesTappable(within: 10))
    XCTAssertEqual(showAll.label, "Show all results")
    XCTAssertTrue(videos.isSelected)
    XCTAssertFalse(moviesFolder.exists)
    XCTAssertTrue(staticTexts["No matching videos"].exists)
    XCTAssertTrue(staticTexts["Try searching all file types."].exists)
    XCTAssertFalse(staticTexts["Nothing matches"].exists)
  }
}
