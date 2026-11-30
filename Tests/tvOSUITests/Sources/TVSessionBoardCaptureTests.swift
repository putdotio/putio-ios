import XCTest

final class TVSessionBoardCaptureTests: XCTestCase {
  func testOfflineBoard() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--putio-harness-scenario", "device-sign-in",
      "--putio-harness-saved-credential-at-launch", "--putio-harness-restore-offline-once",
      "--putio-harness-restore-seconds", "30",
    ]
    app.launch()

    XCTAssertTrue(app.staticTexts["auth.failure"].waitForExistence(timeout: 45))
    let retry = app.buttons["auth.retry"]
    XCTAssertTrue(retry.waitForExistence(timeout: 5))
    XCTAssertTrue(waitUntil(timeout: 5) { retry.hasFocus })
    RunLoop.current.run(until: Date().addingTimeInterval(1))
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "rd-tvos-ses-06-offline"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testWaitingBoard() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--putio-harness-scenario", "signed-out"]
    app.launch()

    XCTAssertTrue(app.staticTexts["auth.awaiting-approval"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any)["auth.qr-code"].waitForExistence(timeout: 10))
    let newCode = app.buttons["auth.new-code"]
    XCTAssertTrue(waitUntil(timeout: 5) { newCode.hasFocus })
    XCTAssertEqual(app.staticTexts["auth.title"].frame.minY, 230, accuracy: 8)
    XCTAssertEqual(app.staticTexts["With your phone"].frame.minY, 450, accuracy: 8)
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "rd-tvos-ses-02-waiting"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testCodeExpiredBoard() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--putio-harness-scenario", "device-sign-in"]
    app.launch()

    XCTAssertTrue(
      app.descendants(matching: .any)["auth.code-expired"].waitForExistence(timeout: 25))
    let newCode = app.buttons["auth.new-code"]
    XCTAssertTrue(waitUntil(timeout: 5) { newCode.hasFocus })
    RunLoop.current.run(until: Date().addingTimeInterval(1))
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "rd-tvos-ses-04-code-expired"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    }
    return condition()
  }
}
