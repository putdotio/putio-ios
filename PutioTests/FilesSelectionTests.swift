import PutioSDK
import RealmSwift
import UIKit
import XCTest
@testable import Putio

final class FilesSelectionTests: XCTestCase {
    func testSelectAllButtonSelectsEveryRowOfALargeListAndDeselectAllClearsThem() throws {
        let fileCount = 5_000
        FilesListStub.answerFilesList(with: fileCount, in: self)
        let folder = try pushLoadedFolder(onto: makeFilesNavigation(), listing: fileCount)

        folder.startEditing()
        let button = try XCTUnwrap(folder.navigationItem.leftBarButtonItem)
        XCTAssertEqual(button.title, "Select All")

        try tap(button)

        XCTAssertEqual(folder.tableView.indexPathsForSelectedRows?.count, fileCount)
        XCTAssertEqual(folder.navigationItem.leftBarButtonItem?.title, "Deselect All")

        try tap(try XCTUnwrap(folder.navigationItem.leftBarButtonItem))

        XCTAssertEqual(folder.tableView.indexPathsForSelectedRows ?? [], [])
        XCTAssertEqual(folder.navigationItem.leftBarButtonItem?.title, "Select All")
    }
}

final class FilesSavedPositionTests: XCTestCase {
    func testASavedPositionReachesTheLoadedFileListWithoutARefresh() throws {
        let folder = try makeLoadedFolder(remembersPosition: true)
        let file = try XCTUnwrap(folder.viewModel.files.first)
        XCTAssertNil(mark(in: folder))

        let media = MediaPlayerItem(file: file, mediaToken: "token")
        AudioPlayerViewController().saveAudioTime(for: media, currentTime: 39, duration: 600, event: .sessionEnd)

        let reopened = MediaPlayerItem(file: try XCTUnwrap(folder.viewModel.files.first), mediaToken: "token")
        XCTAssertEqual(PlayedRule.resumeSeconds(startFrom: reopened.startFrom), 39)
        XCTAssertEqual(mark(in: folder), "Started")

        AudioPlayerViewController().saveAudioTime(for: reopened, currentTime: 560, duration: 600, event: .sessionEnd)

        let replayed = MediaPlayerItem(file: try XCTUnwrap(folder.viewModel.files.first), mediaToken: "token")
        XCTAssertEqual(replayed.startFrom, PlayedRule.playedMarker)
        XCTAssertEqual(PlayedRule.resumeSeconds(startFrom: replayed.startFrom), 0)
        XCTAssertEqual(mark(in: folder), "Played")

        AudioPlayerViewController().saveAudioTime(for: replayed, currentTime: 40, duration: 600, event: .sessionEnd)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, PlayedRule.playedMarker)
        XCTAssertEqual(mark(in: folder), "Played")
    }

    func testAPositionSavedDuringARefreshOutlivesTheOlderAnswer() throws {
        let folder = try makeLoadedFolder(remembersPosition: true)
        let listed = try XCTUnwrap(folder.viewModel.files.first)

        folder.fetchData()
        AudioPlayerViewController().saveAudioTime(
            for: MediaPlayerItem(file: listed, mediaToken: "token"), currentTime: 39, duration: 600, event: .sessionEnd)
        waitForRefresh(of: folder, replacing: listed)

        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 39)
        XCTAssertEqual(mark(in: folder), "Started")

        completeSave(39)
        try refresh(folder)

        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 0)
        XCTAssertNil(mark(in: folder))
    }

    func testAPositionOutlivesAListRequestedWhileItsSaveIsInFlight() throws {
        let folder = try makeLoadedFolder(remembersPosition: true)
        FilesListStub.hold([.save])
        let saved = startSave(39)

        try refresh(folder)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 39)
        XCTAssertEqual(mark(in: folder), "Started")

        let navigationController = try XCTUnwrap(folder.navigationController)
        let reentered = try pushLoadedFolder(onto: navigationController, listing: 1)
        XCTAssertEqual(reentered.viewModel.files.first?.startFrom, 39)

        FilesListStub.release(.save)
        wait(for: [saved], timeout: 10)
        FilesListStub.list(startFrom: 77)
        try refresh(folder)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 77)
    }

    func testAnOlderSaveDoesNotReleaseANewerPosition() throws {
        let folder = try makeLoadedFolder(remembersPosition: true)
        FilesListStub.hold([.save])
        let older = startSave(39)
        let newer = startSave(54)

        FilesListStub.release(.save)
        wait(for: [older], timeout: 10)
        FilesListStub.list(startFrom: 39)
        try refresh(folder)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 54)

        FilesListStub.release(.save)
        wait(for: [newer], timeout: 10)
        FilesListStub.list(startFrom: 77)
        try refresh(folder)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 77)
    }

    func testAFailedSaveGivesWayToTheNextRefresh() throws {
        let folder = try makeLoadedFolder(remembersPosition: true)
        FilesListStub.hold([.save])
        let failed = startSave(39)
        try refresh(folder)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 39)

        FilesListStub.release(.save, succeeds: false)
        wait(for: [failed], timeout: 10)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 39)

        FilesListStub.list(startFrom: 12)
        try refresh(folder)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 12)
    }

    func testOverlappingRefreshesKeepAPositionOnlyFromAnswersOlderThanItsSave() throws {
        let folder = try makeLoadedFolder(remembersPosition: true)
        FilesListStub.hold([.list, .save])
        let saved = startSave(39)
        folder.fetchData()
        waitUntilHeld(1, .list)
        FilesListStub.release(.save)
        wait(for: [saved], timeout: 10)
        FilesListStub.list(startFrom: 77)
        folder.fetchData()
        waitUntilHeld(2, .list)

        var listed = try XCTUnwrap(folder.viewModel.files.first)
        FilesListStub.release(.list)
        waitForRefresh(of: folder, replacing: listed)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 39)

        listed = try XCTUnwrap(folder.viewModel.files.first)
        FilesListStub.release(.list)
        waitForRefresh(of: folder, replacing: listed)
        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 77)
    }

    func testTheListKeepsItsPositionWhenTheAccountDoesNotRememberThem() throws {
        let folder = try makeLoadedFolder(remembersPosition: false)
        let file = try XCTUnwrap(folder.viewModel.files.first)

        AudioPlayerViewController().saveAudioTime(
            for: MediaPlayerItem(file: file, mediaToken: "token"), currentTime: 39, duration: 600, event: .sessionEnd)

        XCTAssertEqual(folder.viewModel.files.first?.startFrom, 0)
        XCTAssertNil(mark(in: folder))
    }

    func testAMarkSavedWhileSelectingShowsOnceSelectionEnds() throws {
        let folder = try makeLoadedFolder(remembersPosition: true)
        let file = try XCTUnwrap(folder.viewModel.files.first)
        folder.startEditing()
        let cell = try XCTUnwrap(folder.tableView.visibleCells.first as? FilesTableViewCell)
        XCTAssertTrue(cell.isEditing)

        AudioPlayerViewController().saveAudioTime(
            for: MediaPlayerItem(file: file, mediaToken: "token"), currentTime: 39, duration: 600, event: .sessionEnd)
        XCTAssertTrue(cell.iconRight.isHidden)

        folder.stopEditing()
        XCTAssertFalse(cell.iconRight.isHidden)
    }

    private func makeLoadedFolder(remembersPosition: Bool) throws -> FilesViewController {
        FilesListStub.answerFilesList(with: 1, in: self)
        completeSave(0)
        FilesListStub.hold([])
        let navigationController = try makeFilesNavigation()
        let realm = try XCTUnwrap(PutioRealm.open(context: "FilesSavedPositionTests.realm"))
        XCTAssertTrue(PutioRealm.write(realm, context: "FilesSavedPositionTests.settings") {
            realm.objects(Putio.User.self).first?.settings?.rememberVideoTime = remembersPosition
        })
        return try pushLoadedFolder(onto: navigationController, listing: 1)
    }

    private func startSave(_ time: Int) -> XCTestExpectation {
        let completed = expectation(description: "save \(time)")
        let heldBefore = FilesListStub.heldCount(.save)
        api.setStartFrom(fileID: 1_000, time: time) { _ in
            XCTAssertTrue(Thread.isMainThread)
            completed.fulfill()
        }
        waitUntilHeld(heldBefore + 1, .save)
        return completed
    }

    private func completeSave(_ time: Int) {
        FilesListStub.hold([.save])
        let completed = startSave(time)
        FilesListStub.release(.save)
        wait(for: [completed], timeout: 10)
    }

    private func waitUntilHeld(_ count: Int, _ route: FilesListStub.Route) {
        let held = expectation(for: NSPredicate { _, _ in FilesListStub.heldCount(route) == count }, evaluatedWith: nil)
        wait(for: [held], timeout: 10)
    }

    private func refresh(_ folder: FilesViewController) throws {
        let listed = try XCTUnwrap(folder.viewModel.files.first)
        folder.fetchData()
        waitForRefresh(of: folder, replacing: listed)
    }

    private func waitForRefresh(of folder: FilesViewController, replacing listed: PutioFile) {
        let refreshed = expectation(for: NSPredicate { _, _ in
            folder.viewModel.files.first.map { $0 !== listed } ?? false
        }, evaluatedWith: nil)
        wait(for: [refreshed], timeout: 10)
        folder.view.layoutIfNeeded()
    }

    private func mark(in folder: FilesViewController) -> String? {
        folder.tableView.visibleCells.first?.accessibilityValue
    }
}
