import XCTest

/// Captures each rd-tvos-acc board's state on the Apple TV simulator against
/// the seeded API, named after its board.
final class AccountBoardCaptureTests: XCTestCase {
  private var app: XCUIApplication!
  private let remote = XCUIRemote.shared

  override func setUp() {
    continueAfterFailure = false
    app = XCUIApplication()
  }

  func testAccountBoards() {
    openAccount()

    XCTAssertTrue(focus("account.manage-trash"))
    attach("rd-tvos-acc-01-account")
    XCTAssertTrue(focus("account.trash"))
    attach("rd-tvos-acc-02-trash-toggle")

    XCTAssertTrue(focus("account.default-sort"))
    remote.press(.select)
    pause(2)
    attach("rd-tvos-acc-03-default-sort")
    remote.press(.menu)
    pause(1)

    XCTAssertTrue(focus("account.resume"))
    XCTAssertTrue(waitUntil(timeout: 2, listTopIsWhole), "the scrolled list cuts its top row")
    attach("rd-tvos-acc-04-playback")
    remote.press(.select)
    XCTAssertTrue(element("account.resume-disable-confirm").waitForExistence(timeout: 5))
    pause(1)
    attach("rd-tvos-acc-05-resume-off")
    remote.press(.menu)
    XCTAssertTrue(waitUntil(timeout: 5) { !self.element("account.resume-disable-confirm").exists })

    XCTAssertTrue(focus("account.proxy"))
    remote.press(.select)
    let retry = menuItem("Try again")
    if retry.waitForExistence(timeout: 5) {
      XCTAssertTrue(focusMenuItem(retry))
      remote.press(.select)
      pause(2)
      XCTAssertTrue(focus("account.proxy"))
      remote.press(.select)
    }
    XCTAssertTrue(menuItem("edge").waitForExistence(timeout: 10))
    pause(1)
    attach("rd-tvos-acc-06-proxy")
    remote.press(.menu)
    pause(1)

    XCTAssertTrue(focus("account.subtitle-selection"))
    XCTAssertTrue(waitUntil(timeout: 2, listTopIsWhole), "the scrolled list cuts its top row")
    attach("rd-tvos-acc-07-subtitles")

    XCTAssertTrue(focus("account.privacy"))
    remote.press(.select)
    XCTAssertTrue(element("privacy.diagnostics").waitForExistence(timeout: 10))
    pause(1)
    attach("rd-tvos-acc-08-privacy")
    XCTAssertTrue(leave("privacy.diagnostics"))
    XCTAssertTrue(element("account.privacy").waitForExistence(timeout: 10))

    XCTAssertTrue(focus("account.app-info", moving: .down, limit: 16))
    XCTAssertTrue(waitUntil(timeout: 2, listTopIsWhole), "the scrolled list cuts its top row")
    attach("rd-tvos-acc-09-app-info")
    XCTAssertTrue(focus("account.manage-account", moving: .down, limit: 8))
    XCTAssertTrue(waitUntil(timeout: 2, listTopIsWhole), "the scrolled list cuts its top row")
    attach("rd-tvos-acc-10-manage")

    XCTAssertTrue(focus("auth.sign-out", moving: .down, limit: 8))
    remote.press(.select)
    XCTAssertTrue(element("auth.sign-out-confirm").waitForExistence(timeout: 5))
    pause(1)
    attach("rd-tvos-acc-11-sign-out")
    remote.press(.menu)
    XCTAssertTrue(waitUntil(timeout: 5) { !self.element("auth.sign-out-confirm").exists })

    XCTAssertTrue(focus("account.show-home", moving: .up, limit: 24))
    remote.press(.select)
    XCTAssertTrue(waitUntil(timeout: 5) { !TVTabBar(self.app).item("Home").exists })
    attach("rd-tvos-acc-14-show-home-off")
    XCTAssertTrue(focus("account.show-home"))
    remote.press(.select)
    XCTAssertTrue(TVTabBar(app).item("Home").waitForExistence(timeout: 5))
  }

  func testLicenseTextBoard() {
    openAccount()
    XCTAssertTrue(focus("account.licenses", moving: .down, limit: 24))
    remote.press(.select)
    XCTAssertTrue(element("licenses.FFmpeg").waitForExistence(timeout: 10))
    pause(1)
    attach("rd-tvos-acc-17-licenses")
    XCTAssertTrue(focus("licenses.FFmpeg", moving: .down, limit: 6))
    remote.press(.select)
    XCTAssertTrue(element("licenses.text-body").waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["GNU LESSER GENERAL PUBLIC LICENSE"].waitForExistence(timeout: 5))
    pause(1)
    attach("rd-tvos-acc-16-license-text")
    remote.press(.down)
    remote.press(.down)
    remote.press(.menu)
    XCTAssertTrue(
      element("licenses.FFmpeg").waitForExistence(timeout: 10), "Back left the text open")
  }

  func testAlmostFullStorage() {
    openAccount(arguments: ["--putio-harness-account-storage-almost-full"])
    XCTAssertTrue(element("account.storage-warning").waitForExistence(timeout: 10))
    XCTAssertTrue(focus("account.manage-trash"))
    attach("rd-tvos-acc-13-storage-full")
  }

  /// The fixture fails the first autoplay save.
  func testSaveFailure() {
    openAccount(arguments: ["--putio-harness-account-settings", "fail-load"])
    XCTAssertTrue(focus("account.autoplay"))
    remote.press(.select)
    XCTAssertTrue(
      app.staticTexts["Couldn’t save this setting"].waitForExistence(timeout: 10),
      "a failed save must say so")
    attach("rd-tvos-acc-12-save-failed")
  }

  func testLoadFailureBoard() {
    app.launchArguments = [
      "--putio-harness-scenario", "signed-in", "--putio-harness-account-settings", "fail-loads",
    ]
    app.launch()
    XCTAssertTrue(TVTabBar(app).open("Account"))
    XCTAssertTrue(element("account.settings-failed").waitForExistence(timeout: 15))
    remote.press(.down)
    XCTAssertTrue(
      waitUntil(timeout: 5) { self.app.buttons["Try again"].hasFocus }, "Try again took no focus")
    pause(1)
    attach("rd-tvos-acc-15-error")
  }

  func testPlayedThresholdBoards() {
    openAccount()
    XCTAssertTrue(focus("account.played-threshold"))
    XCTAssertEqual(element("account.played-threshold").value as? String, "90%")
    XCTAssertTrue(
      app.staticTexts["Videos and audio count as played once you pass this point."]
        .waitForExistence(timeout: 5), "the panel does not explain Mark as played after")
    XCTAssertTrue(waitUntil(timeout: 2, listTopIsWhole), "the scrolled list cuts its top row")
    attach("rd-tvos-acc-18-played-after")
    remote.press(.select)
    let standard = menuItem("90% (default)")
    XCTAssertTrue(standard.waitForExistence(timeout: 5), "the menu has no default 90%")
    XCTAssertTrue(focusMenuItem(standard), "the menu did not open on 90%")
    pause(1)
    attach("rd-tvos-acc-19-played-after-menu")
    remote.press(.menu)
    XCTAssertTrue(waitUntil(timeout: 5) { !standard.exists }, "Back left the menu open")
  }

  private func openAccount(arguments: [String] = []) {
    app.launchArguments = ["--putio-harness-scenario", "signed-in"] + arguments
    app.launch()
    XCTAssertTrue(TVTabBar(app).open("Account"))
    remote.press(.down)
    XCTAssertTrue(element("account.username").waitForExistence(timeout: 15))
  }

  /// A system menu's item: menus drop the identifiers of their buttons, so
  /// items are found by title.
  private func menuItem(_ title: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label == %@", title)).firstMatch
  }

  /// Menus open on their checked item; moving past an end closes them, so
  /// focus walks down only.
  private func focusMenuItem(_ item: XCUIElement) -> Bool {
    let isFocused = {
      item.hasFocus
        || item.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true"))
          .firstMatch.exists
    }
    for _ in 0..<6 {
      if waitUntil(timeout: 1, isFocused) { return true }
      guard item.exists else { return false }
      remote.press(.down)
    }
    return isFocused()
  }

  private func leave(_ identifier: String) -> Bool {
    for _ in 0..<3 {
      remote.press(.menu)
      if waitUntil(timeout: 3, { !self.element(identifier).exists }) { return true }
    }
    return false
  }

  private func element(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  /// Account's menus never report `hasFocus`; the panel names the row they
  /// focus instead.
  private func hasFocus(_ identifier: String) -> Bool {
    if Self.menuRows.contains(identifier) {
      return app.descendants(matching: .any)["account.panel.\(identifier)"].exists
        && !app.descendants(matching: .any)
          .matching(NSPredicate(format: "identifier BEGINSWITH 'account.' AND hasFocus == true"))
          .firstMatch.exists
    }
    return app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", identifier))
      .firstMatch.exists
  }

  private static let menuRows: Set<String> = [
    "account.default-sort", "account.proxy", "account.played-threshold",
  ]

  private func focus(_ identifier: String) -> Bool {
    focus(identifier, moving: .down, limit: 12) || focus(identifier, moving: .up, limit: 24)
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

  private func listTopIsWhole() -> Bool {
    let list = app.scrollViews.containing(
      NSPredicate(format: "identifier BEGINSWITH 'account.'")
    ).firstMatch
    let top = list.frame.minY
    guard let snapshot = try? list.snapshot() else { return false }
    return !Self.partFrames(in: snapshot).contains { $0.minY < top - 1 && $0.maxY > top + 1 }
  }

  private static func partFrames(in snapshot: any XCUIElementSnapshot) -> [CGRect] {
    snapshot.children.flatMap { child in
      let own = [.button, .staticText].contains(child.elementType) ? [child.frame] : []
      return own + partFrames(in: child)
    }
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

  private func attach(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
