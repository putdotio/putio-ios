import XCTest

final class DeepSearchReturnJourneyTests: XCTestCase {
  func testReturnAfterMatchingFolderCreation() throws {
    try checkReturn(creating: "Videos New", matches: true)
  }

  func testReturnAfterUnrelatedFolderCreation() throws {
    try checkReturn(creating: "Notes", matches: false)
  }

  private func checkReturn(creating name: String, matches: Bool) throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--putio-harness-scenario", "files-browser"]
    app.launchEnvironment["PUTIO_HARNESS_MEDIA_BASE_URL"] = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_HARNESS_MEDIA_BASE_URL"])
    app.launch()
    func item(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    func tap(_ element: XCUIElement) {
      XCTAssertTrue(element.becomesTappable(within: 10), "Action did not become tappable")
      element.tap()
    }
    func capture(_ name: String) {
      let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      image.name = (matches ? "matching-" : "unrelated-") + name
      image.lifetime = .keepAlways
      add(image)
    }
    let field = app.searchFields.firstMatch
    let chip = app.buttons["files.search-filter.folders"]
    let anchor = item("files.search-item.410")
    let first = item("files.search-item.7000")
    let fresh = item("files.search-item.415")
    let requests = item("search.requests")
    func checkQuery() {
      XCTAssertTrue(field.appears(within: 10))
      XCTAssertEqual(field.value as? String, "Videos")
      XCTAssertTrue(chip.isSelected)
    }
    func reachAnchor() {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.77))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.31))
      for _ in 0..<20 {
        if anchor.isHittable && anchor.frame.midY < app.frame.height * 0.8 { break }
        start.press(
          forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
      }
      XCTAssertTrue(anchor.becomesTappable(within: 5))
      XCTAssertFalse(first.isHittable)
    }
    tap(app.buttons["auth.sign-in"])
    tap(app.buttons["Search"])
    tap(field)
    field.typeText("Videos\n")
    XCTAssertTrue(first.appears(within: 10))
    tap(chip)
    XCTAssertTrue(first.appears(within: 10))
    XCTAssertTrue(app.staticTexts["60 results"].appears(within: 10))
    reachAnchor()
    checkQuery()
    let y = anchor.frame.midY
    let initial = try XCTUnwrap(requests.value as? String)
    XCTAssertTrue(initial.hasSuffix("Videos|FOLDER"), initial)
    capture("deep-before")

    tap(anchor)
    XCTAssertTrue(item("files.screen.410").appears(within: 10))
    tap(app.navigationBars.buttons["BackButton"])
    checkQuery()
    XCTAssertTrue(anchor.appears(within: 10))
    XCTAssertTrue(anchor.isHittable)
    XCTAssertEqual(anchor.frame.midY, y, accuracy: 2)
    XCTAssertEqual(requests.value as? String, initial)
    capture("deep-control")

    tap(anchor)
    XCTAssertTrue(item("files.screen.410").appears(within: 10))
    tap(app.buttons["files.menu"])
    tap(app.buttons["New folder"])
    let alert = app.putioAlert("New folder")
    XCTAssertTrue(alert.appears(within: 5))
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 5))
    app.typeText(name)
    tap(alert.buttons["Create"])
    XCTAssertTrue(item("files.item.415").appears(within: 10))
    XCTAssertTrue(item("files.item.415").label.contains(name))
    tap(app.navigationBars.buttons["BackButton"])
    checkQuery()
    let refreshed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", initial + ";Videos|FOLDER"), object: requests)
    XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 10), .completed)
    let refreshedRow = item("files.search-item.7049")
    let updated = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label CONTAINS %@", "Videos Archive 50 updated"),
      object: refreshedRow)
    XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed)
    checkQuery()
    XCTAssertTrue(anchor.appears(within: 5))
    XCTAssertTrue(anchor.isHittable)
    XCTAssertEqual(anchor.frame.midY, y, accuracy: 2)
    capture("deep-after")

    for _ in 0..<12 where !first.isHittable { app.swipeDown() }
    XCTAssertTrue(first.becomesHittable(within: 5))
    XCTAssertEqual(fresh.exists, matches)
    XCTAssertEqual(item("files.search-total").label, matches ? "61 results" : "60 results")
    if matches { XCTAssertTrue(fresh.label.contains(name)) }
    capture("deep-fresh")
  }
}
