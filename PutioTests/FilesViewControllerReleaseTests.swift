import ObjectiveC
import PutioSDK
import UIKit
import XCTest
@testable import Putio

final class FilesViewControllerReleaseTests: XCTestCase {
    func testPoppedFolderIsReleasedOnceItsWorkSettles() throws {
        FilesListStub.answerFilesList(with: 3, in: self)
        let navigationController = try makeFilesNavigation()

        weak var released: FilesViewController?
        try autoreleasepool {
            released = try pushLoadedFolder(onto: navigationController, listing: 3)
            navigationController.popViewController(animated: false)
            navigationController.view.layoutIfNeeded()
        }

        let isReleased = expectation(for: NSPredicate { _, _ in released == nil }, evaluatedWith: nil)
        wait(for: [isReleased], timeout: 5)
    }
}

final class FileOpenQueryTests: XCTestCase {
    func testHistoryAndDeeplinkOpensAskForTheConversionStatus() throws {
        try RecordedAPIStub.answer("/v2/files/42", with: ["file": [
            "id": 42,
            "name": "Notes",
            "icon": "file",
            "parent_id": 0,
            "file_type": "OTHER",
            "size": 1024,
            "created_at": "2026-04-20T00:00:00Z",
            "updated_at": "2026-04-20T00:00:00Z",
            "is_shared": false
        ] as [String: Any]], in: self)
        let event = #"{"id": 1, "user_id": 1, "type": "upload", "file_id": 42, "created_at": "2026-04-20T00:00:00Z"}"#
        let history = HistoryViewController()
        let table = UITableView()
        history.tableView = table
        history.viewModel.events = [try JSONDecoder().decode(PutioUploadEvent.self, from: Data(event.utf8))]
        let deeplinks = DeeplinkManager()
        deeplinks.isReadyToHandleURL = true

        history.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0))
        XCTAssertTrue(deeplinks.handleURL(url: try XCTUnwrap(URL(string: "putio://files/42"))))

        let asked = expectation(for: NSPredicate { _, _ in RecordedAPIStub.queries.count == 2 }, evaluatedWith: nil)
        wait(for: [asked], timeout: 10)
        XCTAssertEqual(RecordedAPIStub.queries.map { $0["mp4_status"] }, ["1", "1"])
    }
}

final class VLCHandoffTests: XCTestCase {
    func testTheVLCHandoffAsksForTheVideosStreamURLAndOpensIt() throws {
        FilesListStub.answerFilesList(with: 1, in: self)
        let folder = try pushLoadedFolder(onto: makeFilesNavigation(), listing: 1)
        let payload: [String: Any] = [
            "id": 42,
            "name": "Episode",
            "icon": "video",
            "parent_id": 0,
            "file_type": "VIDEO",
            "size": 1024,
            "created_at": "2026-04-20T00:00:00Z",
            "updated_at": "2026-04-20T00:00:00Z",
            "is_shared": false,
            "stream_url": "https://api.put.io/v2/files/42/stream?oauth_token=signed"
        ]
        try RecordedAPIStub.answer("/v2/files/42", with: ["file": payload], in: self)
        let file = try JSONDecoder().decode(PutioFile.self, from: JSONSerialization.data(withJSONObject: payload))

        let opened = expectation(description: "VLC opened")
        var openedURL: URL?
        let canOpen: @convention(block) (UIApplication, URL) -> Bool = { _, url in url.scheme == "vlc" }
        let open: @convention(block) (UIApplication, URL, NSDictionary, AnyObject?) -> Void = { _, url, _, _ in
            openedURL = url
            opened.fulfill()
        }
        try replace(#selector(UIApplication.canOpenURL(_:)), with: canOpen)
        try replace(#selector(UIApplication.open(_:options:completionHandler:)), with: open)

        folder.openInVLC(file)
        wait(for: [opened], timeout: 10)

        XCTAssertEqual(RecordedAPIStub.queries.map { $0["stream_url"] }, ["1"])
        XCTAssertEqual(openedURL?.absoluteString, "vlc://https://api.put.io/v2/files/42/stream?oauth_token=signed")
    }

    private func replace(_ selector: Selector, with block: Any) throws {
        let method = try XCTUnwrap(class_getInstanceMethod(UIApplication.self, selector))
        let replacement = imp_implementationWithBlock(block)
        let original = method_setImplementation(method, replacement)
        addTeardownBlock {
            method_setImplementation(method, original)
            imp_removeBlock(replacement)
        }
    }
}
