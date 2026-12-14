import XCTest

final class InactiveAccountJourneyTests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    try super.setUpWithError()
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    app = XCUIApplication()
    app.launchArguments = ["--putio-harness-scenario", "files-browser"]
    app.launchEnvironment["PUTIO_HARNESS_MEDIA_BASE_URL"] = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_HARNESS_MEDIA_BASE_URL"]
    )
  }

  func testNoticeShowsWhileInactiveAndClearsAfterRenewalOnReturn() {
    app.launchArguments += [
      "--putio-harness-account-inactive", "owner",
      "--putio-harness-account-renews-in-background",
    ]
    app.launch()
    signIn()

    let notice = element("account.inactive-notice")
    XCTAssertTrue(notice.appears(within: 10), "the inactive account has no notice")
    XCTAssertTrue(
      notice.label.contains("Your account has been deactivated"), "notice title: \(notice.label)")
    XCTAssertTrue(
      notice.label.contains("scheduled to be deleted in 12 days."),
      "notice message: \(notice.label)")
    XCTAssertTrue(element("files.item.410").exists, "the notice blocked the file list")
    XCTAssertFalse(
      notice.buttons.firstMatch.exists, "the notice offers an action")
    addScreenshot(named: "runtime-inactive-notice")

    element("files.item.410").tap()
    XCTAssertTrue(
      element("files.screen.410").appears(within: 10), "browsing stopped while inactive")
    XCTAssertFalse(
      element("account.inactive-notice").exists, "the notice left the Files root")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(notice.appears(within: 10), "the notice did not return with the root")

    openAccount()
    let accountNotice = element("account.status-notice")
    XCTAssertTrue(accountNotice.appears(within: 10), "Account has no inactive notice")
    XCTAssertTrue(
      accountNotice.label.contains("scheduled to be deleted in 12 days."),
      "Account notice message: \(accountNotice.label)")
    XCTAssertFalse(
      accountNotice.buttons.firstMatch.exists, "the Account notice offers an action")
    XCTAssertTrue(element("account.storage-used").exists, "the notice blocked Account")
    addScreenshot(named: "runtime-inactive-account-tab")

    XCUIDevice.shared.press(.home)
    XCTAssertTrue(
      app.wait(for: .runningBackground, timeout: 10), "the app never left the foreground")
    app.activate()
    XCTAssertTrue(
      app.wait(for: .runningForeground, timeout: 10), "the app never returned")
    XCTAssertTrue(
      accountNotice.disappears(within: 10), "renewing did not clear the Account notice on return")
    XCTAssertTrue(element("account.storage-used").exists)
    app.buttons["Files"].tap()
    XCTAssertTrue(element("files.item.410").appears(within: 10))
    XCTAssertFalse(notice.exists, "renewing did not clear the Files notice")
    addScreenshot(named: "runtime-inactive-renewed")
    signOut()
  }

  func testPlaybackOnAnInactiveAccountShowsTheAccountNotice() {
    app.launchArguments += ["--putio-harness-account-inactive", "owner"]
    app.launch()
    signIn()

    element("files.item.412").tap()
    app.answerResumePrompt()
    let notice = element("video.account-notice")
    XCTAssertTrue(
      notice.appears(within: 20), "a refused stream on an inactive account says nothing")
    XCTAssertTrue(app.staticTexts["Your account has been deactivated 😢"].exists)
    XCTAssertTrue(
      app.staticTexts[
        "Your files are still here, but they are scheduled to be deleted in 12 days."
      ].exists)
    XCTAssertFalse(element("video.error").exists, "the generic playback error still shows")
    XCTAssertFalse(app.buttons["Try again"].exists, "the account notice offers a retry")
    XCTAssertTrue(app.videoClose.isHittable, "the account notice hid Close")
    addScreenshot(named: "runtime-inactive-playback")

    app.videoClose.tap()
    XCTAssertTrue(element("account.inactive-notice").appears(within: 10))
    signOut()
  }

  func testACorruptDownloadOnAnInactiveAccountKeepsTryAgain() {
    app.launchArguments += [
      "--putio-harness-account-inactive", "owner", "--putio-harness-downloads", "corrupt",
    ]
    app.launch()
    signIn()

    app.buttons["Downloads"].tap()
    let download = app.buttons["downloads.item.441"].firstMatch
    XCTAssertTrue(download.appears(within: 10), "the corrupt download is not listed")
    download.tap()
    XCTAssertTrue(
      element("video.error").appears(within: 20), "the corrupt download showed no error")
    XCTAssertFalse(
      element("video.account-notice").exists, "a local file failure blames the account")
    XCTAssertTrue(app.buttons["Try again"].exists, "the local file failure offers no retry")
    addScreenshot(named: "runtime-inactive-corrupt-download")
    app.buttons["Play online"].tap()
    XCTAssertTrue(element("video.account-notice").appears(within: 20))
    XCTAssertFalse(app.buttons["Play online"].exists)

    app.videoClose.tap()
    XCTAssertTrue(download.appears(within: 10))
    signOut()
  }

  func testFamilyMemberSeesTheFamilyPlanNoticeWithoutADate() {
    app.launchArguments += ["--putio-harness-account-inactive", "family"]
    app.launch()
    signIn()

    let notice = element("account.inactive-notice")
    XCTAssertTrue(notice.appears(within: 10), "the inactive family member has no notice")
    XCTAssertTrue(
      notice.label.contains("Your family plan is no longer active."),
      "notice: \(notice.label)")
    XCTAssertFalse(notice.label.contains("deleted"), "the family notice names a deletion date")
    openAccount()
    let accountNotice = element("account.status-notice")
    XCTAssertTrue(accountNotice.appears(within: 10), "Account has no family plan notice")
    XCTAssertTrue(
      accountNotice.label.contains("Your family plan is no longer active."),
      "Account notice: \(accountNotice.label)")
    XCTAssertFalse(
      accountNotice.label.contains("deleted"), "the Account family notice names a date")
    signOut()
  }

  func testOwnerWithoutADeletionDateSeesNoDaysLeft() {
    app.launchArguments += ["--putio-harness-account-inactive", "owner-no-date"]
    app.launch()
    signIn()
    let filesNotice = element("account.inactive-notice")
    XCTAssertTrue(filesNotice.appears(within: 10), "the inactive owner has no Files notice")
    XCTAssertFalse(filesNotice.label.contains("deleted"), "the Files notice names a date")
    openAccount()

    let notice = element("account.status-notice")
    XCTAssertTrue(notice.appears(within: 10), "the inactive owner has no Account notice")
    XCTAssertTrue(
      notice.label.contains("Your account has been deactivated"), "notice: \(notice.label)")
    XCTAssertFalse(notice.label.contains("deleted"), "the notice names a deletion date")
    signOut()
  }

  func testFullStorageSaysSoOnAccount() {
    app.launchArguments.append("--putio-harness-account-storage-full")
    app.launch()
    signIn()
    openAccount()

    let full = element("account.storage-full")
    XCTAssertTrue(full.appears(within: 10), "a full account has no storage full line")
    XCTAssertEqual(full.label, "Full. Empty trash or delete files to make room.")
    XCTAssertFalse(
      element("account.storage-used").label.hasSuffix("used"), "full storage still reads used")
    XCTAssertFalse(
      element("account.status-notice").exists, "an active full account sees a notice")
    addScreenshot(named: "runtime-storage-full")
    signOut()
  }

  func testActiveAccountSeesNoNotice() {
    app.launch()
    signIn()
    XCTAssertTrue(element("files.item.410").appears(within: 10))
    element("files.item.412").tap()
    app.answerResumePrompt()
    XCTAssertTrue(element("video.error").appears(within: 10), "the first harness load did not fail")
    XCTAssertFalse(element("video.account-notice").exists, "an active account sees a notice")
    app.buttons["Try again"].tap()
    XCTAssertTrue(element("video.ready").appears(within: 20), "an active account did not play")
    app.revealVideoControls(showing: app.videoClose)
    app.videoClose.tap()
    XCTAssertTrue(element("files.item.410").appears(within: 10))
    XCTAssertFalse(element("account.inactive-notice").exists, "an active account sees a notice")
    openAccount()
    XCTAssertFalse(element("account.status-notice").exists, "Account shows an active notice")
    XCTAssertFalse(element("account.storage-full").exists, "Account calls free storage full")
    signOut()
  }

  private func signIn() {
    let signIn = element("auth.sign-in")
    XCTAssertTrue(signIn.appears(within: 10))
    signIn.tap()
    XCTAssertTrue(element("files.screen.0").appears(within: 10))
  }

  private func openAccount() {
    app.buttons["Account"].tap()
    XCTAssertTrue(element("account.storage-used").appears(within: 10), "Account never opened")
  }

  private func signOut() {
    app.buttons["Account"].tap()
    let signOut = app.revealed("auth.sign-out")
    XCTAssertTrue(signOut.appears(within: 5))
    signOut.tap()
    app.confirmSignOut()
    XCTAssertTrue(element("auth.sign-in").appears(within: 10))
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
