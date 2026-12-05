import XCTest

final class TVPlaybackBoardCaptureTests: XCTestCase {
  private var app: XCUIApplication!
  private let remote = XCUIRemote.shared

  override func setUpWithError() throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchEnvironment["PUTIO_HARNESS_MEDIA_BASE_URL"] = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_HARNESS_MEDIA_BASE_URL"],
      "the harness serves the playback media")
  }

  func testPlayerBoard() {
    app.launchArguments = [
      "--putio-harness-scenario", "signed-in", "--putio-harness-tv-browse",
      "--putio-harness-subtitled-stream",
    ]
    app.launch()
    XCTAssertTrue(TVTabBar(app).open("Files"))
    remote.press(.down)
    XCTAssertTrue(element("files.item.412").waitForExistence(timeout: 15))
    XCTAssertTrue(focus("files.item.412"))
    remote.press(.select)

    XCTAssertTrue(element("video.ready").waitForExistence(timeout: 30))
    pause(3)
    remote.press(.select)
    XCTAssertTrue(waitUntil(timeout: 5) { self.element("video.rate").value as? String == "0" })
    pause(1.5)
    capture("rd-tvos-pb-01-player")
  }

  func testConvertingBoard() {
    app.launchArguments = [
      "--putio-harness-scenario", "signed-in", "--putio-harness-tv-browse",
      "--putio-harness-conversion-cancel",
    ]
    app.launch()
    XCTAssertTrue(TVTabBar(app).open("Files"))
    remote.press(.down)
    XCTAssertTrue(element("files.item.410").waitForExistence(timeout: 15))
    XCTAssertTrue(focus("files.item.410"))
    remote.press(.select)
    XCTAssertTrue(element("files.item.411").waitForExistence(timeout: 15))
    XCTAssertTrue(focus("files.item.411"))
    remote.press(.select)

    XCTAssertTrue(element("video.retry").waitForExistence(timeout: 30))
    XCTAssertTrue(waitUntil(timeout: 5) { self.hasFocus("video.retry") })
    remote.press(.select)
    XCTAssertTrue(element("video.conversion-progress").waitForExistence(timeout: 30))
    XCTAssertTrue(waitUntil(timeout: 5) { self.hasFocus("video.conversion.back") })
    XCTAssertTrue(showsScreenshotBackdrop())
    pause(1)
    capture("rd-tvos-pb-11-converting")
  }

  func testPlaybackErrorBoard() {
    app.launchArguments = [
      "--putio-harness-scenario", "signed-in", "--putio-harness-tv-browse",
      "--putio-harness-video-faults", "undecodable",
    ]
    app.launch()
    XCTAssertTrue(TVTabBar(app).open("Files"))
    remote.press(.down)
    XCTAssertTrue(element("files.item.412").waitForExistence(timeout: 15))
    XCTAssertTrue(focus("files.item.412"))
    remote.press(.right)
    XCTAssertTrue(focus("files.panel.startOver"))
    remote.press(.select)

    let title = element("video.failure.title")
    XCTAssertTrue(title.waitForExistence(timeout: 30))
    XCTAssertEqual(title.label, "Playback error")
    XCTAssertTrue(waitUntil(timeout: 5) { self.hasFocus("video.retry") })
    XCTAssertTrue(showsScreenshotBackdrop())
    pause(1)
    capture("rd-tvos-pb-17-error")
  }

  private func showsScreenshotBackdrop() -> Bool {
    waitUntil(timeout: 10) { self.element("video.backdrop").value as? String == "screenshot" }
  }

  private func capture(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func element(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  private func hasFocus(_ identifier: String) -> Bool {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", identifier))
      .firstMatch.exists
  }

  private func focus(_ identifier: String) -> Bool {
    for direction in [XCUIRemote.Button.down, .up] {
      for _ in 0..<10 {
        if waitUntil(timeout: 0.75, { self.hasFocus(identifier) }) { return true }
        remote.press(direction)
      }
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
}
