import XCTest

final class BoardCaptureTests: XCTestCase {
  private var app: XCUIApplication!
  private var movedHinge = false

  override func setUpWithError() throws {
    try super.setUpWithError()
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = ["--putio-harness-scenario", "files-browser"]
    app.launchEnvironment["PUTIO_HARNESS_MEDIA_BASE_URL"] = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_HARNESS_MEDIA_BASE_URL"]
    )
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_ORIENTATION"] != nil {
      orient(.portrait)
    }
  }

  override func tearDown() {
    orient(.portrait)
    restoreDuoPosture()
    super.tearDown()
  }

  func testFolder() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    XCTAssertFalse(app.buttons["cast.button"].exists, "the folder toolbar draws Cast")
    let title = element("files.title")
    XCTAssertTrue(title.appears(within: 5), "the folder has no title")
    let environment = ProcessInfo.processInfo.environment
    if environment["PUTIO_BOARD_DEVICE"] == "duo-open" {
      assertTitleClearsBarButtons(title)
    } else if environment["PUTIO_BOARD_TEXT_AUDIT"] != "1",
      environment["PUTIO_BOARD_DEVICE"] != "duo-folded"
    {
      XCTAssertEqual(
        title.frame.midX, app.navigationBars.firstMatch.frame.midX, accuracy: 2,
        "the folder title is not centred")
    }
    try captureBoard("rd-ios-02-folder")
  }

  private func assertTitleClearsBarButtons(
    _ title: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    let back = app.navigationBars.buttons["BackButton"].firstMatch
    let sort = element("files.sort").firstMatch
    let more = element("files.menu").firstMatch
    XCTAssertTrue(
      back.exists && sort.exists && more.exists, "the folder bar lacks Back, Sort or More",
      file: file, line: line)
    let group = sort.frame.union(more.frame)
    let frame = title.frame
    XCTAssertGreaterThan(frame.width, 0, "the folder title draws nothing", file: file, line: line)
    XCTAssertTrue(
      frame.minX >= back.frame.maxX && frame.maxX <= group.minX,
      "the folder title \(frame) overlaps Back \(back.frame) or Sort and More \(group)",
      file: file, line: line)
  }

  func testEmptyFolder() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-folder-states")
    app.launch()
    openRoot()
    let folder = element("files.item.423")
    XCTAssertTrue(folder.appears(within: 10), "the empty folder never appeared")
    folder.tap()
    XCTAssertTrue(
      app.staticTexts["No files whatsoever!"].appears(within: 10), "the folder never said empty")
    XCTAssertTrue(app.buttons["Create folder"].exists, "the empty folder offers no Create folder")
    try captureBoard("rd-ios-08-empty")
  }

  func testFolderLoadFailed() throws {
    try captureFolderFailure(
      fault: "500", reason: "Check your connection and try again.", board: "rd-ios-09-error")
  }

  func testFolderNoAccess() throws {
    try captureFolderFailure(
      fault: "403", title: "No access", reason: "You don’t have access to this folder.",
      retries: false, board: "rd-ios-44-no-access")
  }

  func testFolderRateLimited() throws {
    try captureFolderFailure(
      fault: "429", reason: "put.io is receiving too many requests. Try again shortly.",
      board: "rd-ios-74-rate-limited")
  }

  func testFolderUnavailable() throws {
    try captureFolderFailure(
      fault: "503", reason: "put.io is temporarily unavailable. Try again.",
      board: "rd-ios-75-unavailable")
  }

  func testFolderOffline() throws {
    orientForBoardDevice()
    app.launch()
    reachFilesRoot()
    downloadHarnessTrack()
    app.launchArguments += [
      "--putio-harness-folder-fault", "offline,offline,offline,offline,offline,offline@0",
    ]
    app.launch()
    let signIn = element("auth.sign-in")
    let remove = app.buttons["auth.sign-out-remove-downloads"].firstMatch
    addTeardownBlock { @MainActor [self] in
      if !signIn.exists {
        openSignOut()
        if remove.appears(within: 5) { remove.tap() }
      }
      _ = signIn.appears(within: 15)
    }
    if signIn.appears(within: 10) { signIn.tap() }
    let files = tabButton("Files")
    if files.appears(within: 5) { files.tap() }
    let device =
      ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad"
      ? "iPad" : "iPhone"
    XCTAssertTrue(
      app.staticTexts["Offline. Showing what’s on this \(device)."].appears(within: 15),
      "the offline banner is missing")
    XCTAssertTrue(element("files.offline-item.408").exists, "the finished download is missing")
    XCTAssertFalse(
      app.staticTexts["put.io is out of reach"].exists, "the banner came with an error block")
    XCTAssertFalse(element("files.retry.0").exists, "the offline list offers Try again")
    try captureBoard("rd-ios-43-offline")
  }

  func testDownloadsFixture() throws {
    let fixture = try XCTUnwrap(ProcessInfo.processInfo.environment["PUTIO_DOWNLOADS_FIXTURE"])
    let rows = try XCTUnwrap(Self.downloadsFixtureRows[fixture], "unknown fixture \(fixture)")
    let board = try XCTUnwrap(Self.downloadsFixtureBoards[fixture], "no board for \(fixture)")
    let notificationsOff =
      ProcessInfo.processInfo.environment["PUTIO_NOTIFICATIONS_DENIED"] == "1"
    if fixture == "attention-states" { orient(.portrait) } else { orientForBoardDevice() }
    openDownloads(fixture, notificationsDenied: notificationsOff)
    if rows.isEmpty {
      XCTAssertTrue(
        app.staticTexts["Nothing downloaded yet"].appears(within: 5), "the empty fixture has rows")
    }
    for pass in 0..<2 where !rows.isEmpty {
      if pass > 0 { RunLoop.current.run(until: .now.addingTimeInterval(3)) }
      for (id, state) in rows {
        let row = app.revealed("downloads.item.\(id)")
        XCTAssertTrue(row.exists, "\(fixture) has no row \(id)")
        XCTAssertEqual(row.value as? String, state, "\(fixture) row \(id) moved")
      }
      if let first = rows.first { app.scrollDown(toHit: element("downloads.item.\(first.id)")) }
    }
    XCTAssertEqual(
      element("downloads.notifications-off").exists, notificationsOff,
      "the notifications-off row does not follow the permission")
    let onPhone = ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] != "ipad"
    if fixture == "empty", !onPhone { assertIPadEmpty() }
    try captureBoard(board)
    let captureOnly = ProcessInfo.processInfo.environment["PUTIO_BOARD_CAPTURE_ONLY"] == "1"
    guard !notificationsOff, !captureOnly else { return }
    if fixture == "list", onPhone {
      let video = app.buttons["downloads.item.9001"].firstMatch
      app.bringIntoView(video)
      video.tap()
      XCTAssertTrue(element("video.ready").appears(within: 20), "the finished video did not play")
      app.revealVideoControls(showing: app.videoClose)
      app.videoClose.tap()
      let audio = app.buttons["downloads.item.408"].firstMatch
      app.bringIntoView(audio)
      audio.tap()
      XCTAssertTrue(element("audio.state").appears(within: 20), "the finished audio did not play")
      app.buttons["audio.collapse"].tap()
      exerciseDownloadsList()
    }
    if fixture == "attention-states", onPhone { exerciseAttentionRows() }
    if fixture == "downloading-states", onPhone { exerciseDownloadingRings() }
    guard fixture == "offline" else { return }
    tabButton("Files").tap()
    XCTAssertTrue(
      filesOfflineState.appears(within: 15), "the offline fixture left the network up")
  }

  func testDownloadsSwipe() throws {
    let swipe = try XCTUnwrap(ProcessInfo.processInfo.environment["PUTIO_DOWNLOADS_SWIPE"])
    let board = try XCTUnwrap(Self.downloadsSwipeBoards[swipe], "no board for \(swipe)")
    orientForBoardDevice()
    openDownloads("list")
    let device =
      ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad" ? "iPad" : "iPhone"
    switch swipe {
    case "finished":
      revealSwipe(9_001, "downloads.remove.9001", label: "Remove from this \(device)")
    case "downloading":
      revealSwipe(442, "downloads.cancel.442", label: "Cancel download")
    case "failed":
      revealSwipe(444, "downloads.remove.444", label: "Remove from this \(device)")
    default:
      revealSwipe(441, "downloads.remove.441", label: "Remove from this \(device)")
      app.buttons["downloads.remove.441"].firstMatch.tap()
      let alert = app.putioAlert("Remove from this \(device)?")
      XCTAssertTrue(alert.appears(within: 5), "Remove asked for no confirmation")
      XCTAssertTrue(
        alert.staticTexts[
          "“\(episode(1))” stays in your put.io files. Only the copy on this \(device) is removed."
        ].exists, "the alert does not keep the file in the account")
      XCTAssertEqual(
        alert.buttons.allElementsBoundByIndex.map(\.label), ["Cancel", "Remove"],
        "the alert offers more than Cancel and Remove")
    }
    try captureBoard(board)
    guard swipe == "remove" else { return }
    exerciseSwipeRemoval(device: device)
  }

  func testDownloadsSelection() throws {
    let step = try XCTUnwrap(ProcessInfo.processInfo.environment["PUTIO_DOWNLOADS_SELECTION"])
    let board = try XCTUnwrap(Self.downloadsSelectionBoards[step], "no board for \(step)")
    if step == "remove-failed" { app.launchArguments.append("--putio-harness-offline-writes-fail") }
    openDownloads("selection")
    let device =
      ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad" ? "iPad" : "iPhone"
    selectDownloads([442, 443, 441])
    assertSelectionSummary(bytes: 1_386_000_000 + 1_386_000_000 + 3_240_000_000)
    XCTAssertFalse(
      app.buttons["Pause download, \(episode(2))"].exists, "selection kept the ring")
    switch step {
    case "remove-many":
      element("selection.action.remove").tap()
      let alert = app.putioAlert("Remove 3 downloads from this \(device)?")
      XCTAssertTrue(alert.appears(within: 5), "Remove asked for no confirmation")
      XCTAssertTrue(
        alert.staticTexts[
          "The files stay in your put.io account. Only the copies on this \(device) are removed."
        ].exists, "the alert does not keep the files in the account")
    case "remove-failed":
      element("selection.action.remove").tap()
      app.buttons["downloads.remove-confirm"].firstMatch.tap()
      XCTAssertTrue(
        removalFailure.appears(within: 5), "the failed removal was not reported")
    default:
      break
    }
    try captureBoard(board)
    let onPhone = device == "iPhone"
    if step == "remove-failed" { exerciseFailedRemoval(device: device) }
    if step == "selection", onPhone { exerciseDownloadsSelection(device: device) }
  }

  private func selectDownloads(_ ids: [Int]) {
    app.buttons["downloads.more"].firstMatch.tap()
    app.buttons["downloads.select"].firstMatch.tap()
    XCTAssertTrue(app.selectionActions.appears(within: 5), "the selection bar never appeared")
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertTrue(app.tabBarHides(), "selection kept the tab bar")
    }
    assertSelectionBar(["pause", "resume", "remove"])
    if ids.isEmpty {
      for action in ["pause", "resume", "remove"] {
        XCTAssertFalse(
          element("selection.action.\(action)").isEnabled, "an empty selection can \(action)")
      }
    }
    for id in ids {
      let row = element("downloads.item.\(id)")
      app.bringIntoView(row)
      row.tap()
      XCTAssertEqual(row.value as? String, "Selected", "row \(id) did not select")
    }
    XCTAssertTrue(
      app.staticTexts["\(ids.count) selected"].exists, "the header miscounts the selection")
  }

  private func closeSelection() {
    app.buttons["selection.close"].firstMatch.tap()
    XCTAssertTrue(app.selectionActions.disappears(within: 5), "Done kept the selection")
  }

  private var removalFailure: XCUIElement {
    app.putioAlert("Couldn’t remove downloads")
  }

  private func assertSelectionSummary(bytes: Int64) {
    let header = element("downloads.selection.summary")
    for _ in 0..<4 where !header.exists { app.swipeDown() }
    let summary = header.label
    let gigabytes = (Double(bytes) / 1_000_000_000).formatted(
      .number.precision(.fractionLength(0...1)))
    let size = "\(gigabytes) GB"
    XCTAssertTrue(summary.contains("6 items"), "the summary miscounts the rows: \(summary)")
    XCTAssertTrue(
      summary.contains("\(size) selected"), "the summary miscounts the size: \(summary)")
  }

  private func exerciseFailedRemoval(device: String) {
    let alert = removalFailure
    XCTAssertTrue(
      alert.staticTexts[
        "Nothing was removed because this \(device) could not save the change. Remove the downloads again."
      ].exists, "the failure does not say nothing was removed")
    XCTAssertEqual(
      alert.buttons.allElementsBoundByIndex.map(\.label), ["OK", "Try again"],
      "the failure offers more than OK and Try again")
    app.buttons["downloads.remove-failed-retry"].firstMatch.tap()
    Thread.sleep(forTimeInterval: 2)
    XCTAssertTrue(alert.appears(within: 8), "a retry that fails again is not reported")
    app.buttons["downloads.remove-failed-ok"].firstMatch.tap()
    XCTAssertTrue(alert.disappears(within: 5), "OK kept the failure")
    XCTAssertFalse(
      app.putioAlert("Couldn’t save downloads").exists, "the removal also raised the save alert")
    XCTAssertTrue(app.staticTexts["3 selected"].exists, "the failure ended the selection")
    for id in [442, 443, 441] {
      let row = app.revealed("downloads.item.\(id)")
      XCTAssertEqual(row.value as? String, "Selected", "row \(id) left the selection")
    }
  }

  private func exerciseDownloadsSelection(device: String) {
    closeSelection()
    XCTAssertTrue(tabButton("Files").exists, "Done left the tab bar hidden")

    selectDownloads([])
    for id in [442, 443] {
      let row = element("downloads.item.\(id)")
      app.bringIntoView(row)
      row.tap()
    }
    element("selection.action.pause").tap()
    closeSelection()
    XCTAssertTrue(settles(element("downloads.item.442")) { $0 == "paused;42" }, "442 kept running")
    XCTAssertTrue(
      settles(element("downloads.item.443")) { $0 == "paused;42" }, "Pause changed the paused 443")

    selectDownloads([442, 443])
    element("selection.action.resume").tap()
    closeSelection()
    XCTAssertTrue(
      settles(element("downloads.item.442")) { $0 == "downloading;42" }, "442 did not resume")
    XCTAssertTrue(settles(element("downloads.item.443")) { $0 == "queued" }, "443 did not resume")

    let finished = element("downloads.item.9001")
    app.bringIntoView(finished)
    finished.press(forDuration: 1)
    app.buttons["downloads.select.9001"].firstMatch.tap()
    XCTAssertEqual(finished.value as? String, "Selected", "the row menu did not tick its row")
    let audio = element("downloads.item.408")
    app.swipeUp()
    app.bringIntoView(audio)
    audio.tap()
    assertSelectionSummary(bytes: 1_090_000_000 + 48_000_000)
    element("selection.action.remove").tap()
    let alert = app.putioAlert("Remove 2 downloads from this \(device)?")
    XCTAssertTrue(alert.appears(within: 5), "removing two asked for no confirmation")
    app.buttons["downloads.remove-confirm"].firstMatch.tap()
    XCTAssertTrue(finished.disappears(within: 5), "the removed video stayed")
    XCTAssertTrue(audio.disappears(within: 5), "the removed audio stayed")
    XCTAssertTrue(app.selectionActions.disappears(within: 5), "removal kept the selection")

    selectDownloads([])
    app.buttons["selection.toggle-all"].tap()
    XCTAssertTrue(app.staticTexts["4 selected"].exists, "Select all missed a row")
    element("selection.action.remove").tap()
    XCTAssertTrue(
      app.putioAlert("Remove 4 downloads from this \(device)?").appears(within: 5),
      "removing every row asked for no confirmation")
    app.buttons["downloads.remove-confirm"].firstMatch.tap()
    XCTAssertTrue(
      app.staticTexts["Nothing downloaded yet"].appears(within: 5), "the running rows stayed")
    XCTAssertTrue(app.selectionActions.disappears(within: 5), "the empty list kept selecting")
  }

  private static let downloadsSelectionBoards = [
    "selection": "rd-ios-dl-06-selection", "remove-many": "rd-ios-dl-17-remove-many",
    "remove-failed": "rd-ios-dl-18-remove-failed",
  ]

  private func revealSwipe(_ id: Int, _ action: String, label: String) {
    let row = element("downloads.item.\(id)")
    app.bringIntoView(row)
    row.swipeLeft()
    let button = app.buttons[action].firstMatch
    XCTAssertTrue(button.appears(within: 5), "row \(id) showed no swipe action")
    XCTAssertEqual(button.label, label)
    let actions = NSPredicate(
      format:
        "identifier BEGINSWITH 'downloads.remove.' OR identifier BEGINSWITH 'downloads.cancel.'")
    XCTAssertEqual(
      app.buttons.matching(actions).count, 1, "the swipe shows more than one action")
  }

  private func exerciseSwipeRemoval(device: String) {
    let finished = element("downloads.item.441")
    app.buttons["downloads.remove-cancel"].firstMatch.tap()
    XCTAssertTrue(
      app.putioAlert("Remove from this \(device)?").disappears(within: 5), "Cancel kept the alert")
    XCTAssertTrue(finished.exists, "Cancel removed the download")
    let storage = element("downloads.storage-used")
    app.scrollDown(toHit: storage)
    let stored = storage.label

    revealSwipe(441, "downloads.remove.441", label: "Remove from this \(device)")
    app.buttons["downloads.remove.441"].firstMatch.tap()
    app.buttons["downloads.remove-confirm"].firstMatch.tap()
    XCTAssertTrue(finished.disappears(within: 5), "the removed download stayed")
    app.scrollDown(toHit: storage)
    XCTAssertNotEqual(storage.label, stored, "the storage line did not return the bytes")

    let running = element("downloads.item.442")
    revealSwipe(442, "downloads.cancel.442", label: "Cancel download")
    app.buttons["downloads.cancel.442"].firstMatch.tap()
    XCTAssertTrue(running.disappears(within: 5), "the cancelled download stayed")
    XCTAssertFalse(
      app.putioAlert("Remove from this \(device)?").exists, "Cancel download asked to confirm")

    let failed = element("downloads.item.444")
    revealSwipe(444, "downloads.remove.444", label: "Remove from this \(device)")
    app.buttons["downloads.remove.444"].firstMatch.tap()
    app.buttons["downloads.remove-confirm"].firstMatch.tap()
    XCTAssertTrue(failed.disappears(within: 5), "the removed failed download stayed")
  }

  func testDownloadsDetail() throws {
    let state = try XCTUnwrap(ProcessInfo.processInfo.environment["PUTIO_DOWNLOADS_DETAIL"])
    try openDownloadsFixture("list")
    let empty = element("putio.list-detail.empty")
    XCTAssertTrue(empty.appears(within: 5), "landscape iPad Downloads shows no detail column")
    XCTAssertTrue(app.staticTexts["No download selected"].exists)
    XCTAssertTrue(app.staticTexts["Tap a download to see it here."].exists)
    assertColumnMargin(element("downloads.item.442"))
    switch state {
    case "finished":
      selectDownload(441, actions: ["play", "remove"])
      XCTAssertFalse(element("video.ready").exists, "tapping the row played it")
      XCTAssertEqual(app.buttons["downloads.detail.play"].label, "Resume from 18:42")
      assertDetailFacts(
        [
          "size": "3.2 GB", "audio": "English, Turkish",
          "subtitles": "English, English SDH, Turkish",
        ],
        order: ["size", "downloaded", "length", "audio", "subtitles"])
      XCTAssertFalse(element("downloads.detail.status").exists, "a finished download has Status")
      try captureBoard("rd-ios-dl-10-ipad")
    case "downloading":
      selectDownload(442, actions: ["pause", "cancel"])
      assertDetailFacts(
        ["size": "1.39 of 3.3 GB", "status": "Downloading · 42%"], order: ["size", "status"])
      XCTAssertFalse(element("downloads.detail.audio").exists, "a running download lists audio")
      try captureBoard("rd-ios-dl-22-ipad-downloading")
    case "failed":
      selectDownload(444, actions: ["retry", "remove"])
      assertDetailFacts(["status": "Connection lost"], order: ["size", "status"])
      XCTAssertFalse(element("downloads.detail.audio").exists, "a failed download lists audio")
      try captureBoard("rd-ios-dl-23-ipad-failed")
    case "selection":
      selectDownload(441, actions: ["play", "remove"])
      selectDownloads([442, 443, 441])
      assertDetailCleared(empty: empty)
      XCTAssertTrue(tabButton("Files").exists, "selection hid the tab bar")
      XCTAssertTrue(
        element("selection.bar").frame.maxX <= element("downloads.item.442").frame.maxX + 1,
        "the action bar left the list column")
      assertSelectionSummary(bytes: 1_386_000_000 + 3_240_000_000)
      try captureBoard("rd-ios-dl-25-ipad-selection")
      exerciseIPadSelection(empty: empty)
    case "duo-selection":
      selectDownloads([442, 443])
      try captureBoard("duo-downloads-selection")
    case "duo":
      selectDownload(441, actions: ["play", "remove"])
      let play = app.buttons["downloads.detail.play"]
      XCTAssertEqual(play.label, "Resume from 18:42")
      XCTAssertEqual(
        play.frame.midY, app.buttons["downloads.detail.remove"].frame.midY, accuracy: 1,
        "Resume and Remove wrapped")
      assertDetailFacts(
        [
          "size": "3.2 GB", "audio": "English, Turkish",
          "subtitles": "English, English SDH, Turkish",
        ],
        order: ["size", "downloaded", "length", "audio", "subtitles"])
      XCTAssertTrue(app.staticTexts["On this iPhone"].exists, "the open Duo does not say iPhone")
      showDownloadsListTop()
      try captureBoard("rd-ios-dl-26-duo-open")
      assertStorageLineUnderInlineTitle()
      try exerciseDuoDownloads()
    default:
      exerciseDownloadsDetail(empty: empty)
      try captureBoard("ipad-downloads-detail")
    }
  }

  private func assertIPadEmpty() {
    XCTAssertTrue(
      element("downloads.storage-used").label.hasPrefix("0 B on this iPad"),
      "the empty storage line does not name the iPad")
    XCTAssertTrue(
      element("putio.list-detail.empty").appears(within: 5), "the empty tab has no detail column")
    XCTAssertFalse(
      app.staticTexts["No download selected"].exists, "the empty tab shows a detail placeholder")
    XCTAssertFalse(app.staticTexts["Tap a download to see it here."].exists)
  }

  private func assertDetailCleared(empty: XCUIElement) {
    XCTAssertTrue(empty.appears(within: 5), "selection left a detail open")
    XCTAssertTrue(app.staticTexts["No download selected"].exists)
    XCTAssertFalse(element("downloads.detail.441").exists, "selection kept the detail of 441")
  }

  private func exerciseIPadSelection(empty: XCUIElement) {
    for id in [442, 443] {
      let row = element("downloads.item.\(id)")
      row.tap()
      XCTAssertEqual(row.value as? String, "Not selected", "row \(id) did not untick")
    }
    let finished = element("downloads.item.9001")
    app.bringIntoView(finished)
    finished.tap()
    XCTAssertEqual(finished.value as? String, "Selected", "a tap in selection did not tick")
    XCTAssertFalse(element("downloads.detail.9001").exists, "a tap in selection opened the detail")
    element("selection.action.remove").tap()
    let alert = app.putioAlert("Remove 2 downloads from this iPad?")
    XCTAssertTrue(alert.appears(within: 5), "removing two asked for no confirmation")
    XCTAssertTrue(
      alert.staticTexts[
        "The files stay in your put.io account. Only the copies on this iPad are removed."
      ].exists, "the alert does not name the iPad")
    app.buttons["downloads.remove-confirm"].firstMatch.tap()
    XCTAssertTrue(element("downloads.item.441").disappears(within: 5), "441 stayed")
    XCTAssertTrue(finished.disappears(within: 5), "9001 stayed")
    XCTAssertTrue(app.selectionActions.disappears(within: 5), "removal kept the selection")
    XCTAssertTrue(empty.exists, "leaving selection restored a detail")

    selectDownloads([])
    closeSelection()
    XCTAssertTrue(empty.exists, "Done restored a detail")
    let failed = element("downloads.item.444")
    XCTAssertFalse(failed.isSelected, "Done left a row open")
    failed.tap()
    XCTAssertTrue(element("downloads.detail.444").appears(within: 5), "no row opens after Done")
  }

  private func exerciseDownloadsDetail(empty: XCUIElement) {
    let finished = element("downloads.item.441")
    openRowMenu(441, ["play", "select", "remove-menu"])
    XCTAssertFalse(
      app.buttons["downloads.info.441"].exists, "two columns offer Info in the row menu")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.6)).tap()
    selectDownload(441, actions: ["play", "remove"])
    app.buttons["downloads.detail.remove"].tap()
    let confirm = app.buttons["downloads.remove-confirm"].firstMatch
    XCTAssertTrue(confirm.appears(within: 5), "Remove asked for no confirmation")
    confirm.tap()
    XCTAssertTrue(finished.disappears(within: 5), "the removed download stayed")
    XCTAssertTrue(empty.appears(within: 5), "the detail kept the removed download")

    let running = element("downloads.item.442")
    selectDownload(442, actions: ["pause", "cancel"])
    let pause = app.buttons["downloads.detail.pause"]
    let cancel = app.buttons["downloads.detail.cancel"]
    XCTAssertEqual(pause.frame.midY, cancel.frame.midY, accuracy: 1, "the actions wrapped")
    pause.tap()
    XCTAssertTrue(settles(running) { $0 == "paused;42" }, "Pause in the detail did not pause")
    XCTAssertTrue(
      app.buttons["downloads.detail.resume"].appears(within: 5), "the paused detail has no Resume")
    cancel.tap()
    XCTAssertTrue(running.disappears(within: 5), "Cancel download kept the row")
    XCTAssertTrue(empty.appears(within: 5), "the detail kept the cancelled download")

    let failed = element("downloads.item.444")
    selectDownload(444, actions: ["retry", "remove"])
    app.buttons["downloads.detail.retry"].tap()
    XCTAssertTrue(settles(failed) { $0 == "queued" }, "Try again did not restart the download")

    rotate(.portrait)
    let retried = element("downloads.detail.444")
    XCTAssertTrue(
      retried.disappears(within: 5), "portrait iPad Downloads kept the detail column")
    XCTAssertTrue(element("downloads.item.9001").appears(within: 5), "portrait lost the list")
    let window = app.mainWindow.frame.size
    let portrait = XCTAttachment(
      image: Self.oriented(Self.screenshot(showing: window), toMatch: window))
    portrait.name = "ipad-downloads-portrait"
    portrait.lifetime = .keepAlways
    add(portrait)
    rotate(.landscapeLeft)
    XCTAssertTrue(
      retried.appears(within: 5), "landscape iPad Downloads lost the selected download")
    exerciseNarrowestSplit()
  }

  private func exerciseNarrowestSplit() {
    app.terminate()
    app.launchArguments += [
      "--putio-harness-downloads-width", String(Int(Self.narrowestRegularSplitWidth)),
    ]
    openDownloads("list")
    let empty = element("putio.list-detail.empty")
    XCTAssertTrue(
      empty.appears(within: 5), "a regular-width split taller than wide shows no detail column")
    selectDownload(442, actions: ["pause", "cancel"])
    let detail = element("downloads.detail.442")
    let pause = app.buttons["downloads.detail.pause"]
    let cancel = app.buttons["downloads.detail.cancel"]
    XCTAssertEqual(pause.frame.midY, cancel.frame.midY, accuracy: 1, "the split actions wrapped")
    XCTAssertLessThanOrEqual(
      cancel.frame.maxX, detail.frame.maxX + 1, "the split actions overflow the detail")
    let window = app.mainWindow.frame.size
    let split = XCTAttachment(
      image: Self.oriented(Self.screenshot(showing: window), toMatch: window))
    split.name = "ipad-downloads-split"
    split.lifetime = .keepAlways
    add(split)
  }

  private static let narrowestRegularSplitWidth = 678.0

  private func exerciseDuoDownloads() throws {
    let row = element("downloads.item.441")
    let detail = element("downloads.detail.441")
    try fold()
    XCTAssertTrue(detail.disappears(within: 10), "the folded Duo kept the detail")
    XCTAssertTrue(row.appears(within: 5), "folding lost the list")
    XCTAssertTrue(row.isSelected, "folding dropped the selected row")
    let window = app.mainWindow.frame.size
    let folded = XCTAttachment(
      image: Self.oriented(Self.screenshot(showing: window), toMatch: window))
    folded.name = "duo-downloads-folded-selected"
    folded.lifetime = .keepAlways
    add(folded)
    try unfold()
    XCTAssertTrue(detail.appears(within: 10), "unfolding lost the detail")
    let list = app.collectionViews.firstMatch
    for _ in 0..<4 where !row.exists { list.swipeDown() }
    for _ in 0..<6 where !row.exists { list.swipeUp() }
    XCTAssertTrue(row.isSelected, "unfolding lost the selected row")
    app.buttons["downloads.detail.remove"].tap()
    let confirm = app.buttons["downloads.remove-confirm"].firstMatch
    XCTAssertTrue(confirm.appears(within: 5), "Remove asked for no confirmation")
    confirm.tap()
    XCTAssertTrue(row.disappears(within: 5), "the removed download stayed")
    XCTAssertTrue(
      element("putio.list-detail.empty").appears(within: 5), "the detail kept the removed download")
  }

  private func showDownloadsListTop() {
    let storage = element("downloads.storage-used")
    let list = app.collectionViews["downloads.screen"]
    var swipes = 0
    while !(storage.exists && storage.isHittable), swipes < 4 {
      list.swipeDown()
      swipes += 1
    }
    XCTAssertTrue(storage.isHittable, "the Downloads list hides its storage line")
  }

  private func assertStorageLineUnderInlineTitle() {
    let bar = app.navigationBars["Downloads"].firstMatch
    XCTAssertTrue(bar.exists, "the Downloads list has no navigation bar")
    XCTAssertLessThan(
      bar.frame.height, 80, "the Downloads title is large: its bar is \(bar.frame.height) pt tall")
    XCTAssertGreaterThanOrEqual(
      element("downloads.storage-used").frame.minY, bar.frame.maxY - 1,
      "the storage line hides under the Downloads bar")
  }

  private func assertColumnMargin(
    _ row: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(row.appears(within: 5), "the column row never appeared", file: file, line: line)
    XCTAssertEqual(
      row.frame.minX - app.windows.firstMatch.frame.minX, 16, accuracy: 0.5,
      "the row content misses the boards' 16 pt column margin", file: file, line: line)
  }

  private func assertColumnIconMargin(
    _ row: XCUIElement, from columnMinX: CGFloat? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let xxl = ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] == "1"
    assertInkMargin(
      row, from: columnMinX ?? app.windows.firstMatch.frame.minX,
      in: xxl ? 21...24.5 : 20...23.5, yellow: true, "the row icon", file: file, line: line)
  }

  private func assertInkMargin(
    _ content: XCUIElement, from columnMinX: CGFloat, in range: ClosedRange<CGFloat>,
    yellow: Bool = false, _ name: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(content.appears(within: 5), "\(name) never appeared", file: file, line: line)
    let shot = content.screenshot().image
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let flat = UIGraphicsImageRenderer(size: shot.size, format: format).image { _ in
      shot.draw(in: CGRect(origin: .zero, size: shot.size))
    }
    guard let image = flat.cgImage, let data = image.dataProvider?.data as Data? else {
      XCTFail("\(name) has no pixels", file: file, line: line)
      return
    }
    let little = image.bitmapInfo.contains(.byteOrder32Little)
    let start = min(image.width, max(0, Int((columnMinX - content.frame.minX).rounded(.down))))
    let edge = (0..<image.height).compactMap { y in
      (start..<image.width).first { x in
        let offset = y * image.bytesPerRow + x * 4
        let red = Int(data[offset + (little ? 2 : 0)])
        let green = Int(data[offset + 1])
        let blue = Int(data[offset + (little ? 0 : 2)])
        return yellow ? red > 200 && green > 150 && blue < 100 : max(red, green, blue) > 110
      }
    }.min()
    guard let edge else {
      XCTFail("\(name) draws no ink right of its column edge", file: file, line: line)
      return
    }
    let inset = CGFloat(edge) + content.frame.minX - columnMinX
    XCTAssertTrue(
      range.contains(inset),
      "\(name) draws \(inset) pt from its column edge; the boards' 16 pt margin puts it \(range)",
      file: file, line: line)
  }

  private func selectDownload(_ id: Int, actions: [String]) {
    let row = element("downloads.item.\(id)")
    if !row.appears(within: 5) {
      _ = app.revealed("downloads.item.\(id)", swipingIn: app.collectionViews["downloads.screen"])
    }
    app.bringIntoView(row)
    row.tap()
    let detail = element("downloads.detail.\(id)")
    XCTAssertTrue(detail.appears(within: 5), "row \(id) opened no detail")
    XCTAssertTrue(row.isSelected, "row \(id) is not marked selected")
    let buttons = actions.map { app.buttons["downloads.detail.\($0)"] }
    for (action, button) in zip(actions, buttons) {
      XCTAssertTrue(button.exists, "the detail of \(id) has no \(action)")
    }
    let lefts = buttons.map(\.frame.minX)
    XCTAssertEqual(lefts, lefts.sorted(), "the detail actions of \(id) are out of order")
  }

  private func assertDetailFacts(_ values: [String: String], order: [String]) {
    for (id, value) in values {
      XCTAssertEqual(element("downloads.detail.\(id)").value as? String, value, "detail \(id)")
    }
    let rows = order.map { element("downloads.detail.\($0)") }
    for (id, row) in zip(order, rows) {
      XCTAssertTrue(row.appears(within: 10), "the detail has no \(id)")
    }
    let tops = rows.map(\.frame.minY)
    XCTAssertEqual(tops, tops.sorted(), "the detail facts are out of order")
  }

  private func openDownloadsFixture(_ fixture: String) throws {
    let rows = try XCTUnwrap(Self.downloadsFixtureRows[fixture], "unknown fixture \(fixture)")
    if fixture == "attention-states" { orient(.portrait) } else { orientForBoardDevice() }
    openDownloads(fixture)
    if rows.isEmpty {
      XCTAssertTrue(
        app.staticTexts["Nothing downloaded yet"].appears(within: 5), "the empty fixture has rows")
    }
    let list = app.collectionViews.firstMatch
    for pass in 0..<2 where !rows.isEmpty {
      if pass > 0 { RunLoop.current.run(until: .now.addingTimeInterval(3)) }
      for (id, state) in rows {
        let row = app.revealed("downloads.item.\(id)", swipingIn: list)
        XCTAssertTrue(row.exists, "\(fixture) has no row \(id)")
        XCTAssertEqual(row.value as? String, state, "\(fixture) row \(id) moved")
      }
      if let first = rows.first {
        let top = element("downloads.item.\(first.id)")
        for _ in 0..<6 where !top.isHittable { list.swipeDown() }
      }
    }
  }

  func testDownloadsMenu() throws {
    let menu = try XCTUnwrap(ProcessInfo.processInfo.environment["PUTIO_DOWNLOADS_MENU"])
    orient(.portrait)
    openDownloads(menu == "missing" ? "attention-states" : "list")
    let downloading = element("downloads.item.442")
    switch menu {
    case "finished":
      let finished = element("downloads.item.441")
      openRowMenu(441, ["play", "info", "select", "remove-menu"])
      let onPad = ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad"
      XCTAssertEqual(
        app.buttons["downloads.remove-menu.441"].firstMatch.label,
        onPad ? "Remove from this iPad" : "Remove from this iPhone")
      try captureBoard("rd-ios-dl-03-long-press")
      app.buttons["downloads.play.441"].firstMatch.tap()
      XCTAssertTrue(element("video.ready").appears(within: 20), "Play did not play the download")
      app.revealVideoControls(showing: app.videoClose)
      app.videoClose.tap()
      openRowMenu(441, ["play", "info", "select", "remove-menu"])
      app.buttons["downloads.select.441"].firstMatch.tap()
      XCTAssertTrue(settles(finished) { $0 == "Selected" }, "Select did not tick the row")
      app.buttons["selection.close"].firstMatch.tap()
      openRowMenu(441, ["play", "info", "select", "remove-menu"])
      app.buttons["downloads.remove-menu.441"].firstMatch.tap()
      let confirm = app.buttons["downloads.remove-confirm"].firstMatch
      XCTAssertTrue(confirm.appears(within: 5), "Remove asked for no confirmation")
      confirm.tap()
      XCTAssertTrue(finished.disappears(within: 5), "the removed download stayed")
    case "info":
      openRowMenu(441, ["play", "info", "select", "remove-menu"])
      app.buttons["downloads.info.441"].firstMatch.tap()
      let info = element("downloads.info-sheet.441")
      XCTAssertTrue(info.appears(within: 5), "Info opened no sheet")
      XCTAssertTrue(element("downloads.info.length").appears(within: 10), "Info shows no length")
      let facts = ["size", "downloaded", "length", "audio", "subtitles"].map {
        element("downloads.info.\($0)")
      }
      let tops = facts.map(\.frame.minY)
      XCTAssertEqual(tops, tops.sorted(), "the Info rows are out of order")
      XCTAssertEqual(facts[0].value as? String, "3.2 GB")
      XCTAssertFalse((facts[1].value as? String ?? "").isEmpty, "Info shows no download date")
      XCTAssertEqual(facts[3].value as? String, "English, Turkish")
      XCTAssertEqual(facts[4].value as? String, "English, English SDH, Turkish")
      XCTAssertFalse(app.buttons["Done"].exists, "Info has a Done button")
      try captureBoard("rd-ios-dl-27-info")
      info.swipeDown(velocity: .fast)
      XCTAssertTrue(info.disappears(within: 5), "swiping down left Info open")
      openRowMenu(408, ["play", "info", "select", "remove-menu"])
      app.buttons["downloads.info.408"].firstMatch.tap()
      let audioInfo = element("downloads.info-sheet.408")
      XCTAssertTrue(audioInfo.appears(within: 5), "audio Info opened no sheet")
      XCTAssertTrue(
        element("downloads.info.length").appears(within: 10), "audio Info has no length")
      XCTAssertFalse(element("downloads.info.audio").exists, "audio Info lists unstored tracks")
      XCTAssertFalse(element("downloads.info.subtitles").exists, "audio Info lists subtitles")
      audioInfo.swipeDown(velocity: .fast)
      XCTAssertTrue(audioInfo.disappears(within: 5), "swiping down left audio Info open")
      openRowMenu(442, ["pause", "select", "cancel"])
      XCTAssertFalse(app.buttons["downloads.info.442"].exists, "Info shows on a running download")
    case "active":
      openRowMenu(442, ["pause", "select", "cancel"])
      try captureBoard("rd-ios-dl-04-long-press-active")
      app.buttons["downloads.pause.442"].firstMatch.tap()
      XCTAssertTrue(settles(downloading) { $0 == "paused;42" }, "Pause did not pause")
      let queued = element("downloads.item.443")
      openRowMenu(443, ["pause", "select", "cancel"])
      app.buttons["downloads.cancel.443"].firstMatch.tap()
      XCTAssertTrue(queued.disappears(within: 5), "Cancel download kept the row")
    case "paused":
      app.bringIntoView(downloading)
      app.buttons["Pause download, \(episode(2))"].tap()
      XCTAssertTrue(settles(downloading) { $0 == "paused;42" }, "the ring did not pause")
      openRowMenu(442, ["resume", "select", "cancel"])
      try captureBoard("rd-ios-dl-13-long-press-paused")
      app.buttons["downloads.resume.442"].firstMatch.tap()
      XCTAssertTrue(settles(downloading) { $0 == "downloading;42" }, "Resume did not resume")
    case "failed":
      let failed = element("downloads.item.444")
      openRowMenu(444, ["retry", "select", "remove-menu"])
      try captureBoard("rd-ios-dl-14-long-press-failed")
      app.buttons["downloads.retry.444"].firstMatch.tap()
      XCTAssertTrue(settles(failed) { $0 == "queued" }, "Try again did not restart the download")
    case "missing":
      let missing = element("downloads.item.441")
      openRowMenu(441, ["retry", "select", "remove-menu"])
      try captureBoard("downloads-long-press-missing")
      app.buttons["downloads.remove-menu.441"].firstMatch.tap()
      let confirm = app.buttons["downloads.remove-confirm"].firstMatch
      XCTAssertTrue(confirm.appears(within: 5), "Remove asked for no confirmation")
      app.buttons["downloads.remove-cancel"].firstMatch.tap()
      XCTAssertTrue(confirm.disappears(within: 5), "Cancel kept the confirmation open")
      XCTAssertEqual(missing.value as? String, "missing", "Cancel removed the missing download")
      openRowMenu(441, ["retry", "select", "remove-menu"])
      app.buttons["downloads.retry.441"].firstMatch.tap()
      XCTAssertTrue(
        settles(missing) { $0 == "queued" }, "Download again did not restart the download")
    case "more", "resume-all":
      let queued = element("downloads.item.443")
      openDownloadsMore(["downloads.select", "downloads.pause-all"])
      if menu == "more" { try captureBoard("rd-ios-dl-05-more") }
      app.buttons["downloads.pause-all"].firstMatch.tap()
      XCTAssertTrue(settles(downloading) { $0 == "paused;42" }, "Pause all left a download running")
      XCTAssertTrue(settles(queued) { $0 == "paused;0" }, "Pause all left a download queued")
      openDownloadsMore(["downloads.select", "downloads.resume-all"])
      XCTAssertFalse(app.buttons["downloads.pause-all"].exists, "More offers both bulk actions")
      if menu == "resume-all" { try captureBoard("rd-ios-dl-29-more-resume-all") }
      app.buttons["downloads.resume-all"].firstMatch.tap()
      XCTAssertTrue(
        settles(downloading) { $0 == "downloading;42" }, "Resume all did not resume the download")
      XCTAssertTrue(
        settles(queued) { !$0.hasPrefix("paused") }, "Resume all left the queued row paused")
    default:
      XCTFail("unknown Downloads menu \(menu)")
    }
  }

  private func openDownloads(_ fixture: String, notificationsDenied: Bool = false) {
    app.launchArguments += ["--putio-harness-downloads", fixture]
    if notificationsDenied { app.launchArguments.append("--putio-harness-notifications-denied") }
    app.launch()
    let downloads = tabButton("Downloads")
    let signIn = element("auth.sign-in")
    let deadline = Date.now.addingTimeInterval(15)
    while !downloads.exists, !signIn.exists, Date.now < deadline {
      _ = downloads.appears(within: 0.5)
    }
    if signIn.exists { signIn.tap() }
    if !downloads.appears(within: 15) { sidebarToggle().tap() }
    XCTAssertTrue(downloads.appears(within: 5), "the Downloads tab is missing")
    downloads.tap()
    XCTAssertTrue(element("downloads.screen").appears(within: 10), "Downloads never opened")
  }

  private func openRowMenu(_ id: Int, _ actions: [String]) {
    let row = element("downloads.item.\(id)")
    app.bringIntoView(row)
    row.press(forDuration: 1)
    assertMenu(actions.map { "downloads.\($0).\(id)" }, named: "row \(id)")
  }

  private func openDownloadsMore(_ identifiers: [String]) {
    app.buttons["downloads.more"].tap()
    assertMenu(identifiers, named: "More")
  }

  private func assertMenu(_ identifiers: [String], named menu: String) {
    let items = identifiers.map { app.buttons[$0].firstMatch }
    XCTAssertTrue(items[0].appears(within: 5), "the \(menu) menu never opened")
    for (identifier, item) in zip(identifiers, items) {
      XCTAssertTrue(item.exists, "the \(menu) menu has no \(identifier)")
    }
    let tops = items.map(\.frame.minY)
    XCTAssertEqual(tops, tops.sorted(), "the \(menu) menu is out of order")
  }

  private func episode(_ number: Int) -> String {
    "Low Tide – Episode \(number).mkv"
  }

  private func settles(_ row: XCUIElement, _ matches: @escaping (String) -> Bool) -> Bool {
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in matches(row.value as? String ?? "") }, object: nil)
    return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
  }

  private func exerciseDownloadingRings() {
    let queued = element("downloads.item.449")
    app.bringIntoView(queued)
    app.buttons["Cancel download, \(episode(7))"].tap()
    XCTAssertTrue(queued.disappears(within: 5), "the queued download was not cancelled")

    let downloading = element("downloads.item.442")
    app.bringIntoView(downloading)
    app.buttons["Pause download, \(episode(2))"].tap()
    XCTAssertTrue(settles(downloading) { $0 == "paused;42" }, "the download did not pause")
    app.buttons["Resume download, \(episode(2))"].tap()
    XCTAssertTrue(settles(downloading) { $0 == "downloading;42" }, "the download did not resume")

    let network = element("downloads.item.448")
    app.bringIntoView(network)
    app.buttons["Pause download, \(episode(6))"].tap()
    XCTAssertTrue(settles(network) { $0 == "paused;42" }, "the network wait did not pause")
    app.buttons["Resume download, \(episode(6))"].tap()
    XCTAssertTrue(settles(network) { $0 == "downloading;42" }, "the network wait did not resume")

    let converting = element("downloads.item.447")
    app.bringIntoView(converting)
    app.buttons["Pause download, \(episode(5))"].tap()
    XCTAssertTrue(settles(converting) { $0 == "paused;12" }, "the conversion did not pause")
    app.buttons["Resume download, \(episode(5))"].tap()
    XCTAssertTrue(
      settles(converting) { $0 == "converting;12" }, "the conversion did not resume")

    let waitingToConvert = element("downloads.item.450")
    app.bringIntoView(waitingToConvert)
    app.buttons["Pause download, \(episode(8))"].tap()
    XCTAssertTrue(
      settles(waitingToConvert) { $0 == "paused;0" }, "the conversion wait did not pause")
    app.buttons["Resume download, \(episode(8))"].tap()
    XCTAssertTrue(
      settles(waitingToConvert) { $0 == "waiting-to-convert" },
      "the conversion wait did not resume")

    let storage = element("downloads.item.444")
    app.bringIntoView(storage)
    app.buttons["Pause download, \(episode(4))"].tap()
    XCTAssertTrue(settles(storage) { $0 == "paused;0" }, "the storage wait did not pause")

    let paused = element("downloads.item.443")
    app.bringIntoView(paused)
    app.buttons["Resume download, \(episode(3))"].tap()
    XCTAssertTrue(
      settles(paused) { $0 == "queued" }, "a resume with every slot busy did not wait in line")
    XCTAssertTrue(
      app.buttons["Cancel download, \(episode(3))"].exists, "the queued row cannot be cancelled")

    let removing = element("downloads.item.441")
    app.bringIntoView(removing)
    XCTAssertEqual(removing.value as? String, "removing")
    XCTAssertFalse(
      app.buttons["Pause download, \(episode(1))"].exists, "the removing row offers a control")
  }

  private func exerciseAttentionRows() {
    func becomesQueued(_ row: XCUIElement) -> Bool { settles(row) { $0 == "queued" } }
    openDownloadsMore(["downloads.select"])
    XCTAssertFalse(
      app.buttons["downloads.pause-all"].exists || app.buttons["downloads.resume-all"].exists,
      "More offers a bulk action with nothing downloading")
    app.buttons["downloads.select"].tap()
    app.buttons["selection.close"].firstMatch.tap()
    let gone = element("downloads.item.441")
    openRowMenu(441, ["retry", "select", "remove-menu"])
    app.buttons["downloads.select.441"].firstMatch.tap()
    XCTAssertTrue(settles(gone) { $0 == "Selected" }, "Select did not tick the missing row")
    app.buttons["selection.close"].firstMatch.tap()
    let storage = element("downloads.storage-used")
    app.scrollDown(toHit: storage)
    XCTAssertTrue(
      storage.label.hasPrefix("1.1 GB "), "the missing package still counts: \(storage.label)")
    let network = element("downloads.item.442")
    app.bringIntoView(network)
    app.buttons["Retry download, \(episode(2))"].tap()
    XCTAssertTrue(becomesQueued(network), "retry did not move the row to Downloading")
    let missing = element("downloads.item.441")
    app.bringIntoView(missing)
    app.buttons["Download again, \(episode(1))"].tap()
    XCTAssertTrue(becomesQueued(missing), "Download again did not restart the download")
  }
  private func exerciseDownloadsList() {
    let downloading = element("downloads.item.442")
    app.bringIntoView(downloading)
    app.buttons["Pause download, \(episode(2))"].tap()
    XCTAssertTrue(settles(downloading) { $0.hasPrefix("paused") }, "the ring did not pause")
    app.buttons["Resume download, \(episode(2))"].tap()
    XCTAssertTrue(settles(downloading) { !$0.hasPrefix("paused") }, "the ring did not resume")
    let failed = element("downloads.item.444")
    app.bringIntoView(failed)
    app.buttons["Retry download, \(episode(4))"].tap()
    XCTAssertTrue(settles(failed) { $0 == "queued" }, "retry did not restart the download")
    let storage = element("downloads.storage-used")
    app.scrollDown(toHit: storage)
    let stored = storage.label
    XCTAssertTrue(stored.contains("on this iPhone"), "the storage line names no device: \(stored)")
    let finished = app.buttons["downloads.item.9001"].firstMatch
    app.bringIntoView(finished)
    if finished.frame.maxY > app.mainWindow.frame.maxY - 40 {
      app.collectionViews["downloads.screen"].swipeUp()
    }
    finished.swipeLeft()
    app.buttons["downloads.remove.9001"].firstMatch.tap()
    let remove = app.buttons["downloads.remove-confirm"].firstMatch
    XCTAssertTrue(remove.appears(within: 5), "removal asked for no confirmation")
    remove.tap()
    XCTAssertTrue(finished.disappears(within: 5), "the removed download stayed")
    app.scrollDown(toHit: storage)
    XCTAssertNotEqual(storage.label, stored, "the storage line did not update after removal")
  }

  private static let downloadsFixtureBoards = [
    "list": "rd-ios-dl-01-list", "empty": "rd-ios-dl-02-empty",
    "downloading-states": "rd-ios-dl-11-downloading-states",
    "attention-states": "rd-ios-dl-12-attention-states", "offline": "rd-ios-dl-19-offline",
  ]

  private static let downloadsSwipeBoards = [
    "remove": "rd-ios-dl-07-remove", "finished": "rd-ios-dl-08-swipe",
    "downloading": "rd-ios-dl-15-swipe-downloading", "failed": "rd-ios-dl-16-swipe-failed",
  ]

  private static let listFixtureRows: [(id: Int, state: String)] = [
    (442, "downloading;42"), (443, "queued"), (444, "failed;resolution;26"), (441, "completed"),
    (9_001, "completed;watched"), (408, "completed"),
  ]

  private static let downloadsFixtureRows: [String: [(id: Int, state: String)]] = [
    "list": listFixtureRows,
    "offline": [
      (442, "waiting-network;42"), (443, "queued"), (444, "failed;resolution;26"),
      (441, "completed"),
      (9_001, "completed;watched"), (408, "completed"),
    ],
    "selection": [
      (442, "downloading;42"), (443, "paused;42"), (444, "failed;resolution;26"),
      (441, "completed"), (9_001, "completed;watched"), (408, "completed"),
    ],
    "empty": [],
    "downloading-states": [
      (442, "downloading;42"), (447, "converting;12"), (450, "waiting-to-convert"),
      (443, "paused;42"), (448, "waiting-network;42"), (444, "waiting-storage"), (449, "queued"),
      (441, "removing"), (9_001, "completed;watched"),
    ],
    "attention-states": [
      (442, "failed;resolution"), (443, "failed;authentication"), (444, "failed;notFound"),
      (447, "failed;storage"), (448, "failed;download"), (441, "missing"),
      (9_001, "completed;watched"), (408, "completed"),
    ],
  ]

  func testDownloadFileRows() throws {
    let fixture = try XCTUnwrap(ProcessInfo.processInfo.environment["PUTIO_DOWNLOADS_FIXTURE"])
    let board = try XCTUnwrap(Self.fileRowBoards[fixture], "no board for \(fixture)")
    let rows = try XCTUnwrap(Self.fileRowStatus[fixture], "unknown fixture \(fixture)")
    orientForBoardDevice()
    app.launchArguments += ["--putio-harness-downloads", fixture]
    app.launch()
    openSeasonFolder()
    for (id, status) in rows {
      let row = app.revealed("files.item.\(id)")
      XCTAssertTrue(row.exists, "\(fixture) has no row \(id)")
      XCTAssertTrue(row.label.contains(status), "row \(id) does not say \(status): \(row.label)")
    }
    if let first = rows.first { app.scrollDown(toHit: element("files.item.\(first.id)")) }
    try captureBoard(board)
  }

  private static let fileRowBoards = [
    "file-states": "rd-ios-23-download-states", "file-waiting": "rd-ios-65-download-waiting",
  ]

  private static let fileRowStatus: [String: [(id: Int, status: String)]] = [
    "file-states": [
      (441, "On this iP"), (442, "Downloading"), (443, "Converting"), (444, "Paused"),
      (447, "Queued · #1 in line"), (448, "Connection lost"),
    ],
    "file-waiting": [
      (441, "On this iP"), (442, "Waiting for network"), (443, "Waiting for storage"),
      (444, "No longer on this iP"),
    ],
  ]

  func testFolderLoading() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-hold-season-listing")
    app.launch()
    openRoot()
    let harnessFolder = element("files.item.410")
    XCTAssertTrue(harnessFolder.appears(within: 10), "seeded folder row never appeared")
    harnessFolder.tap()
    let spinner = labeled("Loading files…")
    let season = app.navigationBars["Low Tide"]
    let harnessScreen = element("files.screen.410")
    let deadline = Date.now.addingTimeInterval(10)
    while !(season.exists && spinner.exists), !harnessScreen.exists, Date.now < deadline {
      _ = season.appears(within: 0.5)
    }
    if !season.exists {
      XCTAssertTrue(harnessScreen.appears(within: 5), "folder did not open")
      let folder = app.revealed("files.item.440")
      XCTAssertTrue(folder.appears(within: 10), "seeded season folder never appeared")
      folder.tap()
    }
    XCTAssertTrue(spinner.appears(within: 5), "the folder shows no loading spinner")
    XCTAssertTrue(season.exists, "the loading folder has no title")
    try captureBoard("rd-ios-40-loading")
  }

  func testFolderLoadingMore() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-season-more-held")
    app.launch()
    openSeasonFolder()
    XCTAssertTrue(
      labeled("Loading more files…").appears(within: 5), "the next page shows no spinner")
    try captureBoard("rd-ios-41-loading-more")
  }

  func testFolderLoadMoreFailed() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-season-more-fails")
    app.launch()
    openSeasonFolder()
    XCTAssertTrue(
      app.staticTexts["Couldn’t load more files."].appears(within: 5),
      "the failed next page never said so")
    XCTAssertTrue(element("files.more-retry.440").exists, "the failed next page has no Try again")
    XCTAssertTrue(element("files.item.441").exists, "loaded rows left with the failed page")
    try captureBoard("rd-ios-32-load-more-failed")
  }

  func testRowActions() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    openItemMenu("files.item.442")
    XCTAssertTrue(app.buttons["Move to trash"].isHittable, "the menu hides Move to trash")
    openRowActionsSubmenu()
    try captureBoard("rd-ios-03-row-actions")
  }

  func testVLCMenu() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-vlc-installed")
    app.launch()
    openSeasonFolder()
    openItemMenu("files.item.442")
    XCTAssertTrue(app.buttons["Open in VLC"].exists, "the menu has no Open in VLC")
    openRowActionsSubmenu()
    try captureBoard("rd-ios-64-vlc-menu")
  }

  private func openRowActionsSubmenu() {
    switch ProcessInfo.processInfo.environment["PUTIO_ROW_ACTIONS_SUBMENU"] {
    case "play":
      XCTAssertTrue(
        app.submenuAction("Play with Direct play", in: "Play").appears(within: 5),
        "the Play submenu has no Play with Direct play")
    case "download":
      XCTAssertTrue(
        app.submenuAction("Download with Direct play", in: "Download").appears(within: 5),
        "the Download submenu has no Download with Direct play")
    case nil:
      XCTAssertTrue(app.buttons["Download"].exists, "the menu has no Download")
    case let other?:
      XCTFail("unknown PUTIO_ROW_ACTIONS_SUBMENU \(other)")
    }
  }

  func testPreviewVLCNotInstalled() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-vlc-removed")
    app.launch()
    openSeasonFolder()
    openItemMenu("files.item.441")
    app.buttons["Open in VLC"].firstMatch.tap()
    XCTAssertTrue(
      app.putioAlert("VLC isn’t installed").appears(within: 5), "a missing VLC raised no alert")
    try captureBoard("rd-ios-pv-06-vlc")
  }

  func testPreviewVLCFailedToast() throws {
    orient(.portrait)
    app.launchArguments += [
      "--putio-harness-vlc-installed", "--putio-harness-download-token-missing",
    ]
    app.launch()
    openSeasonFolder()
    openItemMenu("files.item.441")
    app.buttons["Open in VLC"].firstMatch.tap()
    XCTAssertTrue(
      app.staticTexts[
        "Couldn’t prepare “Low Tide – Episode 1.mkv” for VLC. "
          + "Sign in again."
      ].appears(within: 5), "the failed handoff showed no toast")
    try captureBoard("rd-ios-pv-21-vlc-failed-toast")
  }

  func testSwipeActions() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    let row = element("files.item.442")
    XCTAssertTrue(row.appears(within: 5), "the partly played episode never appeared")
    row.swipeLeft()
    XCTAssertTrue(app.buttons["Move to trash"].appears(within: 5), "the swipe showed no Trash")
    try captureBoard("rd-ios-11-swipe")
  }

  func testSwipeLeading() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    let row = element("files.item.444")
    XCTAssertTrue(row.appears(within: 5), "the fourth episode never appeared")
    row.swipeRight()
    let move = app.buttons["item-swipe.move"]
    XCTAssertTrue(move.appears(within: 5), "the right swipe showed no Move")
    try captureBoard("rd-ios-11-swipe-leading")
    move.tap()
    XCTAssertTrue(element("files.move-screen.0").appears(within: 5), "Move never opened")
  }

  func testTrashed() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    openItemMenu("files.item.443")
    app.buttons["Move to trash"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Undo"].appears(within: 5), "the trashed toast offers no Undo")
    XCTAssertTrue(element("files.item.443").disappears(within: 5), "the trashed row stayed")
    try captureBoard("rd-ios-10-trashed")
  }

  func testDeletePermanently() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-trash-disabled")
    app.launch()
    openSeasonFolder()
    openItemMenu("files.item.442")
    app.buttons["Delete permanently"].firstMatch.tap()
    XCTAssertTrue(
      app.putioAlert("Delete 1 item permanently?").appears(within: 5), "the delete never asked")
    try captureBoard("rd-ios-22-delete-permanently")
  }

  func testTrashOffMenu() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-trash-disabled")
    app.launch()
    openSeasonFolder()
    openItemMenu("files.item.442")
    XCTAssertTrue(app.buttons["Delete permanently"].exists, "the menu does not delete for good")
    try captureBoard("rd-ios-51-trash-off-menu")
  }

  func testTrashUnknownMenu() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-unconfirmed-settings")
    app.launch()
    reachFilesRoot()
    app.openTab("Account")
    let subtitles = app.switches["playback-settings.subtitles"]
    app.bringIntoView(subtitles)
    XCTAssertTrue(subtitles.appears(within: 10), "Show subtitles never appeared")
    // Form exposes the full row as the switch accessibility frame.
    subtitles.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    app.openTab("Files")
    openSeasonFolder()
    openItemMenu("files.item.442")
    let trash = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Move to trash"))
      .firstMatch
    XCTAssertTrue(trash.exists, "the menu has no Trash row")
    XCTAssertFalse(trash.isEnabled, "Trash is enabled before the setting is confirmed")
    try captureBoard("rd-ios-52-trash-unknown-menu")
  }

  func testTrashLimit() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-trash-limit")
    app.launch()
    reachFilesRoot()
    openItemMenu("files.item.410")
    app.buttons["Move to trash"].firstMatch.tap()
    XCTAssertTrue(
      app.putioAlert("We couldn’t send these files to trash").appears(within: 10),
      "the refused Trash move never asked")
    try captureBoard("rd-ios-53-trash-limit")
  }

  func testFolderLongPress() throws {
    orient(.portrait)
    app.launch()
    reachFilesRoot()
    openItemMenu("files.item.410")
    try captureBoard("rd-ios-17-folder-long-press")
  }

  func testPinned() throws {
    try reachPins("three")
    XCTAssertFalse(element("files.pinned.see-all").exists, "three pins offered See all")
    assertPinsStayOutOfTheTabBar()
    try captureBoard("rd-ios-18-pinned")
  }

  private func assertPinsStayOutOfTheTabBar(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(
      app.buttons["Account"].exists, "Account left the tab bar", file: file, line: line)
    XCTAssertFalse(app.buttons["Pinned"].exists, "Pinned became a tab", file: file, line: line)
    XCTAssertTrue(sidebarPins().isEmpty, "a pin became a tab", file: file, line: line)
  }

  func testPinnedLongPress() throws {
    try reachPins("three")
    element("files.pinned.item.440").press(forDuration: 1)
    XCTAssertTrue(app.buttons["Unpin"].appears(within: 5), "the pin menu has no Unpin")
    XCTAssertTrue(app.buttons["Move"].exists, "the pin menu has no Move")
    XCTAssertTrue(app.buttons["Exclusive link"].exists, "the pin menu has no Exclusive link")
    try captureBoard("rd-ios-34-pinned-long-press")
  }

  func testPinnedSeeAll() throws {
    try reachPins("seven")
    XCTAssertTrue(element("files.pinned.see-all").exists, "seven pins offered no See all")
    XCTAssertFalse(element("files.pinned.item.441").exists, "the section lists more than five")
    try captureBoard("rd-ios-66-pinned-see-all")
  }

  func testPinnedList() throws {
    try reachPins("seven")
    element("files.pinned.see-all").tap()
    XCTAssertTrue(element("files.pinned-list").appears(within: 5), "See all opened no list")
    XCTAssertTrue(app.staticTexts["7 items"].appears(within: 5), "the list does not count pins")
    XCTAssertTrue(element("files.pinned.item.441").exists, "the list leaves out a pin")
    try captureBoard("rd-ios-67-pinned-list")
  }

  private func reachPins(_ mode: String) throws {
    orient(.portrait)
    app.launchArguments += ["--putio-harness-pins", mode]
    app.launch()
    reachFilesRoot()
    XCTAssertTrue(element("files.pinned.item.440").appears(within: 10), "the pins never loaded")
  }

  func testFileMenu() throws {
    orient(.portrait)
    app.launch()
    reachFilesRoot()
    XCTAssertTrue(app.revealed("files.item.407").exists, "the archive row never appeared")
    openItemMenu("files.item.407")
    try captureBoard("rd-ios-63-file-menu")
  }

  func testSharedRoot() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-shared-items")
    app.launch()
    openSharedRoot()
    XCTAssertTrue(element("files.item.522").appears(within: 10), "selin never appeared")
    try captureBoard("rd-ios-54-shared-root")
  }

  func testSharedLongPress() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-shared-items")
    app.launch()
    openSharedFileMenu()
    try captureBoard("rd-ios-55-shared-long-press")
  }

  func testCopy() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-shared-items")
    app.launch()
    openCopySheet()
    try captureBoard("rd-ios-56-copy")
  }

  func testCopied() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-shared-items")
    app.launch()
    openCopySheet()
    app.buttons["Copy to Files"].tap()
    XCTAssertTrue(
      app.staticTexts["Copied “Quiet Hours (2022).mkv” to Files"].appears(within: 15),
      "the copy never confirmed")
    try captureBoard("rd-ios-57-copied")
  }

  private func openSharedRoot() {
    openRoot()
    let shared = app.revealed("files.item.-2", maximumSwipes: 12)
    XCTAssertTrue(shared.exists, "Items shared with you never appeared")
    shared.tap()
    XCTAssertTrue(element("files.item.521").appears(within: 10), "deniz never appeared")
  }

  private func openSharedFileMenu() {
    openSharedRoot()
    element("files.item.521").tap()
    let video = element("files.item.524")
    XCTAssertTrue(video.appears(within: 10), "the shared video never appeared")
    video.press(forDuration: 1)
    XCTAssertTrue(app.buttons["Make a copy"].appears(within: 5), "the menu has no Make a copy")
    XCTAssertTrue(app.staticTexts["Shared by deniz"].exists, "the row never named deniz")
  }

  private func openCopySheet() {
    openSharedFileMenu()
    app.buttons["Make a copy"].tap()
    XCTAssertTrue(element("files.move-screen.0").appears(within: 5), "Copy never opened")
    XCTAssertTrue(app.staticTexts["Copy 1 item"].exists, "the sheet is not titled for a copy")
    XCTAssertTrue(app.buttons["Copy to Files"].appears(within: 10), "Copy to Files never enabled")
  }

  func testMove() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    openMoveSheet(for: "files.item.445")
    try captureBoard("rd-ios-19-move")
  }

  func testExclusiveLinkCreating() throws {
    openExclusiveLink(create: "slow")
    app.buttons["files.exclusive-link.create"].tap()
    XCTAssertTrue(app.staticTexts["Creating link…"].appears(within: 5), "creation never started")
    try captureBoard("rd-ios-78-link-create")
  }

  func testExclusiveLinkCreated() throws {
    openExclusiveLink(create: "ready")
    app.buttons["files.exclusive-link.create"].tap()
    XCTAssertTrue(
      element("files.exclusive-link.created").appears(within: 10), "the link was never created")
    try captureBoard("rd-ios-79-link-created")
  }

  func testExclusiveLinkRefused() throws {
    openExclusiveLink(create: "refusals")
    app.buttons["files.exclusive-link.create"].tap()
    XCTAssertTrue(
      app.staticTexts["You can’t create public links with your current plan."].appears(within: 10),
      "the plan refusal never showed")
    try captureBoard("rd-ios-80-link-refused")
  }

  private func openExclusiveLink(create mode: String) {
    orient(.portrait)
    app.launchArguments += ["--putio-harness-public-link-create", mode]
    app.launch()
    openSeasonFolder()
    openItemMenu("files.item.442")
    app.buttons["Exclusive link"].firstMatch.tap()
    XCTAssertTrue(
      app.buttons["files.exclusive-link.create"].appears(within: 5), "Exclusive link never opened")
  }

  func testMoveFolder() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    openMoveSheet(for: "files.item.445")
    openMoveLevel(410)
    XCTAssertTrue(element("files.move-folder.440").appears(within: 10), "Low Tide is not listed")
    try captureBoard("rd-ios-35-move-folder")
  }

  func testMoveLoading() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-hold-move-folders")
    app.launch()
    openSeasonFolder()
    openMoveSheet(for: "files.item.445")
    openMoveLevel(410)
    XCTAssertTrue(app.staticTexts["Loading folders…"].appears(within: 5), "no loading state")
    XCTAssertTrue(
      app.buttons["files.move-new-folder"].isEnabled, "New folder is disabled while the level loads"
    )
    XCTAssertFalse(app.buttons["sheet.primary"].isEnabled, "a loading level is a target")
    try captureBoard("rd-ios-36-move-loading")
  }

  func testMoveCurrentFolder() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    openMoveSheet(for: "files.item.445")
    openMoveLevel(410)
    openMoveLevel(440)
    XCTAssertTrue(element("files.move-empty.440").appears(within: 10), "no empty state")
    XCTAssertFalse(app.buttons["Move to Low Tide"].isEnabled, "the current folder is a target")
    try captureBoard("rd-ios-37-move-current-folder")
  }

  func testMoveNameTaken() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    openMoveSheet(for: "files.item.445")
    openMoveLevel(410)
    XCTAssertTrue(element("files.move-folder.440").appears(within: 10), "Low Tide is not listed")
    app.buttons["Move to Videos"].tap()
    XCTAssertTrue(element("sheet.failure").appears(within: 10), "a taken name showed no error")
    try captureBoard("rd-ios-38-move-failed")
  }

  func testMoved() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    openMoveSheet(for: "files.item.446")
    openMoveLevel(410)
    app.buttons["Move to Videos"].tap()
    XCTAssertTrue(
      app.staticTexts["1 item is in the selected folder."].appears(within: 10), "no moved toast")
    XCTAssertTrue(element("files.item.446").disappears(within: 5), "the moved row stayed")
    try captureBoard("rd-ios-39-moved")
  }

  func testMoveIntoItself() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    app.navigationBars.buttons["BackButton"].firstMatch.tap()
    XCTAssertTrue(element("files.screen.410").appears(within: 10), "Videos never reopened")
    openMoveSheet(for: "files.item.440")
    openMoveLevel(410)
    openMoveLevel(440)
    XCTAssertTrue(element("sheet.failure").appears(within: 10), "into itself showed no error")
    try captureBoard("rd-ios-69-move-into-itself")
  }

  func testMoreMenu() throws {
    orient(.portrait)
    app.launch()
    reachFilesRoot()
    openMoreMenu()
    try captureBoard("rd-ios-05-more")
  }

  func testRename() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    let alert = openRename()
    XCTAssertEqual(alert.textFields.firstMatch.value as? String, Self.subtitleName)
    XCTAssertFalse(
      alert.buttons["Rename"].firstMatch.isEnabled, "Rename is enabled for an unchanged name")
    try captureBoard("rd-ios-20-rename")
  }

  func testNewFolder() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    openMoreMenu()
    app.buttons["New folder"].tap()
    let alert = app.putioAlert("New folder")
    XCTAssertTrue(alert.appears(within: 5), "New folder never opened")
    XCTAssertTrue(alert.staticTexts["In Low Tide"].exists, "New folder does not name its folder")
    XCTAssertFalse(
      alert.buttons["Create"].firstMatch.isEnabled, "Create is enabled for an empty name")
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 5), "the name field never took focus")
    app.typeText("Season 5")
    XCTAssertTrue(
      alert.buttons["Create"].firstMatch.isEnabled, "Create stayed disabled for a name")
    try captureBoard("rd-ios-21-new-folder")
  }

  func testRenameFailedToast() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    let alert = openRename()
    app.typeText("Low Tide – Episode 1.de")
    XCTAssertEqual(
      alert.textFields.firstMatch.value as? String, "Low Tide – Episode 1.de.srt",
      "typing did not replace only the stem")
    alert.buttons["Rename"].firstMatch.tap()
    XCTAssertTrue(alert.disappears(within: 5), "the alert stayed open after Rename")
    XCTAssertTrue(app.staticTexts["Couldn’t rename"].appears(within: 10), "no failure toast")
    XCTAssertTrue(app.buttons["Try again"].exists, "the failure toast offers no Try again")
    XCTAssertTrue(
      element("files.item.445").label.hasPrefix(Self.subtitleName), "the failed rename stuck")
    try captureBoard("rd-ios-77-rename-failed-toast")
  }

  func testNewFolderFailedToast() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-create-folder-fails-once")
    app.launch()
    openSeasonFolder()
    openMoreMenu()
    app.buttons["New folder"].tap()
    let alert = app.putioAlert("New folder")
    XCTAssertTrue(alert.appears(within: 5), "New folder never opened")
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 5), "the name field never took focus")
    app.typeText("Season 5")
    alert.buttons["Create"].firstMatch.tap()
    XCTAssertTrue(alert.disappears(within: 5), "the alert stayed open after Create")
    XCTAssertTrue(
      app.staticTexts["Couldn’t create folder"].appears(within: 10), "no failure toast")
    let retry = app.buttons["Try again"]
    XCTAssertTrue(retry.exists, "the failure toast offers no Try again")
    XCTAssertFalse(app.staticTexts["Season 5"].exists, "the failed folder appeared")
    try captureBoard("rd-ios-81-new-folder-failed-toast")
    retry.tap()
    XCTAssertTrue(
      app.staticTexts["Season 5"].appears(within: 10), "Try again did not create the same name")
  }

  func testSortMenu() throws {
    orient(.portrait)
    app.launch()
    reachFilesRoot()
    let sort = app.buttons["files.sort"]
    XCTAssertTrue(sort.appears(within: 5), "the folder has no sort button")
    sort.tap()
    XCTAssertTrue(app.staticTexts["Sort by"].appears(within: 5), "the sort menu did not open")
    XCTAssertTrue(app.staticTexts["Videos"].exists, "the sort menu has no Videos section")
    try captureBoard("rd-ios-04-sort")
  }

  func testSortingUpdate() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    let sort = app.buttons["files.sort"]
    XCTAssertTrue(sort.appears(within: 5), "the folder has no sort button")
    sort.tap()
    let sizeChoice = app.sortChoice("Size")
    XCTAssertTrue(sizeChoice.appears(within: 5), "the sort menu has no Size row")
    sizeChoice.tap()
    XCTAssertTrue(
      element("files.sorting.440").shows(within: 2), "the folder never said it was updating")
    try captureBoard("rd-ios-72-sorting")
  }

  func testSelection() throws {
    orient(.portrait)
    app.launch()
    openSeasonFolder()
    select(["files.item.441", "files.item.442", "files.item.443"])
    assertSelectionBar(["move", "download", "watched", "trash"])
    try captureBoard("rd-ios-06-selection")
  }

  func testSelectionMixed() throws {
    orient(.portrait)
    app.launch()
    openRoot()
    select(["files.item.410", "files.item.412", "files.item.413"])
    assertSelectionBar(["move", "trash"])
    try captureBoard("rd-ios-58-selection-mixed")
  }

  func testSelectionNone() throws {
    orient(.portrait)
    app.launch()
    openRoot()
    select([])
    assertSelectionBar(["move", "trash"])
    XCTAssertFalse(element("selection.action.move").isEnabled, "an empty selection can move")
    XCTAssertFalse(element("selection.action.trash").isEnabled, "an empty selection can trash")
    try captureBoard("rd-ios-59-selection-none")
  }

  func testSelectionTrashOff() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-trash-disabled")
    app.launch()
    openSeasonFolder()
    select(["files.item.441", "files.item.442", "files.item.443"])
    assertSelectionBar(["move", "download", "watched", "trash"])
    XCTAssertEqual(element("selection.action.trash").label, "Delete")
    try captureBoard("rd-ios-68-selection-trash-off")
  }

  func testSelectionAll() throws {
    orient(.portrait)
    app.launch()
    openRoot()
    select([])
    app.buttons["selection.toggle-all"].tap()
    XCTAssertEqual(element("files.item.410").value as? String, "Selected")
    XCTAssertEqual(element("files.item.413").value as? String, "Selected")
    assertSelectionBar(["move", "trash"])
    try captureBoard("rd-ios-70-selection-all")
  }

  func testSelectionTrashed() throws {
    orientForBoardDevice()
    app.launch()
    openSeasonFolder()
    select(["files.item.441", "files.item.442", "files.item.443"])
    element("selection.action.trash").tap()
    XCTAssertTrue(
      app.staticTexts["Moved 3 items to trash"].appears(within: 10), "no bulk trash toast")
    XCTAssertTrue(app.selectionActions.disappears(within: 5), "bulk Trash kept selection")
    XCTAssertTrue(app.buttons["Undo"].exists, "the bulk trash toast has no Undo")
    try captureBoard("rd-ios-60-selection-trashed")
  }

  func testSelectionFailed() throws {
    orientForBoardDevice()
    app.launchArguments.append("--putio-harness-bulk-trash-refusal")
    app.launch()
    openSeasonFolder()
    select(["files.item.441", "files.item.442"])
    element("selection.action.trash").tap()
    XCTAssertTrue(
      app.staticTexts["2 items are still in Files."].appears(within: 10), "no failure toast")
    XCTAssertTrue(app.buttons["Try again"].exists, "the failure toast has no Try again")
    XCTAssertLessThanOrEqual(
      app.buttons["Try again"].frame.maxY, element("selection.action.trash").frame.minY,
      "the failure toast covers the selection bar")
    XCTAssertEqual(element("files.item.441").value as? String, "Selected")
    XCTAssertEqual(element("files.item.442").value as? String, "Selected")
    try captureBoard("rd-ios-61-selection-failed")
  }

  func testIPadSelection() throws {
    orient(.landscapeLeft)
    app.launch()
    openSeasonFolder()
    selectVideo(element("files.item.443"), id: 443, primary: "Play")
    select(["files.item.441", "files.item.442"])
    assertSelectionBar(["move", "download", "watched", "trash"])
    XCTAssertTrue(tabButton("Downloads").exists, "selection hid the iPad tab bar")
    XCTAssertTrue(
      element("files.detail.443").disappears(within: 5), "selection kept the open file")
    XCTAssertTrue(app.staticTexts["No file selected"].exists, "selection opened a file")
    try captureBoard("rd-ios-24-ipad-selection")
  }

  func testVideoPlayer() throws {
    try captureVideoPlayer(.landscapeLeft, board: "rd-ios-pb-02-video")
  }

  func testPortraitVideoPlayer() throws {
    app.launchArguments.append("--putio-harness-rotate-off")
    try captureVideoPlayer(.portrait, board: "rd-ios-pb-43-portrait-video")
  }

  func testDuoVideoPlayer() throws {
    playBoardEpisode(orientation: .portrait)
    let playPause = element("video.play-pause")
    app.setVideoPlaying(false, with: playPause)
    assertVideoFillsDuoWindow()
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] != "1" {
      app.setVideoPlaying(true, with: playPause)
    }
    try captureBoard("rd-ios-pb-48-duo-closed-video")
    let environment = ProcessInfo.processInfo.environment
    guard environment["PUTIO_BOARD_TEXT_AUDIT"] != "1",
      environment["PUTIO_BOARD_DEVICE"] == "duo-folded"
    else { return }

    app.setVideoPlaying(false, with: playPause)
    try unfold()
    try assertVideoPlaysAfterPostureChange(resume: true)
    try fold()
    try assertVideoPlaysAfterPostureChange(resume: false)
  }

  private func assertVideoPlaysAfterPostureChange(resume: Bool) throws {
    XCTAssertTrue(element("video.ready").exists, "the posture change closed the video")
    assertVideoFillsDuoWindow()
    let title = element("video.title")
    app.revealVideoControls(showing: title)
    XCTAssertEqual(title.label, "Low Tide – Episode 1.mkv")
    let position = element("video.current-position")
    let start = try XCTUnwrap(position.value as? String, "the player reports no position")
    if resume { app.setVideoPlaying(true, with: element("video.play-pause")) }
    let advanced = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value != %@", start), object: position)
    XCTAssertEqual(
      XCTWaiter.wait(for: [advanced], timeout: 10), .completed,
      "the video does not play after the posture change")
  }

  private func assertVideoFillsDuoWindow() {
    let boardSizes = [Self.foldedDuoSize, Self.openDuoSize]
    XCTAssertTrue(
      waitUntil(10) { boardSizes.contains(app.mainWindow.frame.size) },
      "the player window is not a Duo board size: \(app.mainWindow.frame.size)")
    let window = app.mainWindow.frame
    let castButton = element("cast.button")
    for _ in 0..<3 where !castButton.appears(within: 2) {
      app.mainWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.3)).tap()
    }
    XCTAssertTrue(castButton.appears(within: 5), "the player controls never settled")
    XCTAssertEqual(
      app.videoRouteGroup(), ["video.picture-in-picture", "video.airplay", "cast.button"])
    let close = app.videoClose.frame
    let cast = castButton.frame
    let scrubber = element("video.scrubber").frame
    XCTAssertLessThan(close.midY, window.midY, "Close left the top of the player")
    XCTAssertGreaterThan(scrubber.midY, window.midY, "the scrubber left the bottom of the player")
    XCTAssertGreaterThan(cast.midX, window.midX, "the route buttons left the trailing side")
    XCTAssertLessThanOrEqual(cast.maxX, window.maxX, "the route buttons are cut off")
    XCTAssertLessThanOrEqual(scrubber.maxX, window.maxX, "the scrubber is cut off")
  }

  private func captureVideoPlayer(_ orientation: UIDeviceOrientation, board: String) throws {
    playBoardEpisode(orientation: orientation)
    let playPause = element("video.play-pause")
    let auditsText = ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] == "1"
    app.setVideoPlaying(false, with: playPause)
    XCTAssertEqual(
      app.videoRouteGroup(), ["video.picture-in-picture", "video.airplay", "cast.button"])
    for (chip, label) in [
      ("audio", "Audio: English"), ("subtitles", "Subtitles: English"),
      ("speed", "Playback speed 1×"),
    ] {
      let control = element("video.chip.\(chip)")
      app.revealVideoControls(showing: control)
      XCTAssertEqual(control.label, label)
    }
    let speed = element("video.chip.speed")
    XCTAssertLessThanOrEqual(
      speed.frame.maxY, element("video.scrubber").frame.minY, "the chips overlap the scrubber")
    XCTAssertGreaterThanOrEqual(
      speed.frame.minY, playPause.frame.maxY, "the chips overlap the transport buttons")
    if orientation != .portrait, UIDevice.current.userInterfaceIdiom == .phone {
      let cue = element("video.subtitle-cue")
      XCTAssertTrue(cue.waitForExistence(timeout: 10), "the player draws no subtitle cue")
      XCTAssertGreaterThanOrEqual(
        cue.frame.minY, playPause.frame.maxY, "the subtitle cue touches the transport buttons")
      XCTAssertLessThanOrEqual(
        cue.frame.maxY, speed.frame.minY, "the subtitle cue covers the chips")
    }
    if orientation == .portrait, UIDevice.current.userInterfaceIdiom == .phone {
      app.revealVideoControls(showing: app.videoClose)
      XCTAssertGreaterThanOrEqual(
        element("video.title").frame.minY, app.videoClose.frame.maxY,
        "the portrait title shares the button row")
      XCTAssertLessThan(app.mainWindow.frame.width, app.mainWindow.frame.height)
    }
    if !auditsText { app.setVideoPlaying(true, with: playPause) }
    try captureBoard(board)
  }

  func testVideoNoCastDevice() throws {
    playBoardEpisode(["--putio-harness-cast-no-device"])
    let playPause = element("video.play-pause")
    app.setVideoPlaying(false, with: playPause)
    XCTAssertEqual(app.videoRouteGroup(), ["video.picture-in-picture", "video.airplay"])
    XCTAssertFalse(app.buttons["cast.button"].exists, "Cast showed with no device")
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] != "1" {
      app.setVideoPlaying(true, with: playPause)
    }
    try captureBoard("rd-ios-pb-45-no-cast-device")
  }

  func testCastPicker() throws {
    playBoardEpisode()
    let castButton = app.buttons["cast.button"]
    app.revealVideoControls(showing: castButton)
    castButton.tap()
    let speaker = app.buttons["cast.picker.device.kitchen-speaker"]
    XCTAssertTrue(speaker.appears(within: 5), "Cast opened no picker")
    XCTAssertTrue(app.staticTexts["Cast to"].exists, "the picker has no title")
    XCTAssertTrue(speaker.label.contains("Audio only"), speaker.label)
    XCTAssertTrue(element("cast.picker.searching").exists, "the picker is not searching")
    try captureBoard("rd-ios-pb-31-cast-picker")
  }

  func testCastLocalNetworkOff() throws {
    playBoardEpisode(["--putio-harness-cast-local-network-denied"])
    let castButton = app.buttons["cast.button"]
    app.revealVideoControls(showing: castButton)
    castButton.tap()
    XCTAssertTrue(
      app.staticTexts["Local network access is off"].appears(within: 5),
      "Cast did not explain Local Network")
    XCTAssertTrue(app.staticTexts["Turn it on in Settings to find Cast devices."].exists)
    XCTAssertTrue(app.buttons["cast.local-network.cancel"].exists, "no Cancel")
    XCTAssertTrue(app.buttons["cast.local-network.settings"].exists, "no Open Settings")
    XCTAssertFalse(element("cast.picker").exists, "the picker opened anyway")
    try captureBoard("rd-ios-pb-33-local-network-off")
  }

  func testCastLoading() throws {
    castBoardEpisode(["--putio-harness-cast-load-held"])
    XCTAssertTrue(element("cast.loading").appears(within: 10), "no loading layout")
    XCTAssertTrue(app.staticTexts["Loading on Living Room TV"].exists)
    XCTAssertTrue(app.buttons["cast.stop"].exists, "loading offers no Stop casting")
    try captureBoard("rd-ios-pb-32-cast-loading")
  }

  func testCasting() throws {
    castBoardEpisode()
    XCTAssertTrue(element("cast.playing").appears(within: 15), "the receiver never played")
    XCTAssertTrue(app.staticTexts["Playing on Living Room TV"].exists)
    XCTAssertEqual(app.buttons["cast.toggle"].label, "Pause")
    XCTAssertEqual(app.buttons["cast.button"].label, "Cast, connected")
    XCTAssertFalse(element("video.picture-in-picture").exists, "casting kept Picture in Picture")
    XCTAssertFalse(element("video.chip.speed").exists, "casting kept Speed")
    XCTAssertEqual(element("video.chip.audio").label, "Audio: English")
    XCTAssertEqual(element("video.chip.subtitles").label, "Subtitles: English")
    try captureBoard("rd-ios-pb-08-casting")
  }

  func testCastFailed() throws {
    castBoardEpisode(["--putio-harness-cast-load-fails-once"])
    XCTAssertTrue(element("cast.failed").appears(within: 15), "the failed load showed no failure")
    XCTAssertTrue(app.staticTexts["Can’t play this on Living Room TV."].exists)
    XCTAssertTrue(app.buttons["cast.retry"].exists, "the failure offers no Try again")
    XCTAssertTrue(app.buttons["cast.stop"].exists, "the failure offers no Stop casting")
    try captureBoard("rd-ios-pb-09-cast-failed")
  }

  private func castBoardEpisode(_ arguments: [String] = []) {
    playBoardEpisode(arguments)
    let castButton = app.buttons["cast.button"]
    app.revealVideoControls(showing: castButton)
    castButton.tap()
    let tv = app.buttons["cast.picker.device.living-room-tv"]
    XCTAssertTrue(tv.appears(within: 5), "Cast opened no picker")
    tv.tap()
    XCTAssertTrue(tv.disappears(within: 5), "choosing a device kept the picker open")
  }

  func testVideoAirPlay() throws {
    playBoardEpisode(["--putio-harness-airplay-device", "Living Room"])
    let placeholder = element("video.airplay-placeholder")
    XCTAssertTrue(placeholder.appears(within: 5), "AirPlay showed no placeholder")
    XCTAssertTrue(app.staticTexts["This video is playing on “Living Room”."].exists)
    let playPause = element("video.play-pause")
    app.setVideoPlaying(false, with: playPause)
    XCTAssertFalse(element("video.picture-in-picture").exists, "AirPlay kept Picture in Picture")
    XCTAssertFalse(app.buttons["cast.button"].exists, "AirPlay kept Cast")
    XCTAssertTrue(element("video.airplay").exists, "AirPlay lost its route button")
    let speed = element("video.chip.speed")
    XCTAssertEqual(speed.label, "Playback speed 1×")
    XCTAssertGreaterThanOrEqual(
      playPause.frame.minY, placeholder.frame.maxY, "the transport overlaps the AirPlay message")
    XCTAssertLessThanOrEqual(
      playPause.frame.maxY, speed.frame.minY, "the transport overlaps the chips")
    XCTAssertFalse(element("video.subtitle-cue").exists, "AirPlay drew the subtitle cue")
    try captureBoard("rd-ios-pb-23-airplay")
  }

  func testVideoAudioMenu() throws {
    playBoardEpisode()
    let english = element("video.audio.0")
    openVideoChipMenu("audio", showing: english)
    XCTAssertTrue(english.appears(within: 5), "the Audio chip opened no menu")
    XCTAssertTrue(english.label.contains("English"), english.label)
    XCTAssertTrue(english.label.contains("AAC · mono"), english.label)
    XCTAssertTrue(element("video.audio.1").label.contains("Turkish"))
    try captureBoard("rd-ios-pb-06-audio")
  }

  func testVideoSpeedMenu() throws {
    playBoardEpisode()
    let slowest = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ OR label == %@", "video.speed.0.25", "0.25×"))
      .firstMatch
    openVideoChipMenu("speed", showing: slowest)
    XCTAssertTrue(slowest.appears(within: 5), "the speed chip opened no menu")
    try captureBoard("rd-ios-pb-07-speed")
  }

  private func openVideoChipMenu(_ name: String, showing firstRow: XCUIElement) {
    let playPause = element("video.play-pause")
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] == "1" {
      app.setVideoPlaying(false, with: playPause)
    }
    let chip = element("video.chip.\(name)")
    for _ in 0..<3 {
      app.revealVideoControls(showing: chip)
      chip.tap()
      if firstRow.waitForExistence(timeout: 3) { return }
    }
  }

  func testVideoNextEpisode() throws {
    playBoardEpisode(["--putio-harness-next-episode", "--putio-harness-rotate-off"])
    XCTAssertTrue(element("video.next-lookup").hasValue("id=442", within: 10))
    let playPause = element("video.play-pause")
    let chip = element("video.next-episode")
    app.setVideoPlaying(false, with: playPause)
    app.revealVideoControls(showing: chip)
    XCTAssertEqual(chip.label, "Next episode")
    XCTAssertLessThanOrEqual(
      chip.frame.maxY, element("video.scrubber").frame.minY, "the chip overlaps the scrubber")
    XCTAssertGreaterThanOrEqual(
      chip.frame.minY, playPause.frame.maxY, "the chip overlaps the transport buttons")
    XCTAssertGreaterThan(
      chip.frame.minX, element("video.chip.speed").frame.maxX, "the chip is not after the chips")
    XCTAssertFalse(element("video.up-next").exists, "the card showed before the end")
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] != "1" {
      app.setVideoPlaying(true, with: playPause)
    }
    try captureBoard("rd-ios-pb-35-next-episode")
    app.revealVideoControls(showing: chip)
    chip.tap()
    assertPlaysSecondEpisode("Next episode")
  }

  func testVideoUpNext() throws {
    playBoardEpisode([
      "--putio-harness-next-episode", "--putio-harness-rotate-off",
      "--putio-harness-up-next-held",
    ])
    XCTAssertTrue(element("video.next-lookup").hasValue("id=442", within: 10))
    playBoardEpisodeToItsEnd()
    let card = element("video.up-next")
    XCTAssertTrue(card.appears(within: 30), "the Up next card never showed")
    let cardFrame = card.frame
    XCTAssertLessThanOrEqual(
      cardFrame.maxY, element("video.scrubber").frame.minY, "the card overlaps the scrubber")
    XCTAssertGreaterThanOrEqual(
      cardFrame.minY, element("video.play-pause").frame.maxY,
      "the card covers the transport buttons")
    XCTAssertGreaterThanOrEqual(
      cardFrame.maxX, element("video.remaining").frame.maxX - 1, "the card is not on the right")
    XCTAssertEqual(
      element("video.next-title").label, "Low Tide – Episode 2.mkv")
    let countdown = element("video.next-countdown").label
    XCTAssertTrue(countdown.hasPrefix("Up next in "), "the card read \(countdown)")
    XCTAssertEqual(element("video.cancel-next").label, "Cancel")
    XCTAssertEqual(element("video.play-next").label, "Play next")
    XCTAssertFalse(element("video.next-episode").exists, "the chip stayed beside the card")
    try captureBoard("rd-ios-pb-21-up-next")
    element("video.play-next").tap()
    assertPlaysSecondEpisode("Play next")
  }

  func testVideoNextNotFound() throws {
    playBoardEpisode([
      "--putio-harness-next-episode", "--putio-harness-rotate-off",
      "--putio-harness-next-file-fails", "2", "--putio-harness-up-next-held",
    ])
    XCTAssertTrue(element("video.next-lookup").hasValue("none", within: 10))
    XCTAssertFalse(element("video.next-episode").exists, "a failed lookup offered Next episode")
    playBoardEpisodeToItsEnd()
    let failure = element("video.next-error")
    XCTAssertTrue(failure.appears(within: 30), "the failed lookup showed no error")
    XCTAssertTrue(app.staticTexts["Couldn’t find the next video"].exists)
    XCTAssertTrue(element("video.close").exists, "the error lost Close")
    try captureBoard("video-next-not-found")
    app.buttons["video.next-error.retry"].tap()
    let playNext = element("video.play-next")
    XCTAssertTrue(playNext.appears(within: 10), "Try again did not offer the next video")
    playNext.tap()
    assertPlaysSecondEpisode("Play next")
  }

  private func playBoardEpisodeToItsEnd() {
    let scrubber = element("video.scrubber")
    app.revealVideoControls(showing: scrubber)
    scrubber.adjust(toNormalizedSliderPosition: 0.99)
    XCTAssertTrue(element("video.ended").appears(within: 30), "the episode never ended")
  }

  private func assertPlaysSecondEpisode(_ trigger: String) {
    XCTAssertTrue(
      element("video.presented-route").hasValue("id=442", within: 20),
      "\(trigger) did not open the second episode")
    XCTAssertTrue(element("video.ready").appears(within: 15), "the second episode never played")
  }

  private func playBoardEpisode(
    _ arguments: [String] = [], orientation: UIDeviceOrientation = .landscapeLeft
  ) {
    letPlayerFollowPortraitPosture()
    orient(orientation)
    app.launchArguments +=
      [
        "--putio-harness-subtitled-stream", "--putio-harness-picture-in-picture",
      ] + arguments
    app.launch()
    openSeasonFolder()
    let episode = element("files.item.441")
    XCTAssertTrue(episode.appears(within: 10), "the first episode never appeared")
    episode.tap()
    let detailPlay = element("files.detail.play")
    if detailPlay.appears(within: 3) { detailPlay.tap() }
    let retry = app.buttons["Try again"]
    if retry.appears(within: 10) { retry.tap() }
    XCTAssertTrue(element("video.ready").appears(within: 15), "the episode never played")
    let title = element("video.title")
    app.revealVideoControls(showing: title)
    XCTAssertEqual(title.label, "Low Tide – Episode 1.mkv")
    let position = element("video.current-position")
    let advanced = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value != '0'"), object: position)
    XCTAssertEqual(
      XCTWaiter.wait(for: [advanced], timeout: 10), .completed, "the episode is not playing")
  }

  func testSubtitlesMenu() throws {
    openSubtitledEpisode(tracks: "three")
    openSubtitlesChip()
    for (row, name) in [(0, "English"), (1, "Spanish"), (2, "Turkish")] {
      XCTAssertTrue(
        app.buttons["video.subtitles.\(row)"].label.hasPrefix(name), "row \(row) lacks \(name)")
    }
    XCTAssertTrue(app.buttons["video.subtitles.size-and-timing"].exists)
    try captureBoard("rd-ios-pb-03-subtitles")
  }

  func testNoSubtitles() throws {
    openSubtitledEpisode(tracks: "none")
    XCTAssertEqual(element("video.chip.subtitles").label, "Subtitles: Off")
    openSubtitlesChip()
    let none = app.buttons["video.subtitles.none"]
    XCTAssertTrue(none.appears(within: 5), "the menu does not say no captions are available")
    XCTAssertFalse(none.isEnabled)
    XCTAssertFalse(app.buttons["video.subtitles.size-and-timing"].exists)
    try captureBoard("rd-ios-pb-20-no-subtitles")
  }

  func testSubtitlesFailed() throws {
    openSubtitledEpisode(tracks: "failing")
    openSubtitlesChip()
    let turkish = app.buttons["video.subtitles.1"]
    XCTAssertTrue(turkish.appears(within: 5), "the menu lacks the failing track")
    turkish.tap()
    XCTAssertTrue(
      app.staticTexts["Couldn’t load subtitles"].shows(within: 15), "no toast for the failure")
    try captureBoard("rd-ios-pb-38-subtitles-failed")
    let chip = element("video.chip.subtitles")
    XCTAssertTrue(holds(chip, "label == 'Subtitles: Off'"), chip.label)
  }

  func testSubtitleSizeAndTiming() throws {
    openSubtitledEpisode(tracks: "one")
    openSubtitlesChip()
    let row = app.buttons["video.subtitles.size-and-timing"]
    XCTAssertTrue(row.isEnabled, "Size and timing is disabled")
    XCTAssertTrue(row.label.contains("Medium · 0.0 s"), row.label)
    row.tap()
    XCTAssertTrue(
      app.steppers["video.subtitle-timing"].appears(within: 5), "Size and timing never opened")
    XCTAssertTrue(app.buttons["video.subtitle-timing.reset"].exists)
    try captureBoard("rd-ios-pb-22-size-and-timing")
  }

  private func openSubtitledEpisode(tracks: String) {
    letPlayerFollowPortraitPosture()
    orient(.landscapeLeft)
    app.launchArguments += [
      "--putio-harness-subtitle-tracks", tracks, "--putio-harness-picture-in-picture",
    ]
    app.launch()
    openSeasonFolder()
    let episode = element("files.item.441")
    XCTAssertTrue(episode.appears(within: 10), "the first episode never appeared")
    episode.tap()
    let detailPlay = element("files.detail.play")
    if detailPlay.appears(within: 3) { detailPlay.tap() }
    let retry = app.buttons["Try again"]
    if retry.appears(within: 10) { retry.tap() }
    XCTAssertTrue(element("video.ready").appears(within: 15), "the episode never played")
    let position = element("video.current-position")
    XCTAssertTrue(holds(position, "value != '0'"), "the episode is not playing")
    app.setVideoPlaying(false, with: element("video.play-pause"))
  }

  private func openSubtitlesChip() {
    let chip = element("video.chip.subtitles")
    app.revealVideoControls(showing: chip)
    chip.tap()
    XCTAssertTrue(app.buttons["video.subtitles.off"].appears(within: 5), "no subtitles menu")
  }

  private func holds(_ target: XCUIElement, _ format: String) -> Bool {
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: format), object: target)
    return XCTWaiter.wait(for: [expectation], timeout: 10) == .completed
  }

  func testVideoAccessExpired() throws {
    openFailingEpisode(faults: "forbidden,forbidden")
    XCTAssertTrue(app.staticTexts["Couldn’t play this video"].exists)
    XCTAssertTrue(app.staticTexts["Playback access expired. Try again to refresh it."].exists)
    try captureBoard("rd-ios-pb-18-link-expired")
  }

  func testVideoConnectionLost() throws {
    openFailingEpisode(faults: "refused")
    XCTAssertTrue(app.staticTexts["Connection lost"].exists)
    XCTAssertTrue(app.staticTexts["Check your connection and try again."].exists)
    try captureBoard("rd-ios-pb-19-connection-lost")
  }

  func testConversionQueued() throws {
    openConvertingEpisode("queued", showing: "video.conversion-waiting")
    XCTAssertTrue(app.staticTexts["Waiting to convert"].exists)
    assertConversionActions()
    try captureBoard("rd-ios-pb-28-conversion-queued")
  }

  func testConversionConverting() throws {
    openConvertingEpisode("converting", showing: "video.conversion-progress")
    XCTAssertTrue(app.staticTexts["Converting to MP4…"].exists)
    XCTAssertEqual(element("video.conversion-progress").value as? String, "62%")
    assertConversionActions()
    try captureBoard("rd-ios-pb-15-converting")
  }

  func testPortraitConversionConverting() throws {
    app.launchArguments.append("--putio-harness-rotate-off")
    openConvertingEpisode("converting", showing: "video.conversion-progress", .portrait)
    XCTAssertTrue(app.staticTexts["Converting to MP4…"].exists)
    XCTAssertEqual(element("video.conversion-progress").value as? String, "62%")
    assertConversionActions()
    XCTAssertLessThan(app.mainWindow.frame.width, app.mainWindow.frame.height)
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertGreaterThanOrEqual(
        element("video.title").frame.minY, app.videoClose.frame.maxY,
        "the portrait title shares the button row")
    }
    try captureBoard("rd-ios-pb-44-portrait-converting")
  }

  func testConversionFailed() throws {
    openConvertingEpisode("failed", showing: "video.error")
    XCTAssertTrue(app.staticTexts["Conversion failed"].exists)
    XCTAssertTrue(app.staticTexts["Try again later."].exists)
    XCTAssertTrue(app.buttons["Convert again"].exists, "the failure offers no Convert again")
    try captureBoard("rd-ios-pb-16-conversion-failed")
  }

  func testConversionStatusFailed() throws {
    openConvertingEpisode("offline", showing: "video.error")
    XCTAssertTrue(app.staticTexts["Can’t check conversion status"].exists)
    XCTAssertTrue(app.staticTexts["Check your connection and try again."].exists)
    XCTAssertTrue(app.buttons["Try again"].exists, "the status failure offers no Try again")
    XCTAssertFalse(app.staticTexts["Conversion failed"].exists)
    try captureBoard("rd-ios-pb-29-conversion-status-failed")
  }

  func testCannotConvert() throws {
    openConvertingEpisode("unavailable", showing: "video.error")
    XCTAssertTrue(app.staticTexts["Can’t play this file"].exists)
    XCTAssertTrue(app.staticTexts["This video can’t be converted."].exists)
    XCTAssertTrue(app.buttons["Open in VLC"].exists, "Can’t play this file offers no VLC")
    try captureBoard("rd-ios-pb-30-cannot-convert")
  }

  func testCantPlayTheOriginal() throws {
    app.launchArguments += [
      "--putio-harness-original-fails", "none", "--putio-harness-vlc-installed",
    ]
    letPlayerFollowPortraitPosture()
    orient(.landscapeLeft)
    app.launch()
    openSeasonFolder()
    let episode = element("files.item.441")
    XCTAssertTrue(episode.appears(within: 10), "the first episode never appeared")
    episode.tap()
    let detailPlay = element("files.detail.play")
    if detailPlay.appears(within: 3) { detailPlay.tap() }
    app.answerResumePrompt()
    XCTAssertTrue(element("video.error").appears(within: 30), "the original never gave up")
    XCTAssertTrue(app.staticTexts["Can’t play this file"].exists)
    let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    XCTAssertTrue(
      app.staticTexts[
        "This \(device) can’t play the original file, and it has no converted version."
      ].exists, "the message does not name this \(device)")
    XCTAssertTrue(app.buttons["Open in VLC"].exists, "Can’t play this file offers no VLC")
    XCTAssertEqual(
      element("video.title").label, "Low Tide – Episode 1.mkv")
    try captureBoard("rd-ios-pb-17-cant-play")
  }

  private func openConvertingEpisode(
    _ conversion: String, showing state: String,
    _ orientation: UIDeviceOrientation = .landscapeLeft
  ) {
    app.launchArguments += [
      "--putio-harness-episode-conversion", conversion, "--putio-harness-vlc-installed",
    ]
    letPlayerFollowPortraitPosture()
    orient(orientation)
    app.launch()
    openSeasonFolder()
    let episode = element("files.item.441")
    XCTAssertTrue(episode.appears(within: 10), "the first episode never appeared")
    episode.tap()
    let detailPlay = element("files.detail.play")
    if detailPlay.appears(within: 3) { detailPlay.tap() }
    XCTAssertTrue(element(state).appears(within: 15), "the gate never showed \(state)")
    XCTAssertEqual(
      element("video.title").label, "Low Tide – Episode 1.mkv")
  }

  private func assertConversionActions() {
    XCTAssertTrue(element("conversion.explanation").exists, "the gate has no explanation")
    XCTAssertTrue(app.buttons["Cancel"].exists, "the gate offers no Cancel")
    XCTAssertTrue(app.buttons["Open in VLC"].exists, "the gate offers no Open in VLC")
  }

  private func openFailingEpisode(faults: String) {
    app.launchArguments += ["--putio-harness-video-faults", faults]
    letPlayerFollowPortraitPosture()
    orient(.landscapeLeft)
    app.launch()
    openSeasonFolder()
    let episode = element("files.item.441")
    XCTAssertTrue(episode.appears(within: 10), "the first episode never appeared")
    episode.tap()
    let detailPlay = element("files.detail.play")
    if detailPlay.appears(within: 3) { detailPlay.tap() }
    XCTAssertTrue(element("video.error").appears(within: 15), "the episode never failed")
    XCTAssertTrue(app.buttons["Try again"].exists, "the error offers no Try again")
    XCTAssertEqual(
      element("video.title").label, "Low Tide – Episode 1.mkv")
  }

  func testPreparingVideo() throws {
    openHeldVideo(.start)
    XCTAssertTrue(element("video.preparing").appears(within: 15), "the player never said it waits")
    XCTAssertTrue(app.staticTexts["Preparing video…"].exists, "the wait has no label")
    XCTAssertTrue(app.videoClose.exists, "the wait offers no Close")
    XCTAssertFalse(element("video.play-pause").exists, "the wait shows the transport")
    try captureBoard("rd-ios-pb-24-preparing-video")
  }

  func testBuffering() throws {
    openHeldVideo(.middle)
    let spinner = element("video.buffering-spinner")
    XCTAssertTrue(spinner.appears(within: 50), "playback never buffered")
    XCTAssertFalse(element("video.buffering").exists, "the label showed before 10 seconds")
    XCTAssertTrue(element("video.skip-back").exists, "buffering hid the other controls")
    XCTAssertTrue(element("video.scrubber").exists, "buffering hid the scrubber")
    try captureBoard("rd-ios-pb-10-buffering")
  }

  func testBufferingLong() throws {
    openHeldVideo(.middle)
    XCTAssertTrue(element("video.buffering").appears(within: 60), "the label never showed")
    XCTAssertTrue(app.staticTexts["Buffering…"].exists, "the label reads differently")
    XCTAssertTrue(element("video.buffering-spinner").exists, "the label replaced the spinner")
    try captureBoard("rd-ios-pb-26-buffering-long")
  }

  func testStalled() throws {
    openHeldVideo(.middle)
    XCTAssertTrue(element("video.stalled").appears(within: 80), "playback never stalled")
    XCTAssertTrue(app.staticTexts["Playback stalled"].exists, "the stall has no title")
    XCTAssertEqual(app.buttons["video.stalled.back"].label, "Back")
    XCTAssertEqual(app.buttons["video.stalled.retry"].label, "Try again")
    XCTAssertTrue(app.videoClose.exists, "the stall offers no Close")
    XCTAssertFalse(element("video.play-pause").exists, "the stall shows the transport")
    let retry = app.buttons["video.stalled.retry"].frame
    XCTAssertEqual(
      screenLuminance(at: CGPoint(x: retry.midX, y: retry.maxY + 32)), 0x11 / 255, accuracy: 0.01,
      "the last video frame shows behind the stall")
    try captureBoard("rd-ios-pb-27-stalled")
  }

  private func openHeldVideo(_ hold: HeldStream.Hold) {
    let stream = HeldStream()
    app.launchEnvironment["PUTIO_HARNESS_HELD_STREAM"] = stream.environment(hold)
    addTeardownBlock { stream.release() }
    letPlayerFollowPortraitPosture()
    orient(.landscapeLeft)
    app.launch()
    openSeasonFolder()
    let episode = element("files.item.441")
    XCTAssertTrue(episode.appears(within: 10), "the first episode never appeared")
    episode.tap()
    let detailPlay = element("files.detail.play")
    if detailPlay.appears(within: 3) { detailPlay.tap() }
    XCTAssertTrue(
      element("video.presented-route").hasValue("id=441", within: 10), "the player never opened")
  }

  func testDirectPlayVideo() throws {
    try openDirectPlay()
    try captureBoard("direct-play-video")
  }

  func testDirectPlayAudioMenu() throws {
    try openDirectPlay()
    let audio = element("video.chip.audio")
    app.revealVideoControls(showing: audio)
    audio.tap()
    XCTAssertTrue(app.buttons["video.audio.2"].appears(within: 5), "the Audio menu never opened")
    try captureBoard("direct-play-audio")
  }

  private func openDirectPlay() throws {
    orient(.landscapeLeft)
    app.launchArguments.append("--putio-harness-picture-in-picture")
    app.launch()
    openRoot()
    let row = element("files.item.412")
    XCTAssertTrue(row.appears(within: 10), "the root video never appeared")
    row.press(forDuration: 1)
    let playWith = app.submenuAction("Play with Direct play", in: "Play")
    XCTAssertTrue(playWith.appears(within: 5), "the menu has no Play with Direct play")
    playWith.tap()
    let startOver = app.buttons["video.resume.start-over"].firstMatch
    if startOver.waitForExistence(timeout: 5) { startOver.tap() }
    XCTAssertTrue(element("video.ready").appears(within: 30), "the original never played")
    let source = element("video.source")
    XCTAssertEqual(source.value as? String, "original-engine")
    let position = element("video.current-position")
    let advanced = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value.intValue >= 2"), object: position)
    XCTAssertEqual(
      XCTWaiter.wait(for: [advanced], timeout: 15), .completed, "the original is not playing")
    let playPause = element("video.play-pause")
    app.setVideoPlaying(false, with: playPause)
    let audio = element("video.chip.audio")
    app.revealVideoControls(showing: audio)
    XCTAssertEqual(audio.label, "Audio: English")
  }

  func testIPadSplit() throws {
    orient(.landscapeLeft)
    app.launch()
    openSeasonFolder()
    let row = element("files.item.442")
    selectVideo(row, id: 442, primary: "Resume from 21:00")
    XCTAssertGreaterThanOrEqual(
      row.frame.maxX, 384, "the list column is narrower than its 384 pt minimum")
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] != "1" {
      XCTAssertEqual(
        element("files.item.443").frame.minY - row.frame.minY, 60, accuracy: 1,
        "iPad Files rows are not 60 pt apart")
    }
    XCTAssertFalse(element("video.ready").exists, "selecting a video started playback")
    assertFact("length", "Length, 49:49")
    assertFact("subtitles", "Subtitles, English, Turkish")
    assertFact("folder", "Folder, Videos / Low Tide")
    XCTAssertTrue(element("files.detail.download").exists, "the detail offers no Download")
    XCTAssertTrue(element("files.detail.more").exists, "the detail offers no More")
    XCTAssertTrue(
      element("files.detail.preview-poster").appears(within: 15), "the poster frame never showed")
    try captureBoard("rd-ios-12-ipad-split")

    rotate(.portrait)
    XCTAssertTrue(element("files.screen.440").appears(within: 5), "rotating reset the Files path")
    XCTAssertTrue(element("files.detail.442").disappears(within: 5), "portrait kept the detail")
    rotate(.landscapeLeft)
    XCTAssertTrue(element("files.detail.442").appears(within: 5), "rotating lost the selection")
    XCTAssertTrue(row.isSelected, "rotating lost the selected row")

    app.navigationBars.buttons["BackButton"].firstMatch.tap()
    XCTAssertTrue(element("files.screen.410").appears(within: 5), "Back never left the folder")
    XCTAssertTrue(element("files.detail.442").exists, "going back emptied the detail")
    assertFact("folder", "Folder, Videos / Low Tide")
    let folder = element("files.item.440")
    XCTAssertTrue(folder.appears(within: 5), "the season folder row is missing")
    folder.tap()
    XCTAssertTrue(element("files.header.440").appears(within: 10), "the folder never pushed")
    XCTAssertTrue(element("files.detail.442").exists, "opening a folder emptied the detail")
    XCTAssertTrue(row.appears(within: 5) && row.isSelected, "the reopened folder lost the tint")

    element("files.detail.play").tap()
    let selection = element("files.selection")
    XCTAssertTrue(selection.appears(within: 10), "Play never opened the video")
    XCTAssertEqual(selection.value as? String, "id=442;parent=440;kind=video")
  }

  func testIPadDetailNotDownloaded() throws {
    orient(.landscapeLeft)
    app.launch()
    openSeasonFolder()
    selectVideo(element("files.item.443"), id: 443, primary: "Play")
    XCTAssertTrue(
      element("files.detail.preview-poster").appears(within: 15), "the poster frame never showed")
    XCTAssertTrue(element("files.detail.download").exists, "the detail offers no Download")
    XCTAssertFalse(element("files.detail.on-device").exists, "a remote file shows on device")
    assertFact("size", "Size, 3.1 GB")
    assertFact("added", "Added, Oct 20, 2026")
    try captureBoard("rd-ios-33-ipad-detail-not-downloaded")

    reachFilesRoot()
    let signIn = element("auth.sign-in")
    let remove = app.buttons["auth.sign-out-remove-downloads"].firstMatch
    addTeardownBlock { @MainActor [self] in
      if !signIn.exists {
        openSignOut()
        if remove.appears(within: 5) { remove.tap() }
      }
      _ = signIn.appears(within: 15)
    }
    selectVideo(element("files.item.412"), id: 412, primary: "Resume from 8:40")
    assertFact("folder", "Folder, Files")
    XCTAssertFalse(
      element("files.detail.preview-poster").appears(within: 5),
      "a video without a screenshot shows a poster")
    element("files.detail.download").tap()
    XCTAssertTrue(element("downloads.screen").appears(within: 10), "Downloads never opened")
    tabButton("Files").tap()
    let onDevice = element("files.detail.on-device")
    XCTAssertTrue(onDevice.appears(within: 90), "the finished download never showed on device")
    XCTAssertFalse(onDevice.isEnabled, "the on-device button is tappable")
    let window = app.mainWindow.frame.size
    let onDeviceCapture = XCTAttachment(
      image: Self.oriented(Self.screenshot(showing: window), toMatch: window))
    onDeviceCapture.name = "ipad-detail-on-device"
    onDeviceCapture.lifetime = .keepAlways
    add(onDeviceCapture)
    XCTAssertFalse(element("files.detail.download").exists, "Download stayed beside on device")
  }

  func testDuoOpen() throws {
    app.launch()
    openSeasonFolder()
    let row = element("files.item.442")
    selectVideo(row, id: 442, primary: "Resume from 21:00")
    assertFact("folder", "Folder, Videos / Low Tide")
    XCTAssertTrue(
      element("files.detail.preview-poster").appears(within: 15), "the poster frame never showed")
    assertColumnIconMargin(row)
    try captureBoard("rd-ios-15-duo-open")

    try fold()
    XCTAssertTrue(element("files.detail.442").appears(within: 10), "folding dropped the selection")
    XCTAssertEqual(element("files.detail.play").label, "Resume from 21:00")
    try unfold()
    XCTAssertTrue(element("files.detail.442").appears(within: 10), "unfolding lost the selection")
    XCTAssertTrue(element("files.screen.440").appears(within: 10), "unfolding reset the path")
    XCTAssertTrue(row.appears(within: 5) && row.isSelected, "unfolding lost the selected row")

    navigationBack().tap()
    XCTAssertTrue(element("files.screen.410").appears(within: 5), "Back never left the folder")
    openFolder(440)
    XCTAssertTrue(element("files.detail.442").exists, "opening a folder emptied the detail")

    try fold()
    XCTAssertTrue(element("files.detail.442").appears(within: 10), "folding dropped the selection")
    navigationBack().tap()
    XCTAssertTrue(element("files.screen.440").appears(within: 5), "Back left the folder")
    XCTAssertTrue(element("files.detail.442").disappears(within: 5), "Back kept the file open")
    navigationBack().tap()
    XCTAssertTrue(element("files.screen.410").appears(within: 5), "Back never left the folder")
    openFolder(440)
    try unfold()
    XCTAssertTrue(element("files.screen.440").appears(within: 10), "unfolding reset the path")
    XCTAssertTrue(app.staticTexts["No file selected"].appears(within: 5), "a closed file came back")
  }

  func testDuoNothingSelected() throws {
    app.launch()
    openSeasonFolder()
    XCTAssertTrue(
      app.staticTexts["No file selected"].appears(within: 5), "the empty detail has no title")
    XCTAssertTrue(app.staticTexts["Tap a file to see it here."].exists)
    try captureBoard("rd-ios-16-duo-nothing")
  }

  func testDuoFoldKeepsScroll() throws {
    app.launchArguments += [
      "--putio-harness-continue-watching", "three", "--putio-harness-pins", "three",
    ]
    app.launch()
    reachFilesRoot()
    let card = element("files.continue-watching.item.442")
    XCTAssertTrue(card.appears(within: 10), "Continue playing never loaded")
    try captureBoard("rd-ios-duo-02-closed-files")
    let list = element("files.screen.0")
    for _ in 0..<2 where card.exists && card.isHittable { list.swipeUp() }
    XCTAssertFalse(card.exists && card.isHittable, "the root never scrolled")
    try unfold()
    XCTAssertTrue(app.staticTexts["No file selected"].appears(within: 10), "the root never opened")
    XCTAssertTrue(list.appears(within: 10), "unfolding left the root")
    XCTAssertFalse(card.exists && card.isHittable, "unfolding scrolled the root to the top")
    try fold()
    XCTAssertTrue(list.appears(within: 10), "folding left the root")
    XCTAssertFalse(card.exists && card.isHittable, "folding scrolled the root to the top")
  }

  private func openFolder(_ id: Int) {
    let folder = app.revealed("files.item.\(id)")
    XCTAssertTrue(folder.appears(within: 10), "the folder row \(id) is missing")
    folder.tap()
    XCTAssertTrue(element("files.header.\(id)").appears(within: 10), "the folder never pushed")
  }

  private func fold() throws {
    try setHinge(degrees: 0)
    let window = app.mainWindow
    XCTAssertTrue(
      waitUntil(10) { window.exists && window.frame.width < Self.regularWidthThreshold },
      "the iPhone Duo never folded: window is \(window.frame.size) pt")
  }

  private func unfold() throws {
    try setHinge(degrees: 180)
    let window = app.mainWindow
    XCTAssertTrue(
      waitUntil(10) { window.exists && window.frame.size == Self.openDuoSize },
      "the iPhone Duo never unfolded: window is \(window.frame.size) pt")
  }

  private func restoreDuoPosture() {
    guard movedHinge else { return }
    switch ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] {
    case "duo-folded": try? setHinge(degrees: 0)
    case "duo-open": try? setHinge(degrees: 180)
    default: break
    }
  }

  private func setHinge(degrees: Int) throws {
    let tool = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_DUO_POSTURE_TOOL"],
      "the harness passed no iPhone Duo posture tool")
    let arguments = [tool, "angle", String(degrees)]
    var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
    defer { for pointer in argv { free(pointer) } }
    var pid: pid_t = 0
    let spawned = posix_spawn(&pid, tool, nil, nil, &argv, environ)
    XCTAssertEqual(
      spawned, 0, "the posture tool did not start: \(String(cString: strerror(spawned)))")
    guard spawned == 0 else { return }
    movedHinge = true
    var status: Int32 = 0
    var waited: pid_t
    repeat { waited = waitpid(pid, &status, 0) } while waited == -1 && errno == EINTR
    XCTAssertEqual(
      waited, pid, "waiting for the posture tool failed: \(String(cString: strerror(errno)))")
    XCTAssertEqual(status, 0, "the posture tool exited with \(status)")
  }

  private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date.now.addingTimeInterval(timeout)
    while !condition() {
      guard Date.now < deadline else { return false }
      RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
    }
    return true
  }

  func testIPadDetailMore() throws {
    orient(.landscapeLeft)
    app.launch()
    openSeasonFolder()
    selectVideo(element("files.item.441"), id: 441, primary: nil)
    XCTAssertTrue(
      element("files.detail.preview-poster").appears(within: 15), "the poster frame never showed")
    openDetailMore(lacking: ["Play", "Download", "Share", "Select"])
    XCTAssertTrue(
      app.buttons["Mark as played"].exists || app.buttons["Mark as unplayed"].exists,
      "More has no Mark as played or unplayed")
    try captureBoard("rd-ios-29-ipad-detail-more")
  }

  func testIPadDetailImage() throws {
    orient(.landscapeLeft)
    app.launch()
    reachFilesRoot()
    selectFile(element("files.item.406"), id: 406)
    XCTAssertTrue(
      element("files.detail.preview-image").appears(within: 15), "the image never showed")
    assertFactShown("size")
    assertFact("added", "Added, Aug 28, 2026")
    assertFact("folder", "Folder, Files")
    XCTAssertFalse(element("files.detail.fact.length").exists, "an image lists a length")
    XCTAssertFalse(element("files.detail.fact.subtitles").exists, "an image lists subtitles")
    XCTAssertFalse(element("files.detail.download").exists, "an image offers Download")
    XCTAssertTrue(element("files.detail.share").exists, "the image detail offers no Share")
    try captureBoard("rd-ios-30-ipad-detail-image")

    openDetailMore(
      lacking: ["Play", "Download", "Share", "Select", "Mark as played", "Mark as unplayed"])
    element("files.detail.fact.folder").tap()
    XCTAssertTrue(app.buttons["Rename"].disappears(within: 5), "the detail More stayed open")
    let row = element("files.item.406")
    element("files.detail.open").tap()
    assertPreviewFillsWindow(fileID: 406)
    assertPreviewKeepsFileAcrossRotation(fileID: 406) { element("preview.image") }
    assertBackReturnsToDetail(row, fileID: 406)

    row.tap()
    assertPreviewFillsWindow(fileID: 406)
    assertBackReturnsToDetail(row, fileID: 406)
  }

  func testIPadDetailText() throws {
    orient(.landscapeLeft)
    app.launch()
    openSeasonFolder()
    selectFile(element("files.item.445"), id: 445)
    XCTAssertTrue(
      element("files.detail.preview-glyph").appears(within: 5), "the text file shows no glyph")
    assertFactShown("size")
    assertFact("added", "Added, Oct 13, 2026")
    assertFact("folder", "Folder, Videos / Low Tide")
    XCTAssertFalse(element("files.detail.fact.length").exists, "a text file lists a length")
    try captureBoard("rd-ios-31-ipad-detail-text")

    let renamed = "Low Tide – Episode 1.de.srt"
    openDetailMore(lacking: ["Share", "Select"])
    app.buttons["Rename"].firstMatch.tap()
    let alert = app.putioAlert("Rename")
    XCTAssertTrue(alert.appears(within: 5), "Rename never opened from the detail")
    app.typeText("Low Tide – Episode 1.de")
    alert.buttons["Rename"].firstMatch.tap()
    let retry = app.buttons["Try again"]
    XCTAssertTrue(retry.appears(within: 10), "the seeded first rename did not fail")
    retry.tap()
    let title = element("files.detail.title")
    let titled = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", renamed), object: title)
    XCTAssertEqual(
      XCTWaiter.wait(for: [titled], timeout: 10), .completed, "the detail kept the old name")
    XCTAssertTrue(element("files.detail.445").exists, "renaming emptied the detail")

    openDetailMore(lacking: [])
    app.buttons["Move to trash"].firstMatch.tap()
    XCTAssertTrue(element("files.detail.445").disappears(within: 10), "trash kept the detail")
    XCTAssertTrue(app.staticTexts["No file selected"].exists, "trash left a file open")
    XCTAssertTrue(element("files.item.445").disappears(within: 5), "the trashed row stayed")
  }

  private func selectFile(_ row: XCUIElement, id: Int) {
    XCTAssertTrue(row.appears(within: 10), "the row for \(id) never appeared")
    row.tap()
    XCTAssertTrue(
      element("files.detail.\(id)").appears(within: 10), "selecting \(id) showed no detail")
    XCTAssertTrue(row.isSelected, "the selected row is not marked open")
    XCTAssertFalse(element("preview.screen.\(id)").exists, "selecting \(id) opened the preview")
    let open = element("files.detail.open")
    XCTAssertTrue(open.appears(within: 5), "the detail has no Open")
    XCTAssertEqual(open.label, "Open")
    XCTAssertFalse(element("files.detail.play").exists, "a file that is not a video offers Play")
  }

  private func openFileRow(_ row: XCUIElement, id: Int) {
    row.tap()
    let detail = element("files.detail.\(id)")
    let preview = element("preview.screen.\(id)")
    let opened = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in detail.exists || preview.exists }, object: nil)
    XCTAssertEqual(
      XCTWaiter.wait(for: [opened], timeout: 10), .completed,
      "tapping \(id) showed neither the detail nor the preview")
    if detail.exists { element("files.detail.open").tap() }
  }

  private func openDetailMore(lacking absent: [String]) {
    let before = absent.map { labelledButtons($0).count }
    let more = element("files.detail.more")
    XCTAssertTrue(more.appears(within: 5), "the detail has no More")
    more.tap()
    XCTAssertTrue(app.buttons["Rename"].appears(within: 5), "the detail More never opened")
    for label in ["Move", "Exclusive link", "Move to trash"] {
      XCTAssertTrue(app.buttons[label].exists, "the detail More lacks \(label)")
    }
    XCTAssertTrue(
      app.buttons["Pin"].exists || app.buttons["Unpin"].exists, "the detail More has no Pin")
    for (label, count) in zip(absent, before) {
      XCTAssertEqual(labelledButtons(label).count, count, "the detail More repeats \(label)")
    }
  }

  private func labelledButtons(_ label: String) -> XCUIElementQuery {
    app.buttons.matching(NSPredicate(format: "label == %@", label))
  }

  private func selectVideo(_ row: XCUIElement, id: Int, primary: String?) {
    XCTAssertTrue(row.appears(within: 10), "the row for \(id) never appeared")
    row.tap()
    XCTAssertTrue(
      element("files.detail.\(id)").appears(within: 10), "selecting \(id) showed no detail")
    XCTAssertTrue(row.isSelected, "the selected row is not marked open")
    let play = element("files.detail.play")
    XCTAssertTrue(play.appears(within: 5), "the detail has no primary button")
    if let primary { XCTAssertEqual(play.label, primary) }
  }

  private func assertFactShown(_ id: String) {
    XCTAssertTrue(
      element("files.detail.fact.\(id)").appears(within: 10), "the detail lists no \(id)")
  }

  private func assertFact(_ id: String, _ label: String) {
    let fact = element("files.detail.fact.\(id)")
    XCTAssertTrue(fact.appears(within: 10), "the detail lists no \(id)")
    XCTAssertEqual(fact.label, label)
  }

  func testSearch() throws {
    orientForBoardDevice()
    app.launch()
    searchTide()
    assertWideSearchRowMargins()
    try captureBoard("rd-ios-07-search")
  }

  private func assertWideSearchRowMargins() {
    let sideTabBar: CGFloat
    switch ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] {
    case "duo-open": sideTabBar = 84
    case "ipad": sideTabBar = 0
    default: return
    }
    let row = element("files.search-item.441")
    XCTAssertTrue(row.appears(within: 10), "the search lost the episode")
    let window = app.mainWindow.frame
    guard let end = separatorEnd(below: row.frame, in: window) else {
      return XCTFail("the first result draws no separator")
    }
    XCTAssertEqual(
      window.maxX - end, 44 + sideTabBar, accuracy: 1,
      "a result separator misses the trailing margin")
  }

  private func separatorEnd(below row: CGRect, in window: CGRect) -> CGFloat? {
    let screen = Self.oriented(Self.screenshot(showing: window.size), toMatch: window.size)
    guard let image = screen.cgImage else { return nil }
    let scale = CGFloat(image.width) / window.width
    let centre = Int(((row.maxY - window.minY) * scale).rounded())
    let band = (centre - 3)...(centre + 3)
    let width = image.width
    var pixels = [UInt8](repeating: 0, count: width * band.count * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: band.count, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.translateBy(x: 0, y: CGFloat(band.count - image.height + band.lowerBound))
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
      return true
    }
    guard drawn else { return nil }
    func luminance(_ x: Int, _ line: Int) -> Int {
      let offset = (line * width + x) * 4
      return Int(pixels[offset]) + Int(pixels[offset + 1]) + Int(pixels[offset + 2])
    }
    var last: Int?
    for x in 2..<(width - 2) {
      for line in 0..<band.count where abs(luminance(x, line) - luminance(1, line)) > 15 {
        last = x
      }
    }
    return last.map { CGFloat($0 + 1) / scale + window.minX }
  }

  func testSearchLoading() throws {
    orientForBoardDevice()
    app.launchArguments.append("--putio-harness-hold-search")
    app.launch()
    reachFilesRoot()
    typeSearch("tide")
    XCTAssertTrue(labeled("Searching files…").appears(within: 10), "the search shows no spinner")
    XCTAssertTrue(element("files.search-filter.all").exists, "the filters left while loading")
    try captureBoard("rd-ios-42-search-loading")
  }

  func testSearchFilter() throws {
    orientForBoardDevice()
    app.launch()
    searchTide()
    element("files.search-filter.videos").tap()
    XCTAssertTrue(
      element("files.search-item.440").disappears(within: 10), "Videos kept the folder result")
    XCTAssertTrue(element("files.search-item.441").appears(within: 10), "Videos lost the episode")
    XCTAssertFalse(element("files.search-group.folders").exists, "Videos kept the Folders group")
    try captureBoard("rd-ios-48-search-filter")
  }

  func testSearchLongPress() throws {
    orientForBoardDevice()
    app.launch()
    searchTide()
    let result = element("files.search-item.441")
    result.press(forDuration: 1)
    XCTAssertTrue(app.buttons["Move"].appears(within: 5), "the result menu never opened")
    XCTAssertFalse(app.buttons["Rename"].exists, "the result menu offers Rename")
    try captureBoard("rd-ios-49-search-long-press")
  }

  func testSearchFilteredEmpty() throws {
    orientForBoardDevice()
    app.launch()
    reachFilesRoot()
    typeSearch("Movies")
    app.filterMoviesByVideos()
    try captureBoard("rd-ios-search-filtered-empty")
  }

  func testSearchNone() throws {
    orientForBoardDevice()
    app.launch()
    reachFilesRoot()
    typeSearch("blorp")
    XCTAssertTrue(labeled("Nothing matches").appears(within: 10), "no empty search state")
    try captureBoard("rd-ios-28-search-none")
  }

  func testSearchFailed() throws {
    orientForBoardDevice()
    app.launchArguments.append("--putio-harness-search-offline")
    app.launch()
    reachFilesRoot()
    typeSearch("tide")
    XCTAssertTrue(labeled("Couldn’t search").appears(within: 10), "no failed search state")
    try captureBoard("rd-ios-46-search-failed")
  }

  func testSearchMoreFailed() throws {
    orientForBoardDevice()
    app.launchArguments.append("--putio-harness-search-more-fails")
    app.launch()
    searchTide()
    XCTAssertTrue(
      element("files.search-more-retry").appears(within: 10), "the next page never failed")
    try captureBoard("rd-ios-47-search-more-failed")
  }

  func testSearchLongQuery() throws {
    orientForBoardDevice()
    app.launch()
    reachFilesRoot()
    typeSearch("paper satellites the complete directors commentary edition")
    XCTAssertTrue(labeled("Nothing matches").appears(within: 10), "no empty search state")
    try captureBoard("rd-ios-71-search-long-query")
  }

  func testSearchRecent() throws {
    orientForBoardDevice()
    app.launchArguments += ["--putio-harness-search-history", "recent"]
    app.launch()
    reachFilesRoot()
    tabButton("Search").tap()
    XCTAssertTrue(app.staticTexts["Recent searches"].appears(within: 10), "no recent searches")
    XCTAssertTrue(
      app.buttons["files.search-recent.static bloom"].exists, "a recent search is missing")
    try captureBoard("rd-ios-27-search-recent")
  }

  func testSearchStart() throws {
    orientForBoardDevice()
    app.launch()
    reachFilesRoot()
    tabButton("Search").tap()
    XCTAssertTrue(app.staticTexts["Find your files"].appears(within: 10), "no first-use state")
    try captureBoard("rd-ios-45-search-start")
  }

  private func typeSearch(_ query: String) {
    tabButton("Search").tap()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.appears(within: 10), "the search field never appeared")
    field.tap()
    field.typeText(query + "\n")
  }

  private func searchTide() {
    reachFilesRoot()
    typeSearch("tide")
    XCTAssertTrue(element("files.search-item.440").appears(within: 10), "no folder result")
    XCTAssertTrue(element("files.search-item.445").appears(within: 10), "no subtitle result")
    let location = app.staticTexts["in Low Tide"].firstMatch
    XCTAssertTrue(location.appears(within: 10), "results never named their folder")
  }

  func testFilesRoot() throws {
    orient(.portrait)
    try reachContinueWatching()
    try captureBoard("Main")
  }

  func testContinueWatchingMenu() throws {
    orient(.portrait)
    try reachContinueWatching()
    element("files.continue-watching.item.442").press(forDuration: 1)
    XCTAssertTrue(
      app.buttons["Remove from Continue playing"].appears(within: 5),
      "the card menu has no Remove")
    try captureBoard("rd-ios-25-continue-watching-menu")
  }

  func testIPadRoot() throws {
    orient(.landscapeLeft)
    app.launchArguments += ["--putio-harness-pins", "three"]
    try reachContinueWatching()
    XCTAssertTrue(element("files.pinned.item.440").appears(within: 10), "the pins never loaded")
    XCTAssertTrue(
      app.staticTexts["No file selected"].exists, "the empty detail is missing beside the root")
    XCTAssertTrue(app.staticTexts["Tap a file to see it here."].exists)
    assertPinsStayOutOfTheTabBar()
    assertColumnIconMargin(element("files.item.410"))
    try captureBoard("rd-ios-26-ipad-root")
  }

  func testNowPlaying() throws {
    try playMusic(path: ["files.item.3101", "files.item.3103"], track: 3103)
    XCTAssertTrue(
      expectEnabled(app.buttons["audio.previous"]), "the middle file offers no previous")
    XCTAssertTrue(app.buttons["audio.next"].isEnabled, "the middle file offers no next")
    XCTAssertTrue(labeled("Music").exists, "the folder name is missing")
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "duo-folded" {
      try assertNowPlayingInTrailingBar()
    }
    try captureBoard("rd-ios-pb-04-now-playing")
  }

  func testNowPlayingCasting() throws {
    try playMusic(path: ["files.item.3101", "files.item.3103"], track: 3103)
    let castButton = app.buttons["cast.button"]
    XCTAssertTrue(castButton.appears(within: 5), "Now Playing offers no Cast")
    castButton.tap()
    let speaker = app.buttons["cast.picker.device.kitchen-speaker"]
    XCTAssertTrue(speaker.appears(within: 5), "Cast opened no picker")
    speaker.tap()
    XCTAssertTrue(speaker.disappears(within: 5), "the picker stayed open")
    XCTAssertTrue(
      element("audio.state").hasValue("id=3103;state=playing;receiver", within: 15),
      "the speaker never played")
    XCTAssertTrue(labeled("Playing on Kitchen speaker").appears(within: 5))
    XCTAssertEqual(castButton.label, "Cast, connected")
    XCTAssertFalse(app.buttons["audio.speed"].exists, "casting kept Speed")
    XCTAssertTrue(app.buttons["audio.sleep-timer"].exists)
    XCTAssertTrue(app.buttons["audio.up-next"].exists)
    try captureBoard("rd-ios-pb-34-now-playing-casting")
  }

  private func assertNowPlayingInTrailingBar() throws {
    let window = app.mainWindow.frame
    let collapse = app.buttons["audio.collapse"]
    let airPlay = element("audio.airplay")
    let more = app.buttons["More"].firstMatch
    for (name, control) in [("Back", collapse), ("AirPlay", airPlay), ("More", more)] {
      XCTAssertTrue(control.appears(within: 5), "\(name) is missing")
      XCTAssertGreaterThan(control.frame.minX, window.midX, "\(name) left the trailing bar")
    }
    XCTAssertEqual(airPlay.frame.midX, collapse.frame.midX, accuracy: 2, "AirPlay is off the bar")
    XCTAssertEqual(more.frame.midX, collapse.frame.midX, accuracy: 2, "More is off the bar")
    XCTAssertLessThan(collapse.frame.midY, airPlay.frame.midY, "Back is not above AirPlay")
    XCTAssertLessThan(airPlay.frame.midY, more.frame.midY, "AirPlay is not above More")
    let rows: [(name: String, canvas: CGFloat, actual: CGFloat)] = [
      ("Title", 341, element("audio.title").frame.midY),
      ("Scrubber", 400, element("audio.scrubber").frame.midY),
      ("Play", 490, app.buttons["audio.play-pause"].frame.midY),
      ("Up next", 572, app.buttons["audio.up-next"].frame.midY),
    ].map { ($0.0, $0.1, $0.2 - window.minY) }
    let report = rows.map { "\($0.name) \(Int($0.actual)) (canvas \(Int($0.canvas)))" }
    let auditsText = ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] == "1"
    for row in rows where !auditsText && abs(row.actual - row.canvas) > 4 {
      XCTFail("\(row.name) is off the canvas row: \(report.joined(separator: ", "))")
    }
    let cast = app.buttons["Cast"].firstMatch
    XCTAssertFalse(cast.exists, "Cast sits in the bar, not in More")
    more.tap()
    XCTAssertTrue(cast.appears(within: 5), "More has no Cast")
    cast.tap()
    let pickerTitle = app.staticTexts["Cast to"]
    XCTAssertTrue(pickerTitle.appears(within: 5), "Cast in More opened no picker")
    app.buttons["sheet.trailing"].tap()
    XCTAssertTrue(pickerTitle.disappears(within: 5), "the Cast picker never closed")
    let title = element("audio.title")
    XCTAssertLessThan(title.frame.maxX, collapse.frame.minX, "the title runs under the bar")
  }

  func testSingleAudio() throws {
    try playMusic(
      path: ["files.item.3105", "files.item.3106", "files.item.3107"], track: 3107)
    XCTAssertTrue(labeled("Music").appears(within: 10), "the folder name is missing")
    XCTAssertFalse(app.buttons["audio.previous"].isEnabled)
    XCTAssertFalse(app.buttons["audio.next"].isEnabled)
    XCTAssertFalse(app.buttons["audio.up-next"].isEnabled)
    try captureBoard("rd-ios-pb-39-single-audio")
  }

  func testPreparingAudio() throws {
    app.launchArguments.append("--putio-harness-audio-held")
    try playMusic(path: ["files.item.3101", "files.item.3103"], track: 3103, state: "loading")
    XCTAssertTrue(app.staticTexts["Preparing audio…"].exists, "the loading state has no label")
    try captureBoard("rd-ios-pb-25-preparing-audio")
  }

  func testAudioError() throws {
    app.launchArguments.append("--putio-harness-audio-fails-once")
    try playMusic(path: ["files.item.3101", "files.item.3103"], track: 3103, state: "failed")
    XCTAssertTrue(app.staticTexts["Couldn’t play this audio"].exists)
    XCTAssertTrue(app.staticTexts["put.io is temporarily unavailable. Try again."].exists)
    XCTAssertTrue(app.buttons["audio.retry"].exists)
    try captureBoard("rd-ios-pb-37-audio-error")
  }

  func testUpNext() throws {
    try playMusic(path: ["files.item.3101", "files.item.3102"], track: 3102)
    let upNext = app.buttons["audio.up-next"]
    XCTAssertTrue(expectEnabled(upNext), "the four-file folder offers no Up next")
    upNext.tap()
    let current = element("audio.up-next.3102")
    XCTAssertTrue(current.appears(within: 10), "the Up next list never opened")
    XCTAssertTrue(element("audio.up-next.3108").exists, "the list stops short of the folder")
    XCTAssertTrue(current.isSelected, "the playing file is not marked")
    try captureBoard("rd-ios-pb-12-up-next")
  }

  func testMiniPlayer() throws {
    let isPad = ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad"
    try playMusic(path: ["files.item.3101", "files.item.3103"], track: 3103)
    app.buttons["audio.collapse"].tap()
    let mini = app.buttons["audio.mini.open"]
    XCTAssertTrue(mini.appears(within: 5), "collapsing showed no mini player")
    let toggle = app.buttons["audio.mini.toggle"]
    XCTAssertEqual(toggle.label, "Pause")
    toggle.tap()
    XCTAssertEqual(toggle.label, "Play")
    XCTAssertEqual(mini.label, "Open player")
    let value = mini.value as? String ?? ""
    XCTAssertTrue(
      value.hasPrefix("Static Bloom Open Air Session, October 13, 2026.mp3, ")
        && value.contains(" of "),
      "the mini player reads \(value)")
    XCTAssertEqual(app.buttons["audio.mini.stop"].label, "Stop playback")
    openRoot()
    if isPad {
      openSeasonFolder()
      let row = element("files.item.442")
      selectVideo(row, id: 442, primary: nil)
      let window = app.mainWindow.frame
      let tabBar = tabButton("Files").frame
      XCTAssertLessThanOrEqual(
        app.buttons["audio.mini.stop"].frame.maxX, row.frame.maxX,
        "the mini player reaches past the list column")
      XCTAssertGreaterThan(mini.frame.minY, tabBar.maxY, "the mini player covers the tab bar")
      XCTAssertLessThanOrEqual(mini.frame.maxY, window.maxY, "the mini player is cut off")
    }
    XCTAssertTrue(mini.isHittable, "the mini player left with the folder")
    if !isPad {
      let stop = app.buttons["audio.mini.stop"].frame
      XCTAssertFalse(
        stop.union(mini.frame).intersects(tabButton("Files").frame),
        "the mini player covers the tab bar")
      XCTAssertLessThanOrEqual(
        mini.frame.maxY, app.mainWindow.frame.maxY, "the mini player is cut off")
    }
    try captureBoard(isPad ? "rd-ios-pb-41-ipad-mini" : "rd-ios-pb-05-mini")
  }

  func testSleepTimerMenu() throws {
    try playMusic(path: ["files.item.3101", "files.item.3103"], track: 3103)
    app.buttons["audio.sleep-timer"].tap()
    XCTAssertTrue(
      app.buttons["1 hour"].appears(within: 5), "the sleep timer menu never opened")
    XCTAssertTrue(app.buttons["Off"].exists)
    try captureBoard("rd-ios-pb-11-sleep")
  }

  func testSleepTimerRunning() throws {
    app.launchArguments.append("--putio-harness-sleep-clock")
    try playMusic(path: ["files.item.3101", "files.item.3103"], track: 3103)
    let chip = app.buttons["audio.sleep-timer"]
    chip.tap()
    let fifteen = app.buttons["15 minutes"]
    XCTAssertTrue(fifteen.appears(within: 5), "the sleep timer menu never opened")
    fifteen.tap()
    XCTAssertTrue(fifteen.disappears(within: 5), "the sleep timer menu stayed open")
    let clock = element("audio.sleep-clock")
    XCTAssertTrue(clock.appears(within: 5))
    clock.tap()
    let running = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", "Sleep timer, 11:42 left"), object: chip)
    XCTAssertEqual(
      XCTWaiter.wait(for: [running], timeout: 5), .completed, "the chip shows \(chip.label)")
    try captureBoard("rd-ios-pb-36-sleep-running")
  }

  private func playMusic(path: [String], track: Int, state: String = "playing") throws {
    orientForBoardDevice()
    app.launchArguments.append("--putio-harness-music")
    app.launch()
    openRoot()
    var screen = "files.screen.0"
    for identifier in path {
      let row = app.revealed(identifier, swipingIn: app.collectionViews[screen].firstMatch)
      XCTAssertTrue(row.appears(within: 10), "\(identifier) never appeared")
      row.tap()
      screen = identifier.replacingOccurrences(of: "files.item.", with: "files.screen.")
    }
    let probe = element("audio.state")
    let reached = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", "id=\(track);state=\(state)"), object: probe)
    XCTAssertEqual(
      XCTWaiter.wait(for: [reached], timeout: 15), .completed,
      "Now Playing never reached \(state): \(String(describing: probe.value))")
  }

  private func expectEnabled(_ control: XCUIElement) -> Bool {
    let enabled = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "enabled == true"), object: control)
    return XCTWaiter.wait(for: [enabled], timeout: 10) == .completed
  }

  private func reachContinueWatching() throws {
    app.launchArguments += ["--putio-harness-continue-watching", "three"]
    app.launch()
    reachFilesRoot()
    for id in [442, 411, 414] {
      XCTAssertTrue(
        element("files.continue-watching.item.\(id)").appears(within: 10),
        "the card for \(id) never appeared")
    }
  }

  func testHistoryList() throws {
    openHistory("board")
    XCTAssertTrue(
      element("history.item.907").appears(within: 10), "the seeded history never loaded")
    XCTAssertTrue(app.staticTexts["Today"].exists, "History has no Today section")
    XCTAssertTrue(app.staticTexts["Yesterday"].exists, "History has no Yesterday section")
    for (id, kind) in [
      (907, "Shared with you"), (904, "Transfer failed"), (903, "RSS filter paused"),
    ] {
      XCTAssertTrue(
        element("history.item.\(id)").label.contains(kind), "event \(id) does not read \(kind)")
    }
    assertHistoryColumn()
    if app.mainWindow.horizontalSizeClass == .regular {
      let column = element("history.list").frame.minX
      let xxl = ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] == "1"
      assertInkMargin(
        element("history.item.907"), from: column, in: xxl ? 23...26 : 21...24,
        "the History row icon")
      assertInkMargin(app.staticTexts["Today"], from: column, in: 15...18, "the History day header")
    }
    try captureBoard("rd-ios-hist-01-list")
  }

  func testHistoryFolderFullWidth() throws {
    orientForBoardDevice()
    app.launch()
    reachFilesRoot()
    tabButton("History").tap()
    let folderEvent = element("history.item.810")
    XCTAssertTrue(folderEvent.appears(within: 10), "the seeded history never loaded")
    assertHistoryColumn()
    folderEvent.tap()
    let folder = element("files.screen.410")
    XCTAssertTrue(folder.appears(within: 10), "the folder event never opened its folder")
    XCTAssertEqual(
      folder.frame.width, app.mainWindow.frame.width, accuracy: 1,
      "the folder opened from History is not full width")
    try captureBoard("ipad-history-folder")

    app.navigationBars.buttons["BackButton"].firstMatch.tap()
    XCTAssertTrue(folderEvent.appears(within: 5), "Back did not return to History")
    assertHistoryColumn()
    let window = app.mainWindow.frame
    rotate(window.width > window.height ? .portrait : .landscapeLeft)
    XCTAssertTrue(
      waitUntil(10) { app.mainWindow.frame.width != window.width },
      "the iPad never rotated")
    let storage = element("shell.storage")
    let sidebarShows = waitUntil(3) {
      storage.exists && !storage.frame.isEmpty && app.mainWindow.frame.contains(storage.frame)
    }
    if sidebarShows {
      XCTAssertGreaterThan(
        element("history.list").frame.minX, storage.frame.maxX,
        "the History column sits under the sidebar")
      sidebarToggle().tap()
      XCTAssertTrue(storage.disappears(within: 5), "the sidebar never closed")
    }
    assertHistoryColumn()
  }

  private func assertHistoryColumn() {
    let list = element("history.list")
    XCTAssertTrue(list.appears(within: 5), "History shows no list")
    let more = app.buttons["history.menu"]
    XCTAssertTrue(more.appears(within: 5), "History has no More menu")
    let window = app.mainWindow.frame
    let column = list.frame
    let device = ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"]
    if device == "ipad" || device == "duo-open" {
      XCTAssertEqual(
        column.width, Self.historyColumnWidth, accuracy: 1,
        "History is not one readable column on \(device ?? "")")
      if device == "ipad" {
        XCTAssertEqual(
          column.midX, window.midX, accuracy: 2, "the History column is not centred")
      } else {
        XCTAssertLessThanOrEqual(
          column.maxX, tabButton("History").frame.minX,
          "the History column runs under the trailing bars")
      }
      XCTAssertGreaterThan(
        more.frame.minX, column.midX, "More is not at the column's trailing edge")
      XCTAssertLessThanOrEqual(
        more.frame.maxX, column.maxX + 1, "More sits outside the History column")
      XCTAssertGreaterThan(
        more.frame.maxX, column.maxX - Self.historyMoreInset,
        "More is not at the column's trailing edge")
    } else if window.width < Self.historyColumnWidth {
      XCTAssertEqual(column.width, window.width, accuracy: 1, "History is not full width")
    }
  }

  private static let historyColumnWidth: CGFloat = 640
  private static let trashColumnWidth: CGFloat = 600
  private static let historyMoreInset: CGFloat = 48

  func testHistoryMore() throws {
    let more = openHistoryMore()
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad" {
      let action = clearHistoryItem.frame
      XCTAssertLessThan(
        abs(action.maxX - more.maxX), 80, "the More menu does not anchor to its button")
    }
    try captureBoard("rd-ios-hist-03-more")
  }

  func testHistoryClearConfirm() throws {
    openHistoryMore()
    clearHistoryItem.tap()
    XCTAssertTrue(
      app.putioAlert("Clear history?").appears(within: 5), "Clear history never asked")
    XCTAssertTrue(
      app.buttons["confirm-alert.confirm"].exists, "the clear alert has no Clear button")
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad" {
      XCTAssertEqual(
        app.putioAlert("Clear history?").frame.midX, app.mainWindow.frame.midX, accuracy: 2,
        "the clear alert is not centred")
    }
    try captureBoard("rd-ios-hist-04-clear")
  }

  func testHistoryClearFailed() throws {
    openHistoryMore()
    clearHistoryItem.tap()
    let confirm = app.buttons["confirm-alert.confirm"].firstMatch
    XCTAssertTrue(confirm.appears(within: 5), "Clear history never asked")
    confirm.tap()
    XCTAssertTrue(
      app.putioAlert("Couldn’t clear history").appears(within: 10), "the clear never failed")
    XCTAssertTrue(
      app.buttons["history.clear-failed.ok"].exists, "the clear failure has no OK button")
    XCTAssertTrue(element("history.item.907").exists, "the failed clear dropped the list")
    try captureBoard("rd-ios-hist-11-clear-failed")
  }

  @discardableResult
  private func openHistoryMore() -> CGRect {
    openHistory("board")
    XCTAssertTrue(
      element("history.item.907").appears(within: 10), "the seeded history never loaded")
    let menu = app.buttons["history.menu"]
    XCTAssertTrue(menu.appears(within: 5), "History has no More menu")
    let frame = menu.frame
    menu.tap()
    XCTAssertTrue(clearHistoryItem.appears(within: 5), "More has no Clear history")
    return frame
  }

  private var clearHistoryItem: XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Clear history")).firstMatch
  }

  func testHistorySwipe() throws {
    openHistory("board")
    let event = element("history.item.906")
    XCTAssertTrue(event.appears(within: 10), "the seeded history never loaded")
    event.swipeLeft()
    let delete = app.buttons["history.swipe.delete"]
    XCTAssertTrue(delete.appears(within: 5), "the swipe shows no Delete action")
    XCTAssertEqual(delete.label, "Delete")
    try captureBoard("rd-ios-hist-05-swipe")
  }

  func testHistoryLoadingMore() throws {
    openHistory("more-held")
    XCTAssertTrue(
      element("history.item.907").appears(within: 10), "the seeded history never loaded")
    let more = element("history.more")
    app.bringIntoView(more)
    let filesTab = app.buttons["Files"].firstMatch.frame
    let visibleBottom = filesTab.minY > app.frame.midY ? filesTab.minY : app.frame.maxY
    for _ in 0..<3 where more.frame.maxY > visibleBottom { app.swipeUp() }
    XCTAssertLessThanOrEqual(more.frame.maxY, visibleBottom, "the tab bar covers the spinner")
    XCTAssertTrue(
      labeled("Loading more history…").appears(within: 5), "the next page shows no spinner")
    XCTAssertFalse(element("history.more-error").exists, "the held page already failed")
    try captureBoard("rd-ios-hist-09-loading-more")
  }

  func testHistoryLoadMoreFailed() throws {
    openHistory("more-fails")
    XCTAssertTrue(
      element("history.item.907").appears(within: 10), "the seeded history never loaded")
    app.bringIntoView(element("history.more-retry"))
    XCTAssertTrue(
      app.staticTexts["Couldn’t load more history."].appears(within: 10),
      "the next page never failed")
    XCTAssertTrue(element("history.more-retry").exists, "the failed page offers no retry")
    XCTAssertTrue(element("history.item.901").exists, "the failed page dropped loaded rows")
    XCTAssertFalse(
      app.staticTexts["Retry History continuation"].exists, "the footer shows the raw failure")
    try captureBoard("rd-ios-hist-10-load-more-failed")
  }

  func testHistoryLoading() throws {
    openHistory("slow")
    XCTAssertTrue(labeled("Loading history…").appears(within: 5), "History shows no spinner")
    XCTAssertEqual(app.navigationBars["History"].buttons.count, 0, "loading History offers More")
    showSettledTabBar()
    try captureBoard("rd-ios-hist-06-loading")
  }

  func testHistoryEmpty() throws {
    openHistory("empty")
    XCTAssertTrue(app.staticTexts["No history yet"].appears(within: 10), "History never read empty")
    XCTAssertTrue(
      app.staticTexts["Completed transfers and shared files will appear here."].exists,
      "the empty History has no message")
    XCTAssertEqual(app.navigationBars["History"].buttons.count, 0, "the empty History offers More")
    XCTAssertFalse(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "identifier BEGINSWITH %@", "history.item.")
      ).firstMatch.exists, "the empty History shows events")
    showSettledTabBar()
    try captureBoard("rd-ios-hist-02-empty")
  }

  func testHistoryLoadFailed() throws {
    openHistory("failing")
    XCTAssertTrue(app.buttons["history.retry"].appears(within: 10), "History never failed")
    XCTAssertTrue(app.staticTexts["Couldn’t load history"].exists, "the failure has no title")
    XCTAssertTrue(
      app.staticTexts["Check your connection and try again."].exists,
      "the failure has no message")
    XCTAssertEqual(app.navigationBars["History"].buttons.count, 0, "failed History offers More")
    showSettledTabBar()
    try captureBoard("rd-ios-hist-07-error")
  }

  private func openHistory(_ mode: String) {
    orientForBoardDevice()
    app.launchArguments += ["--putio-harness-history", mode]
    app.launch()
    reachFilesRoot()
    tabButton("History").tap()
    XCTAssertTrue(app.navigationBars["History"].appears(within: 5), "History never opened")
  }

  func testHistoryTabHidden() throws {
    orientForBoardDevice()
    app.launchArguments += [
      "--putio-harness-history-disabled", "--putio-harness-continue-watching", "three",
    ]
    app.launch()
    reachFilesRoot()
    XCTAssertFalse(tabButton("History").exists, "disabled history remained in the tab bar")
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad" {
      openSidebar()
      XCTAssertFalse(labeled("History").exists, "disabled history remained in the sidebar")
      sidebarToggle().tap()
      XCTAssertTrue(
        element("shell.storage").becomesUnhittable(within: 5), "the sidebar did not close")
    }
    try captureBoard("rd-ios-hist-13-tab-hidden")
  }

  func testIPadSidebar() throws {
    orient(.landscapeLeft)
    app.launchArguments += ["--putio-harness-pins", "three"]
    app.launch()
    openHarnessFolder()
    openSidebar()
    XCTAssertTrue(element("files.screen.410").exists, "opening the sidebar reset the Files path")
    assertSidebarPins([440, 410, 412])
    assertTitleClearsBarButtons(element("files.title"))
    try captureBoard("rd-ios-13-ipad-sidebar")

    sidebarPin(440).tap()
    XCTAssertTrue(element("files.screen.440").appears(within: 10), "the pinned folder never opened")
    sidebarPin(410).tap()
    XCTAssertTrue(element("files.screen.410").appears(within: 10), "the second pin never opened")

    let pinnedRow = element("files.item.440")
    XCTAssertTrue(pinnedRow.appears(within: 10), "the pinned folder row never appeared")
    pinnedRow.press(forDuration: 1)
    XCTAssertTrue(app.buttons["Unpin"].appears(within: 5), "the pinned folder offers no Unpin")
    app.buttons["Unpin"].tap()
    XCTAssertTrue(sidebarPin(440).disappears(within: 5), "Unpin left the pin in the sidebar")
    assertSidebarPins([410, 412])

    let nested = element("files.item.411")
    nested.press(forDuration: 1)
    XCTAssertTrue(app.buttons["Pin"].appears(within: 5), "the nested video offers no Pin")
    app.buttons["Pin"].tap()
    assertSidebarPins([411, 410, 412])

    sidebarPin(411).tap()
    let selection = element("files.selection")
    XCTAssertTrue(selection.appears(within: 10), "the pinned file never opened")
    XCTAssertEqual(selection.value as? String, "id=411;parent=410;kind=video")

    app.terminate()
    app.launchArguments[app.launchArguments.count - 1] = "fail"
    app.launch()
    openHarnessFolder()
    openSidebar()
    XCTAssertTrue(labeled("Account").exists, "failed pins hid the tabs")
    XCTAssertFalse(labeled("Pinned").appears(within: 3), "failed pins drew the Pinned section")
    XCTAssertEqual(sidebarPins().count, 0, "failed pins listed a pin")
  }

  func testIPadPortrait() throws {
    orient(.landscapeLeft)
    app.launch()
    openSeasonFolder()
    let toggle = sidebarToggle()
    XCTAssertTrue(toggle.appears(within: 5), "the top tabs have no sidebar button")
    toggle.tap()
    XCTAssertTrue(element("shell.storage").appears(within: 5))
    sidebarToggle().tap()
    XCTAssertTrue(
      element("shell.storage").becomesUnhittable(within: 5), "the sidebar did not close")
    rotate(.portrait)
    XCTAssertTrue(
      element("files.screen.440").appears(within: 5), "rotating reset the Files path")
    try captureBoard("rd-ios-14-ipad-portrait")
  }

  func testListDetailNothingSelected() throws {
    orient(.landscapeLeft)
    launchListDetailGallery()
    XCTAssertTrue(
      app.staticTexts["No file selected"].appears(within: 5), "the empty detail has no title")
    XCTAssertTrue(app.staticTexts["Tap a file to see it here."].exists)
    XCTAssertFalse(listDetailRow(0).isSelected, "a row is open with nothing selected")
    try captureBoard("gallery-split-ipad-none")
  }

  func testListDetailKeepsSelectionAcrossRotation() throws {
    orient(.landscapeLeft)
    launchListDetailGallery()
    let row = listDetailRow(0)
    row.tap()
    assertListDetailOpen(row, "selecting a row")
    rotate(.portrait)
    assertListDetailOpen(row, "rotating to portrait")
    rotate(.landscapeLeft)
    assertListDetailOpen(row, "rotating back to landscape")
    XCTAssertFalse(listDetailRow(1).isSelected, "a second row opened")
    try captureBoard("gallery-split-ipad-detail")
  }

  func testWelcome() throws {
    launchSignedOut(welcomeFrame: 0)
    XCTAssertTrue(signInButton.appears(within: 15), "the welcome screen never appeared")
    try captureBoard("rd-ios-ses-01-welcome")
  }

  func testWelcomeSecondFrame() throws {
    launchSignedOut(welcomeFrame: 1)
    XCTAssertTrue(signInButton.appears(within: 15), "the welcome screen never appeared")
    let stage = element("welcome.stage").firstMatch
    XCTAssertTrue(stage.appears(within: 5), "the welcome stage probe is missing")
    XCTAssertEqual(
      stage.value as? String, "frame=1;rolling=false;dots=true", "the second frame is not shown")
    try captureBoard("rd-ios-ses-02-welcome-frame-2")
  }

  func testCheckingSession() throws {
    launchSignedOut(welcomeFrame: 0, extra: ["--putio-harness-sign-in-check-seconds", "600"])
    XCTAssertTrue(signInButton.appears(within: 15), "the welcome screen never appeared")
    signInButton.tap()
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label == %@", "Checking your session…"))
        .firstMatch.appears(within: 10),
      "the button never became busy")
    try captureBoard("rd-ios-ses-04-waiting")
  }

  func testSignInFailed() throws {
    launchSignedOut(welcomeFrame: nil, extra: ["--putio-harness-sign-in-fails-once"])
    XCTAssertTrue(signInButton.appears(within: 15), "the welcome screen never appeared")
    signInButton.tap()
    XCTAssertTrue(element("auth.notice").appears(within: 10), "the failed notice never appeared")
    try captureBoard("rd-ios-ses-05-failed")
  }

  func testSessionExpired() throws {
    launchSignedOut(welcomeFrame: 0, extra: ["--putio-harness-session-expires"])
    XCTAssertTrue(signInButton.appears(within: 15), "the welcome screen never appeared")
    signInButton.tap()
    XCTAssertTrue(
      app.staticTexts["Welcome back!"].appears(within: 15), "the session never expired")
    try captureBoard("rd-ios-ses-06-expired")
  }

  func testRestoring() throws {
    launchSavedCredential(extra: ["--putio-harness-restore-seconds", "600"])
    XCTAssertTrue(
      app.staticTexts["Restoring your session…"].appears(within: 15), "restore showed no progress")
    try captureBoard("rd-ios-ses-13-restoring")
  }

  func testSessionCheckFailed() throws {
    launchSavedCredential(extra: ["--putio-harness-restore-offline-once"])
    XCTAssertTrue(element("auth.retry").appears(within: 15), "the session check never failed")
    try captureBoard("rd-ios-ses-14-check-failed")
  }

  func testSecureStorageUnavailable() throws {
    launchSavedCredential(extra: ["--putio-harness-credential-read-fails-once"])
    XCTAssertTrue(element("auth.retry").appears(within: 15), "the credential read never failed")
    try captureBoard("rd-ios-ses-07-storage")
  }

  func testSigningOut() throws {
    launchSignedOut(welcomeFrame: 0, extra: ["--putio-harness-sign-out-seconds", "600"])
    XCTAssertTrue(signInButton.appears(within: 15), "the welcome screen never appeared")
    signInButton.tap()
    XCTAssertTrue(element("files.screen.0").appears(within: 15), "sign-in never finished")
    let account = tabButton("Account")
    if !account.appears(within: 3) { sidebarToggle().tap() }
    XCTAssertTrue(account.appears(within: 5), "the Account tab is missing")
    account.tap()
    let signOut = app.descendants(matching: .any)["auth.sign-out"]
    let list = app.collectionViews.firstMatch
    var swipes = 0
    while !signOut.appears(within: 3), swipes < 6 {
      if list.exists { list.swipeUp() } else { app.swipeUp() }
      swipes += 1
    }
    XCTAssertTrue(signOut.appears(within: 5), "Account has no Sign out")
    signOut.tap()
    app.confirmSignOut()
    XCTAssertTrue(
      app.staticTexts["Signing out…"].appears(within: 10), "sign-out showed no progress")
    try captureBoard("rd-ios-ses-15-signing-out")
  }

  func testSignOutWithDownloads() throws {
    orientForBoardDevice()
    app.launch()
    reachFilesRoot()
    downloadHarnessTrack()
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad", !isPortraitBoard {
      openSignOutBesidePrivacy()
    } else {
      openSignOut()
    }
    let remove = app.buttons["auth.sign-out-remove-downloads"].firstMatch
    let signIn = element("auth.sign-in")
    addTeardownBlock { @MainActor [remove, signIn] in
      guard remove.exists else { return }
      remove.tap()
      _ = signIn.appears(within: 15)
    }
    XCTAssertTrue(remove.appears(within: 5), "the dialog offers no download removal")
    XCTAssertTrue(
      app.buttons["auth.sign-out-confirm"].firstMatch.exists, "the dialog has no plain Sign out")
    let sizedMessage = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Downloads use ")
    ).firstMatch
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] == "1" {
      XCTAssertEqual(remove.label, "Sign out and remove downloads")
      XCTAssertTrue(sizedMessage.exists, "at XX Large the message does not carry the size")
    } else {
      XCTAssertTrue(
        remove.label.range(
          of: #"^Sign out and remove downloads \([^)]*[1-9][^)]*\)$"#, options: .regularExpression)
          != nil, "the remove action does not show the downloads' size: \(remove.label)")
      XCTAssertFalse(sizedMessage.exists, "the message repeats the size the action shows")
    }
    try captureBoard("rd-ios-ses-08-sign-out")
    if !remove.exists {
      element("auth.sign-out").tap()
      XCTAssertTrue(remove.appears(within: 5), "Sign out never reopened after the audit")
    }
    remove.tap()
    XCTAssertTrue(signIn.appears(within: 15), "sign-out never reached Welcome")
  }

  func testSignOutWithoutDownloads() throws {
    orientForBoardDevice()
    app.launch()
    reachFilesRoot()
    openSignOut()
    let alert = app.putioAlert("Sign out of put.io?")
    XCTAssertTrue(alert.appears(within: 5), "sign-out with no downloads showed no alert")
    XCTAssertFalse(
      app.buttons["auth.sign-out-remove-downloads"].exists,
      "the alert offers download removal; a download outlived an earlier capture")
    XCTAssertTrue(alert.buttons["Cancel"].exists, "the alert has no Cancel")
    try captureBoard("rd-ios-ses-16-sign-out-no-downloads")
    alert.buttons["Cancel"].tap()
    XCTAssertTrue(alert.disappears(within: 5), "Cancel left the alert open")
  }

  func testPreviewLoading() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-previews")
    app.launch()
    openLongPreview()
    XCTAssertTrue(
      element("preview.loading").appears(within: 10), "the preview never showed loading")
    try captureBoard("rd-ios-pv-07-loading")
  }

  func testPreviewError() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-previews")
    app.launch()
    openLongPreview()
    XCTAssertTrue(
      element("preview.loading").appears(within: 10), "the preview never showed loading")
    app.buttons["preview.back"].tap()
    XCTAssertTrue(
      element("preview.screen.428").disappears(within: 5), "Back did not close the preview")
    openLongPreview()
    XCTAssertTrue(
      app.staticTexts["Couldn’t load this"].appears(within: 10),
      "the failed load has no error state")
    try captureBoard("rd-ios-pv-08-error")
  }

  func testPreviewCannotShow() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-previews")
    app.launch()
    reachFilesRoot()
    let row = app.revealed("files.item.429")
    XCTAssertTrue(row.exists, "the disk image row never appeared")
    row.tap()
    XCTAssertTrue(
      element("preview.cannot-show").appears(within: 10), "the disk image has no cannot-show state")
    try captureBoard("rd-ios-pv-05-unsupported")
  }

  func testPreviewImage() throws {
    orient(.portrait)
    openPosterPreview()
    try captureBoard("rd-ios-pv-01-image")
  }

  func testDuoPreviewImage() throws {
    openPosterPreview()
    assertPreviewFillsWindowWithRail()
    try captureBoard("rd-ios-pv-16-duo-image")

    let position = element("preview.position")
    app.mainWindow.swipeLeft(velocity: .fast)
    XCTAssertTrue(
      waitUntil(5) { position.label == "2 of 3" },
      "one swipe did not move one file: \(position.label)")
    app.mainWindow.swipeRight(velocity: .fast)
    XCTAssertTrue(
      waitUntil(5) { position.label == "1 of 3" }, "one swipe did not move back: \(position.label)")
    XCTAssertTrue(
      app.images["Northbound Poster.png"].appears(within: 5), "the poster did not return")

    let image = element("preview.image").images.firstMatch
    let resting = image.frame.width
    element("preview.image").doubleTap()
    XCTAssertTrue(
      waitUntil(5) { image.frame.width > resting * 2.9 },
      "double tap did not zoom 3x into the filled image: \(image.frame.width) from \(resting)")
    element("preview.image").doubleTap()
    XCTAssertTrue(
      waitUntil(5) { abs(image.frame.width - resting) < 1 }, "double tap did not zoom back out")

    try fold()
    assertPreviewFillsWindowWithRail()
    try unfold()
    assertPreviewFillsWindowWithRail()
    element("preview.back").tap()
    XCTAssertTrue(element("preview.image").disappears(within: 5), "Back in the rail never closed")
  }

  private func assertPreviewFillsWindowWithRail() {
    let boardSizes = [Self.foldedDuoSize, Self.openDuoSize]
    XCTAssertTrue(
      waitUntil(10) { boardSizes.contains(app.mainWindow.frame.size) },
      "the window never settled on a Duo board size: \(app.mainWindow.frame.size)")
    let window = app.mainWindow.frame
    let image = element("preview.image").images.firstMatch
    XCTAssertTrue(
      waitUntil(5) { image.exists && image.frame.insetBy(dx: -1, dy: -1).contains(window) },
      "the image letterboxes: \(image.frame) in \(window)")
    XCTAssertFalse(element("preview.title").exists, "the rail viewer shows a title")
    XCTAssertFalse(app.navigationBars.staticTexts["Northbound Poster.png"].exists)
    XCTAssertTrue(element("preview.back").appears(within: 5), "the rail has no Back")
    let back = element("preview.back").frame
    let share = element("preview.share").frame
    let more = element("preview.more").frame
    let folded = window.width < window.height
    XCTAssertEqual(back.midX, window.maxX - 42, accuracy: 2, "Back is off the rail column")
    XCTAssertEqual(back.midY, folded ? 174 : 126, accuracy: 3, "Back is off its board height")
    XCTAssertEqual(back.width, 44, accuracy: 1, "Back is not the board's 44 pt circle")
    XCTAssertEqual(share.midX, back.midX, accuracy: 1, "Back and Share are not in one rail")
    XCTAssertEqual(more.midX, back.midX, accuracy: 1, "Back and More are not in one rail")
    XCTAssertEqual(share.midY, folded ? 228 : 180, accuracy: 3, "Share is off its board height")
    XCTAssertEqual(more.midY, folded ? 272 : 224, accuracy: 3, "More is off its board height")
    let position = element("preview.position").frame
    XCTAssertEqual(position.midX, window.midX, accuracy: 1, "the position label is off centre")
  }

  func testPreviewMoreMenu() throws {
    orient(.portrait)
    openPosterPreview()
    openPreviewMore()
    XCTAssertTrue(app.buttons["Exclusive link"].firstMatch.exists, "More has no Exclusive link")
    try captureBoard("rd-ios-pv-02-more")
  }

  func testPreviewRename() throws {
    orient(.portrait)
    openPosterPreview()
    openPreviewMore()
    app.buttons["Rename"].firstMatch.tap()
    let alert = app.putioAlert("Rename")
    XCTAssertTrue(alert.appears(within: 5), "Rename never opened over the viewer")
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 5), "the name field never took focus")
    XCTAssertEqual(alert.textFields.firstMatch.value as? String, "Northbound Poster.png")
    try captureBoard("rd-ios-pv-20-rename")
  }

  func testPreviewTrashed() throws {
    orient(.portrait)
    openGalleryThird()
    let position = element("preview.position")
    let deadline = Date.now.addingTimeInterval(10)
    while !(position.exists && position.label == "3 of 4"), Date.now < deadline {
      RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
    }
    openPreviewMore()
    app.buttons["Move to trash"].firstMatch.tap()
    let settled = Date.now.addingTimeInterval(4)
    while !(position.exists && position.label == "3 of 3"), Date.now < settled {
      RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
    }
    try captureBoard("rd-ios-pv-11-trashed")
    XCTAssertTrue(position.exists, "the viewer lost its position")
    XCTAssertEqual(position.label, "3 of 3", "the set still counts the trashed file")
    XCTAssertEqual(element("preview.title").label, "Gallery 4.png", "the viewer did not move on")
  }

  func testPreviewMoreTrashOff() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-trash-disabled")
    openAlbumCover()
    openPreviewMore()
    XCTAssertTrue(app.buttons["Delete permanently"].firstMatch.exists, "More has no delete row")
    XCTAssertTrue(app.buttons["Exclusive link"].firstMatch.exists, "More has no Exclusive link")
    try captureBoard("rd-ios-pv-18-more-trash-off")
    leaveAlbum()
  }

  func testPreviewDeleteConfirm() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-trash-disabled")
    openAlbumCover()
    openPreviewMore()
    app.buttons["Delete permanently"].firstMatch.tap()
    XCTAssertTrue(
      app.putioAlert("Delete 1 item permanently?").appears(within: 5), "the delete never confirmed")
    try captureBoard("rd-ios-pv-19-delete-confirm")
    app.buttons["putio-alert.cancel"].tap()
    leaveAlbum()
  }

  private func openPreviewMore() {
    let more = app.buttons["preview.more"]
    XCTAssertTrue(more.appears(within: 10), "the viewer has no More")
    more.tap()
    let rename = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Rename")).firstMatch
    XCTAssertTrue(rename.appears(within: 15), "the viewer More never opened")
  }

  func testPreviewPosition() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-previews")
    app.launch()
    reachFilesRoot()
    let gallery = app.revealed("files.item.470", maximumSwipes: 8)
    XCTAssertTrue(gallery.exists, "the gallery folder never appeared")
    gallery.tap()
    let first = element("files.item.471")
    XCTAssertTrue(first.appears(within: 10), "the gallery never loaded")
    first.tap()
    let position = element("preview.position")
    XCTAssertTrue(position.appears(within: 10), "the gallery image shows no position")
    for _ in 0..<2 { app.swipeLeft() }
    let deadline = Date.now.addingTimeInterval(10)
    while position.label != "3 of 4", Date.now < deadline {
      RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
    }
    XCTAssertEqual(position.label, "3 of 4", "the preview did not page to the third image")
    XCTAssertTrue(
      app.images["Gallery 3.png"].appears(within: 10), "the third image did not settle")
    var reachedBehindViewer: [String] = []
    try app.performAccessibilityAudit(for: .dynamicType) { issue in
      if let identifier = issue.element?.identifier, identifier.hasPrefix("files.") {
        reachedBehindViewer.append(identifier)
      }
      return true
    }
    XCTAssertEqual(reachedBehindViewer, [], "accessibility reaches the folder behind the viewer")
    try captureBoard("rd-ios-pv-09-position")
  }

  func testPreviewLandscapeImage() throws {
    orient(.portrait)
    openPosterPreview()
    rotate(.landscapeLeft)
    let window = app.mainWindow
    let deadline = Date.now.addingTimeInterval(10)
    while window.frame.width < window.frame.height, Date.now < deadline {
      RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
    }
    XCTAssertGreaterThan(window.frame.width, window.frame.height, "the viewer did not rotate")
    XCTAssertTrue(
      app.images["Northbound Poster.png"].appears(within: 5), "the image did not settle")
    try captureBoard("rd-ios-pv-13-landscape-image")
  }

  func testPreviewDocument() throws {
    orient(.portrait)
    openDocumentOnSecondPage()
    try captureBoard("rd-ios-pv-03-pdf")
  }

  func testIPadPreviewImage() throws {
    orient(.landscapeLeft)
    openPosterPreview()
    assertPreviewFillsWindow(fileID: 406)
    try captureBoard("rd-ios-pv-14-ipad-image")
    assertPreviewKeepsFileAcrossRotation(fileID: 406) {
      app.images["Northbound Poster.png"]
    }
    assertBackReturnsToRow("files.item.406", fileID: 406)
  }

  func testIPadPreviewDocument() throws {
    orient(.landscapeLeft)
    openDocumentOnSecondPage()
    assertPreviewFillsWindow(fileID: 413)
    try captureBoard("rd-ios-pv-15-ipad-pdf")
    assertPreviewKeepsFileAcrossRotation(fileID: 413) {
      element("preview.page")
    }
    assertBackReturnsToRow("files.item.413", fileID: 413)
  }

  func testIPadDetailDocument() throws {
    orient(.landscapeLeft)
    app.launchArguments += ["--putio-harness-previews", "--putio-harness-board-document-name"]
    app.launch()
    reachFilesRoot()
    let row = app.revealed("files.item.413")
    XCTAssertTrue(row.exists, "the document row never appeared")
    let portrait = ProcessInfo.processInfo.environment["PUTIO_BOARD_ORIENTATION"] == "portrait"
    assertWindowSettles(portrait: portrait)
    guard !portrait else {
      row.tap()
      assertPreviewFillsWindow(fileID: 413)
      XCTAssertTrue(
        app.staticTexts["put.io harness page 1"].appears(within: 10), "the document never loaded")
      try captureBoard("rd-ios-pv-17-ipad-detail-pdf")
      assertBackReturnsToRow("files.item.413", fileID: 413)
      return
    }
    selectFile(row, id: 413)
    XCTAssertTrue(
      element("files.detail.preview-glyph").appears(within: 5), "the document shows no glyph")
    XCTAssertEqual(element("files.detail.title").label, "field-notes-march-2026.pdf")
    assertFact("size", "Size, 1.1 MB")
    assertFact("added", "Added, Mar 18, 2026")
    assertFact("folder", "Folder, Files")
    XCTAssertFalse(element("files.detail.fact.length").exists, "a document lists a length")
    XCTAssertFalse(element("files.detail.download").exists, "a document offers Download")
    try captureBoard("rd-ios-pv-17-ipad-detail-pdf")

    let share = element("files.detail.share")
    let sheet = app.openShareSheet(from: share, sharing: "field-notes-march-2026.pdf")
    app.dismissShareSheet(sheet)
    XCTAssertTrue(row.isSelected, "sharing cleared the selection")

    openDetailMore(lacking: ["Open", "Share", "Select", "Download"])
    element("files.detail.fact.folder").tap()
    XCTAssertTrue(app.buttons["Rename"].disappears(within: 5), "the detail More stayed open")

    element("files.detail.open").tap()
    assertPreviewFillsWindow(fileID: 413)
    assertPreviewKeepsFileAcrossRotation(fileID: 413) { element("preview.page") }
    assertBackReturnsToDetail(row, fileID: 413)

    row.tap()
    assertPreviewFillsWindow(fileID: 413)
    assertBackReturnsToDetail(row, fileID: 413)
  }

  private func assertBackReturnsToDetail(_ row: XCUIElement, fileID: Int) {
    assertBackReturnsToRow(row.identifier, fileID: fileID)
    XCTAssertTrue(
      element("files.detail.\(fileID)").appears(within: 5), "Back did not keep the detail")
    XCTAssertTrue(row.isSelected, "Back did not keep the row selected")
  }

  private func openDocumentOnSecondPage() {
    app.launchArguments += ["--putio-harness-previews", "--putio-harness-board-document-name"]
    app.launch()
    reachFilesRoot()
    let row = app.revealed("files.item.413")
    XCTAssertTrue(row.exists, "the document row never appeared")
    openFileRow(row, id: 413)
    XCTAssertTrue(
      app.staticTexts["put.io harness page 1"].appears(within: 10), "the document never loaded")
    let pill = element("preview.page")
    XCTAssertTrue(pill.appears(within: 5), "the document has no page pill")
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
    var drags = 0
    while pill.label != "Page 2 of 12", drags < 12 {
      start.press(forDuration: 0.05, thenDragTo: end)
      drags += 1
    }
    XCTAssertEqual(pill.label, "Page 2 of 12", "the document did not reach page 2")
    RunLoop.current.run(until: Date.now.addingTimeInterval(2))
  }

  private func assertPreviewFillsWindow(fileID: Int) {
    let screen = element("preview.screen.\(fileID)")
    XCTAssertTrue(screen.appears(within: 10), "the viewer never opened")
    XCTAssertEqual(
      screen.frame, app.mainWindow.frame, "the viewer does not fill the window")
    XCTAssertFalse(tabButton("Downloads").isHittable, "the tab bar shows over the viewer")
    XCTAssertFalse(element("files.screen.0").isHittable, "the list shows beside the viewer")
  }

  private func assertWindowSettles(portrait: Bool) {
    let window = app.mainWindow
    let deadline = Date.now.addingTimeInterval(10)
    while (window.frame.width < window.frame.height) != portrait, Date.now < deadline {
      RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
    }
    XCTAssertEqual(
      window.frame.width < window.frame.height, portrait, "the window never settled")
  }

  private func assertPreviewKeepsFileAcrossRotation(
    fileID: Int, content: () -> XCUIElement
  ) {
    for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
      rotate(orientation)
      assertWindowSettles(portrait: orientation == .portrait)
      XCTAssertTrue(content().appears(within: 10), "rotating lost the open file")
      assertPreviewFillsWindow(fileID: fileID)
    }
  }

  private func assertBackReturnsToRow(_ identifier: String, fileID: Int) {
    app.buttons["preview.back"].tap()
    XCTAssertTrue(
      element("preview.screen.\(fileID)").disappears(within: 5), "Back did not close the viewer")
    XCTAssertTrue(
      element(identifier).becomesHittable(within: 5), "Back did not return to the same row")
  }

  func testPreviewText() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-previews")
    app.launch()
    openSeasonFolder()
    let row = app.revealed("files.item.445")
    XCTAssertTrue(row.exists, "the subtitle row never appeared")
    row.tap()
    XCTAssertTrue(element("preview.text").appears(within: 10), "the subtitle never loaded")
    try captureBoard("rd-ios-pv-04-text")
  }

  func testPreviewTextTruncated() throws {
    orient(.portrait)
    app.launchArguments.append("--putio-harness-previews")
    app.launch()
    reachFilesRoot()
    let row = app.revealed("files.item.432", maximumSwipes: 6)
    XCTAssertTrue(row.exists, "the long text row never appeared")
    row.tap()
    let text = element("preview.text")
    XCTAssertTrue(text.appears(within: 10), "the long text never loaded")
    let notice = element("preview.text.truncated")
    text.scrollTextToEnd(revealing: notice)
    XCTAssertTrue(notice.isOnScreen, "scrolling never reached the end line")
    XCTAssertTrue(notice.appears(within: 5))
    try captureBoard("rd-ios-pv-10-text-truncated")
    guard UIDevice.current.userInterfaceIdiom == .pad else { return }
    for control in [app.buttons["preview.text.share"], app.buttons["preview.share"]] {
      let name = control.identifier.replacing(".", with: "-")
      let sheet = app.openShareSheet(from: control, sharing: "Low Tide – Complete Season.en.srt")
      let anchored = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      anchored.name = "share-anchor-\(name)"
      anchored.lifetime = .keepAlways
      add(anchored)
      app.dismissShareSheet(sheet)
    }
  }

  private func openGalleryThird() {
    app.launchArguments.append("--putio-harness-previews")
    app.launch()
    reachFilesRoot()
    let gallery = app.revealed("files.item.470", maximumSwipes: 8)
    XCTAssertTrue(gallery.exists, "the gallery folder never appeared")
    gallery.tap()
    let third = element("files.item.474")
    XCTAssertTrue(third.appears(within: 10), "the gallery never loaded")
    third.tap()
    XCTAssertTrue(app.images["Gallery 3.png"].appears(within: 10), "the third image never loaded")
  }

  private func openAlbumCover() {
    app.launchArguments.append("--putio-harness-previews")
    app.launch()
    reachFilesRoot()
    let gallery = app.revealed("files.item.470", maximumSwipes: 8)
    XCTAssertTrue(gallery.exists, "the gallery folder never appeared")
    gallery.tap()
    let album = element("files.item.496")
    XCTAssertTrue(album.appears(within: 10), "the album never appeared")
    album.tap()
    let cover = element("files.item.497")
    XCTAssertTrue(cover.appears(within: 10), "the album never loaded")
    cover.tap()
    XCTAssertTrue(app.images["Album Cover.png"].appears(within: 10), "the cover never loaded")
  }

  private func leaveAlbum() {
    let viewer = element("preview.screen.497")
    for _ in 0..<3 where viewer.exists {
      app.buttons["preview.back"].tap()
      _ = viewer.disappears(within: 2)
    }
    let album = element("files.screen.496")
    let gallery = element("files.screen.470")
    for _ in 0..<3 where album.exists || gallery.exists {
      app.navigationBars.buttons.firstMatch.tap()
      _ = album.disappears(within: 2)
    }
    XCTAssertFalse(album.exists || gallery.exists, "the album stayed open for the next launch")
  }

  private func openPosterPreview() {
    app.launchArguments.append("--putio-harness-previews")
    app.launch()
    reachFilesRoot()
    let row = app.revealed("files.item.406")
    XCTAssertTrue(row.exists, "the image row never appeared")
    openFileRow(row, id: 406)
    XCTAssertTrue(element("preview.image").appears(within: 10), "the image never loaded")
    XCTAssertTrue(
      app.images["Northbound Poster.png"].appears(within: 5), "the image did not settle")
  }

  func testInactiveNotice() throws {
    orient(.portrait)
    try launchInactiveAccount()
    try captureBoard("rd-ios-ses-19-inactive")
  }

  func testIPadInactiveNotice() throws {
    orient(.landscapeLeft)
    try launchInactiveAccount()
    assertEmptyFileDetail()
    try captureBoard("rd-ios-ses-26-ipad-inactive")
  }

  private func launchInactiveAccount() throws {
    let account = try XCTUnwrap(ProcessInfo.processInfo.environment["PUTIO_INACTIVE_ACCOUNT"])
    app.launchArguments += ["--putio-harness-account-inactive", account]
    try reachContinueWatching()
    let notice = element("account.inactive-notice")
    XCTAssertTrue(notice.appears(within: 10), "the \(account) notice never showed")
    XCTAssertLessThanOrEqual(
      notice.frame.maxY, element("files.continue-watching.item.442").frame.minY,
      "the \(account) notice is not above Continue playing")
  }

  private func openLongPreview() {
    reachFilesRoot()
    let row = element("files.item.428")
    XCTAssertTrue(row.appears(within: 10), "the long-named image row never appeared")
    openFileRow(row, id: 428)
    XCTAssertTrue(
      element("preview.screen.428").appears(within: 10), "the preview did not open")
  }

  func testAccountTop() throws {
    openAccount()
    try captureBoard("rd-ios-acc-02-account")
  }

  func testAccountPlayback() throws {
    openAccount()
    scrollAccount(untilNearTop: "playback-settings.resume")
    try captureBoard("rd-ios-acc-03-account-middle")
  }

  func testAccountSecurity() throws {
    openAccount()
    scrollAccount(untilNearTop: "playback-settings.subtitles")
    XCTAssertEqual(element("account.two-factor").label, "Two-factor authentication, Off")
    try captureBoard("rd-ios-acc-43-two-factor-off")
  }

  func testAccountSecurityTwoFactorOn() throws {
    app.launchArguments.append("--putio-harness-two-factor-on")
    openAccount()
    scrollAccount(untilNearTop: "playback-settings.subtitles")
    XCTAssertEqual(element("account.two-factor").label, "Two-factor authentication, On")
    try captureBoard("rd-ios-acc-22-account-security")
  }

  func testAccountDestroy() throws {
    openAccount()
    let destroy = app.revealed("account.destroy-account", maximumSwipes: 8)
    app.bringIntoView(destroy)
    destroy.tap()
    XCTAssertTrue(
      app.navigationBars["Destroy your account"].appears(within: 5), "Destroy never opened")
    XCTAssertTrue(element("danger.destroy").exists, "Destroy has no Destroy account row")
    try captureBoard("rd-ios-acc-17-destroy")
  }

  func testAccountEnd() throws {
    openAccount()
    let destroy = element("account.destroy-account")
    var swipes = 0
    while !(destroy.exists && destroy.isHittable), swipes < 8 {
      app.swipeUp()
      swipes += 1
    }
    XCTAssertTrue(destroy.appears(within: 5))
    XCTAssertTrue(destroy.isHittable, "the end of Account never scrolled into view")
    try captureBoard("rd-ios-acc-04-account-end")
  }

  func testAccountDownloads() throws {
    orient(.portrait)
    app.launch()
    reachFilesRoot()
    downloadHarnessTrack()
    XCTAssertFalse(element("downloads.concurrency").exists, "Downloads still sets the limit")
    let header = element("downloads.storage-used")
    XCTAssertTrue(header.appears(within: 5), "Downloads has no storage header")
    let downloaded = try XCTUnwrap(
      Self.byteSize(in: [header.label, header.value as? String ?? ""]),
      "the Downloads header shows no size")
    tabButton("Account").tap()
    let row = app.revealed("account.downloads")
    XCTAssertTrue(row.appears(within: 5), "Account has no Downloads row")
    XCTAssertEqual(Self.byteSize(in: [row.label, row.value as? String ?? ""]), downloaded)
    row.tap()
    let limit = element("downloads.concurrency")
    XCTAssertTrue(limit.appears(within: 5), "Account Downloads never opened")
    XCTAssertTrue(
      [limit.label, limit.value as? String ?? ""].contains { $0.hasSuffix("3") },
      "a fresh install does not allow 3 at a time")
    let stored = element("downloads.settings.stored")
    XCTAssertTrue(stored.appears(within: 5), "Account Downloads has no stored size")
    XCTAssertEqual(Self.byteSize(in: [stored.label, stored.value as? String ?? ""]), downloaded)
    try captureBoard("rd-ios-acc-01-downloads")
  }

  private static func byteSize(in texts: [String]) -> String? {
    let pattern = /[0-9][0-9.,]*\s?(?:bytes|B|kB|KB|MB|GB|TB)/
    return texts.lazy.compactMap { $0.firstMatch(of: pattern).map { String($0.output) } }.first
  }

  func testAccountStorageFull() throws {
    app.launchArguments.append("--putio-harness-account-storage-full")
    openAccount()
    XCTAssertTrue(element("account.storage-full").appears(within: 5), "storage never read full")
    try captureBoard("rd-ios-acc-28-storage-full")
  }

  func testAccountInactive() throws {
    let account = try XCTUnwrap(ProcessInfo.processInfo.environment["PUTIO_INACTIVE_ACCOUNT"])
    app.launchArguments += ["--putio-harness-account-inactive", account]
    openAccount()
    XCTAssertTrue(
      element("account.status-notice").appears(within: 10), "Account has no \(account) notice")
    try captureBoard("rd-ios-acc-29-inactive")
  }

  func testAnalyticsPrompt() throws {
    orient(.portrait)
    launchAnalyticsPrompt()
    try captureBoard("rd-ios-ses-10-analytics")
  }

  func testAnalyticsPromptSaving() throws {
    orient(.portrait)
    launchAnalyticsPrompt()
    let allow = app.buttons["analytics-prompt.allow"]
    allow.tap()
    let saving = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isEnabled == false"), object: allow)
    XCTAssertEqual(XCTWaiter.wait(for: [saving], timeout: 2), .completed, "Allow never started")
    try captureBoard("rd-ios-ses-17-analytics-saving")
  }

  func testAnalyticsPromptFailed() throws {
    orient(.portrait)
    launchAnalyticsPrompt()
    app.buttons["analytics-prompt.allow"].tap()
    XCTAssertTrue(
      element("analytics-prompt.failure").appears(within: 10), "the first save never failed")
    try captureBoard("rd-ios-ses-18-analytics-failed")
  }

  func testIPadAnalyticsPrompt() throws {
    orient(.landscapeLeft)
    app.launchArguments += ["--putio-harness-continue-watching", "three"]
    launchAnalyticsPrompt()
    _ = element("files.continue-watching.item.442").appears(within: 10)
    try captureBoard("rd-ios-ses-25-ipad-analytics")
    let deny = app.buttons["analytics-prompt.deny"]
    deny.tap()
    if element("analytics-prompt.failure").appears(within: 5) { deny.tap() }
    XCTAssertTrue(element("analytics-prompt").disappears(within: 10), "the prompt stayed open")
    XCTAssertTrue(
      element("files.continue-watching.item.442").appears(within: 10),
      "Continue playing was not behind the prompt")
    assertEmptyFileDetail()
  }

  private func assertEmptyFileDetail() {
    XCTAssertTrue(
      element("putio.list-detail.empty").appears(within: 10),
      "the Files root has no detail column")
    XCTAssertTrue(app.staticTexts["No file selected"].exists, "the empty detail has no title")
    XCTAssertTrue(app.staticTexts["Tap a file to see it here."].exists)
  }

  func testAccountSettingsLoading() throws {
    app.launchArguments += ["--putio-harness-account-settings", "slow-load"]
    openAccount()
    let loading = element("account.settings-loading")
    XCTAssertTrue(loading.appears(within: 5), "settings never showed loading")
    try captureBoard("rd-ios-acc-26-settings-loading")
    XCTAssertTrue(loading.exists, "settings loaded during the capture")
    XCTAssertFalse(element("account.settings-failed").exists, "settings failed during the capture")
  }

  func testAccountSettingsFailed() throws {
    app.launchArguments += ["--putio-harness-account-settings", "fail-load"]
    openAccount()
    XCTAssertTrue(element("account.settings-failed").appears(within: 10), "settings never failed")
    try captureBoard("rd-ios-acc-27-settings-failed")
  }

  func testAccountSaveFailed() throws {
    app.launchArguments += ["--putio-harness-account-settings", "slow-load"]
    openAccount()
    app.releaseAccountSettingsLoads()
    XCTAssertTrue(element("settings.default-sort").appears(within: 15), "settings never loaded")
    scrollAccount(untilNearTop: "settings.default-sort")
    let autoplay = app.switches["playback-settings.autoplay"]
    XCTAssertTrue(autoplay.appears(within: 5))
    autoplay.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    XCTAssertTrue(
      app.staticTexts["Couldn’t save this setting"].appears(within: 10), "no save failure toast")
    let reverted = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@ AND enabled == true", "0"), object: autoplay)
    XCTAssertEqual(XCTWaiter.wait(for: [reverted], timeout: 5), .completed)
    try captureBoard("rd-ios-acc-21-save-failed")
  }

  func testAccountDefaultSort() throws {
    openAccountSettings()
    element("settings.default-sort").tap()
    XCTAssertTrue(app.staticTexts["Sort by"].appears(within: 5), "the sort menu never opened")
    XCTAssertTrue(app.staticTexts["Videos"].exists, "the sort menu has no Videos section")
    XCTAssertTrue(app.sortChoice("Size").exists, "the sort menu has no Size field")
    XCTAssertTrue(app.sortChoice("Z to A").exists, "the sort menu has no Z to A order")
    XCTAssertTrue(app.sortChoice("Played first").exists, "the sort menu has no video order")
    try captureBoard("rd-ios-acc-05-default-sort")
  }

  func testAccountResetSort() throws {
    openAccountSettings()
    let reset = element("settings.reset-sort")
    app.bringIntoView(reset)
    reset.tap()
    XCTAssertTrue(
      app.putioAlert("Reset all folder sorts?").appears(within: 5), "the reset alert never showed")
    try captureBoard("rd-ios-acc-23-reset-sort")
  }

  func testAccountTrashOff() throws {
    openAccountSettings()
    let trash = app.switches["settings.trash"]
    app.bringIntoView(trash)
    trash.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    XCTAssertTrue(
      app.putioAlert("Turn off trash?").appears(within: 5), "the trash alert never showed")
    try captureBoard("rd-ios-acc-24-trash-off")
  }

  func testAccountWithTrashOff() throws {
    app.launchArguments.append("--putio-harness-trash-disabled")
    openAccountSettings()
    XCTAssertFalse(element("account.trash").exists, "the Trash row shows with trash off")
    try captureBoard("rd-ios-acc-59-trash-off-account")
  }

  func testAccountResumeOff() throws {
    openAccountSettings()
    scrollAccount(untilNearTop: "playback-settings.resume")
    let resume = app.switches["playback-settings.resume"]
    XCTAssertTrue(resume.appears(within: 5))
    resume.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    XCTAssertTrue(
      app.putioAlert("Turn off resume?").appears(within: 5), "the resume alert never showed")
    try captureBoard("rd-ios-acc-60-resume-off-confirm")
  }

  func testAccountPlayedAfter() throws {
    openAccountSettings()
    scrollAccount(untilNearTop: "playback-settings.resume")
    XCTAssertEqual(app.switches["playback-settings.resume"].value as? String, "1")
    let playedAfter = element("playback-settings.played-threshold")
    XCTAssertTrue(playedAfter.appears(within: 5), "Resume on hides Mark as played after")
    XCTAssertTrue(playedAfter.label.hasPrefix("Mark as played after"), playedAfter.label)
    XCTAssertTrue(playedAfter.label.hasSuffix("90%"), playedAfter.label)
    try captureBoard("rd-ios-acc-65-played-after")
  }

  func testAccountPlayedAfterPicker() throws {
    openAccountSettings()
    let playedAfter = app.revealed("playback-settings.played-threshold")
    XCTAssertTrue(playedAfter.appears(within: 5), "Resume on hides Mark as played after")
    playedAfter.tap()
    let standard = proxyChoice("90%")
    XCTAssertTrue(standard.appears(within: 5), "the played picker never opened")
    XCTAssertTrue(standard.label.contains("Default"), standard.label)
    XCTAssertTrue(standard.isSelected, "90% is not checked")
    for title in ["Any progress", "80%", "95%"] {
      XCTAssertTrue(proxyChoice(title).exists, "the picker has no \(title)")
      XCTAssertFalse(proxyChoice(title).isSelected, "\(title) is checked")
    }
    try captureBoard("rd-ios-acc-66-played-after-picker")
  }

  func testAccountPlayedAfterResumeOff() throws {
    app.launchArguments += [
      "--putio-harness-playback-preferences", "--putio-harness-reset-file-preferences",
    ]
    openAccountSettings()
    scrollAccount(untilNearTop: "playback-settings.resume")
    let resume = app.switches["playback-settings.resume"]
    let playedAfter = element("playback-settings.played-threshold")
    XCTAssertTrue(playedAfter.appears(within: 5), "Resume on hides Mark as played after")
    let alert = app.putioAlert("Turn off resume?")
    resume.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    XCTAssertTrue(alert.appears(within: 5), "the resume alert never showed")
    alert.buttons["confirm-alert.confirm"].firstMatch.tap()
    let failure = app.staticTexts["Couldn’t save this setting"]
    if failure.appears(within: 5) {
      XCTAssertTrue(failure.disappears(within: 10), "the failed save toast stayed")
      resume.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
      XCTAssertTrue(alert.appears(within: 5), "the resume alert never showed again")
      alert.buttons["confirm-alert.confirm"].firstMatch.tap()
    }
    XCTAssertTrue(resume.hasValue("0", within: 10), "Resume never turned off")
    XCTAssertTrue(playedAfter.disappears(within: 5), "Resume off kept Mark as played after")
    try captureBoard("rd-ios-acc-67-played-after-resume-off")
  }

  func testAccountPrivacy() throws {
    openAccountSettings()
    let privacy = app.revealed("account.privacy")
    XCTAssertTrue(privacy.appears(within: 5))
    privacy.tap()
    XCTAssertTrue(
      app.switches["privacy.diagnostics"].appears(within: 5), "Privacy controls never opened")
    app.showTabBar()
    let downloads = tabButton("Downloads")
    XCTAssertTrue(downloads.becomesHittable(within: 5), "the tab bar stayed minimized")
    XCTAssertTrue(holdsFrame(downloads, within: 5), "the tab bar never settled")
    try captureBoard("rd-ios-acc-08-privacy")
  }

  func testAccountAppInfo() throws {
    openAppInfo()
    try captureBoard("rd-ios-acc-09-app-info")
  }

  func testAccountAppInfoCopied() throws {
    openAppInfo()
    app.buttons["app-info.copy"].tap()
    XCTAssertTrue(
      app.staticTexts["Copied to clipboard"].appears(within: 5), "the copied toast never showed")
    try captureBoard("rd-ios-acc-34-app-info-copied")
  }

  func testAccountLicenses() throws {
    openAccountSettings()
    let licenses = app.revealed(
      "account.licenses", swipingIn: app.collectionViews.firstMatch)
    XCTAssertTrue(licenses.appears(within: 5))
    licenses.tap()
    XCTAssertTrue(
      element("licenses.notice").appears(within: 5), "Open source licenses never opened")
    showSettledTabBar()
    try captureBoard("rd-ios-acc-10-licenses")
  }

  func testAccountLicenseText() throws {
    openAccountSettings()
    let licenses = app.revealed(
      "account.licenses", swipingIn: app.collectionViews.firstMatch)
    XCTAssertTrue(licenses.appears(within: 5))
    licenses.tap()
    let notices = app.collectionViews.containing(.any, identifier: "licenses.notice").firstMatch
    let sentry = app.revealed("licenses.text.Sentry", maximumSwipes: 16, swipingIn: notices)
    XCTAssertTrue(sentry.appears(within: 5), "Sentry's License text row never showed")
    sentry.tap()
    XCTAssertTrue(
      app.navigationBars["Sentry"].appears(within: 5), "Sentry's license text never opened")
    XCTAssertTrue(app.staticTexts["The MIT License (MIT)"].appears(within: 5))
    app.swipeUp()
    app.swipeDown()
    app.swipeDown()
    showSettledTabBar()
    XCTAssertTrue(
      app.staticTexts["The MIT License (MIT)"].isHittable, "the license text stayed scrolled")
    try captureBoard("rd-ios-acc-63-license-text")
  }

  private func openAppInfo() {
    openAccountSettings()
    let about = app.revealed("account.about")
    XCTAssertTrue(about.appears(within: 5))
    about.tap()
    XCTAssertTrue(app.buttons["app-info.copy"].appears(within: 5), "App info never opened")
    showSettledTabBar()
  }

  private func showSettledTabBar() {
    app.showTabBar()
    let downloads = tabButton("Downloads")
    XCTAssertTrue(downloads.becomesHittable(within: 5), "the tab bar stayed minimized")
    XCTAssertTrue(holdsFrame(downloads, within: 5), "the tab bar never settled")
  }

  func testAccountHistoryOff() throws {
    openAccountSettings()
    scrollAccount(untilNearTop: "playback-settings.subtitles")
    let history = app.switches["settings.history"]
    app.bringIntoView(history)
    history.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    XCTAssertTrue(
      app.putioAlert("Turn off history?").appears(within: 5), "the history alert never showed")
    try captureBoard("rd-ios-acc-25-history-off")
  }

  func testAccountPlaybackMethod() throws {
    openAccountSettings()
    let method = app.revealed("playback-settings.method")
    XCTAssertTrue(method.appears(within: 5))
    method.tap()
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Direct play")).firstMatch
        .appears(within: 5), "the playback method screen never opened")
    try captureBoard("rd-ios-acc-06-playback-method")
  }

  func testPlaybackResume() throws {
    app.launch()
    openSeasonFolder()
    let episode = element("files.item.442")
    XCTAssertTrue(episode.appears(within: 10), "the partly watched episode never appeared")
    episode.tap()
    let play = element("files.detail.play")
    if play.appears(within: 3) { play.tap() }
    XCTAssertTrue(
      app.putioAlert("Resume from 21:00?").appears(within: 10),
      "the episode never asked where to start")
    XCTAssertTrue(app.buttons["video.resume.start-over"].exists, "the prompt has no Start over")
    XCTAssertTrue(app.buttons["video.resume.resume"].exists, "the prompt has no Resume")
    XCTAssertFalse(element("video.close").exists, "the player opened before the answer")
    try captureBoard("rd-ios-pb-01-resume")
  }

  func testAccountProxy() throws {
    app.launchArguments += ["--putio-harness-proxy", "ready"]
    openProxy()
    XCTAssertTrue(proxyChoice("Washington, D.C.").appears(within: 10), "proxies never loaded")
    try captureBoard("rd-ios-acc-07-proxy")
  }

  func testAccountProxyLoading() throws {
    app.launchArguments += ["--putio-harness-proxy", "slow"]
    openProxy()
    XCTAssertTrue(element("proxy.loading").appears(within: 5), "proxies never started loading")
    try captureBoard("rd-ios-acc-31-proxy-loading")
  }

  func testAccountProxyFailed() throws {
    openProxy()
    XCTAssertTrue(app.buttons["proxy.retry"].appears(within: 10), "proxies never failed")
    try captureBoard("rd-ios-acc-32-proxy-failed")
  }

  func testAccountProxyUnavailable() throws {
    app.launchArguments += ["--putio-harness-proxy", "refused"]
    openProxy()
    let london = proxyChoice("London")
    XCTAssertTrue(london.appears(within: 10), "proxies never loaded")
    london.tap()
    XCTAssertTrue(
      app.putioAlert("That proxy isn’t available for your account.").appears(within: 10),
      "the refused proxy showed no alert")
    try captureBoard("rd-ios-acc-33-proxy-unavailable")
  }

  func testAccountPublicLinks() throws {
    openPublicLinks("ready")
    XCTAssertTrue(element("public-links.item.903").appears(within: 10), "links never loaded")
    XCTAssertFalse(element("public-links.item.904").exists, "an expired link is listed")
    showSettledTabBar()
    try captureBoard("rd-ios-acc-12-links")
  }

  func testAccountPublicLinksEmpty() throws {
    openPublicLinks("empty")
    XCTAssertTrue(element("public-links.empty").appears(within: 10), "links never read empty")
    showSettledTabBar()
    try captureBoard("rd-ios-acc-11-links-empty")
  }

  func testAccountPublicLinksLoading() throws {
    openPublicLinks("slow")
    XCTAssertTrue(element("public-links.loading").appears(within: 5), "links never loaded")
    try captureBoard("rd-ios-acc-38-links-loading")
  }

  func testAccountPublicLinksFailed() throws {
    openPublicLinks("failing")
    XCTAssertTrue(app.buttons["public-links.retry"].appears(within: 10), "links never failed")
    showSettledTabBar()
    try captureBoard("rd-ios-acc-39-links-failed")
  }

  func testTrashList() throws {
    openTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    XCTAssertTrue(element("trash.header").exists, "Trash has no size and retention line")
    for expiry in ["Gone in 14 days", "Gone in 12 days", "Gone tomorrow", "Gone today"] {
      XCTAssertTrue(app.staticTexts[expiry].exists, "no row says \(expiry)")
    }
    XCTAssertTrue(app.buttons["trash.menu"].exists, "Trash has no More button")
    try captureTrashBoard("rd-ios-trash-01-list")
  }

  func testTrashEmpty() throws {
    openTrash("empty")
    XCTAssertTrue(
      app.staticTexts["Your trash is empty"].appears(within: 10), "Trash never read empty")
    XCTAssertFalse(element("trash.header").exists, "the empty Trash shows a header")
    XCTAssertFalse(app.buttons["trash.menu"].exists, "the empty Trash offers More")
    try captureTrashBoard("rd-ios-trash-06-empty")
  }

  func testTrashLoading() throws {
    openTrash("slow")
    XCTAssertTrue(labeled("Loading Trash…").appears(within: 5), "Trash shows no spinner")
    try captureTrashBoard("rd-ios-trash-12-loading")
  }

  func testTrashLoadFailed() throws {
    openTrash("failing")
    XCTAssertTrue(app.buttons["trash.retry"].appears(within: 10), "Trash never failed")
    XCTAssertTrue(app.staticTexts["Couldn’t load this"].exists, "the failure has no title")
    XCTAssertTrue(
      app.staticTexts["Check your connection and try again."].exists,
      "the failure has no message")
    try captureTrashBoard("rd-ios-trash-13-error")
  }

  func testTrashLoadingMore() throws {
    openTrash("more-loading")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    XCTAssertTrue(element("trash.load-more").exists, "Trash shows no loading-more footer")
    XCTAssertFalse(element("trash.more-error").exists, "the loading footer shows a failure")
    try captureTrashBoard("rd-ios-trash-14-loading-more")
  }

  func testTrashLoadMoreFailed() throws {
    openTrash("more-failing")
    XCTAssertTrue(
      app.buttons["trash.more-retry"].appears(within: 10), "the next Trash page never failed")
    XCTAssertTrue(app.staticTexts["Couldn’t load this"].exists, "the failed footer has no title")
    XCTAssertTrue(app.staticTexts["poster.jpg"].exists, "the failed page hid the loaded rows")
    try captureTrashBoard("rd-ios-trash-15-load-more-failed")
  }

  func testTrashLongPress() throws {
    openTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    element("trash.item.4302").firstMatch.press(forDuration: 1.0)
    let restore = menuRestore
    XCTAssertTrue(restore.appears(within: 5), "the long-press menu has no Restore")
    XCTAssertEqual(restore.label, "Restore")
    let select = trashMenuItem("Select")
    XCTAssertTrue(select.exists, "the long-press menu has no Select")
    XCTAssertEqual(select.label, "Select")
    XCTAssertGreaterThan(select.frame.minY, restore.frame.minY, "Select is above Restore")
    let delete = menuDelete
    XCTAssertTrue(delete.exists, "the long-press menu has no Delete permanently")
    XCTAssertEqual(delete.label, "Delete permanently")
    XCTAssertGreaterThan(delete.frame.minY, select.frame.minY, "Delete permanently is not last")
    try captureBoard("rd-ios-trash-02-long-press")
  }

  func testTrashSwipeRestore() throws {
    openTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    showSettledTabBar()
    let start = element("trash.item.4304").firstMatch
      .coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
    start.press(
      forDuration: 0.05,
      thenDragTo: start.withOffset(CGVector(dx: 150, dy: 0)),
      withVelocity: .slow,
      thenHoldForDuration: 0.1
    )
    let restore = app.buttons["trash.restore.4304"]
    XCTAssertTrue(restore.appears(within: 5), "the leading swipe has no Restore")
    XCTAssertEqual(restore.label, "Restore")
    XCTAssertTrue(element("trash.item.4304").exists, "the partial swipe restored the row")
    try captureBoard("rd-ios-trash-03-swipe")
  }

  private var menuRestore: XCUIElement { trashMenuItem("Restore") }

  private var menuDelete: XCUIElement { trashMenuItem("Delete permanently") }

  private func trashMenuItem(_ label: String) -> XCUIElement {
    app.buttons.matching(
      NSPredicate(
        format:
          "label == %@ AND NOT (identifier BEGINSWITH %@) AND NOT (identifier BEGINSWITH %@)",
        label, "trash.", "selection.")
    ).firstMatch
  }

  func testTrashRestored() throws {
    openTrash("board")
    swipeRestoreGlassOrchard()
    XCTAssertFalse(element("trash.progress").exists, "restore blocked Trash")
    XCTAssertTrue(
      app.staticTexts["Restore started"].appears(within: 10), "no Restore started toast")
    XCTAssertTrue(
      element("trash.header").label.contains("1.7 GB"), "the size line kept the restored row")
    try captureTrashBoard("rd-ios-trash-05-restored")
  }

  func testTrashRestoreFailed() throws {
    openTrash("restore-rejected")
    swipeRestoreGlassOrchard()
    XCTAssertTrue(
      app.staticTexts["Restore couldn’t start"].appears(within: 10), "no failed restore toast")
    let row = element("trash.item.4302").firstMatch
    XCTAssertTrue(row.appears(within: 5), "the refused restore lost the row")
    try captureBoard("rd-ios-trash-16-restore-failed")
    XCTAssertGreaterThan(
      row.frame.minY, element("trash.item.4301").firstMatch.frame.minY, "the row moved up")
    XCTAssertLessThan(
      row.frame.minY, element("trash.item.4303").firstMatch.frame.minY, "the row moved down")
    XCTAssertTrue(
      element("trash.header").label.contains("10.4 GB"), "the size line lost the refused row")
  }

  func testTrashStillMoving() throws {
    openTrash("still-moving")
    swipeRestoreGlassOrchard()
    let alert = app.putioAlert("Restore couldn’t start")
    XCTAssertTrue(alert.appears(within: 10), "the still-moving restore never asked")
    XCTAssertTrue(
      alert.staticTexts[
        "This item is still moving to trash. You can try restoring it later."
      ].exists, "the alert has no message")
    XCTAssertEqual(
      alert.buttons.allElementsBoundByIndex.map(\.label), ["OK"], "the alert offers more than OK")
    XCTAssertTrue(element("trash.item.4302").exists, "the still-moving row left")
    try captureBoard("rd-ios-trash-18-still-moving")
    alert.buttons["trash.still-moving.ok"].tap()
    XCTAssertTrue(alert.disappears(within: 5), "OK kept the alert")
    XCTAssertTrue(element("trash.item.4302").exists, "OK removed the row")
  }

  func testTrashDeleteConfirm() throws {
    openTrash("board")
    let name = "The Glass Orchard (2021).mkv"
    XCTAssertTrue(app.staticTexts[name].appears(within: 10), "Trash never loaded")
    showSettledTabBar()
    element("trash.item.4302").firstMatch.press(forDuration: 1.0)
    let delete = menuDelete
    XCTAssertTrue(delete.appears(within: 5), "the long-press menu has no Delete permanently")
    delete.tap()
    let alert = app.putioAlert("Delete permanently?")
    XCTAssertTrue(alert.appears(within: 5), "Delete permanently never asked")
    XCTAssertTrue(
      alert.staticTexts[
        "“\(name)” will be removed from trash right away. This can’t be undone."
      ].exists, "the alert has no message")
    XCTAssertTrue(alert.buttons["Cancel"].exists, "the alert has no Cancel")
    XCTAssertEqual(alert.buttons["confirm-alert.confirm"].label, "Delete")
    try captureBoard("rd-ios-trash-07-delete-confirm")
  }

  func testTrashDeleteFailed() throws {
    openTrash("delete-fails")
    XCTAssertTrue(
      app.staticTexts["The Glass Orchard (2021).mkv"].appears(within: 10),
      "Trash never loaded")
    confirmTrashDelete(4302)
    XCTAssertTrue(
      app.staticTexts["The request couldn’t start"].appears(within: 10),
      "no failed delete toast")
    XCTAssertTrue(element("trash.item.4302").exists, "the failed delete lost the row")
    XCTAssertTrue(
      element("trash.header").label.contains("10.4 GB"), "the size line lost the kept row")
    try captureTrashBoard("rd-ios-trash-17-delete-failed")
  }

  func testTrashDeleted() throws {
    openTrash("board")
    XCTAssertTrue(app.staticTexts["notes.txt"].appears(within: 10), "Trash never loaded")
    confirmTrashDelete(4306)
    XCTAssertTrue(
      app.staticTexts["“notes.txt” is no longer in trash."].appears(within: 10),
      "no deleted toast")
    XCTAssertTrue(element("trash.item.4306").disappears(within: 5), "the deleted row stayed")
    XCTAssertTrue(element("trash.item.4307").exists, "the delete removed another row")
    try captureTrashBoard("rd-ios-trash-21-deleted")
  }

  func testTrashSwipeTrailing() throws {
    openTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    showSettledTabBar()
    openTrailingTrashSwipe(4302)
    let delete = app.buttons["trash.delete.4302"]
    XCTAssertTrue(delete.appears(within: 5), "the trailing swipe has no Delete permanently")
    XCTAssertEqual(delete.label, "Delete permanently")
    XCTAssertFalse(app.putioAlert("Delete permanently?").exists, "a partial swipe asked")
    try captureBoard("rd-ios-trash-03-swipe-trailing")
  }

  func testTrashMoreMenu() throws {
    openTrashMoreMenu()
    let select = trashMenuItem("Select")
    let restoreAll = trashMenuItem("Restore all")
    let empty = trashMenuItem("Empty trash")
    for item in [select, restoreAll, empty] {
      XCTAssertTrue(item.exists, "More has no \(item.label)")
    }
    XCTAssertLessThan(select.frame.minY, restoreAll.frame.minY, "Restore all is above Select")
    XCTAssertLessThan(restoreAll.frame.minY, empty.frame.minY, "Empty trash is not last")
    try captureBoard("rd-ios-trash-04-more")
  }

  func testTrashEmptyConfirm() throws {
    let alert = openTrashEmptyAlert()
    XCTAssertTrue(
      alert.staticTexts[
        "Every item in trash will be removed right away. This can’t be undone."
      ].exists, "the alert has no message")
    XCTAssertTrue(alert.buttons["Cancel"].exists, "the alert has no Cancel")
    XCTAssertEqual(alert.buttons["confirm-alert.confirm"].label, "Empty trash")
    try captureBoard("rd-ios-trash-08-empty-confirm")
  }

  func testTrashEmptied() throws {
    let alert = openTrashEmptyAlert()
    alert.buttons["confirm-alert.confirm"].tap()
    XCTAssertTrue(
      app.staticTexts["Your trash is empty"].appears(within: 10), "Trash never read empty")
    XCTAssertTrue(app.staticTexts["Trash is empty."].appears(within: 5), "no emptied toast")
    XCTAssertFalse(element("trash.header").exists, "the emptied Trash shows a header")
    XCTAssertFalse(app.buttons["trash.menu"].exists, "the emptied Trash offers More")
    try captureBoard("rd-ios-trash-22-emptied")
  }

  func testTrashSelection() throws {
    openTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    selectTrashRows([4302, 4304])
    XCTAssertFalse(app.buttons["trash.menu"].exists, "Select mode offers More")
    XCTAssertTrue(app.buttons["selection.close"].exists, "Select mode has no close button")
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertTrue(app.tabBarHides(), "Select mode kept the tab bar")
    }
    let summary = element("trash.selection.summary")
    XCTAssertTrue(summary.label.contains("7 items"), "the summary miscounts Trash")
    XCTAssertTrue(summary.label.contains("8.9 GB selected"), "the summary misses the size")
    try captureBoard("rd-ios-trash-09-selection")
  }

  func testTrashDeleteSelected() throws {
    openTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    selectTrashRows([4302, 4304])
    element("selection.action.delete").tap()
    let alert = app.putioAlert("Delete 2 items permanently?")
    XCTAssertTrue(alert.appears(within: 5), "Delete permanently never asked")
    XCTAssertTrue(
      alert.staticTexts[
        "They will be removed from trash right away. This can’t be undone."
      ].exists, "the alert has no message")
    XCTAssertTrue(alert.buttons["Cancel"].exists, "the alert has no Cancel")
    XCTAssertEqual(alert.buttons["confirm-alert.confirm"].label, "Delete")
    try captureBoard("rd-ios-trash-10-delete-selected")
  }

  func testTrashRestorePartlyFailed() throws {
    openTrash("partly-refused")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    selectTrashRows([4302, 4304])
    element("selection.action.restore").tap()
    XCTAssertTrue(app.selectionActions.disappears(within: 5), "Restore kept Select mode")
    XCTAssertTrue(
      app.staticTexts["Couldn’t restore 1 item from trash"].appears(within: 30),
      "no partly failed restore toast")
    XCTAssertTrue(app.buttons["Try again"].exists, "the toast has no Try again")
    XCTAssertTrue(element("trash.item.4302").exists, "the refused row left")
    XCTAssertFalse(element("trash.item.4304").exists, "the restored row stayed")
    XCTAssertTrue(
      element("trash.header").label.contains("10.2 GB"), "the size line kept the restored row")
    try captureTrashBoard("rd-ios-trash-11-restore-partly-failed")
  }

  private func selectTrashRows(_ ids: [Int]) {
    showSettledTabBar()
    app.buttons["trash.menu"].tap()
    let select = trashMenuItem("Select")
    XCTAssertTrue(select.appears(within: 5), "More has no Select")
    select.tap()
    XCTAssertTrue(app.selectionActions.appears(within: 5), "the selection bar never appeared")
    assertSelectionBar(["restore", "delete"])
    XCTAssertFalse(element("selection.action.restore").isEnabled, "an empty selection restores")
    XCTAssertFalse(element("selection.action.delete").isEnabled, "an empty selection deletes")
    for id in ids {
      let row = element("trash.item.\(id)")
      row.tap()
      XCTAssertEqual(row.value as? String, "Selected", "\(id) did not select")
    }
    XCTAssertTrue(
      app.staticTexts["\(ids.count) selected"].exists, "the header miscounts the selection")
    XCTAssertTrue(element("selection.action.restore").isEnabled, "the selection cannot restore")
  }

  private func openTrashMoreMenu() {
    openTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    showSettledTabBar()
    let more = app.buttons["trash.menu"]
    XCTAssertEqual(more.label, "More")
    more.tap()
    XCTAssertTrue(
      trashMenuItem("Empty trash").appears(within: 5), "More opened no menu")
  }

  private func openTrashEmptyAlert() -> XCUIElement {
    openTrashMoreMenu()
    trashMenuItem("Empty trash").tap()
    let alert = app.putioAlert("Empty trash?")
    XCTAssertTrue(alert.appears(within: 5), "Empty trash never asked")
    return alert
  }

  private func confirmTrashDelete(_ id: Int) {
    showSettledTabBar()
    openTrailingTrashSwipe(id)
    let delete = app.buttons["trash.delete.\(id)"]
    XCTAssertTrue(delete.appears(within: 5), "the trailing swipe has no Delete permanently")
    delete.tap()
    let confirm = app.putioAlert("Delete permanently?").buttons["confirm-alert.confirm"]
    XCTAssertTrue(confirm.appears(within: 5), "Delete permanently never asked")
    confirm.tap()
  }

  private func openTrailingTrashSwipe(_ id: Int) {
    let start = element("trash.item.\(id)").firstMatch
      .coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
    start.press(
      forDuration: 0.05,
      thenDragTo: start.withOffset(CGVector(dx: -150, dy: 0)),
      withVelocity: .slow,
      thenHoldForDuration: 0.1
    )
  }

  private func swipeRestoreGlassOrchard() {
    XCTAssertTrue(
      app.staticTexts["The Glass Orchard (2021).mkv"].appears(within: 10),
      "Trash never loaded")
    showSettledTabBar()
    let start = element("trash.item.4302").firstMatch
      .coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
    start.press(
      forDuration: 0.05,
      thenDragTo: start.withOffset(CGVector(dx: 150, dy: 0)),
      withVelocity: .slow,
      thenHoldForDuration: 0.1
    )
    let restore = app.buttons["trash.restore.4302"]
    XCTAssertTrue(restore.appears(within: 5), "the leading swipe has no Restore")
    restore.tap()
    XCTAssertTrue(
      element("trash.item.4302").disappears(within: 2), "the restored row waited for the reply")
  }

  private func openTrash(_ mode: String) {
    app.launchArguments += ["--putio-harness-trash", mode]
    orientForBoardDevice()
    app.launch()
    reachFilesRoot()
    let profile = element("account.profile")
    app.openTab("Account")
    XCTAssertTrue(profile.appears(within: 10), "Account never opened")
    let row = app.revealed("account.trash")
    app.bringIntoView(row)
    row.tap()
    XCTAssertTrue(app.navigationBars["Trash"].appears(within: 5), "Trash never opened")
  }

  private func captureTrashBoard(_ board: String) throws {
    showSettledTabBar()
    try captureBoard(board)
  }

  func testAccountPublicLinkMenu() throws {
    openPublicLinks("ready")
    let northbound = element("public-links.item.902")
    XCTAssertTrue(northbound.appears(within: 10), "links never loaded")
    showSettledTabBar()
    northbound.press(forDuration: 1.2)
    XCTAssertTrue(publicLinkAction("Copy link").appears(within: 5), "long press opened no menu")
    try captureBoard("rd-ios-acc-35-links-menu")
  }

  func testAccountPublicLinkSwipe() throws {
    openPublicLinks("ready")
    let northbound = element("public-links.item.902")
    XCTAssertTrue(northbound.appears(within: 10), "links never loaded")
    showSettledTabBar()
    northbound.swipeLeft()
    XCTAssertTrue(
      app.buttons["public-links.swipe-revoke"].appears(within: 5), "swipe showed no Revoke")
    try captureBoard("rd-ios-acc-36-links-swipe")
  }

  func testAccountPublicLinkRevoke() throws {
    openPublicLinks("ready")
    let northbound = element("public-links.item.902")
    XCTAssertTrue(northbound.appears(within: 10), "links never loaded")
    showSettledTabBar()
    northbound.tap()
    let revoke = publicLinkAction("Revoke")
    XCTAssertTrue(revoke.appears(within: 5), "a tap opened no menu")
    revoke.tap()
    XCTAssertTrue(
      app.putioAlert("Revoke this link?").appears(within: 5), "the revoke alert never showed")
    try captureBoard("rd-ios-acc-37-links-revoke")
  }

  func testIPadAccount() throws {
    openIPadAccount()
    if !isPortraitBoard {
      XCTAssertTrue(
        element("putio.list-detail.empty").appears(within: 5), "a screen opened before a row")
    }
    XCTAssertFalse(element("account.public-links").isSelected, "a row is open before a tap")
    try captureBoard("rd-ios-acc-57-ipad-account")
  }

  func testIPadAccountPrivacy() throws {
    openIPadAccount()
    let privacy = scrollIPadAccount(toHit: "account.privacy")
    privacy.tap()
    XCTAssertTrue(
      app.switches["privacy.diagnostics"].appears(within: 5), "Privacy controls never opened")
    assertIPadAccountOpen("account.privacy", "opening Privacy controls")
    try captureBoard("rd-ios-acc-18-ipad-privacy")
  }

  func testIPadAccountProxyKeepsScreenAcrossRotation() throws {
    app.launchArguments += ["--putio-harness-proxy", "ready"]
    openIPadAccount()
    let proxy = scrollIPadAccount(toHit: "playback-settings.route")
    proxy.tap()
    XCTAssertTrue(proxyChoice("Washington, D.C.").appears(within: 10), "proxies never loaded")
    let (start, turned): (UIDeviceOrientation, UIDeviceOrientation) =
      isPortraitBoard ? (.portrait, .landscapeLeft) : (.landscapeLeft, .portrait)
    assertIPadProxyOpen(in: start, "opening Proxy")
    rotate(turned)
    assertIPadProxyOpen(in: turned, "rotating away")
    rotate(start)
    assertIPadProxyOpen(in: start, "rotating back")
    try captureBoard("rd-ios-acc-20-ipad-proxy")
  }

  private func assertIPadProxyOpen(in orientation: UIDeviceOrientation, _ step: String) {
    XCTAssertTrue(
      proxyChoice("Washington, D.C.").appears(within: 10), "Proxy closed after \(step)")
    guard orientation.isLandscape else {
      XCTAssertTrue(
        app.navigationBars["Choose your proxy"].appears(within: 5),
        "portrait closed Proxy after \(step)")
      XCTAssertTrue(
        element("playback-settings.route").becomesUnhittable(within: 5),
        "portrait kept the Account list beside Proxy after \(step)")
      return
    }
    if element("shell.storage").becomesHittable(within: 3) {
      sidebarToggle().tap()
      XCTAssertTrue(
        element("shell.storage").becomesUnhittable(within: 5), "the tab sidebar did not close")
    }
    assertIPadAccountOpen("playback-settings.route", step)
  }

  func testIPadAccountClearData() throws {
    openIPadAccount()
    let clear = scrollIPadAccount(toHit: "account.clear-data")
    clear.tap()
    XCTAssertTrue(
      element("danger.clear.files").appears(within: 5), "Clear your data never opened")
    selectClearCategories()
    assertIPadAccountOpen("account.clear-data", "opening Clear your data")
    try captureBoard("rd-ios-acc-58-ipad-danger")
  }

  func testIPadAccountScreen() throws {
    let identifier = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PUTIO_IPAD_ACCOUNT_ROW"], "no Account row to open")
    openIPadAccount()
    let row = scrollIPadAccount(toHit: identifier)
    row.tap()
    XCTAssertTrue(
      element("putio.list-detail.empty").disappears(within: 5), "\(identifier) never opened")
    assertIPadAccountOpen(identifier, "opening \(identifier)")
    try captureBoard("ipad-account-screen")
  }

  func testIPadTrash() throws {
    openIPadTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    assertTrashSize(10_400_000_000, "loading Trash")
    XCTAssertTrue(app.buttons["trash.menu"].exists, "Trash has no More button")
    XCTAssertTrue(tabButton("Account").isHittable, "Trash hid the top tabs")
    assertInTrashColumn(app.staticTexts["poster.jpg"], "the Trash list")
    let isDuoOpen = ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "duo-open"
    let title = app.navigationBars["Trash"].staticTexts["Trash"].firstMatch.frame
    let columnStart =
      isPortraitBoard ? 0 : 2 * app.navigationBars.staticTexts["Account"].firstMatch.frame.midX
    let columnEnd = isDuoOpen ? tabButton("Account").frame.minX : app.mainWindow.frame.maxX
    XCTAssertEqual(
      title.midX, (columnStart + columnEnd) / 2, accuracy: 8,
      "the Trash title \(title) is off the centre of \(columnStart)...\(columnEnd)")
    if !isPortraitBoard {
      let account = app.navigationBars.staticTexts["Account"].firstMatch.frame
      XCTAssertEqual(
        title.height, account.height, accuracy: 1,
        "the Trash title \(title) is not drawn at the Account title size \(account)")
    }
    let divider = element("putio.list-detail.divider").firstMatch.frame.maxX
    let detailEnd = isDuoOpen ? tabButton("Account").frame.minX : app.mainWindow.frame.maxX
    let trashColumn = divider + max(0, (detailEnd - divider - Self.trashColumnWidth) / 2)
    assertInkMargin(element("trash.header"), from: trashColumn, in: 17...20, "the Trash header")
    assertColumnIconMargin(
      app.cells.containing(.any, identifier: "trash.item.4302").firstMatch, from: trashColumn)
    if isDuoOpen {
      let bar = tabButton("Account").frame
      XCTAssertEqual(
        app.buttons["trash.menu"].frame.midX, bar.midX, accuracy: 2,
        "More is off the trailing bar")
      XCTAssertLessThanOrEqual(
        app.staticTexts["poster.jpg"].frame.maxX, bar.minX,
        "the Trash list runs under the trailing bars")
    }
    try captureBoard("rd-ios-trash-19-ipad")
  }

  func testIPadTrashSelection() throws {
    openIPadTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    selectTrashRows([4302, 4304])
    XCTAssertTrue(app.buttons["selection.close"].exists, "Select mode has no close button")
    XCTAssertFalse(app.buttons["trash.menu"].exists, "Select mode offers More")
    let summary = element("trash.selection.summary")
    XCTAssertTrue(summary.label.contains("7 items"), "the summary miscounts Trash")
    XCTAssertTrue(summary.label.contains("8.9 GB selected"), "the summary misses the size")
    XCTAssertTrue(tabButton("Account").isHittable, "Select mode hid the top tabs")
    if !isPortraitBoard {
      let row = element("account.trash")
      XCTAssertTrue(row.isHittable, "Select mode hid the Account list")
      XCTAssertTrue(row.isSelected, "Select mode closed the Trash row")
      XCTAssertGreaterThan(
        element("selection.action.restore").frame.minX, row.frame.maxX,
        "the selection bar left the detail column")
    }
    try captureBoard("rd-ios-trash-20-ipad-selection")
  }

  func testIPadTrashLongPress() throws {
    openIPadTrash("board")
    let row = element("trash.item.4302").firstMatch
    XCTAssertTrue(row.appears(within: 10), "Trash never loaded")
    row.press(forDuration: 1.0)
    let restore = trashMenuItem("Restore")
    XCTAssertTrue(restore.appears(within: 5), "the long-press menu has no Restore")
    XCTAssertTrue(trashMenuItem("Select").exists, "the menu has no Select")
    XCTAssertTrue(
      trashMenuItem("Delete permanently").exists, "the menu has no Delete permanently")
    assertInTrashColumn(restore, "the long-press menu")
    try captureBoard("ipad-trash-long-press")
  }

  func testIPadTrashMore() throws {
    openIPadTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    app.buttons["trash.menu"].tap()
    let empty = trashMenuItem("Empty trash")
    XCTAssertTrue(empty.appears(within: 5), "More opened no menu")
    XCTAssertTrue(trashMenuItem("Select").exists, "More has no Select")
    XCTAssertTrue(trashMenuItem("Restore all").exists, "More has no Restore all")
    assertInTrashColumn(empty, "the More menu")
    try captureBoard("ipad-trash-more")
  }

  func testIPadTrashDeleteConfirm() throws {
    openIPadTrash("board")
    let row = element("trash.item.4302").firstMatch
    XCTAssertTrue(row.appears(within: 10), "Trash never loaded")
    let alert = openIPadTrashDeleteAlert(row)
    assertCentred(alert, "Delete permanently?")
    try captureBoard("ipad-trash-delete-confirm")
  }

  func testIPadTrashEmptyConfirm() throws {
    openIPadTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    let alert = openIPadTrashEmptyAlert()
    assertCentred(alert, "Empty trash?")
    try captureBoard("ipad-trash-empty-confirm")
  }

  func testIPadTrashEmpty() throws {
    openIPadTrash("empty")
    XCTAssertTrue(
      app.staticTexts["Your trash is empty"].appears(within: 10), "Trash never read empty")
    XCTAssertFalse(app.buttons["trash.menu"].exists, "the empty Trash offers More")
    assertAccountTrashSize(0, "loading an empty Trash")
    try captureBoard("ipad-trash-empty")
  }

  func testIPadTrashSizeFollowsEveryMutation() throws {
    openIPadTrash("board")
    let glassOrchard = element("trash.item.4302").firstMatch
    XCTAssertTrue(glassOrchard.appears(within: 10), "Trash never loaded")
    assertTrashSize(10_400_000_000, "loading Trash")

    glassOrchard.press(forDuration: 1.0)
    let restore = trashMenuItem("Restore")
    XCTAssertTrue(restore.appears(within: 5), "the long-press menu has no Restore")
    restore.tap()
    let toast = app.staticTexts["Restore started"]
    XCTAssertTrue(toast.appears(within: 10), "no Restore started toast")
    assertInTrashColumn(toast, "the restore toast")
    assertTrashSize(1_700_000_000, "restoring a row")
    try captureBoard("ipad-trash-size-follows")

    let backup = element("trash.item.4305").firstMatch
    XCTAssertTrue(backup.appears(within: 5), "the restore removed another row")
    let alert = openIPadTrashDeleteAlert(backup)
    alert.buttons["confirm-alert.confirm"].tap()
    XCTAssertTrue(backup.disappears(within: 10), "the deleted row stayed")
    assertTrashSize(300_000_000, "deleting a row")

    openIPadTrashEmptyAlert().buttons["confirm-alert.confirm"].tap()
    XCTAssertTrue(
      app.staticTexts["Your trash is empty"].appears(within: 10), "Trash never read empty")
    if isPortraitBoard {
      app.navigationBars.buttons["BackButton"].firstMatch.tap()
      let row = element("account.trash")
      XCTAssertTrue(row.appears(within: 5), "Back never returned to Account")
      XCTAssertTrue(reads(row, "0 B", within: 5), "the Account Trash row kept a size")
    } else {
      assertAccountTrashSize(0, "emptying Trash")
    }
  }

  func testIPadTrashOffClosesDetail() throws {
    let startsInPortrait = isPortraitBoard
    app.launchArguments += [
      "--putio-harness-file-preferences", "--putio-harness-reset-file-preferences",
    ]
    openIPadTrash("board")
    XCTAssertTrue(app.staticTexts["poster.jpg"].appears(within: 10), "Trash never loaded")
    if startsInPortrait {
      rotate(.landscapeLeft)
      XCTAssertTrue(
        element("account.trash").becomesHittable(within: 5), "landscape hid the Account list")
      XCTAssertTrue(element("trash.header").appears(within: 5), "landscape closed Trash")
    }
    _ = scrollIPadAccount(toHit: "settings.trash")
    let trash = app.switches["settings.trash"]
    trash.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    let confirm = app.putioAlert("Turn off trash?").buttons["Turn off"].firstMatch
    XCTAssertTrue(confirm.appears(within: 5), "the trash alert never showed")
    confirm.tap()
    XCTAssertTrue(
      app.staticTexts["Couldn’t save this setting"].appears(within: 10),
      "the seeded first settings save did not fail")
    XCTAssertTrue(element("trash.header").exists, "a failed save closed Trash")
    trash.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    XCTAssertTrue(confirm.appears(within: 5), "the trash alert never showed again")
    confirm.tap()
    XCTAssertTrue(element("trash.header").disappears(within: 10), "Trash stayed open")
    XCTAssertTrue(
      element("putio.list-detail.empty").appears(within: 5), "the detail column is not empty")
    XCTAssertFalse(element("account.trash").exists, "the Trash row stayed in the list")
    if startsInPortrait {
      rotate(.portrait)
      XCTAssertTrue(
        element("settings.trash").appears(within: 5), "portrait left the Account list")
      XCTAssertFalse(app.navigationBars["Trash"].exists, "portrait reopened Trash")
      XCTAssertFalse(element("trash.header").exists, "portrait reopened Trash")
    }
    try captureBoard("ipad-trash-off")
  }

  private var isPortraitBoard: Bool {
    ProcessInfo.processInfo.environment["PUTIO_BOARD_ORIENTATION"] == "portrait"
  }

  private func openIPadTrash(_ mode: String) {
    app.launchArguments += ["--putio-harness-trash", mode]
    openIPadAccount()
    scrollIPadAccount(toHit: "account.trash").tap()
    XCTAssertTrue(app.navigationBars["Trash"].appears(within: 10), "Trash never opened")
    if isPortraitBoard {
      XCTAssertTrue(
        element("account.trash").becomesUnhittable(within: 5),
        "portrait kept the Account list beside Trash")
    } else {
      XCTAssertTrue(
        element("putio.list-detail.empty").disappears(within: 5), "Trash never filled the detail")
      assertIPadAccountOpen("account.trash", "opening Trash")
    }
  }

  private func openIPadTrashDeleteAlert(_ row: XCUIElement) -> XCUIElement {
    row.press(forDuration: 1.0)
    let delete = trashMenuItem("Delete permanently")
    XCTAssertTrue(delete.appears(within: 5), "the long-press menu has no Delete permanently")
    delete.tap()
    let alert = app.putioAlert("Delete permanently?")
    XCTAssertTrue(alert.appears(within: 5), "Delete permanently never asked")
    return alert
  }

  private func openIPadTrashEmptyAlert() -> XCUIElement {
    let menu = app.buttons["trash.menu"]
    let settled = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "enabled == true"), object: menu)
    XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed, "More stayed busy")
    menu.tap()
    let empty = trashMenuItem("Empty trash")
    XCTAssertTrue(empty.appears(within: 5), "More opened no menu")
    empty.tap()
    let alert = app.putioAlert("Empty trash?")
    XCTAssertTrue(alert.appears(within: 5), "Empty trash never asked")
    return alert
  }

  private func assertTrashSize(_ bytes: Int64, _ step: String) {
    let size = Self.trashSizeText(bytes)
    XCTAssertTrue(
      reads(element("trash.header"), size, within: 5),
      "the Trash header does not read \(size) after \(step)")
    assertAccountTrashSize(bytes, step)
  }

  private func assertAccountTrashSize(_ bytes: Int64, _ step: String) {
    guard !isPortraitBoard else { return }
    let size = Self.trashSizeText(bytes)
    XCTAssertTrue(
      reads(element("account.trash"), size, within: 5),
      "the Account Trash row does not read \(size) after \(step)")
  }

  private static func trashSizeText(_ bytes: Int64) -> String {
    bytes > 0 ? bytes.formatted(.byteCount(style: .file)) : "0 B"
  }

  private func reads(_ element: XCUIElement, _ text: String, within timeout: TimeInterval)
    -> Bool
  {
    let deadline = Date.now.addingTimeInterval(timeout)
    repeat {
      if element.exists, element.label.contains(text) || element.staticTexts[text].exists {
        return true
      }
      RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
    } while Date.now < deadline
    return false
  }

  private func assertInTrashColumn(_ element: XCUIElement, _ name: String) {
    guard !isPortraitBoard else { return }
    XCTAssertGreaterThan(
      element.frame.minX, self.element("account.trash").frame.maxX,
      "\(name) sits over the Account list")
  }

  private func assertCentred(_ alert: XCUIElement, _ title: String) {
    XCTAssertEqual(
      alert.frame.midX, app.mainWindow.frame.midX, accuracy: 2, "\(title) is not centred")
  }

  private func openIPadAccount() {
    orient(.landscapeLeft)
    app.launch()
    reachFilesRoot()
    app.openTab("Account")
    XCTAssertTrue(element("account.profile").appears(within: 10), "Account never opened")
    XCTAssertTrue(
      element("settings.default-sort").appears(within: 15), "account settings never loaded")
  }

  private func scrollIPadAccount(toHit identifier: String) -> XCUIElement {
    let target = element(identifier)
    var steps = 0
    while !(target.exists && target.isHittable), steps < 12 {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.8))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.45))
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
      steps += 1
    }
    XCTAssertTrue(target.isHittable, "\(identifier) never scrolled into the list column")
    XCTAssertTrue(holdsFrame(target, within: 5), "the Account list never stopped scrolling")
    return target
  }

  private func assertIPadAccountOpen(_ identifier: String, _ step: String) {
    let row = element(identifier)
    XCTAssertTrue(row.appears(within: 5), "the Account list is hidden after \(step)")
    XCTAssertTrue(row.becomesHittable(within: 5), "the open row is off screen after \(step)")
    XCTAssertTrue(row.isSelected, "the open row is not selected after \(step)")
    XCTAssertTrue(holdsFrame(row, within: 5), "the open row never settled after \(step)")
    let closedRow = Self.iPadAccountRows.lazy.filter { $0 != identifier }.map { self.element($0) }
      .first {
        $0.exists && $0.isHittable && self.isClearOfListEdges($0)
      }
    if let closedRow {
      XCTAssertGreaterThan(
        Self.fillLuminance(of: row), Self.fillLuminance(of: closedRow) + Self.openRowFillGain,
        "the open row has no lighter fill than \(closedRow.identifier) after \(step)")
    } else {
      XCTFail("no closed Account row is in view to compare with after \(step)")
    }
    let window = app.mainWindow.frame
    XCTAssertLessThan(
      row.frame.maxX, window.midX, "the Account list is not the left column after \(step)")
  }

  private static let openRowFillGain = 0.02

  private static let iPadAccountRows = [
    "account.public-links", "account.trash", "playback-settings.method",
    "playback-settings.route", "account.downloads", "account.privacy",
    "security.apps", "security.link-device", "account.two-factor", "account.about",
    "account.licenses", "account.clear-data", "account.destroy-account",
  ]

  private func isClearOfListEdges(_ row: XCUIElement) -> Bool {
    let window = app.mainWindow.frame
    return row.frame.minY > window.minY + window.height * 0.25
      && row.frame.maxY < window.maxY - window.height * 0.08
  }

  private static func fillLuminance(of row: XCUIElement) -> Double {
    guard let image = row.screenshot().image.cgImage else { return 0 }
    return averageLuminance(
      of: image, in: CGRect(x: image.width - 8, y: image.height / 5, width: 6, height: 6)) ?? 0
  }

  private func screenLuminance(at point: CGPoint) -> Double {
    let window = app.mainWindow.frame
    let screen = Self.oriented(Self.screenshot(showing: window.size), toMatch: window.size)
    guard let image = screen.cgImage else { return 1 }
    let scale = CGFloat(image.width) / window.width
    let center = CGPoint(x: (point.x - window.minX) * scale, y: (point.y - window.minY) * scale)
    return Self.averageLuminance(
      of: image, in: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)) ?? 1
  }

  private static func averageLuminance(of image: CGImage, in patch: CGRect) -> Double? {
    guard let corner = image.cropping(to: patch) else { return nil }
    let side = 6
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(corner, in: CGRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    guard drawn else { return nil }
    var total = 0.0
    for offset in stride(from: 0, to: pixels.count, by: 4) {
      total +=
        0.2126 * Double(pixels[offset]) + 0.7152 * Double(pixels[offset + 1]) + 0.0722
        * Double(pixels[offset + 2])
    }
    return total / Double(side * side) / 255
  }

  private func openPublicLinks(_ mode: String) {
    app.launchArguments += ["--putio-harness-public-links", mode]
    openAccount()
    let row = element("account.public-links")
    XCTAssertTrue(row.appears(within: 5), "Account has no Exclusive links row")
    row.tap()
    XCTAssertTrue(
      app.navigationBars["Exclusive links"].appears(within: 5), "Exclusive links never opened")
  }

  private func publicLinkAction(_ title: String) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
  }

  func testAccountApps() throws {
    openLoggedInApps()
    try captureBoard("rd-ios-acc-13-apps")
  }

  func testAccountAppsSwipe() throws {
    openLoggedInApps()
    let tv = element("security.app.42")
    tv.swipeLeft()
    XCTAssertTrue(
      app.buttons["security.app.revoke.42"].appears(within: 5), "the swipe showed no Revoke")
    try captureBoard("rd-ios-acc-40-apps-swipe")
  }

  func testAccountAppsRevokeFailed() throws {
    openLoggedInApps()
    element("security.app.42").swipeLeft()
    let revoke = app.buttons["security.app.revoke.42"]
    XCTAssertTrue(revoke.appears(within: 5), "the swipe showed no Revoke")
    revoke.tap()
    XCTAssertTrue(
      app.staticTexts["Check your connection and try again."].appears(within: 10),
      "the revoke never failed")
    XCTAssertTrue(revoke.disappears(within: 5), "the swipe stayed open")
    try captureBoard("rd-ios-acc-41-apps-revoke-failed")
  }

  func testAccountAppsSignOutOthers() throws {
    openLoggedInApps()
    let row = app.revealed("security.apps.sign-out-others")
    XCTAssertTrue(row.becomesHittable(within: 10), "the sign-out row is missing")
    row.tap()
    XCTAssertTrue(
      app.putioAlert("Sign out of all other apps?").appears(within: 5), "the alert never showed")
    try captureBoard("rd-ios-acc-13b-apps-confirm")
  }

  func testAccountLinkDevice() throws {
    let code = openLinkDevice()
    dismissKeyboard()
    XCTAssertEqual(code.value as? String, "X7K2QM")
    showSettledTabBar()
    try captureBoard("rd-ios-acc-49-link-device")
  }

  func testAccountLinkDeviceLinking() throws {
    app.launchArguments += ["--putio-harness-link-device", "hold"]
    let code = openLinkDevice()
    app.buttons["security.link-submit"].tap()
    XCTAssertTrue(code.wait(for: \.isEnabled, toEqual: false, timeout: 5), "linking never started")
    XCTAssertTrue(app.keyboards.firstMatch.disappears(within: 5), "the keyboard stayed up")
    showSettledTabBar()
    try captureBoard("rd-ios-acc-50-link-device-linking")
  }

  func testAccountLinkDeviceFailed() throws {
    let code = openLinkDevice()
    app.buttons["security.link-submit"].tap()
    XCTAssertTrue(element("security.link-failure").appears(within: 10), "the link never failed")
    XCTAssertTrue(app.keyboards.firstMatch.disappears(within: 5), "the keyboard stayed up")
    XCTAssertEqual(code.value as? String, "X7K2QM", "the rejected code was cleared")
    showSettledTabBar()
    try captureBoard("rd-ios-acc-51-link-device-failed")
  }

  func testAccountLinkDeviceLinked() throws {
    app.launchArguments += ["--putio-harness-link-device", "accept"]
    _ = openLinkDevice()
    dismissKeyboard()
    showSettledTabBar()
    app.buttons["security.link-submit"].tap()
    XCTAssertTrue(app.putioAlert("Connected").appears(within: 10), "the link never connected")
    try captureBoard("rd-ios-acc-52-link-device-linked")
  }

  func testAccountClearData() throws {
    openClearData()
    selectClearCategories()
    showClearDataTabBar()
    try captureBoard("rd-ios-acc-15-clear")
  }

  func testAccountClearDataConfirm() throws {
    openClearData()
    selectClearCategories()
    showClearDataTabBar()
    tapClear()
    XCTAssertTrue(
      app.putioAlert("Clear the selected data?").appears(within: 5), "the confirm never showed")
    try captureBoard("rd-ios-acc-16-clear-confirm")
  }

  func testAccountClearDataNone() throws {
    openClearData()
    XCTAssertFalse(app.buttons["danger.clear"].isEnabled, "Clear was enabled with no selection")
    showClearDataTabBar()
    try captureBoard("rd-ios-acc-53-clear-none")
  }

  func testAccountClearDataProgress() throws {
    app.launchArguments += ["--putio-harness-clear-data", "hold"]
    confirmClearData()
    XCTAssertTrue(
      app.buttons["danger.clear.files"].wait(for: \.isEnabled, toEqual: false, timeout: 5),
      "clearing never started")
    showClearDataTabBar()
    try captureBoard("rd-ios-acc-54-clear-progress")
  }

  func testAccountClearDataDone() throws {
    app.launchArguments += ["--putio-harness-clear-data", "accept"]
    confirmClearData()
    XCTAssertTrue(element("danger.clear-success").appears(within: 10), "clearing never finished")
    showClearDataTabBar()
    try captureBoard("rd-ios-acc-55-clear-done")
  }

  func testAccountClearDataFailed() throws {
    confirmClearData()
    XCTAssertTrue(element("danger.clear-failure").appears(within: 10), "clearing never failed")
    showClearDataTabBar()
    try captureBoard("rd-ios-acc-56-clear-failed")
  }

  private func openClearData() {
    app.launchArguments.append("--putio-harness-account-security")
    openAccount()
    let row = app.revealed("account.clear-data", maximumSwipes: 8)
    app.bringIntoView(row)
    XCTAssertTrue(row.becomesHittable(within: 10), "Account has no Clear your data row")
    row.tap()
    XCTAssertTrue(
      app.navigationBars["Clear your data"].appears(within: 5), "Clear your data never opened")
    XCTAssertTrue(app.buttons["danger.clear.files"].appears(within: 5), "the checklist is missing")
  }

  private func selectClearCategories() {
    for category in ["files", "history", "trash"] {
      let row = app.buttons["danger.clear.\(category)"]
      app.bringIntoView(row)
      row.tap()
      XCTAssertTrue(row.isSelected, "\(category) was not checked")
    }
  }

  private func showClearDataTabBar() {
    let downloads = tabButton("Downloads")
    var swipes = 0
    while !downloads.isHittable, swipes < 4 {
      if swipes.isMultiple(of: 2) {
        app.swipeDown()
      } else {
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        bottom.press(
          forDuration: 0.05, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 0)
        top.press(
          forDuration: 0.05, thenDragTo: bottom, withVelocity: .slow, thenHoldForDuration: 0.3)
      }
      swipes += 1
    }
    XCTAssertTrue(downloads.becomesHittable(within: 5), "the tab bar stayed minimized")
    XCTAssertTrue(holdsFrame(downloads, within: 5), "the tab bar never settled")
  }

  private func tapClear() {
    let clear = app.buttons["danger.clear"]
    app.bringIntoView(clear)
    clear.tap()
  }

  private func confirmClearData() {
    openClearData()
    selectClearCategories()
    tapClear()
    XCTAssertTrue(
      app.putioAlert("Clear the selected data?").appears(within: 5), "the confirm never showed")
    app.buttons["confirm-alert.confirm"].firstMatch.tap()
  }

  private func dismissKeyboard() {
    app.swipeDown()
    XCTAssertTrue(app.keyboards.firstMatch.disappears(within: 5), "the keyboard stayed up")
  }

  private func openLinkDevice() -> XCUIElement {
    app.launchArguments.append("--putio-harness-account-security")
    openAccount()
    let row = app.revealed("security.link-device")
    app.bringIntoView(row)
    XCTAssertTrue(row.becomesHittable(within: 10), "Account has no Link a device row")
    row.tap()
    XCTAssertTrue(
      app.navigationBars["Link a device"].appears(within: 5), "Link a device never opened")
    let code = app.textFields["security.link-code"]
    XCTAssertTrue(code.becomesHittable(within: 5), "the code field is missing")
    code.tap()
    code.typeText("x7k2qm")
    return code
  }

  private func openLoggedInApps() {
    app.launchArguments.append("--putio-harness-account-security")
    openAccountSettings()
    let apps = app.revealed("security.apps")
    XCTAssertTrue(apps.appears(within: 5))
    apps.tap()
    XCTAssertTrue(
      app.navigationBars["Logged-in apps"].appears(within: 5), "Logged-in apps never opened")
    XCTAssertTrue(element("security.app.44").appears(within: 10), "the apps never loaded")
    XCTAssertTrue(
      app.staticTexts["Used on Oct 30, 2026"].appears(within: 5), "the dates never loaded")
    app.showTabBar()
    let downloads = tabButton("Downloads")
    XCTAssertTrue(downloads.becomesHittable(within: 5), "the tab bar stayed minimized")
    XCTAssertTrue(holdsFrame(downloads, within: 5), "the tab bar never settled")
  }

  private func openProxy() {
    openAccountSettings()
    let proxy = app.revealed("playback-settings.route")
    XCTAssertTrue(proxy.appears(within: 5))
    proxy.tap()
    XCTAssertTrue(
      app.navigationBars["Choose your proxy"].appears(within: 5), "the proxy screen never opened")
  }

  private func proxyChoice(_ title: String) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
  }

  private func openAccountSettings() {
    openAccount()
    XCTAssertTrue(
      element("settings.default-sort").appears(within: 15), "account settings never loaded")
  }

  func testGalleryPage() throws {
    let environment = ProcessInfo.processInfo.environment
    let board = try XCTUnwrap(environment["PUTIO_BOARD_ID"])
    let page = try XCTUnwrap(environment["PUTIO_GALLERY_PAGE"])
    orient(.portrait)
    app.launchArguments = [
      "--putio-harness-scenario", "gallery", "--putio-harness-gallery-page", page,
    ]
    app.launch()
    XCTAssertTrue(app.staticTexts.firstMatch.appears(within: 15), "gallery page never rendered")
    try captureBoard(board)
  }

  private func launchAnalyticsPrompt() {
    app.launchArguments += [
      "--putio-harness-analytics-prompt", "--putio-harness-file-preferences",
      "--putio-harness-reset-file-preferences",
    ]
    app.launch()
    let prompt = element("analytics-prompt")
    let signIn = element("auth.sign-in")
    let deadline = Date.now.addingTimeInterval(15)
    while !prompt.exists, !signIn.exists, Date.now < deadline {
      _ = prompt.appears(within: 0.5)
    }
    if signIn.exists { signIn.tap() }
    XCTAssertTrue(prompt.appears(within: 15), "the analytics prompt never appeared")
    XCTAssertTrue(
      app.buttons["analytics-prompt.allow"].appears(within: 5), "the prompt has no Allow")
  }

  private var signInButton: XCUIElement { element("auth.sign-in").firstMatch }

  private func launchSignedOut(welcomeFrame: Int?, extra: [String] = []) {
    let isPad = ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad"
    orient(isPad ? .landscapeLeft : .portrait)
    app.launchArguments += ["--putio-harness-signed-out-at-launch"] + extra
    if let welcomeFrame {
      app.launchArguments += ["--putio-harness-welcome-frame", String(welcomeFrame)]
    }
    app.launch()
  }

  private func launchSavedCredential(extra: [String]) {
    let isPad = ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "ipad"
    orient(isPad ? .landscapeLeft : .portrait)
    app.launchArguments += ["--putio-harness-saved-credential-at-launch"] + extra
    app.launch()
  }

  private static let listDetailFileName = "Low Tide – Episode 1.mkv"

  private func launchListDetailGallery() {
    app.launchArguments = [
      "--putio-harness-scenario", "gallery", "--putio-harness-gallery-page", "split",
    ]
    app.launch()
    XCTAssertTrue(listDetailRow(0).appears(within: 15), "the list and detail page never rendered")
  }

  private func listDetailRow(_ index: Int) -> XCUIElement {
    element("gallery.split.row.\(index)").firstMatch
  }

  private func assertListDetailOpen(_ row: XCUIElement, _ step: String) {
    let title = element("gallery.split.detail-title").firstMatch
    XCTAssertTrue(title.appears(within: 5), "no detail after \(step)")
    XCTAssertEqual(title.label, Self.listDetailFileName, "the detail changed after \(step)")
    XCTAssertTrue(row.appears(within: 5), "the list column is hidden after \(step)")
    XCTAssertTrue(row.isSelected, "the open row lost its selection after \(step)")
    XCTAssertFalse(app.staticTexts["No file selected"].exists, "the detail emptied after \(step)")
  }

  private func orientForBoardDevice() {
    let environment = ProcessInfo.processInfo.environment
    switch environment["PUTIO_BOARD_ORIENTATION"] {
    case "portrait": orient(.portrait)
    case "landscape": orient(.landscapeLeft)
    default: orient(environment["PUTIO_BOARD_DEVICE"] == "ipad" ? .landscapeLeft : .portrait)
    }
  }

  private func downloadHarnessTrack() {
    openItemMenu("files.item.408")
    app.buttons["Download"].firstMatch.tap()
    tabButton("Downloads").tap()
    let item = element("downloads.item.408")
    XCTAssertTrue(item.appears(within: 10), "the harness track never queued")
    let completed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", "completed"), object: item)
    XCTAssertEqual(
      XCTWaiter.wait(for: [completed], timeout: 60), .completed,
      "the harness track never finished downloading")
  }

  private func openSignOut() {
    let account = tabButton("Account")
    if !account.appears(within: 3) { sidebarToggle().tap() }
    XCTAssertTrue(account.appears(within: 5), "the Account tab is missing")
    account.tap()
    let signOut = app.descendants(matching: .any)["auth.sign-out"]
    let list = app.collectionViews.firstMatch
    var swipes = 0
    while !signOut.appears(within: 3), swipes < 6 {
      if list.exists { list.swipeUp() } else { app.swipeUp() }
      swipes += 1
    }
    XCTAssertTrue(signOut.appears(within: 5), "Account has no Sign out")
    app.bringIntoView(signOut)
    XCTAssertTrue(signOut.becomesHittable(within: 5), "Sign out never became tappable")
    signOut.tap()
  }

  private func openSignOutBesidePrivacy() {
    app.openTab("Account")
    XCTAssertTrue(
      element("settings.default-sort").appears(within: 15), "account settings never loaded")
    scrollIPadAccount(toHit: "account.privacy").tap()
    XCTAssertTrue(
      app.switches["privacy.diagnostics"].appears(within: 5), "Privacy controls never opened")
    assertIPadAccountOpen("account.privacy", "opening Privacy controls")
    scrollIPadAccount(toHit: "auth.sign-out").tap()
  }

  private func openAccount() {
    orient(.portrait)
    app.launch()
    reachFilesRoot()
    app.openTab("Account")
    XCTAssertTrue(element("account.profile").appears(within: 10), "Account never opened")
    XCTAssertTrue(element("account.storage-used").exists, "Account has no storage row")
  }

  private func scrollAccount(untilNearTop identifier: String) {
    let target = element(identifier)
    let window = app.mainWindow.frame
    let ceiling = window.minY + window.height * 0.24
    var steps = 0
    while !(target.exists && target.frame.minY < ceiling), steps < 60 {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52))
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
      steps += 1
    }
    XCTAssertTrue(target.exists, "\(identifier) never scrolled into view")
    XCTAssertLessThan(target.frame.minY, ceiling, "\(identifier) did not reach the top")
    XCTAssertTrue(target.appears(within: 5))
  }

  private func reachFilesRoot() {
    let root = element("files.screen.0")
    let folderScreens = [
      "files.screen.410", "files.screen.440", "files.screen.470", "files.screen.496",
    ].map(element)
    let signIn = element("auth.sign-in")
    let deadline = Date.now.addingTimeInterval(15)
    while !root.exists, !signIn.exists, !folderScreens.contains(where: \.exists),
      Date.now < deadline
    {
      _ = root.appears(within: 0.5)
    }
    if signIn.exists { signIn.tap() }
    for _ in folderScreens where !root.isHittable && folderScreens.contains(where: \.exists) {
      navigationBack().tap()
      _ = root.appears(within: 2)
    }
    XCTAssertTrue(root.appears(within: 15), "seeded session never reached Files")
  }

  private func navigationBack() -> XCUIElement {
    let backs = app.descendants(matching: .any).matching(identifier: "BackButton")
    let hittable = backs.allElementsBoundByIndex.last(where: \.isHittable)
    return hittable ?? app.navigationBars.buttons.firstMatch
  }

  private func tabButton(_ label: String) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  private func holdsFrame(_ element: XCUIElement, within timeout: TimeInterval) -> Bool {
    let deadline = Date.now.addingTimeInterval(timeout)
    var previous = element.frame
    while Date.now < deadline {
      RunLoop.current.run(until: Date.now.addingTimeInterval(0.3))
      let current = element.frame
      if current == previous { return true }
      previous = current
    }
    return false
  }

  private func openSidebar() {
    let toggle = sidebarToggle()
    XCTAssertTrue(toggle.appears(within: 5), "the top tabs have no sidebar button")
    toggle.tap()
    XCTAssertTrue(element("shell.storage").appears(within: 5), "the sidebar has no storage meter")
  }

  private func sidebarPin(_ id: Int) -> XCUIElement {
    element("shell.pinned.item.\(id)")
  }

  private func sidebarPins() -> [XCUIElement] {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", "shell.pinned.item."))
      .allElementsBoundByIndex
  }

  private func assertSidebarPins(
    _ ids: [Int], file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(
      labeled("Pinned").appears(within: 10), "the sidebar has no Pinned section",
      file: file, line: line)
    let rows = ids.map(sidebarPin)
    for (id, row) in zip(ids, rows) {
      XCTAssertTrue(row.appears(within: 10), "sidebar pin \(id) is missing", file: file, line: line)
    }
    let tops = rows.map(\.frame.minY)
    XCTAssertEqual(tops, tops.sorted(), "sidebar pins are out of order", file: file, line: line)
    XCTAssertEqual(
      Set(sidebarPins().map(\.identifier)).count, ids.count, "the sidebar lists other pins",
      file: file, line: line)
  }

  private func sidebarToggle() -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "sidebar")).firstMatch
  }

  private func openRoot() {
    let root = element("files.screen.0")
    let signIn = element("auth.sign-in")
    let back = app.buttons["BackButton"].firstMatch
    var settledSince: Date?
    let deadline = Date.now.addingTimeInterval(30)
    while Date.now < deadline {
      if signIn.exists {
        signIn.tap()
      } else if back.exists {
        back.tap()
      } else if root.exists {
        if Date.now.timeIntervalSince(settledSince ?? .now) >= 2 { break }
        settledSince = settledSince ?? .now
      } else {
        settledSince = nil
      }
      _ = root.appears(within: 0.5)
    }
    XCTAssertTrue(root.exists && !back.exists, "seeded session never reached Files")
  }

  private func labeled(_ label: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  private func openHarnessFolder() {
    let root = element("files.screen.0")
    let folderScreen = element("files.screen.410")
    let signIn = element("auth.sign-in")
    let otherFolders = ["files.screen.440", "files.screen.470", "files.screen.496"].map(element)
    let deadline = Date.now.addingTimeInterval(15)
    while !root.exists, !folderScreen.exists, !signIn.exists,
      !otherFolders.contains(where: \.exists), Date.now < deadline
    {
      _ = root.appears(within: 0.5)
    }
    if signIn.exists { signIn.tap() }
    if !folderScreen.exists {
      reachFilesRoot()
      let folder = element("files.item.410")
      XCTAssertTrue(folder.appears(within: 10), "seeded folder row never appeared")
      folder.tap()
    }
    XCTAssertTrue(folderScreen.appears(within: 10), "folder did not open")
  }

  private var filesOfflineState: XCUIElement {
    app.descendants(matching: .any).matching(
      NSPredicate(
        format: "label == %@ OR identifier == %@", "put.io is out of reach",
        "files.offline-banner")
    ).firstMatch
  }

  private func captureFolderFailure(
    fault: String, title: String = "Couldn’t load this", reason: String, retries: Bool = true,
    board: String
  ) throws {
    orientForBoardDevice()
    app.launchArguments += ["--putio-harness-folder-fault", "\(fault),\(fault),\(fault)@440"]
    app.launch()
    openRoot()
    openHarnessFolder()
    let season = element("files.item.440")
    XCTAssertTrue(season.appears(within: 10), "seeded season folder never appeared")
    season.tap()
    XCTAssertTrue(app.staticTexts[title].appears(within: 10), "the folder never failed")
    XCTAssertTrue(app.staticTexts[reason].exists, "the failure names the wrong reason")
    XCTAssertEqual(
      element("files.retry.440").exists, retries, "the failure's Try again is wrong")
    try captureBoard(board)
  }

  private func openSeasonFolder() {
    if !element("files.screen.440").appears(within: 5) {
      if !element("files.screen.410").exists { openHarnessFolder() }
      let folder = element("files.item.440")
      XCTAssertTrue(folder.appears(within: 10), "seeded season folder never appeared")
      folder.tap()
    }
    XCTAssertTrue(element("files.header.440").appears(within: 10), "season folder has no header")
  }

  private func openItemMenu(_ identifier: String) {
    let row = element(identifier)
    XCTAssertTrue(row.appears(within: 10), "\(identifier) never appeared")
    row.press(forDuration: 1)
    XCTAssertTrue(app.buttons["Rename"].appears(within: 5), "the item menu never opened")
  }

  private func openMoveSheet(for identifier: String) {
    openItemMenu(identifier)
    app.buttons["Move"].firstMatch.tap()
    XCTAssertTrue(element("files.move-screen.0").appears(within: 5), "Move never opened")
    XCTAssertTrue(element("files.move-folder.410").appears(within: 10), "Files lists no folders")
  }

  private func openMoveLevel(_ id: Int) {
    let row = element("files.move-folder.\(id)")
    XCTAssertTrue(row.appears(within: 10), "move folder \(id) never appeared")
    row.tap()
    XCTAssertTrue(element("files.move-screen.\(id)").appears(within: 5), "level \(id) never opened")
  }

  private static let subtitleName = "Low Tide – Episode 1.en.srt"

  private func openMoreMenu() {
    tapFolderMore()
    XCTAssertTrue(
      app.buttons["New folder"].appears(within: 5), "More never listed New folder")
  }

  private func tapFolderMore() {
    app.tapToolbarItem("files.menu", title: "More")
  }

  private func select(_ identifiers: [String]) {
    tapFolderMore()
    let start = app.buttons["Select"].firstMatch
    XCTAssertTrue(start.appears(within: 5), "More has no Select")
    start.tap()
    XCTAssertTrue(app.selectionActions.appears(within: 5), "the selection bar never appeared")
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertTrue(app.tabBarHides(), "selection kept the tab bar")
    }
    for identifier in identifiers {
      let row = element(identifier)
      XCTAssertTrue(row.appears(within: 5), "\(identifier) never appeared")
      row.tap()
      XCTAssertEqual(row.value as? String, "Selected", "\(identifier) did not select")
    }
    XCTAssertTrue(
      app.staticTexts["\(identifiers.count) selected"].exists, "the header miscounts the selection")
  }

  private func assertSelectionBar(_ actions: [String]) {
    let shown = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "selection.action.")
    ).allElementsBoundByIndex.map(\.identifier)
    XCTAssertEqual(shown, actions.map { "selection.action.\($0)" })
  }

  private func openRename() -> XCUIElement {
    openItemMenu("files.item.445")
    app.buttons["Rename"].firstMatch.tap()
    let alert = app.putioAlert("Rename")
    XCTAssertTrue(alert.appears(within: 5), "Rename never opened")
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 5), "the name field never took focus")
    return alert
  }

  private func captureBoard(_ defaultBoard: String) throws {
    let board = ProcessInfo.processInfo.environment["PUTIO_BOARD_ID"] ?? defaultBoard
    try requireBoardDevicePosture()
    let window = app.mainWindow.frame
    let screen = Self.screenshot(showing: window.size)
    let capture = Self.oriented(screen, toMatch: window.size)
    assertSplitDividerTop(board: board, window: window)
    let image = XCTAttachment(image: capture)
    image.name = board
    image.lifetime = .keepAlways
    add(image)

    let layout = try JSONSerialization.data(
      withJSONObject: [
        "width": Double(window.width),
        "height": Double(window.height),
        "scale": Double(capture.scale),
      ],
      options: [.sortedKeys])
    let data = XCTAttachment(data: layout, uniformTypeIdentifier: "public.json")
    data.name = "\(board)-layout"
    data.lifetime = .keepAlways
    add(data)
    if ProcessInfo.processInfo.environment["PUTIO_BOARD_TEXT_AUDIT"] == "1" {
      let auditedApp: XCUIApplication = app
      var unlabeledSignOutClips = 0
      var unlabeledDialogClips = 0
      let pinnedSheets = app.descendants(matching: .any)
        .matching(identifier: "harness.content-height-sheet").allElementsBoundByIndex
        .map(\.frame)
      try auditedApp.performAccessibilityAudit(for: .textClipped) { issue in
        if Self.isAcceptedXXLargeClip(issue, board: board, app: auditedApp) {
          if issue.element != nil { return true }
          unlabeledSignOutClips += 1
          return unlabeledSignOutClips == 1
        }
        guard let element = issue.element else {
          guard Self.fullWidthDialogClipBoards.contains(board),
            Self.isInFullWidthSystemDialog(issue, app: auditedApp)
          else { return false }
          unlabeledDialogClips += 1
          return unlabeledDialogClips == 1
        }
        if Self.isAboveTextSizeCap(issue),
          pinnedSheets.contains(where: {
            $0.contains(CGPoint(x: element.frame.midX, y: element.frame.midY))
          })
        {
          return true
        }
        if element.elementType == .searchField { return true }
        return
          (Self.isMiddleTruncatedFileName(element.label) || Self.containsEmoji(element.label))
          && element.frame.height >= Self.minimumXXLargeLineHeight
      }
    }
  }

  private func assertSplitDividerTop(board: String, window: CGRect) {
    guard let expected = Self.splitDividerTops[board] else { return }
    let divider = element("putio.list-detail.divider").firstMatch
    guard divider.exists else { return XCTFail("\(board) draws no split divider") }
    let top = divider.frame.minY - window.minY
    XCTAssertEqual(
      top, expected, accuracy: 1,
      "\(board) split divider starts at \(top) pt, the board starts it at \(expected) pt")
  }

  private static let splitDividerTops: [String: CGFloat] = [
    "rd-ios-15-duo-open": 14, "rd-ios-16-duo-nothing": 14, "rd-ios-duo-05-open-files": 14,
    "rd-ios-acc-62-duo-open": 14, "rd-ios-dl-26-duo-open": 14, "rd-ios-trash-24-duo-open": 14,
    "rd-ios-12-ipad-split": 96, "rd-ios-24-ipad-selection": 96, "rd-ios-trash-19-ipad": 96,
    "rd-ios-ses-24-ipad-sign-out": 96,
  ]

  private static func isAcceptedXXLargeClip(
    _ issue: XCUIAccessibilityAuditIssue, board: String, app: XCUIApplication
  ) -> Bool {
    guard board == "rd-ios-ses-24-ipad-sign-out" else { return false }
    let removeLabel = "Sign out and remove downloads"
    guard let element = issue.element else {
      let remove = app.buttons["auth.sign-out-remove-downloads"].firstMatch
      return issue.detailedDescription.contains("UILabel") && remove.exists
        && remove.label == removeLabel
        && remove.frame.width < app.mainWindow.frame.width - fullWidthDialogMargins
    }
    return element.label == removeLabel
  }

  private static func isAboveTextSizeCap(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
    issue.detailedDescription.contains("at larger Dynamic Type sizes")
  }

  private static let fullWidthDialogClipBoards: Set<String> = ["rd-ios-ses-08-sign-out"]

  private static func isInFullWidthSystemDialog(
    _ issue: XCUIAccessibilityAuditIssue, app: XCUIApplication
  ) -> Bool {
    guard issue.detailedDescription.contains("UILabel") else { return false }
    let dialog = [app.sheets.firstMatch, app.alerts.firstMatch].first { $0.exists }
    guard let dialog else { return false }
    return dialog.frame.width >= app.mainWindow.frame.width - fullWidthDialogMargins
  }

  private func requireBoardDevicePosture() throws {
    let device = ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"]
    guard device == "duo-folded" || device == "duo-open" else { return }
    let window = app.mainWindow
    XCTAssertTrue(window.appears(within: 10), "app window never appeared")
    if device == "duo-folded" {
      XCTAssertLessThan(
        window.frame.width, Self.regularWidthThreshold,
        "folded iPhone Duo window is \(window.frame.width) pt wide")
      return
    }
    XCTAssertEqual(
      window.frame.size, Self.openDuoSize,
      "open iPhone Duo window is \(window.frame.size) pt, not the book posture")
    XCTAssertEqual(
      window.horizontalSizeClass, .regular,
      "open iPhone Duo window is \(window.frame.size) pt with compact width")
    XCTAssertEqual(
      window.verticalSizeClass, .regular,
      "open iPhone Duo window is \(window.frame.size) pt with compact height")
  }

  private static let regularWidthThreshold: CGFloat = 600
  private static let foldedDuoSize = CGSize(width: 466, height: 678)
  private static let openDuoSize = CGSize(width: 951, height: 669)

  private func orient(_ orientation: UIDeviceOrientation) {
    let environment = ProcessInfo.processInfo.environment
    guard environment["PUTIO_BOARD_DEVICE"] != "duo-open" else { return }
    switch environment["PUTIO_BOARD_ORIENTATION"] {
    case "portrait": XCUIDevice.shared.orientation = .portrait
    case "landscape": XCUIDevice.shared.orientation = .landscapeLeft
    default: XCUIDevice.shared.orientation = orientation
    }
  }

  private func letPlayerFollowPortraitPosture() {
    guard ProcessInfo.processInfo.environment["PUTIO_BOARD_ORIENTATION"] == "portrait" else {
      return
    }
    app.launchArguments.append("--putio-harness-rotate-off")
  }

  private func rotate(_ orientation: UIDeviceOrientation) {
    guard ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] != "duo-open" else {
      XCTFail("this board rotates the device, and the open iPhone Duo is never rotated")
      return
    }
    XCUIDevice.shared.orientation = orientation
  }

  private static func screenshot(showing size: CGSize) -> UIImage {
    let main = XCUIScreen.main.screenshot().image
    guard !fits(main.size, size) else { return main }
    return XCUIScreen.screens.lazy.map { $0.screenshot().image }.first { fits($0.size, size) }
      ?? main
  }

  private static func fits(_ image: CGSize, _ window: CGSize) -> Bool {
    let sides = { (size: CGSize) in [size.width, size.height].sorted() }
    return zip(sides(image), sides(window)).allSatisfy { abs($0 - $1) < 1 }
  }

  private static func oriented(_ screen: UIImage, toMatch size: CGSize) -> UIImage {
    let upright = UIGraphicsImageRenderer(size: screen.size, format: rendererFormat(screen)).image {
      _ in screen.draw(in: CGRect(origin: .zero, size: screen.size))
    }
    return rotated(upright, toMatch: size)
  }

  private static func rendererFormat(_ image: UIImage) -> UIGraphicsImageRendererFormat {
    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    return format
  }

  private static func rotated(_ image: UIImage, toMatch size: CGSize) -> UIImage {
    let landscapeImage = image.size.width > image.size.height
    guard landscapeImage != (size.width > size.height) else { return image }
    let clockwise =
      XCUIDevice.shared.orientation == .landscapeRight
      || ProcessInfo.processInfo.environment["PUTIO_BOARD_DEVICE"] == "duo-open"
    let rotated = CGSize(width: image.size.height, height: image.size.width)
    return UIGraphicsImageRenderer(size: rotated, format: rendererFormat(image)).image {
      context in
      let cg = context.cgContext
      cg.translateBy(x: rotated.width / 2, y: rotated.height / 2)
      cg.rotate(by: clockwise ? .pi / 2 : -.pi / 2)
      image.draw(
        in: CGRect(
          x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width,
          height: image.size.height))
    }
  }

  private static let minimumXXLargeLineHeight: CGFloat = 24
  private static let fullWidthDialogMargins: CGFloat = 40

  private static func containsEmoji(_ label: String?) -> Bool {
    label?.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }
      ?? false
  }

  private static func isMiddleTruncatedFileName(_ label: String?) -> Bool {
    guard let label, let dot = label.lastIndex(of: "."), dot != label.startIndex else {
      return false
    }
    let fileExtension = label[label.index(after: dot)...]
    return (1...5).contains(fileExtension.count)
      && fileExtension.allSatisfy { $0.isLetter || $0.isNumber }
      && fileExtension.contains(where: \.isLetter)
  }

  private func element(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }
}
