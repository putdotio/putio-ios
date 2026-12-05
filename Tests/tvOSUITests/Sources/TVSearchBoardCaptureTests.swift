import XCTest

final class TVSearchBoardCaptureTests: XCTestCase {
  private var app: XCUIApplication!
  private let remote = XCUIRemote.shared

  override func setUp() {
    continueAfterFailure = false
    app = XCUIApplication()
  }

  func testSearchStartBoard() {
    let field = openSearch()
    XCTAssertTrue(element("search.start").waitForExistence(timeout: 10))
    pause(1)
    capture("rd-tvos-srch-01-start")
    let missing = "glass orchard 4k"
    field.typeText(missing)
    XCTAssertTrue(element("search.empty").waitForExistence(timeout: 10))
    pause(1)
    capture("rd-tvos-srch-07-none")
    field.typeText(
      String(repeating: XCUIKeyboardKey.delete.rawValue, count: missing.count)
        + "Paper Satellites The Complete Directors Commentary Edition")
    XCTAssertTrue(label(containing: "Paper Satellites The").waitForExistence(timeout: 10))
    pause(1)
    capture("rd-tvos-srch-09-long-query")
  }

  func testSearchRecentAndResultBoards() {
    let field = openSearch(["--putio-harness-search-history", "seeded"])
    XCTAssertTrue(element("search.recent.static bloom").waitForExistence(timeout: 10))
    XCTAssertEqual(
      element("search.recent.northbound").frame.minY - element("search.recent.low tide").frame.minY,
      98, accuracy: 1)
    pause(1)
    capture("rd-tvos-srch-02-recent")
    XCTAssertTrue(focus("search.recent.northbound", moving: .down, limit: 8))
    remote.press(.select, forDuration: 1.2)
    XCTAssertTrue(menuItem("Remove from recent searches").waitForExistence(timeout: 5))
    pause(1)
    capture("rd-tvos-srch-03-recent-menu")
    remote.press(.menu)
    pause(1)

    XCTAssertTrue(focusKeyboard())
    field.typeText("orchard")
    XCTAssertTrue(element("search.more-retry").waitForExistence(timeout: 10))
    XCTAssertTrue(focus("search.more-retry", moving: .down, limit: 6))
    remote.press(.select)
    XCTAssertTrue(element("search.item.411").waitForExistence(timeout: 10))
    XCTAssertTrue(focus("search.item.411", moving: .down, limit: 6))
    XCTAssertTrue(element("search.panel").waitForExistence(timeout: 5))
    pause(1)
    assertPanelClearsKeyboard()
    XCTAssertTrue(element("search.panel.length").waitForExistence(timeout: 5))
    capture("rd-tvos-srch-05-results")
    remote.press(.right)
    XCTAssertTrue(focus("search.panel.play", moving: .up, limit: 6))
    XCTAssertTrue(element("search.panel.length").exists)
    XCTAssertFalse(element("search.panel.subtitles").exists)
    pause(1)
    assertPanelClearsKeyboard()
    capture("rd-tvos-srch-06-result-actions")
  }

  func testSearchingBoard() {
    let field = openSearch(["--putio-harness-hold-search"])
    field.typeText("bunny")
    XCTAssertTrue(waitUntil(timeout: 10) { self.app.activityIndicators.count > 0 })
    pause(1)
    capture("rd-tvos-srch-04-searching")
  }

  func testOfflineBoard() {
    let field = openSearch([
      "--putio-harness-search-history", "seeded", "--putio-harness-search-offline",
    ])
    field.typeText("northbound")
    XCTAssertTrue(element("search.retry").waitForExistence(timeout: 10))
    XCTAssertTrue(focus("search.retry", moving: .down, limit: 6))
    pause(1)
    capture("rd-tvos-srch-08-offline")
  }

  private func openSearch(_ arguments: [String] = []) -> XCUIElement {
    app.launchArguments = ["--putio-harness-scenario", "signed-in"] + arguments
    app.launch()
    XCTAssertTrue(TVTabBar(app).open("Search"))
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    pause(1)
    for _ in 0..<3 {
      remote.press(.down)
      if app.keyboards.firstMatch.waitForExistence(timeout: 3) { break }
    }
    return field
  }

  private func focusKeyboard() -> Bool {
    let keyboard = app.keyboards.firstMatch
    for _ in 0..<8 {
      if waitUntil(timeout: 2, { keyboard.exists && keyboard.hasFocus }) { return true }
      remote.press(.up)
    }
    return keyboard.exists && keyboard.hasFocus
  }

  private func assertPanelClearsKeyboard() {
    let panel = element("search.panel").frame
    let keyboard = app.keyboards.firstMatch.frame
    XCTAssertGreaterThanOrEqual(
      panel.minY, keyboard.maxY, "the result panel starts below the keyboard row")
    for action in element("search.panel").buttons.allElementsBoundByIndex {
      XCTAssertLessThanOrEqual(
        action.frame.maxY, panel.maxY, "\(action.identifier) fits inside the panel")
    }
  }

  private func menuItem(_ title: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label == %@", title)).firstMatch
  }

  private func element(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  private func label(containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
      .firstMatch
  }

  private func hasFocus(_ identifier: String) -> Bool {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", identifier))
      .firstMatch.exists
  }

  private func focus(_ identifier: String) -> Bool {
    focus(identifier, moving: .down, limit: 14) || focus(identifier, moving: .up, limit: 20)
  }

  private func focus(
    _ identifier: String, moving direction: XCUIRemote.Button, limit: Int
  ) -> Bool {
    for _ in 0..<limit {
      if waitUntil(timeout: 0.75, { self.hasFocus(identifier) }) { return true }
      remote.press(direction)
    }
    return waitUntil(timeout: 1.5) { self.hasFocus(identifier) }
  }

  private func pause(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
  }

  private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    }
    return condition()
  }

  private func capture(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
