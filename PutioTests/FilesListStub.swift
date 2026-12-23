import os
import RealmSwift
import UIKit
import XCTest
@testable import Putio

final class FilesListStub: URLProtocol {
    enum Failure {
        case offline
        case serverError
    }

    enum Route {
        case list
        case save
    }

    private struct State {
        var savedStartFrom = 0
        var holds: Set<Route> = []
        var held: [Route: [(_ succeeds: Bool) -> Void]] = [:]
    }

    private static let state = OSAllocatedUnfairLock(uncheckedState: State())
    private static let listedFiles = OSAllocatedUnfairLock(initialState: 0)
    private static let failures = OSAllocatedUnfairLock(initialState: [Failure?]())

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.put.io"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.path.hasSuffix("/start-from/set") {
            return answer(.save) { succeeds in
                guard succeeds else { return self.fail() }
                self.respond(url: url, statusCode: 200, body: Data(#"{"status": "OK"}"#.utf8))
            }
        }
        guard url.path == "/v2/files/list" else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }

        switch Self.failures.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .serverError:
            respond(url: url, statusCode: 500, body: Data(#"{"error_type": "INTERNAL_ERROR", "status_code": 500}"#.utf8))
        case nil:
            let body = Self.listing(fileCount: Self.listedFiles.withLock { $0 })
            answer(.list) { _ in self.respond(url: url, statusCode: 200, body: body) }
        }
    }

    private func fail() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    private func answer(_ route: Route, _ reply: @escaping (_ succeeds: Bool) -> Void) {
        let isHeld = Self.state.withLockUnchecked { state in
            guard state.holds.contains(route) else { return false }
            state.held[route, default: []].append(reply)
            return true
        }
        if !isHeld { reply(true) }
    }

    static func hold(_ routes: Set<Route>) {
        state.withLockUnchecked { $0.holds = routes }
    }

    static func heldCount(_ route: Route) -> Int {
        state.withLockUnchecked { $0.held[route]?.count ?? 0 }
    }

    static func release(_ route: Route, succeeds: Bool = true) {
        let reply = state.withLockUnchecked { $0.held[route]?.removeFirst() }
        reply?(succeeds)
    }

    static func list(startFrom: Int) {
        state.withLockUnchecked { $0.savedStartFrom = startFrom }
    }

    private func respond(url: URL, statusCode: Int, body: Data) {
        guard let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func listing(fileCount: Int) -> Data {
        let files = (0..<fileCount).map { file(id: 1_000 + $0, name: "File \($0).mp4", type: "VIDEO") }
        let json = """
        {
          "parent": \(file(id: 0, name: "Home", type: "FOLDER")),
          "files": [\(files.joined(separator: ","))],
          "cursor": null,
          "total": \(fileCount)
        }
        """
        return Data(json.utf8)
    }

    private static func file(id: Int, name: String, type: String) -> String {
        """
        {
          "id": \(id),
          "name": "\(name)",
          "icon": "\(type == "FOLDER" ? "folder" : "video")",
          "parent_id": 0,
          "size": 1048576,
          "created_at": "2026-04-24T10:00:00Z",
          "updated_at": "2026-04-24T10:00:00Z",
          "file_type": "\(type)",
          "is_shared": false,
          "start_from": \(state.withLockUnchecked { $0.savedStartFrom }),
          "sort_by": "NAME_ASC"
        }
        """
    }

    static func answerFilesList(with fileCount: Int, after scriptedFailures: [Failure?] = [], in testCase: XCTestCase) {
        listedFiles.withLock { $0 = fileCount }
        state.withLockUnchecked { $0 = State() }
        failures.withLock { $0 = scriptedFailures }
        URLProtocol.registerClass(FilesListStub.self)
        testCase.addTeardownBlock { URLProtocol.unregisterClass(FilesListStub.self) }
    }
}

final class RecordedAPIStub: URLProtocol {
    private static let state = OSAllocatedUnfairLock(initialState: (path: "", body: Data(), queries: [[String: String]]()))

    static var queries: [[String: String]] { state.withLock { $0.queries } }

    static func answer(_ path: String, with payload: [String: Any], in testCase: XCTestCase) throws {
        let body = try JSONSerialization.data(withJSONObject: payload)
        state.withLock { $0 = (path, body, []) }
        URLProtocol.registerClass(RecordedAPIStub.self)
        testCase.addTeardownBlock { URLProtocol.unregisterClass(RecordedAPIStub.self) }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.put.io" && request.url?.path == state.withLock { $0.path }
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
        let body = Self.state.withLock { state -> Data in
            state.queries.append(query)
            return state.body
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension XCTestCase {
    func makeFilesNavigation() throws -> UINavigationController {
        let previousRealm = Realm.Configuration.defaultConfiguration
        let configuration = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        Realm.Configuration.defaultConfiguration = configuration
        let realm = try XCTUnwrap(PutioRealm.open(context: "FilesListStub.realm", configuration: configuration))
        let user = Putio.User()
        user.settings = UserSettings()
        XCTAssertTrue(PutioRealm.write(realm, context: "FilesListStub.user") { realm.add(user) })

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let navigationController = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigationController
        window.makeKeyAndVisible()
        addTeardownBlock {
            window.isHidden = true
            realm.invalidate()
            Realm.Configuration.defaultConfiguration = previousRealm
        }
        return navigationController
    }

    func pushLoadedFolder(onto navigationController: UINavigationController, listing fileCount: Int) throws -> FilesViewController {
        let storyboard = UIStoryboard(name: "Main", bundle: Bundle(for: FilesViewController.self))
        let folder = try XCTUnwrap(storyboard.instantiateViewController(withIdentifier: "Files") as? FilesViewController)
        navigationController.pushViewController(folder, animated: false)
        navigationController.view.layoutIfNeeded()
        XCTAssertNotNil(folder.viewIfLoaded?.window)

        let loaded = expectation(for: NSPredicate { [weak folder] _, _ in
            folder?.tableView.numberOfRows(inSection: 0) == fileCount && folder?.viewModel.file != nil
        }, evaluatedWith: nil)
        wait(for: [loaded], timeout: 10)
        return folder
    }
}
