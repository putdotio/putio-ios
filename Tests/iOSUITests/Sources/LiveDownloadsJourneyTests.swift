import XCTest

final class LiveDownloadsJourneyTests: XCTestCase {
  private struct Failed: Error {
    let reason: String
  }

  private struct Fixture {
    let path: [Int]
    var id: Int { path[path.count - 1] }
  }

  private var app: XCUIApplication!
  private var checks: [[String: String]] = []
  private var answeredNotifications = false

  func testDownloadsPlayOfflineAndASharedFileCopies() throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      environment["PUTIO_HARNESS_LIVE"] == "1", "live journeys run only from the harness")
    let video = try fixture("PUTIO_HARNESS_LIVE_VIDEO_PATH")
    let videoBytes = try XCTUnwrap(environment["PUTIO_HARNESS_LIVE_VIDEO_BYTES"].flatMap(Int.init))
    let mp3 = try fixture("PUTIO_HARNESS_LIVE_MP3_PATH")
    let flac = try fixture("PUTIO_HARNESS_LIVE_FLAC_PATH")
    let shared = try fixture("PUTIO_HARNESS_LIVE_SHARED_PATH")
    let sharedName = try XCTUnwrap(environment["PUTIO_HARNESS_LIVE_SHARED_NAME"])
    let sharedBytes = try XCTUnwrap(
      environment["PUTIO_HARNESS_LIVE_SHARED_BYTES"].flatMap(Int.init))
    continueAfterFailure = true
    app = XCUIApplication()
    addTeardownBlock { [self] in attachResults() }

    var signedIn = false
    check("sign-in") {
      launch()
      let signIn = element("auth.sign-in")
      try require(signIn.appears(within: 20), "the sign-in screen never appeared")
      signIn.tap()
      try require(
        element("files.screen.0").appears(within: 180), "the approved device code never signed in")
      signedIn = true
      screenshot("live-downloads-signed-in")
      return "signed in with one device code"
    }
    guard signedIn else { return }

    var initialMethod: String?
    check("direct-play-set") {
      initialMethod = try choosePlaybackMethod("Direct play")
      return "playback method was \(initialMethod ?? "unknown"), now Direct play"
    }

    var packageStored = false
    check("714-download-with-standard-stores-hls-package") {
      let row = try reveal(video)
      row.press(forDuration: 1)
      let standard = app.submenuAction("Download with Standard", in: "Download")
      try require(standard.appears(within: 5), "the menu has no Download with Standard")
      standard.tap()
      allowNotificationsIfAsked()
      try finishDownload(video.id, within: 900)
      let package = try storedDownload(video.id)
      try require(package.pathExtension == "movpkg", "stored at \(package.lastPathComponent)")
      let files =
        FileManager.default.enumerator(atPath: package.path)?.allObjects as? [String] ?? []
      try require(
        files.contains { $0.hasSuffix(".m3u8") }, "the package holds no playlist: \(files.count)")
      packageStored = true
      return "stored \(package.lastPathComponent) with \(files.count) files"
    }

    check("713-download-stores-every-audio-track-and-subtitle") {
      try require(packageStored, "the Standard download did not finish")
      let item = element("downloads.item.\(video.id)")
      try require(item.appears(within: 10), "the download is not listed")
      item.press(forDuration: 1)
      let infoButton = app.buttons["downloads.info.\(video.id)"].firstMatch
      try require(infoButton.appears(within: 5), "the finished row offers no Info")
      infoButton.tap()
      let info = element("downloads.info-sheet.\(video.id)")
      try require(info.appears(within: 5), "Info opened no sheet")
      let audio = value(element("downloads.info.audio"))
      let subtitles = value(element("downloads.info.subtitles"))
      screenshot("live-downloads-info")
      info.swipeDown(velocity: .fast)
      _ = info.disappears(within: 5)
      try require(
        audio.contains("English") && audio.contains("Turkish"), "stored audio reads “\(audio)”")
      try require(subtitles.contains("English"), "stored subtitles read “\(subtitles)”")
      return "audio: \(audio); subtitles: \(subtitles)"
    }

    var storedAudio: [Int] = []
    check("1208-audio-downloads-finish") {
      var failures: [String] = []
      for (kind, track) in [("mp3", mp3), ("flac", flac)] {
        do {
          let row = try reveal(track)
          row.press(forDuration: 1)
          let download = app.buttons["Download"].firstMatch
          try require(download.appears(within: 5), "the track menu has no Download")
          download.tap()
          allowNotificationsIfAsked()
          try finishDownload(track.id, within: 600)
          storedAudio.append(track.id)
        } catch let failure as Failed {
          failures.append("\(kind) \(track.id): \(failure.reason)")
        }
      }
      screenshot("live-downloads-finished")
      try require(failures.isEmpty, failures.joined(separator: "; "))
      return "mp3 \(mp3.id) and flac \(flac.id) completed"
    }

    check("711-downloads-tab-lists-with-the-network-cut") {
      try require(packageStored, "the Standard download did not finish")
      let online = value(element("session.check"))
      let onlineRefusals = value(element("downloads.cut-requests"))
      try require(online == "confirmed", "the connected session reads “\(online)”")
      try require(onlineRefusals == "0", "the connected launch refused \(onlineRefusals)")
      try openDownloadsCut()
      let item = element("downloads.item.\(video.id)")
      try require(item.appears(within: 10), "the finished download is not listed")
      try require(rowState(item) == "completed", "the row reads \(value(item))")
      let refused = Int(value(element("downloads.cut-requests"))) ?? 0
      try require(refused > 0, "the cut launch refused no request")
      screenshot("live-downloads-offline-list")
      return "connected: session confirmed, 0 refused; cut: session unconfirmed, \(cutRequests())"
    }

    check("711-713-download-plays-and-switches-audio-with-the-network-cut") {
      try require(packageStored, "the Standard download did not finish")
      try openDownloadsCut()
      let item = element("downloads.item.\(video.id)")
      try require(item.appears(within: 10), "the finished download is not listed")
      item.tap()
      let source = try playStored()
      let audio = element("video.audio-language")
      try require(audio.appears(within: 15), "the player reports no audio language")
      let initial = value(audio)
      let target = initial == "tr" ? ("English", "en") : ("Turkish", "tr")
      let chip = element("video.chip.audio")
      let choice = app.buttons.matching(
        NSPredicate(format: "identifier BEGINSWITH 'video.audio.' AND label CONTAINS %@", target.0)
      ).firstMatch
      for _ in 0..<3 where !choice.exists {
        app.revealVideoControls(showing: chip)
        chip.tap()
        _ = choice.appears(within: 4)
      }
      try require(choice.exists, "the stored \(target.0) track is not offered")
      choice.tap()
      try require(
        audio.hasValue(target.1, within: 15), "audio stayed on \(value(audio))")
      try advance(to: 4)
      screenshot("live-downloads-offline-video")
      app.closeVideo()
      return "source \(source); audio \(initial) to \(target.1); refused \(cutRequests())"
    }

    check("1208-mp3-and-flac-play-after-relaunch-with-the-network-cut") {
      try require(!storedAudio.isEmpty, "no audio download finished")
      var states: [String] = []
      for track in [mp3, flac] where storedAudio.contains(track.id) {
        try openDownloadsCut()
        let item = app.revealed("downloads.item.\(track.id)")
        try require(item.appears(within: 10), "download \(track.id) is not listed")
        try require(rowState(item) == "completed", "the row reads \(value(item))")
        item.tap()
        let state = element("audio.state")
        let playing = "id=\(track.id);state=playing"
        try require(
          state.hasValue(playing, within: 30), "audio \(track.id) reads \(value(state))")
        let elapsed = element("audio.elapsed-seconds")
        let start = Int(value(elapsed)) ?? 0
        try require(
          waits(15) { (Int(value(elapsed)) ?? 0) >= start + 3 },
          "audio \(track.id) stayed at \(value(elapsed)) s")
        try require(
          value(state) == playing, "audio \(track.id) stopped: \(value(state))")
        states.append("\(playing);elapsed=\(value(elapsed))")
        screenshot(
          track.id == flac.id ? "live-downloads-offline-audio" : "live-downloads-offline-mp3")
      }
      try require(
        storedAudio.count == 2, "played \(states.joined(separator: ", ")); one download failed")
      return states.joined(separator: ", ")
    }

    var originalStored = false
    check("714-direct-play-download-stores-the-original") {
      launch()
      try require(app.signedInShell.appears(within: 40), "the session did not restore")
      _ = try choosePlaybackMethod("Direct play")
      app.openTab("Downloads")
      let item = element("downloads.item.\(video.id)")
      if item.appears(within: 10) {
        item.press(forDuration: 1)
        let remove = app.buttons["downloads.remove-menu.\(video.id)"].firstMatch
        try require(remove.appears(within: 5), "the finished row offers no removal")
        remove.tap()
        let confirm = app.buttons["downloads.remove-confirm"].firstMatch
        try require(confirm.appears(within: 5), "removal asked for no confirmation")
        confirm.tap()
        try require(item.disappears(within: 20), "the Standard download was not removed")
      }
      let row = try reveal(video)
      row.press(forDuration: 1)
      let download = app.submenuAction("Download", in: "Download")
      try require(download.appears(within: 5), "the menu has no Download")
      download.tap()
      allowNotificationsIfAsked()
      try finishDownload(video.id, within: 900)
      let directory = try storedDownload(video.id)
      let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      let stored = try unwrap(
        names.first { $0.hasPrefix("original") }, "no original in \(names)")
      let attributes = try FileManager.default.attributesOfItem(
        atPath: directory.appending(path: stored).path)
      let bytes = (attributes[.size] as? NSNumber)?.intValue ?? -1
      try require(bytes == videoBytes, "stored \(bytes) bytes, put.io lists \(videoBytes)")
      originalStored = true
      return "stored \(stored), \(bytes) bytes, equal to the file on put.io"
    }

    check("715-direct-play-download-plays-offline-with-subtitles-on-a-turkish-device") {
      try require(originalStored, "the Direct play download did not finish")
      try openDownloadsCut(turkish: true)
      let item = element("downloads.item.\(video.id)")
      try require(item.appears(within: 10), "the finished download is not listed")
      item.tap()
      let source = try playStored()
      try require(source == "original-engine", "the download played as \(source)")
      let audio = element("video.audio-language")
      try require(audio.hasValue("tr", within: 15), "audio started on \(value(audio))")
      let chip = element("video.chip.subtitles")
      let stored = app.buttons.matching(
        NSPredicate(
          format: "identifier BEGINSWITH 'video.subtitles.' AND NOT (identifier IN %@)",
          ["video.subtitles.off", "video.subtitles.none", "video.subtitles.size-and-timing"])
      ).firstMatch
      for _ in 0..<3 where !stored.exists {
        app.revealVideoControls(showing: chip)
        chip.tap()
        _ = stored.appears(within: 4)
      }
      try require(stored.exists, "no stored subtitle is offered")
      let name = label(stored)
      stored.tap()
      let subtitle = element("video.subtitle")
      try require(subtitle.appears(within: 15), "no subtitle was selected")
      let selected = value(subtitle)
      try require(!selected.isEmpty, "the selected subtitle has no language")
      try advance(to: 4)
      screenshot("live-downloads-offline-direct-play")
      let refused = cutRequests()
      app.closeVideo()
      try openDownloadsCut()
      try require(item.appears(within: 10), "the finished download is not listed")
      item.tap()
      _ = try playStored()
      try require(
        audio.hasValue("en", within: 15),
        "control: an English device started on \(value(audio))")
      app.closeVideo()
      return
        "Turkish device started on tr, English device on en; subtitle “\(name)” "
        + "(\(selected)); refused \(refused)"
    }

    check("983-make-a-copy-of-a-shared-file") {
      launch()
      try require(app.signedInShell.appears(within: 40), "the session did not restore")
      let row = try reveal(shared)
      let storage = element("account.storage-used-bytes")
      try require(storage.appears(within: 10), "the account reports no storage")
      let before = Int(value(storage)) ?? -1
      row.press(forDuration: 1)
      let copy = app.buttons["Make a copy"].firstMatch
      try require(copy.appears(within: 5), "the menu has no Make a copy")
      copy.tap()
      try require(app.staticTexts["Copy 1 item"].appears(within: 10), "Copy never opened")
      let confirm = app.buttons["Copy to Files"].firstMatch
      try require(confirm.appears(within: 15), "Copy to Files never enabled")
      confirm.tap()
      try require(
        app.staticTexts["Copied “\(sharedName)” to Files."].appears(within: 60),
        "the copy never finished")
      let changed = waits(30) { Int(value(storage)) ?? before != before }
      let after = Int(value(storage)) ?? -1
      try require(changed, "account storage stayed at \(before)")
      for _ in 0..<4 {
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        guard back.exists, back.isHittable else { break }
        back.tap()
        RunLoop.current.run(until: .now.addingTimeInterval(0.8))
      }
      try require(element("files.screen.0").appears(within: 10), "Files did not return to root")
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).press(
        forDuration: 0.1,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.85)),
        withVelocity: .slow, thenHoldForDuration: 1)
      let clone = app.descendants(matching: .any).matching(
        NSPredicate(
          format: "identifier BEGINSWITH 'files.item.' AND label CONTAINS %@",
          (sharedName as NSString).deletingPathExtension)
      ).firstMatch
      try require(scroll(to: clone), "the copy is not in Files")
      app.bringIntoView(clone)
      screenshot("live-downloads-copied")
      return
        "copy listed in Files as “\(label(clone))”; storage \(before) to \(after) bytes, "
        + "delta \(after - before), file is \(sharedBytes) bytes"
    }

    check("playback-method-restored") {
      guard let initialMethod, initialMethod != "Direct play" else {
        return "playback method was already Direct play"
      }
      launch()
      try require(app.signedInShell.appears(within: 40), "the session did not restore")
      _ = try choosePlaybackMethod(initialMethod)
      return "playback method is \(initialMethod) again"
    }

    check("sign-out") {
      launch()
      try require(app.signedInShell.appears(within: 40), "the session did not restore")
      app.openTab("Account")
      let signOut = app.revealed("auth.sign-out")
      try require(signOut.appears(within: 10), "the sign-out action never appeared")
      if !signOut.isHittable { app.swipeUp() }
      signOut.tap()
      let remove = app.buttons["auth.sign-out-remove-downloads"].firstMatch
      if remove.appears(within: 5) { remove.tap() } else { app.confirmSignOut() }
      try require(
        element("auth.sign-in").appears(within: 30), "sign-out did not return to sign-in")
      screenshot("live-downloads-signed-out")
      return "signed out through Account and removed the downloads"
    }
  }

  private func check(_ name: String, _ body: () throws -> String) {
    XCTContext.runActivity(named: name) { _ in
      do {
        let detail = try body()
        checks.append(["name": name, "result": "passed", "detail": detail])
      } catch let failure as Failed {
        screenshot("failed-\(name)")
        checks.append(["name": name, "result": "failed", "detail": failure.reason])
        XCTFail("\(name): \(failure.reason)")
      } catch {
        screenshot("failed-\(name)")
        checks.append(["name": name, "result": "failed", "detail": "\(error)"])
        XCTFail("\(name): \(error)")
      }
    }
  }

  private func require(_ condition: @autoclosure () -> Bool, _ reason: @autoclosure () -> String)
    throws
  {
    if !condition() { throw Failed(reason: reason()) }
  }

  private func unwrap<Value>(_ value: Value?, _ reason: @autoclosure () -> String) throws -> Value {
    guard let value else { throw Failed(reason: reason()) }
    return value
  }

  private func fixture(_ key: String) throws -> Fixture {
    let value = try XCTUnwrap(ProcessInfo.processInfo.environment[key], key)
    let path = value.split(separator: ",").compactMap { Int($0) }
    XCTAssertFalse(path.isEmpty, key)
    return Fixture(path: path)
  }

  private func launch(cut: Bool = false, turkish: Bool = false) {
    if app.state != .notRunning { app.terminate() }
    var arguments = ["--putio-harness-scenario", "live"]
    if cut { arguments.append("--putio-harness-network-cut") }
    if turkish { arguments += ["-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"] }
    app.launchArguments = arguments
    app.launch()
  }

  private func openDownloadsCut(turkish: Bool = false) throws {
    launch(cut: true, turkish: turkish)
    let session = element("session.check")
    try require(
      session.hasValue("unconfirmed", within: 40),
      "the cut launch did not open the saved account: \(value(session))")
    let downloads = app.buttons["Downloads"].firstMatch
    try require(downloads.appears(within: 15), "the Downloads tab is missing")
    downloads.tap()
    try require(element("downloads.screen").appears(within: 10), "Downloads never opened")
  }

  private func cutRequests() -> String {
    let count = value(element("downloads.cut-requests"))
    let paths = Set(
      (value(element("downloads.cut-paths"))).split(separator: ",").map(
        String.init)
    ).sorted()
    return "\(count) requests: \(paths.joined(separator: " | "))"
  }

  private func reveal(_ fixture: Fixture) throws -> XCUIElement {
    app.openTab("Files")
    for _ in 0..<6 {
      let back = app.navigationBars.buttons["BackButton"].firstMatch
      guard back.exists, back.isHittable else { break }
      back.tap()
      RunLoop.current.run(until: .now.addingTimeInterval(0.8))
    }
    try require(element("files.screen.0").appears(within: 20), "Files did not return to root")
    for id in fixture.path.dropLast() {
      let folder = element("files.item.\(id)")
      try require(scroll(to: folder), "folder \(id) is not listed")
      app.bringIntoView(folder)
      folder.tap()
      try require(
        element("files.screen.\(id)").appears(within: 30), "folder \(id) never opened")
    }
    let row = element("files.item.\(fixture.id)")
    try require(scroll(to: row), "file \(fixture.id) is not listed")
    app.bringIntoView(row)
    return row
  }

  private func scroll(to target: XCUIElement) -> Bool {
    if target.appears(within: 5) { return true }
    for _ in 0..<16 {
      app.swipeUp()
      if target.shows(within: 1) { return target.appears(within: 3) }
    }
    for _ in 0..<32 {
      app.swipeDown()
      if target.shows(within: 1) { return target.appears(within: 3) }
    }
    return false
  }

  private func finishDownload(_ id: Int, within timeout: TimeInterval) throws {
    app.openTab("Downloads")
    let item = app.revealed("downloads.item.\(id)")
    try require(item.appears(within: 20), "download \(id) never queued")
    var last = ""
    let finished = waits(timeout) {
      last = rowState(item)
      return last == "completed" || last.hasPrefix("failed") || last == "missing"
    }
    try require(finished && last == "completed", "download \(id) reads “\(last)”")
  }

  private func playStored() throws -> String {
    let startOver = app.buttons["video.resume.start-over"].firstMatch
    let ready = element("video.ready")
    if startOver.appears(before: [ready], within: 10) { startOver.tap() }
    try require(ready.appears(within: 40), "the download did not play")
    let source = element("video.source")
    try require(source.appears(within: 10), "the player reports no source")
    let location = element("video.location")
    try require(location.hasValue("file", within: 5), "the player plays \(value(location))")
    return value(source)
  }

  private func advance(to seconds: Int) throws {
    let position = element("video.current-position")
    try require(position.appears(within: 15), "the player reports no position")
    let start = Int(value(position)) ?? 0
    let moved = waits(40) { (Int(value(position)) ?? 0) >= start + seconds }
    try require(moved, "playback stayed at \(value(position))")
  }

  private func choosePlaybackMethod(_ name: String) throws -> String {
    app.openTab("Account")
    let method = app.revealed("playback-settings.method")
    try require(method.appears(within: 15), "the playback method row is missing")
    let initial = try unwrap(
      ["Direct play", "Standard"].first { label(method).hasSuffix($0) },
      "the method row reads \(label(method))")
    for _ in 0..<3 where !label(method).hasSuffix(name) {
      method.tap()
      let choice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name))
        .firstMatch
      try require(choice.appears(within: 10), "\(name) is not offered")
      choice.tap()
      let failed = app.staticTexts["Couldn’t save this setting"]
      if failed.waitForExistence(timeout: 4) {
        _ = failed.disappears(within: 10)
        choice.tap()
      }
      app.navigationBars.buttons["BackButton"].firstMatch.tap()
      _ = waits(8) { label(method).hasSuffix(name) }
    }
    try require(label(method).hasSuffix(name), "the method row reads \(label(method))")
    return initial
  }

  private func allowNotificationsIfAsked() {
    guard !answeredNotifications else { return }
    let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    guard alert.waitForExistence(timeout: 10 * XCUIElement.timeoutScale) else { return }
    answeredNotifications = true
    let allow = alert.buttons["Allow"]
    if allow.exists { allow.tap() } else { alert.buttons.element(boundBy: 1).tap() }
  }

  private func storedDownload(_ fileID: Int) throws -> URL {
    let fileManager = FileManager.default
    let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
    for container in try fileManager.contentsOfDirectory(
      at: containers, includingPropertiesForKeys: nil)
    {
      let root = container.appending(path: "Library/Application Support/OfflineDownloads")
      let accounts = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
      for account in accounts where account.hasPrefix("account-") {
        let queue = root.appending(path: account).appending(path: "queue.json")
        guard let data = try? Data(contentsOf: queue),
          let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let items = document["items"] as? [[String: Any]],
          let item = items.first(where: { $0["id"] as? Int == fileID }),
          let localPath = item["localPath"] as? String
        else { continue }
        return localPath.hasPrefix("/")
          ? URL(fileURLWithPath: localPath) : container.appending(path: localPath)
      }
    }
    throw Failed(reason: "no stored download \(fileID) under \(containers.path)")
  }

  private func waits(_ timeout: TimeInterval, until reached: () -> Bool) -> Bool {
    let deadline = Date.now.addingTimeInterval(timeout * XCUIElement.timeoutScale)
    while !reached() {
      guard Date.now < deadline else { return false }
      RunLoop.current.run(until: min(deadline, Date.now.addingTimeInterval(0.5)))
    }
    return true
  }

  private func rowState(_ row: XCUIElement) -> String {
    value(row).split(separator: ";").first.map(String.init) ?? ""
  }

  private func value(_ element: XCUIElement) -> String {
    (try? element.snapshot())?.value as? String ?? ""
  }

  private func label(_ element: XCUIElement) -> String {
    (try? element.snapshot())?.label ?? ""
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

  private func attachResults() {
    let device = [
      "name": ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "",
      "model": ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "",
      "system": ProcessInfo.processInfo.operatingSystemVersionString,
    ]
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: ["device": device, "checks": checks],
        options: [.prettyPrinted, .sortedKeys])
    else { return }
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
    attachment.name = "live-downloads-results"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
