import XCTest
@testable import Putio

final class OriginalFileExportTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "OriginalFileExportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testFileNameKeepsOriginalNameAndExtension() {
        XCTAssertEqual(OriginalFileExport.exportFileName(name: "Movie (2024).mkv", id: 1), "Movie (2024).mkv")
    }

    func testFileNameReplacesPathSeparators() {
        XCTAssertEqual(OriginalFileExport.exportFileName(name: "AC/DC: Live.mkv", id: 1), "AC-DC- Live.mkv")
    }

    func testFileNameIsNeverHidden() {
        XCTAssertEqual(OriginalFileExport.exportFileName(name: "..hidden.mkv", id: 1), "hidden.mkv")
    }

    func testFileNameFallsBackToID() {
        XCTAssertEqual(OriginalFileExport.exportFileName(name: "  ", id: 42), "putio-42")
    }

    func testRoomCheckRejectsSizeBeyondAnyDisk() {
        XCTAssertFalse(OriginalFileExport.hasRoom(for: .max, in: directory))
        XCTAssertTrue(OriginalFileExport.hasRoom(for: 0, in: directory))
    }

    func testCancelledTransferIsCancelled() {
        let outcome = OriginalFileExport.outcome(
            location: nil, response: nil, error: URLError(.cancelled), destination: destination
        )
        guard case .cancelled = outcome else { return XCTFail("Expected cancelled, got \(outcome)") }
    }

    func testNetworkErrorIsTransferFailure() {
        let outcome = OriginalFileExport.outcome(
            location: nil, response: nil, error: URLError(.notConnectedToInternet), destination: destination
        )
        guard case .transferFailed = outcome else { return XCTFail("Expected transfer failure, got \(outcome)") }
    }

    func testErrorStatusIsTransferFailureAndDiscardsBody() throws {
        let body = try makeDownloadedFile()
        let outcome = OriginalFileExport.outcome(
            location: body, response: response(status: 404), error: nil, destination: destination
        )
        guard case .transferFailed(let error) = outcome else { return XCTFail("Expected transfer failure, got \(outcome)") }
        XCTAssertEqual((error as? OriginalFileExport.HTTPStatusError)?.statusCode, 404)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testMissingOriginalSaysItWasDeleted() {
        XCTAssertEqual(
            OriginalFileExport.transferFailureMessage(for: OriginalFileExport.HTTPStatusError(statusCode: 404)),
            "The original version of this file has been deleted from your put.io account."
        )
        XCTAssertEqual(
            OriginalFileExport.transferFailureMessage(for: URLError(.notConnectedToInternet)),
            "The download didn't finish. Check your connection and try again."
        )
    }

    func testSuccessfulTransferMovesFileToDestination() throws {
        let body = try makeDownloadedFile()
        let outcome = OriginalFileExport.outcome(
            location: body, response: response(status: 200), error: nil, destination: destination
        )
        guard case .downloaded(let url) = outcome else { return XCTFail("Expected downloaded, got \(outcome)") }
        XCTAssertEqual(url, destination)
        XCTAssertEqual(try Data(contentsOf: url), Data("original".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: body.path))
    }

    func testMissingDownloadIsSaveFailure() {
        let outcome = OriginalFileExport.outcome(
            location: directory.appending(path: "missing"), response: response(status: 200), error: nil, destination: destination
        )
        guard case .saveFailed = outcome else { return XCTFail("Expected save failure, got \(outcome)") }
    }

    func testDestinationKeepsNameWhenFolderHasNone() {
        XCTAssertEqual(
            OriginalFileExport.availableDestination(for: "Movie.mkv", in: directory),
            directory.appending(path: "Movie.mkv")
        )
    }

    func testDestinationNumbersAroundExistingFiles() throws {
        try Data().write(to: directory.appending(path: "Movie.mkv"))
        try Data().write(to: directory.appending(path: "Movie 2.mkv"))
        XCTAssertEqual(
            OriginalFileExport.availableDestination(for: "Movie.mkv", in: directory),
            directory.appending(path: "Movie 3.mkv")
        )
    }

    func testDestinationNumbersNameWithoutExtension() throws {
        try Data().write(to: directory.appending(path: "README"))
        XCTAssertEqual(
            OriginalFileExport.availableDestination(for: "README", in: directory),
            directory.appending(path: "README 2")
        )
    }

    func testMoveIntoFolderNeverReplacesExistingFile() throws {
        let folder = directory.appending(path: "Picked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appending(path: "Movie.mkv"))
        let staged = try makeDownloadedFile()

        let saved = try OriginalFileExport.moveIntoFolder(staged, folder: folder, fileName: "Movie.mkv")

        XCTAssertEqual(saved, folder.appending(path: "Movie 2.mkv"))
        XCTAssertEqual(try Data(contentsOf: saved), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Movie.mkv")), Data("mine".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
    }

    private var destination: URL {
        directory.appending(path: "export").appending(path: "Movie.mkv")
    }

    private func makeDownloadedFile() throws -> URL {
        let url = directory.appending(path: "CFNetworkDownload.tmp")
        try Data("original".utf8).write(to: url)
        return url
    }

    private func response(status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://api.put.io/v2/files/1/download")!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}
