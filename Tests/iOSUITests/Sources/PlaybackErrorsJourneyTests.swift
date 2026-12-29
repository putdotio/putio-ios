import XCTest

final class PlaybackErrorsJourneyTests: XCTestCase {
  private var app: XCUIApplication!

  func testExpiredAccessAndALostConnectionRecoverWithTryAgainAtTheSavedPosition() throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = [
      "--putio-harness-scenario", "files-browser",
      "--putio-harness-video-faults", "forbidden,forbidden,refused,forbidden,none",
    ]
    app.launchEnvironment["PUTIO_HARNESS_MEDIA_BASE_URL"] = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_HARNESS_MEDIA_BASE_URL"])
    app.launch()
    let signIn = element("auth.sign-in")
    XCTAssertTrue(signIn.appears(within: 10), "sign-in screen never appeared")
    signIn.tap()
    let rootVideo = element("files.item.412")
    XCTAssertTrue(rootVideo.appears(within: 10), "the root video never appeared")
    rootVideo.tap()
    app.answerResumePrompt()

    let error = element("video.error")
    let failures = element("video.reported-failures")
    XCTAssertTrue(error.appears(within: 15), "a second 403 did not show an error")
    XCTAssertEqual(failures.value as? String, "accessExpired,accessExpired")
    XCTAssertTrue(app.staticTexts["Couldn’t play this video"].appears(within: 5))
    XCTAssertTrue(
      app.staticTexts["Playback access expired. Try again to refresh it."].appears(within: 5))
    assertKeepsCloseAndFileName()
    addScreenshot(named: "runtime-video-access-expired")

    let retry = app.buttons["Try again"]
    retry.tap()
    XCTAssertTrue(
      app.staticTexts["Connection lost"].appears(within: 15), "a refused stream did not say so")
    XCTAssertTrue(app.staticTexts["Check your connection and try again."].appears(within: 5))
    XCTAssertTrue(waitForValue(failures, "accessExpired,accessExpired,connectionLost"))
    assertKeepsCloseAndFileName()
    addScreenshot(named: "runtime-video-connection-lost")

    retry.tap()
    let ready = element("video.ready")
    XCTAssertTrue(ready.appears(within: 15), "Try again never played after one silent refetch")
    XCTAssertFalse(error.exists, "the silent refetch showed an error")
    XCTAssertEqual(
      failures.value as? String, "accessExpired,accessExpired,connectionLost,accessExpired",
      "the last load did not get its 403 before playing")
    XCTAssertEqual(element("video.resume-position").value as? String, "520")
    let position = element("video.current-position")
    let resumed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value.integerValue >= 520"), object: position)
    XCTAssertEqual(
      XCTWaiter.wait(for: [resumed], timeout: 10), .completed,
      "Try again did not resume at the saved position")
    addScreenshot(named: "runtime-video-recovered")
  }

  func testRetryDownloadedVideo() throws {
    try retryDownload(original: false)
  }

  func testRetryDownloadedOriginalAtLargeText() throws {
    try retryDownload(original: true)
  }

  private func retryDownload(original: Bool) throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = [
      "--putio-harness-scenario", "files-browser", "--putio-harness-network-cut",
      "--putio-harness-downloads", original ? "corrupt-original" : "corrupt",
      "--putio-harness-video-faults", original ? "none" : "refused,none",
    ]
    if original { app.launchArguments.append("--putio-harness-accessibility") }
    app.launchEnvironment["PUTIO_HARNESS_MEDIA_BASE_URL"] = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_HARNESS_MEDIA_BASE_URL"])
    app.launch()
    app.signInIfAsked()
    let downloads = app.buttons["Downloads"]
    XCTAssertTrue(downloads.appears(within: 15))
    downloads.tap()
    let item = app.buttons["downloads.item.441"].firstMatch
    XCTAssertTrue(item.appears(within: 10))
    item.tap()

    let retry = app.buttons["Try again"]
    let online = app.buttons["Play online"]
    let message = app.staticTexts["Try the downloaded copy again."]
    let failures = element("video.reported-failures")
    let name = original ? "original" : "download"
    for attempt in 1...5 {
      let reported = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in
          (failures.value as? String)?.split(separator: ",").count == attempt
        }, object: failures)
      XCTAssertEqual(XCTWaiter.wait(for: [reported], timeout: 15), .completed)
      XCTAssertTrue(message.appears(within: 5))
      XCTAssertTrue(app.descendants(matching: .any)["Couldn’t play this video"].exists)
      XCTAssertTrue(retry.isHittable)
      XCTAssertTrue(app.videoClose.isHittable)
      if attempt == 3 {
        XCTAssertFalse(online.exists)
        try auditRecovery()
        addScreenshot(named: "runtime-\(name)-retry-offline")
        CFNotificationCenterPostNotification(
          CFNotificationCenterGetDarwinNotifyCenter(),
          CFNotificationName("io.put.harness.downloads-network-restore" as CFString), nil, nil, true
        )
        XCTAssertTrue(online.appears(within: 10))
        try auditRecovery()
        addScreenshot(named: "runtime-\(name)-retry-online")
      }
      XCTAssertEqual(online.exists, attempt >= 3)
      if attempt < 5 { retry.tap() }
    }
    XCTAssertTrue(online.isHittable)
    online.tap()
    if !original {
      XCTAssertTrue(app.staticTexts["Connection lost"].appears(within: 15))
      XCTAssertFalse(online.exists)
      retry.tap()
    }
    XCTAssertTrue(element("video.ready").appears(within: 20))
    XCTAssertEqual(element("video.location").value as? String, "remote")
    if original { XCTAssertEqual(element("video.source").value as? String, "original-engine") }
    app.revealVideoControls(showing: app.videoClose)
    app.videoClose.tap()
    XCTAssertTrue(item.appears(within: 10))
    item.tap()
    XCTAssertTrue(message.appears(within: 15))
  }

  private func auditRecovery() throws {
    try app.performAccessibilityAudit(for: [
      .sufficientElementDescription, .trait, .textClipped,
    ])
  }

  private func assertKeepsCloseAndFileName(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(app.videoClose.isHittable, "the error hid Close", file: file, line: line)
    XCTAssertEqual(
      element("video.title").label, "Quiet Hours (2022).mkv", "the error hid the file name",
      file: file, line: line)
  }

  private func waitForValue(_ element: XCUIElement, _ value: String) -> Bool {
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", value), object: element)
    return XCTWaiter.wait(for: [expectation], timeout: 10) == .completed
  }

  private func element(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  private func addScreenshot(named name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
