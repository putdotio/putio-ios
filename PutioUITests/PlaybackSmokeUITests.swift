import XCTest

private func launchFixtureApp(
    offlineRoutes: String? = nil,
    failRoutes: String? = nil,
    upgradingFrom258: Bool = false,
    animated: Bool = false
) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchEnvironment["PUTIO_E2E_MOCK_API"] = "1"
    app.launchEnvironment["PUTIO_E2E_ACCESS_TOKEN"] = "e2e-token"
    app.launchEnvironment["PUTIO_E2E_RESET_STATE"] = "1"
    app.launchEnvironment["PUTIO_E2E_OFFLINE_ROUTES"] = offlineRoutes
    app.launchEnvironment["PUTIO_E2E_FAIL_ROUTES"] = failRoutes
    app.launchEnvironment["PUTIO_E2E_UPGRADING_FROM_258"] = upgradingFrom258 ? "1" : nil
    app.launchEnvironment["PUTIO_E2E_ANIMATIONS"] = animated ? "1" : nil
    app.launch()
    return app
}

private extension XCTestCase {
    func attachScreenshot(of app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

final class PlaybackSmokeUITests: XCTestCase {
    private static let offlineBootstrap = "GET /v2/account/info,GET /v2/config"

    // Without a Realm user, only the update from 2.58.0 skips the account. Any
    // other failed bootstrap lands on Login, so a broken mocked one fails loudly.
    func testFailedBootstrapWithoutCachedUserShowsLogin() {
        let failures: [(offline: String?, fail: String?)] = [
            (nil, "GET /v2/account/info"),
            (nil, "GET /v2/config"),
            (Self.offlineBootstrap, nil)
        ]
        for (offlineRoutes, failRoutes) in failures {
            let app = launchFixtureApp(offlineRoutes: offlineRoutes, failRoutes: failRoutes)
            let route = offlineRoutes ?? failRoutes ?? ""

            let alert = app.alerts["Couldn't load your account"]
            XCTAssertTrue(alert.appears(within: 20), route)
            XCTAssertEqual(app.alerts.count, 1, route)
            XCTAssertTrue(alert.buttons["Retry"].exists, route)
            if failRoutes == "GET /v2/config" {
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "Failed session load"
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }

            alert.buttons["Retry"].tap()
            XCTAssertTrue(alert.appears(within: 20), route)
            XCTAssertEqual(app.alerts.count, 1, route)

            alert.buttons["Cancel"].tap()
            XCTAssertTrue(alert.disappears(within: 5), route)
            XCTAssertTrue(app.buttons["Log in"].exists, route)
            XCTAssertFalse(app.tabItem("Files").exists)
            app.terminate()
        }
    }

    // The reset leaves a token and no Realm user, as the first launch after the
    // update from 2.58.0 does. Offline, that must open downloads, not Login.
    func testOfflineUpgradeLaunchWithoutCachedUserOpensDownloads() {
        let app = launchFixtureApp(offlineRoutes: Self.offlineBootstrap, upgradingFrom258: true)
        guard app.waitForSignedInTabBar() else { return }

        app.tabItem("Downloads").tap()
        XCTAssertTrue(app.tables["putio-downloads-table"].cells["putio-download-42"].appears(within: 10))

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Offline upgrade launch without a cached user"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testMockedPlaybackResumeFlowWithAnimations() {
        let app = launchFixtureApp(animated: true)

        guard app.waitForSignedInTabBar() else { return }
        let movie = app.tables["putio-files-table"].cells["putio-file-42"]
        XCTAssertTrue(movie.appears(within: 10))

        movie.tap()

        let resumeDialog = app.alerts["Where would you like to start?"]
        XCTAssertTrue(resumeDialog.appears(within: 5))
        XCTAssertTrue(resumeDialog.staticTexts["Last saved timestamp for this video is 00:02:05"].exists)
        let landscape = NSPredicate { element, _ in
            guard let frame = (element as? XCUIElement)?.frame else { return false }
            return frame.width > frame.height
        }
        XCTAssertTrue(app.windows.firstMatch.reaches(landscape, within: 5), "video playback should hold landscape")

        resumeDialog.buttons["Continue watching"].tap()

        let player = app.otherElements["putio-video-player"]
        XCTAssertTrue(player.appears(within: 5))

        XCTAssertTrue(player.reaches(NSPredicate(format: "value == %@", "ready"), within: 10), "the player should report ready")
    }

    func testCorruptedDownloadOffersRedownloadAndAPlayableOneStillPlays() {
        let app = launchFixtureApp()
        guard app.waitForSignedInTabBar() else { return }

        app.tabItem("Downloads").tap()
        let downloadsTable = app.tables["putio-downloads-table"]
        let corrupted = downloadsTable.cells["putio-download-71"]
        XCTAssertTrue(corrupted.appears(within: 10))
        corrupted.tap()

        let alert = app.alerts["File Unavailable"]
        XCTAssertTrue(alert.appears(within: 10), "a package the player can't read must offer Re-download")
        XCTAssertTrue(alert.buttons["Re-download"].exists)
        XCTAssertFalse(app.otherElements["putio-video-player"].exists)
        attachScreenshot(of: app, named: "Corrupted download offers Re-download")

        alert.buttons["Close"].tap()
        XCTAssertTrue(alert.disappears(within: 5))
        XCTAssertEqual(corrupted.label, "Sintel.mp4, Failed: File not reachable")

        downloadsTable.cells["putio-download-42"].tap()
        let player = app.otherElements["putio-video-player"]
        XCTAssertTrue(player.appears(within: 5))
        XCTAssertTrue(player.reaches(NSPredicate(format: "value == %@", "ready"), within: 10), "a playable download should play")
        XCTAssertFalse(app.alerts["File Unavailable"].exists)
    }

    func testAudioPlaybackSpeedCanChange() {
        let app = launchFixtureApp()

        guard app.waitForSignedInTabBar() else { return }
        let song = app.tables["putio-files-table"].cells["putio-file-43"]
        XCTAssertTrue(song.appears(within: 10))
        song.tap()
        XCTAssertTrue(app.staticTexts["10:00"].appears(within: 15))

        let speedButton = app.buttons["Playback speed"]
        XCTAssertTrue(speedButton.appears(within: 5))
        XCTAssertEqual(speedButton.value as? String, "1×")

        speedButton.tap()
        let fasterRate = app.buttons["1.5×"]
        XCTAssertTrue(fasterRate.appears(within: 5))
        fasterRate.tap()

        XCTAssertEqual(speedButton.value as? String, "1.5×")
    }

    func testReopenedAudioResumesWithoutRefreshingTheList() {
        let app = launchFixtureApp()

        guard app.waitForSignedInTabBar() else { return }
        let song = app.tables["putio-files-table"].cells["putio-file-43"]
        XCTAssertTrue(song.appears(within: 10))
        XCTAssertNotEqual(song.value as? String, "Started")
        song.tap()
        XCTAssertTrue(app.staticTexts["10:00"].appears(within: 15))

        let position = app.sliders["Playback position"]
        position.adjust(toNormalizedSliderPosition: 0.5)
        let halfway = NSPredicate(format: "label MATCHES %@", "0?[3-7]:[0-9]{2}")
        XCTAssertTrue(app.staticTexts.matching(halfway).firstMatch.appears(within: 10))
        app.navigationBars.buttons["Close"].tap()

        XCTAssertTrue(song.reaches(NSPredicate(format: "value == %@", "Started"), within: 5), "the row should show the saved position")
        song.tap()
        XCTAssertTrue(app.staticTexts["10:00"].appears(within: 15))
        XCTAssertTrue(app.staticTexts.matching(halfway).firstMatch.appears(within: 5), "audio should resume where it stopped")
        attachScreenshot(of: app, named: "Reopened audio resumes")
    }
}

final class LibrarySmokeUITests: XCTestCase {
    func testFilesAndAccountScreensLoadAndConcurrencyPickerUpdatesCaption() {
        let app = launchFixtureApp()
        guard app.waitForSignedInTabBar() else { return }
        let movie = app.tables["putio-files-table"].cells["putio-file-42"]
        XCTAssertTrue(movie.appears(within: 10))
        XCTAssertFalse(app.descendants(matching: .any)["putio-account-notice"].exists, "an active account sees no notice")
        attachScreenshot(of: app, named: "Files Phosphor icons")

        app.tabItem("Account").tap()

        XCTAssertTrue(app.navigationBars["Account"].appears(within: 5))
        XCTAssertTrue(app.staticTexts["Default sort option for files"].exists)
        XCTAssertTrue(app.staticTexts["Choose your proxy"].exists)
        XCTAssertTrue(app.staticTexts["Two-factor authentication"].exists)
        attachScreenshot(of: app, named: "Account Phosphor icons")

        let setting = app.cells.containing(
            .staticText,
            identifier: "Simultaneous downloads"
        ).firstMatch
        XCTAssertTrue(setting.appears(within: 5))
        XCTAssertTrue(setting.staticTexts["3 at a time"].exists)
        setting.tap()

        let picker = app.alerts["Simultaneous downloads"]
        XCTAssertTrue(picker.appears(within: 5))
        picker.buttons["1 at a time"].tap()

        XCTAssertTrue(setting.staticTexts["1 at a time"].appears(within: 5))
    }

    func testDownloadsMultiSelectDeletesCompletedItemsAndLeavesActiveDownload() {
        let app = launchFixtureApp()
        guard app.waitForSignedInTabBar() else { return }

        app.tabItem("Downloads").tap()
        let downloadsTable = app.tables["putio-downloads-table"]
        let firstDownload = downloadsTable.cells["putio-download-42"]
        let secondDownload = downloadsTable.cells["putio-download-71"]
        let activeDownload = downloadsTable.cells["putio-download-72"]
        XCTAssertTrue(firstDownload.appears(within: 10))
        XCTAssertTrue(secondDownload.exists)
        XCTAssertTrue(activeDownload.exists)
        XCTAssertEqual(
            activeDownload.label,
            "Tears of Steel.mp4, Downloading... 62%"
        )

        app.buttons["Select completed downloads"].tap()
        XCTAssertTrue(app.navigationBars["Select Items"].appears(within: 5))

        activeDownload.tap()
        XCTAssertTrue(app.navigationBars["Select Items"].exists, "active downloads must not become selected")

        firstDownload.tap()
        secondDownload.tap()
        XCTAssertTrue(app.navigationBars["2 Items"].appears(within: 5))

        firstDownload.tap()
        XCTAssertTrue(app.navigationBars["1 Item"].appears(within: 5))
        firstDownload.tap()
        XCTAssertTrue(app.navigationBars["2 Items"].appears(within: 5))

        app.buttons["Delete 2 selected downloads"].tap()
        let confirmation = app.sheets["Delete 2 Downloads?"]
        XCTAssertTrue(confirmation.appears(within: 5))
        confirmation.buttons["Delete"].tap()

        XCTAssertTrue(firstDownload.disappears(within: 10))
        XCTAssertTrue(secondDownload.disappears(within: 10))
        XCTAssertTrue(activeDownload.exists)
        XCTAssertTrue(app.navigationBars["Downloads"].exists)
    }
}
