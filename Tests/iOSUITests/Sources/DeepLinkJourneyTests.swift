import XCTest

final class DeepLinkJourneyTests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    try super.setUpWithError()
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = [
      "--putio-harness-scenario", "files-browser", "--putio-harness-deep-links",
    ]
    app.launchEnvironment["PUTIO_HARNESS_MEDIA_BASE_URL"] = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_HARNESS_MEDIA_BASE_URL"])
  }

  func testColdWarmAndSignedOutLinksUseExistingScreens() throws {
    try openCold("putio-dev:///files/410")
    signIn()
    XCTAssertTrue(element("link.loading").appears(within: 5))
    screenshot("runtime-deep-link-loading")
    XCTAssertTrue(app.staticTexts["Can’t open link"].appears(within: 10))
    screenshot("runtime-deep-link-error")
    app.buttons["link.retry"].tap()
    XCTAssertTrue(element("files.screen.410").appears(within: 10))
    XCTAssertTrue(element("files.item.411").exists)
    screenshot("runtime-deep-link-folder")

    try open("putio-dev:///link?code=ab12cd")
    let linkCode = app.textFields["security.link-code"]
    XCTAssertTrue(linkCode.appears(within: 10))
    XCTAssertEqual(linkCode.value as? String, "AB12CD", "the link did not prefill its code")
    // An account link returns the stack to its root.
    try open("putio-dev://put.io/settings")
    XCTAssertTrue(app.navigationBars["Account"].appears(within: 10))
    XCTAssertFalse(app.textFields["security.link-code"].exists)
    try open("io.put.dev.ios.vlc:///files/410")
    XCTAssertTrue(element("files.screen.410").appears(within: 10))
    try open("putio-dev:///files/411")
    XCTAssertTrue(element("video.error").appears(within: 10))
    app.buttons["Try again"].tap()
    app.answerResumePrompt()
    XCTAssertTrue(element("video.ready").appears(within: 15))
    try open("putio-dev://history")
    XCTAssertTrue(element("history.item.810").appears(within: 10))
    XCTAssertTrue(element("video.ready").disappears(within: 5))

    try open("putio-dev:///files/413")
    XCTAssertTrue(element("preview.screen.413").appears(within: 10))
    XCTAssertTrue(element("preview.document").appears(within: 10))
    app.buttons["preview.back"].tap()
    XCTAssertTrue(element("preview.screen.413").disappears(within: 5))
    // Nothing is queued, so the item link falls back to the Downloads list.
    try open("putio-dev:///downloads/411")
    XCTAssertTrue(element("downloads.screen").appears(within: 10))
    try open("putio-dev:///downloads/abc")
    XCTAssertTrue(
      app.staticTexts["This link can’t be opened in this app yet."].appears(within: 5))
    app.buttons["link.close"].tap()

    // The PDF lives in the root, so its link resets the Files stack to root.
    app.buttons["Files"].tap()
    XCTAssertTrue(element("files.screen.0").appears(within: 5))
    XCTAssertFalse(app.navigationBars.buttons["BackButton"].exists)
    element("files.item.410").tap()
    XCTAssertTrue(element("files.screen.410").appears(within: 5))

    app.terminate()
    app.launchArguments.append("--putio-harness-link-restoration")
    try openCold("putio-dev:///files/412")
    app.answerResumePrompt()
    XCTAssertTrue(element("video.error").appears(within: 10))
    app.buttons["Try again"].tap()
    XCTAssertTrue(element("video.ready").appears(within: 15))
    app.closeVideo()
    XCTAssertTrue(element("files.screen.0").appears(within: 5))
    XCTAssertFalse(app.navigationBars.buttons["BackButton"].exists)
    // Outwait the seeded restoration response to detect a late path overwrite.
    let staleRestoration = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == true"), object: element("files.screen.410"))
    staleRestoration.isInverted = true
    XCTAssertEqual(XCTWaiter.wait(for: [staleRestoration], timeout: 6), .completed)

    app.terminate()
    app.launchArguments.removeAll { $0 == "--putio-harness-link-restoration" }
    try openCold("putio-dev:///account")
    XCTAssertTrue(app.navigationBars["Account"].appears(within: 10))
    XCTAssertFalse(element("auth.sign-in").exists)
    signOut()
    try open("putio-dev://history")
    XCTAssertTrue(element("auth.sign-in").appears(within: 5))
    XCTAssertFalse(element("history.item.810").exists)
    signIn()
    XCTAssertTrue(element("history.item.810").appears(within: 10))
    try open("putio-dev:///account")
    signOut()

    app.terminate()
    try openCold("putio-dev:///link")
    signIn()
    XCTAssertTrue(app.textFields["security.link-code"].appears(within: 10))

    try open("putio-dev:///files/0")
    XCTAssertTrue(element("files.item.412").appears(within: 10))
    try open("putio-dev:///link")
    XCTAssertTrue(app.textFields["security.link-code"].appears(within: 10))
    XCTAssertTrue(app.textFields["security.link-code"].becomesHittable(within: 5))
    app.navigationBars.buttons["BackButton"].tap()
    XCTAssertTrue(app.navigationBars["Account"].appears(within: 5))
    signOut()

    app.terminate()
    app.launchArguments += [
      "--putio-harness-saved-credential-at-launch", "--putio-harness-restore-seconds", "6",
    ]
    try openCold("putio-dev://history")
    let restoring = app.staticTexts["Restoring your session…"].firstMatch
    XCTAssertTrue(restoring.appears(within: 10))
    screenshot("runtime-deep-link-restoring")
    XCTAssertTrue(element("history.item.810").appears(within: 15))
    XCTAssertFalse(restoring.exists)
    screenshot("runtime-deep-link-restored")
  }

  private func openCold(_ value: String) throws {
    app.open(try XCTUnwrap(URL(string: value)))
  }

  private func open(_ value: String) throws {
    XCTAssertEqual(app.state, .runningForeground)
    XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: value)))
  }

  private func signIn() {
    let button = element("auth.sign-in")
    XCTAssertTrue(button.appears(within: 10))
    button.tap()
  }

  private func signOut() {
    let button = app.revealed("auth.sign-out")
    XCTAssertTrue(button.appears(within: 5))
    button.tap()
    app.confirmSignOut()
    XCTAssertTrue(element("auth.sign-in").appears(within: 10))
  }

  private func element(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  private func screenshot(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
