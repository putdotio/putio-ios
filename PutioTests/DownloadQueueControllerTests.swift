import Foundation
import os
import PutioSDK
import RealmSwift
import UIKit
import XCTest
@testable import Putio

final class DownloadQueuePolicyTests: XCTestCase {
    func testSharesOneFIFOLimitAcrossMedia() {
        let items = [
            DownloadQueueItem(id: 1, state: .queued, createdAt: Date(timeIntervalSince1970: 1)),
            DownloadQueueItem(id: 2, state: .queued, createdAt: Date(timeIntervalSince1970: 2)),
            DownloadQueueItem(id: 3, state: .queued, createdAt: Date(timeIntervalSince1970: 3))
        ]

        XCTAssertEqual(DownloadQueuePolicy.nextDownloadIDs(from: items, occupiedIDs: [], limit: 1), [1])
        XCTAssertEqual(DownloadQueuePolicy.nextDownloadIDs(from: items, occupiedIDs: [1], limit: 2), [2])
        XCTAssertEqual(
            DownloadQueuePolicy.overflowDownloadIDs(from: items, activeIDs: [1, 2, 3], limit: 1),
            [2, 3]
        )
        XCTAssertEqual(
            DownloadQueuePolicy.overflowDownloadIDs(
                from: [items[0], DownloadQueueItem(id: 4, state: .starting, createdAt: .distantFuture)],
                activeIDs: [1],
                limit: 1
            ),
            [4]
        )
    }

    func testRestorationAdmitsOldestActiveWorkAndRequeuesOverflow() {
        let items = [
            DownloadQueueItem(id: 1, state: .active, createdAt: Date(timeIntervalSince1970: 2)),
            DownloadQueueItem(id: 2, state: .starting, createdAt: Date(timeIntervalSince1970: 1)),
            DownloadQueueItem(id: 3, state: .queued, createdAt: Date(timeIntervalSince1970: 0)),
            DownloadQueueItem(id: 4, state: .active, createdAt: Date(timeIntervalSince1970: 3))
        ]

        let plan = DownloadQueuePolicy.restorationPlan(
            from: items,
            restoredIDs: [1, 2, 3],
            limit: 1
        )

        XCTAssertEqual(plan.admittedIDs, [2])
        XCTAssertEqual(plan.overflowIDs, [1, 4])
    }

    func testConcurrencyPreferencePersistsAllowedLimit() throws {
        let suiteName = "DownloadConcurrencyPreferenceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(DownloadConcurrencyPreference.limit(defaults: defaults), 3)
        DownloadConcurrencyPreference.setLimit(1, defaults: defaults)
        XCTAssertEqual(DownloadConcurrencyPreference.limit(defaults: defaults), 1)
        DownloadConcurrencyPreference.setLimit(99, defaults: defaults)
        XCTAssertEqual(DownloadConcurrencyPreference.limit(defaults: defaults), 1)
    }
}

final class DownloadQueueLifecyclePolicyTests: XCTestCase {
    func testBackgroundSessionRestorationRequiresSupportedIdentifierAndRealAPI() {
        XCTAssertTrue(
            DownloadQueueLifecyclePolicy.shouldRestoreBackgroundSession(
                identifier: DOWNLOAD_VIDEO_BACKGROUND_SESSION_IDENTIFIER,
                isMockAPIEnabled: false
            )
        )
        XCTAssertFalse(
            DownloadQueueLifecyclePolicy.shouldRestoreBackgroundSession(
                identifier: DOWNLOAD_VIDEO_BACKGROUND_SESSION_IDENTIFIER,
                isMockAPIEnabled: true
            )
        )
        XCTAssertFalse(
            DownloadQueueLifecyclePolicy.shouldRestoreBackgroundSession(
                identifier: "unsupported",
                isMockAPIEnabled: false
            )
        )
    }

    func testQueueStartsOnlyWhenRequestedOutsideMockMode() {
        XCTAssertTrue(DownloadQueueLifecyclePolicy.shouldStartQueue(requested: true, isMockAPIEnabled: false))
        XCTAssertFalse(DownloadQueueLifecyclePolicy.shouldStartQueue(requested: false, isMockAPIEnabled: false))
        XCTAssertFalse(DownloadQueueLifecyclePolicy.shouldStartQueue(requested: true, isMockAPIEnabled: true))
    }

    func testAccountChangeRequiresTwoDifferentKnownAccounts() {
        XCTAssertFalse(DownloadQueueLifecyclePolicy.accountDidChange(previousID: nil, currentID: 2))
        XCTAssertFalse(DownloadQueueLifecyclePolicy.accountDidChange(previousID: 2, currentID: 2))
        XCTAssertTrue(DownloadQueueLifecyclePolicy.accountDidChange(previousID: 1, currentID: 2))
    }

    func testCachedLaunchKnowsAccountOnlyWhenTheTokenOwnerIsTheCachedUser() {
        XCTAssertTrue(DownloadQueueLifecyclePolicy.cachedLaunchKnowsAccount(tokenOwnerID: 2, cachedUserID: 2))
        XCTAssertFalse(DownloadQueueLifecyclePolicy.cachedLaunchKnowsAccount(tokenOwnerID: 1, cachedUserID: 2))
        XCTAssertFalse(DownloadQueueLifecyclePolicy.cachedLaunchKnowsAccount(tokenOwnerID: nil, cachedUserID: 2))
        XCTAssertFalse(DownloadQueueLifecyclePolicy.cachedLaunchKnowsAccount(tokenOwnerID: nil, cachedUserID: nil))
    }

    func testUnsupportedBackgroundSessionCompletesImmediately() {
        let completed = expectation(description: "completion handler called")

        AppDelegate().application(
            UIApplication.shared,
            handleEventsForBackgroundURLSession: "unsupported"
        ) {
            completed.fulfill()
        }

        wait(for: [completed], timeout: 1)
    }
}

final class DownloadQueueAccountChangeTests: XCTestCase {
    private let audioPath = "putio_adm_402_account_change_test.mp3"
    private var originalConfiguration: Realm.Configuration!
    private var realm: Realm!
    private var heldDeletes = [() -> Void]()
    private var recordDeletesFail = false
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!
    private var audioURL: URL {
        DownloadSupport.absoluteDocumentsURL(for: audioPath)!
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: name)
        realm = try Realm()
        defaultsSuiteName = "DownloadQueueAccountChangeTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
        try realm.write {
            for (id, fileType) in [(401, Download.FileType.video), (402, .audio)] {
                realm.add(makeDownload(id: id, fileType: fileType))
            }
        }
        try Data("old account".utf8).write(to: audioURL)
        UserDefaults.standard.set(audioPath, forKey: "402")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: audioURL)
        UserDefaults.standard.removeObject(forKey: "402")
        heldDeletes = []
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        defaults = nil
        realm = nil
        Realm.Configuration.defaultConfiguration = originalConfiguration
        super.tearDown()
    }

    func testStartWaitsForEveryAccountChangeDelete() {
        let controller = makeController()

        controller.clearDownloadsForAccountChange()
        controller.start()

        XCTAssertEqual(heldDeletes.count, 2)
        XCTAssertFalse(controller.isEnabled)
        runHeldDelete(at: 0)
        XCTAssertFalse(controller.isEnabled)
        runHeldDelete(at: 1)
        XCTAssertTrue(controller.isEnabled)
    }

    func testAccountChangeHidesOldDownloadsBeforeTheirFilesAreDeleted() {
        let controller = makeController()

        controller.clearDownloadsForAccountChange()

        XCTAssertEqual(heldDeletes.count, 2)
        XCTAssertTrue(realm.objects(Download.self).isEmpty)
        XCTAssertNil(UserDefaults.standard.object(forKey: "402"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
    }

    func testPauseDuringAccountChangeKeepsTheQueueStopped() {
        let controller = makeController()

        controller.clearDownloadsForAccountChange()
        controller.start()
        controller.pause()
        runHeldDelete(at: 0)
        runHeldDelete(at: 1)

        XCTAssertFalse(controller.isEnabled)
    }

    func testDeferredAccountChangeCleanupKeepsAReplacementDownload() throws {
        let controller = makeController()

        controller.clearDownloadsForAccountChange()
        try realm.write { realm.add(makeDownload(id: 402, fileType: .audio)) }
        try Data("replacement".utf8).write(to: audioURL)
        UserDefaults.standard.set(audioPath, forKey: "402")
        runHeldDelete(at: 0)
        runHeldDelete(at: 1)

        realm.refresh()
        XCTAssertNotNil(realm.object(ofType: Download.self, forPrimaryKey: 402))
        XCTAssertEqual(UserDefaults.standard.string(forKey: "402"), audioPath)
        XCTAssertEqual(try Data(contentsOf: audioURL), Data("replacement".utf8))
    }

    func testFailedRecordDeleteKeepsFilesAndTheQueueStoppedUntilCleanupSucceeds() {
        recordDeletesFail = true
        let controller = makeController()

        controller.clearDownloadsForAccountChange()
        controller.start()

        XCTAssertTrue(heldDeletes.isEmpty)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertEqual(realm.objects(Download.self).count, 2)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "402"), audioPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))

        recordDeletesFail = false
        let relaunched = makeController()
        let creationDuringPendingCleanup = relaunched.recordCreationWillStart(id: 403)
        XCTAssertFalse(relaunched.isRecordCreationCurrent(creationDuringPendingCleanup))
        relaunched.recordCreationDidFinish(id: 403, outcome: .notWritten)
        relaunched.start()
        XCTAssertEqual(heldDeletes.count, 2)
        let creationAfterCleanup = relaunched.recordCreationWillStart(id: 403)
        XCTAssertTrue(relaunched.isRecordCreationCurrent(creationAfterCleanup))
        relaunched.recordCreationDidFinish(id: 403, outcome: .notWritten)
        XCTAssertFalse(relaunched.isEnabled)
        runHeldDelete(at: 0)
        runHeldDelete(at: 1)

        realm.refresh()
        XCTAssertTrue(relaunched.isEnabled)
        XCTAssertTrue(realm.objects(Download.self).isEmpty)
        XCTAssertNil(UserDefaults.standard.object(forKey: "402"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
    }

    func testTheNoAccountMarkerSurvivesAFailedCleanupAndClearsOnTheRetry() {
        PutioRealm.setDownloadsHaveNoAccount(true, defaults: defaults)
        let controller = makeController()

        recordDeletesFail = true
        controller.clearDownloadsForAccountChange()
        XCTAssertTrue(PutioRealm.downloadsHaveNoAccount(defaults: defaults))

        recordDeletesFail = false
        controller.start()
        XCTAssertFalse(PutioRealm.downloadsHaveNoAccount(defaults: defaults))
    }

    func testPendingCleanupRefusesNewDownloadsUntilARetrySucceeds() throws {
        recordDeletesFail = true
        let controller = makeController()
        controller.clearDownloadsForAccountChange()
        controller.start()
        try realm.write { realm.object(ofType: Download.self, forPrimaryKey: 401)?.state = .active }

        XCTAssertFalse(controller.prepareRecordCreation())
        _ = controller.recordCreationWillStart(id: 401)
        controller.recordCreationDidFinish(id: 401, outcome: .notWritten)
        realm.refresh()
        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: 401)?.state, .active)

        recordDeletesFail = false
        XCTAssertTrue(controller.prepareRecordCreation())
        let creation = controller.recordCreationWillStart(id: 403)
        XCTAssertTrue(controller.isRecordCreationCurrent(creation))
        controller.recordCreationDidFinish(id: 403, outcome: .notWritten)
        runHeldDelete(at: 0)
        runHeldDelete(at: 1)

        realm.refresh()
        XCTAssertTrue(realm.objects(Download.self).isEmpty)
        XCTAssertTrue(controller.isEnabled)
    }

    func testFailedMoveAsideDeletesTheFileInPlace() throws {
        let readOnlyDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AccountChangeAside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDirectory, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDirectory.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDirectory.path)
            try? FileManager.default.removeItem(at: readOnlyDirectory)
        }

        let location = DownloadSupport.moveAsideForDeletion(.resolved(audioURL), asideDirectory: readOnlyDirectory)

        XCTAssertEqual(DownloadSupport.deleteLocalFile(at: location, context: #function), .removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
    }

    private func makeController() -> DownloadQueueController {
        DownloadQueueController(
            scheduleFileDeletion: { [unowned self] in heldDeletes.append($0) },
            deleteDownloadRecords: { [unowned self] realm in
                !recordDeletesFail && DownloadSupport.write(realm, context: "DownloadQueueAccountChangeTests") {
                    realm.delete(realm.objects(Download.self))
                }
            },
            defaults: defaults
        )
    }

    private func makeDownload(id: Int, fileType: Download.FileType) -> Download {
        let download = Download()
        download.id = id
        download.fileType = fileType
        download.state = .completed
        download.createdAt = Date()
        return download
    }

    private func runHeldDelete(at index: Int) {
        heldDeletes[index]()
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 1)
    }
}

final class DownloadPersistencePolicyTests: XCTestCase {
    func testPersistenceRetriesOnceAndReturnsFinalResult() {
        var attempts = 0
        XCTAssertTrue(DownloadSupport.performWithOneRetry {
            attempts += 1
            return attempts == 2
        })
        XCTAssertEqual(attempts, 2)

        attempts = 0
        XCTAssertFalse(DownloadSupport.performWithOneRetry {
            attempts += 1
            return false
        })
        XCTAssertEqual(attempts, 2)
    }

    func testCompletionReleasesSlotOnlyAfterPersistence() {
        var releases = 0

        XCTAssertFalse(DownloadSupport.releaseAfterPersistence(false) { releases += 1 })
        XCTAssertEqual(releases, 0)
        XCTAssertTrue(DownloadSupport.releaseAfterPersistence(true) { releases += 1 })
        XCTAssertEqual(releases, 1)
    }
}

final class DownloadArtifactTests: XCTestCase {
    func testReplacementPreservesExistingFileOnCopyFailure() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArtifactCopyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source")
        let destination = directory.appendingPathComponent("destination")
        try Data("complete".utf8).write(to: source)

        XCTAssertNil(DownloadSupport.copyDownloadedArtifact(from: source, to: destination))
        XCTAssertNotNil(
            DownloadSupport.copyDownloadedArtifact(
                from: directory.appendingPathComponent("missing"),
                to: destination
            )
        )
        XCTAssertEqual(try Data(contentsOf: destination), Data("complete".utf8))
    }

    func testReplacementReplacesExistingFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArtifactReplacementTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source")
        let destination = directory.appendingPathComponent("destination")
        try Data("new".utf8).write(to: source)
        try Data("old".utf8).write(to: destination)

        XCTAssertNil(DownloadSupport.copyDownloadedArtifact(from: source, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), Data("new".utf8))
    }

    func testHTTPErrorBodyIsNotSavedAsArtifact() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArtifactStatusTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source")
        let destination = directory.appendingPathComponent("destination")
        let url = try XCTUnwrap(URL(string: "https://api.put.io/v2/files/1/stream"))
        let response = { (statusCode: Int) in
            HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil)
        }
        try Data("{\"error_type\":\"NotFound\"}".utf8).write(to: source)

        let error = DownloadSupport.saveDownloadedArtifact(response: response(404), from: source, to: destination)

        XCTAssertEqual(error as? DownloadSupport.ArtifactSaveError, .httpStatus(404))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))

        try Data("audio".utf8).write(to: source, options: .atomic)
        XCTAssertNil(DownloadSupport.saveDownloadedArtifact(response: response(200), from: source, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), Data("audio".utf8))
    }
}

final class AudioDownloadManagerTests: XCTestCase {
    private var originalConfiguration: Realm.Configuration!
    private var realm: Realm!
    private var session: URLSession!

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: name)
        realm = try Realm()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubAudioURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        session = nil
        realm = nil
        Realm.Configuration.defaultConfiguration = originalConfiguration
        super.tearDown()
    }

    func testRestoredFinishedTaskCompletesItsActiveDownload() throws {
        let suspendedID = 9_005_385
        let finishedID = 9_005_386
        let cancelledID = 9_005_387
        for id in [suspendedID, finishedID, cancelledID] { try addDownload(id: id, state: .active) }
        let suspended = try makeTask(id: suspendedID)
        let finished = try makeTask(id: finishedID)
        let cancelled = try makeTask(id: cancelledID)
        finished.resume()
        cancelled.cancel()
        wait(for: [completion(of: finished), completion(of: cancelled)], timeout: 10)
        XCTAssertNil(finished.error)
        XCTAssertNotNil(cancelled.error)
        let manager = AudioDownloadManager.sharedInstance

        XCTAssertEqual(manager.restore([suspended, finished, cancelled]), [suspendedID, finishedID])

        manager.urlSession(session, downloadTask: finished, didFinishDownloadingTo: try makeFinishedFile())
        manager.urlSession(session, task: finished, didCompleteWithError: nil)

        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: finishedID)?.state, .completed)
        let savedURL = try XCTUnwrap(manager.getLocalFileURL(for: finishedID))
        XCTAssertEqual(try Data(contentsOf: savedURL), Data("audio".utf8))
    }

    func testUnmappedTaskCancelledBySystemLeavesItsDownloadForRequeue() throws {
        let id = 9_005_384
        try addDownload(id: id, state: .active)
        let task = try makeTask(id: id)

        AudioDownloadManager.sharedInstance.urlSession(
            session,
            task: task,
            didCompleteWithError: Self.forceQuitCancellation
        )

        let download = try XCTUnwrap(realm.object(ofType: Download.self, forPrimaryKey: id))
        XCTAssertEqual(download.state, .active)
        XCTAssertEqual(download.message, "")
    }

    func testUnmappedFinishedTaskCompletesItsActiveDownload() throws {
        let id = 9_005_381
        try addDownload(id: id, state: .active)
        let task = try makeTask(id: id)
        task.resume()
        wait(for: [completion(of: task)], timeout: 10)
        let location = try makeFinishedFile()
        let manager = AudioDownloadManager.sharedInstance

        manager.urlSession(session, downloadTask: task, didFinishDownloadingTo: location)
        manager.urlSession(session, task: task, didCompleteWithError: nil)

        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: id)?.state, .completed)
        let savedURL = try XCTUnwrap(manager.getLocalFileURL(for: id))
        XCTAssertEqual(try Data(contentsOf: savedURL), Data("audio".utf8))
    }

    func testUnmappedFinishedTaskWithoutActiveDownloadDeletesItsFile() throws {
        let stoppedID = 9_005_382
        let missingID = 9_005_383
        try addDownload(id: stoppedID, state: .stopped)
        let manager = AudioDownloadManager.sharedInstance

        for id in [stoppedID, missingID] {
            let task = try makeTask(id: id)
            let location = try makeFinishedFile()

            manager.urlSession(session, downloadTask: task, didFinishDownloadingTo: location)
            manager.urlSession(session, task: task, didCompleteWithError: nil)

            XCTAssertFalse(FileManager.default.fileExists(atPath: location.path))
            XCTAssertNil(manager.getLocalFileURL(for: id))
        }
        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: stoppedID)?.state, .stopped)
        XCTAssertNil(realm.object(ofType: Download.self, forPrimaryKey: missingID))
    }

    func testOnlyAllowlistedMIMETypesGetAFileExtension() {
        let expected: [(mimeType: String?, fileExtension: String?)] = [
            ("audio/mpeg", "mp3"),
            ("audio/mp4", "m4a"),
            ("audio/aac", "m4a"),
            ("audio/x-m4a", "m4a"),
            ("audio/flac", "flac"),
            ("audio/wav", "wav"),
            ("audio/x-wav", "wav"),
            ("audio/x-matroska", nil),
            ("audio/ogg", nil),
            ("application/octet-stream", nil),
            (nil, nil)
        ]
        for (mimeType, fileExtension) in expected {
            XCTAssertEqual(AudioDownloadManager.fileExtension(forMIMEType: mimeType), fileExtension, mimeType ?? "missing")
        }
    }

    func testFinishedDownloadFailsUnlessItsMIMETypeIsAllowlisted() throws {
        let mp3ID = 9_005_401
        let matroskaID = 9_005_402
        let notFoundID = 9_005_403
        for id in [mp3ID, matroskaID, notFoundID] { try addDownload(id: id, state: .active) }
        let tasks = [
            try makeTask(id: mp3ID, contentType: "audio/mpeg"),
            try makeTask(id: matroskaID, contentType: "audio/x-matroska"),
            try makeTask(id: notFoundID, contentType: "application/json", statusCode: 404)
        ]
        tasks.forEach { $0.resume() }
        wait(for: tasks.map(completion(of:)), timeout: 10)
        let manager = AudioDownloadManager.sharedInstance

        for task in tasks {
            manager.urlSession(session, downloadTask: task, didFinishDownloadingTo: try makeFinishedFile())
            manager.urlSession(session, task: task, didCompleteWithError: nil)
        }

        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: mp3ID)?.state, .completed)
        XCTAssertEqual(manager.getLocalFileURL(for: mp3ID)?.pathExtension, "mp3")
        let matroska = try XCTUnwrap(realm.object(ofType: Download.self, forPrimaryKey: matroskaID))
        XCTAssertEqual(matroska.state, .failed)
        XCTAssertEqual(matroska.message, "This audio format can't be played offline.")
        XCTAssertNil(manager.getLocalFileURL(for: matroskaID))
        let notFound = try XCTUnwrap(realm.object(ofType: Download.self, forPrimaryKey: notFoundID))
        XCTAssertEqual(notFound.state, .failed)
        XCTAssertEqual(notFound.message, "Download failed. Tap to retry.")
    }

    func testUnplayableDownloadStopsAtItsFirstProgressCallback() throws {
        let mp3ID = 9_005_404
        let matroskaID = 9_005_405
        for id in [mp3ID, matroskaID] { try addDownload(id: id, state: .active) }
        let mp3 = try makeTask(id: mp3ID, contentType: "audio/mpeg", finishes: false)
        let matroska = try makeTask(id: matroskaID, contentType: "audio/x-matroska", finishes: false)
        let tasks = [mp3, matroska]
        tasks.forEach { $0.resume() }
        wait(for: tasks.map(responseArrival(of:)), timeout: 10)
        let manager = AudioDownloadManager.sharedInstance
        XCTAssertEqual(manager.restore(tasks), [mp3ID, matroskaID])

        for task in tasks {
            manager.urlSession(session, downloadTask: task, didWriteData: 5, totalBytesWritten: 5, totalBytesExpectedToWrite: 600_000_000)
        }

        XCTAssertEqual(mp3.state, .suspended)
        wait(for: [completion(of: matroska)], timeout: 10)
        XCTAssertEqual((matroska.error as? URLError)?.code, .cancelled)
        manager.urlSession(session, task: matroska, didCompleteWithError: matroska.error)
        let download = try XCTUnwrap(realm.object(ofType: Download.self, forPrimaryKey: matroskaID))
        XCTAssertEqual(download.state, .failed)
        XCTAssertEqual(download.message, "This audio format can't be played offline.")
    }

    private static let forceQuitCancellation = NSError(
        domain: NSURLErrorDomain,
        code: NSURLErrorCancelled,
        userInfo: [NSURLErrorBackgroundTaskCancelledReasonKey: NSURLErrorCancelledReasonUserForceQuitApplication]
    )

    private func addDownload(id: Int, state: Download.State) throws {
        let download = Download()
        download.id = id
        download.name = "Background Episode"
        download.fileType = .audio
        download.state = state
        download.createdAt = Date()
        try realm.write { realm.add(download) }
    }

    private func makeTask(
        id: Int,
        contentType: String = "audio/mpeg",
        statusCode: Int = 200,
        finishes: Bool = true
    ) throws -> URLSessionDownloadTask {
        var components = try XCTUnwrap(URLComponents(string: "https://example.com/\(id)"))
        components.queryItems = [
            URLQueryItem(name: "content_type", value: contentType),
            URLQueryItem(name: "status_code", value: String(statusCode)),
            URLQueryItem(name: "finishes", value: String(finishes))
        ]
        let task = session.downloadTask(with: try XCTUnwrap(components.url))
        task.taskDescription = String(id)
        addTeardownBlock {
            let manager = AudioDownloadManager.sharedInstance
            manager.discardDownload(id: id)
            if let url = manager.getLocalFileURL(for: id) {
                try? FileManager.default.removeItem(at: url)
            }
            UserDefaults.standard.removeObject(forKey: String(id))
        }
        return task
    }

    private func completion(of task: URLSessionTask) -> XCTestExpectation {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in task.state == .completed },
            object: nil
        )
        expectation.expectationDescription = "task \(task.taskDescription ?? "") completed"
        return expectation
    }

    private func responseArrival(of task: URLSessionTask) -> XCTestExpectation {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in task.response != nil },
            object: nil
        )
        expectation.expectationDescription = "task \(task.taskDescription ?? "") received its response"
        return expectation
    }

    private func makeFinishedFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudioDownloadManagerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let location = directory.appendingPathComponent("download.tmp")
        try Data("audio".utf8).write(to: location)
        return location
    }
}

final class DownloadCreationTests: XCTestCase {
    private var originalConfiguration: Realm.Configuration!
    private var realm: Realm!

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: name)
        realm = try Realm()
    }

    override func tearDown() {
        realm = nil
        Realm.Configuration.defaultConfiguration = originalConfiguration
        super.tearDown()
    }

    func testVideoCreateDownloadDoesNotWaitOnTheRealmWriteLock() throws {
        try assertCreateDownloadLeavesMainThread(id: 9_004_991, fileType: "VIDEO") {
            VideoDownloadManager.sharedInstance.createDownload(from: $0)
        }
    }

    func testAudioCreateDownloadDoesNotWaitOnTheRealmWriteLock() throws {
        try assertCreateDownloadLeavesMainThread(id: 9_004_992, fileType: "AUDIO") {
            AudioDownloadManager.sharedInstance.createDownload(from: $0)
        }
    }

    private func assertCreateDownloadLeavesMainThread(
        id: Int,
        fileType: String,
        create: (PutioFile) -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let putioFile = try makePutioFile(id: id, fileType: fileType)
        let configuration = Realm.Configuration.defaultConfiguration
        let lockHeld = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        let holderOutcome = OSAllocatedUnfairLock(initialState: WriteLockHolderOutcome.openFailed)
        Thread {
            defer { released.signal() }
            guard let holder = try? Realm(configuration: configuration) else { lockHeld.signal(); return }
            holder.beginWrite()
            lockHeld.signal()
            let outcome: WriteLockHolderOutcome = release.wait(timeout: .now() + 3) == .timedOut ? .timedOut : .released
            try? holder.commitWrite()
            holderOutcome.withLock { $0 = outcome }
        }.start()
        lockHeld.wait()

        create(putioFile)

        release.signal()
        released.wait()
        XCTAssertEqual(holderOutcome.withLock { $0 }, .released, "createDownload waited on the Realm write lock on the main thread", file: file, line: line)
        DownloadSupport.recordQueue.sync {}
        realm.refresh()
        XCTAssertNotNil(
            realm.object(ofType: Download.self, forPrimaryKey: id),
            "createDownload left its Realm write for a later main-thread turn",
            file: file,
            line: line
        )
        drainMainQueue()
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: String(id)) }
    }

    func testAccountChangeDropsADownloadStillBeingCreated() throws {
        let id = 9_004_993
        let putioFile = try makePutioFile(id: id, fileType: "VIDEO")
        let writeMayRun = DispatchSemaphore(value: 0)
        DownloadSupport.recordQueue.async { writeMayRun.wait() }

        VideoDownloadManager.sharedInstance.createDownload(from: putioFile)
        DownloadQueueController.sharedInstance.clearDownloadsForAccountChange()
        writeMayRun.signal()
        DownloadSupport.recordQueue.sync {}
        drainMainQueue()

        realm.refresh()
        XCTAssertNil(realm.object(ofType: Download.self, forPrimaryKey: id))
    }

    func testCancellingDropsARedownloadStillBeingCreated() throws {
        let id = 9_004_994
        let putioFile = try makePutioFile(id: id, fileType: "VIDEO")
        let existing = try XCTUnwrap(Download(file: putioFile, url: ""))
        existing.state = .failed
        try realm.write { realm.add(existing) }
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: String(id)) }
        let writeMayRun = DispatchSemaphore(value: 0)
        DownloadSupport.recordQueue.async { writeMayRun.wait() }

        VideoDownloadManager.sharedInstance.createDownload(from: putioFile)
        VideoDownloadManager.sharedInstance.cancelDownload(id: id)
        writeMayRun.signal()
        DownloadSupport.recordQueue.sync {}
        drainMainQueue()

        realm.refresh()
        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: id)?.state, .stopped)
    }

    func testDeletingARedownloadBetweenItsCommitAndCompletionRemovesIt() throws {
        let id = 9_004_995
        let putioFile = try makePutioFile(id: id, fileType: "VIDEO")
        let existing = try XCTUnwrap(Download(file: putioFile, url: ""))
        existing.state = .failed
        try realm.write { realm.add(existing) }
        let partialAsset = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadCreationTests-\(UUID().uuidString).movpkg", isDirectory: true)
        try FileManager.default.createDirectory(at: partialAsset, withIntermediateDirectories: true)
        UserDefaults.standard.set(try partialAsset.bookmarkData(), forKey: String(id))
        addTeardownBlock {
            UserDefaults.standard.removeObject(forKey: String(id))
            try? FileManager.default.removeItem(at: partialAsset)
        }
        var createdCount = 0

        XCTAssertTrue(createVideoRecord(id: id, file: putioFile) { createdCount += 1 })
        DownloadSupport.recordQueue.sync {}
        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: id)?.state, .failed)
        let deleted = expectation(description: "deletion finished")
        var didDelete = false
        VideoDownloadManager.sharedInstance.deleteDownload(id: id) {
            didDelete = $0
            deleted.fulfill()
        }
        wait(for: [deleted], timeout: 10)
        drainMainQueue()
        DownloadSupport.recordQueue.sync {}

        realm.refresh()
        XCTAssertTrue(didDelete)
        XCTAssertNil(realm.object(ofType: Download.self, forPrimaryKey: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialAsset.path))
        XCTAssertNil(UserDefaults.standard.object(forKey: String(id)))
        XCTAssertEqual(createdCount, 0)
    }

    func testAFailedDeleteOfARedownloadBetweenItsCommitAndCompletionKeepsTheRow() throws {
        let id = 9_004_999
        let putioFile = try makePutioFile(id: id, fileType: "VIDEO")
        let existing = try XCTUnwrap(Download(file: putioFile, url: ""))
        existing.state = .failed
        try realm.write { realm.add(existing) }
        UserDefaults.standard.set("unresolvable bookmark", forKey: String(id))
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: String(id)) }

        XCTAssertTrue(createVideoRecord(id: id, file: putioFile) {})
        DownloadSupport.recordQueue.sync {}
        let deleted = expectation(description: "deletion finished")
        var didDelete = true
        VideoDownloadManager.sharedInstance.deleteDownload(id: id) {
            didDelete = $0
            deleted.fulfill()
        }
        wait(for: [deleted], timeout: 10)
        drainMainQueue()
        DownloadSupport.recordQueue.sync {}

        realm.refresh()
        XCTAssertFalse(didDelete)
        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: id)?.state, .stopped)
        XCTAssertNotNil(UserDefaults.standard.object(forKey: String(id)))
    }

    func testASignOutBetweenCommitAndCompletionCapturesNothing() throws {
        let id = 9_004_998
        let putioFile = try makePutioFile(id: id, fileType: "VIDEO")
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: String(id)) }
        var createdCount = 0

        XCTAssertTrue(createVideoRecord(id: id, file: putioFile) { createdCount += 1 })
        DownloadSupport.recordQueue.sync {}
        AccountNoticeStore.shared.clear()
        drainMainQueue()

        realm.refresh()
        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: id)?.state, .queued)
        XCTAssertEqual(createdCount, 0)
    }

    func testAccountChangeBetweenCommitAndCompletionCapturesNothing() throws {
        let id = 9_004_996
        let putioFile = try makePutioFile(id: id, fileType: "VIDEO")
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: String(id)) }
        var createdCount = 0

        XCTAssertTrue(createVideoRecord(id: id, file: putioFile) { createdCount += 1 })
        DownloadSupport.recordQueue.sync {}
        DownloadQueueController.sharedInstance.clearDownloadsForAccountChange()
        drainMainQueue()
        DownloadSupport.recordQueue.sync {}

        realm.refresh()
        XCTAssertNil(realm.object(ofType: Download.self, forPrimaryKey: id))
        XCTAssertEqual(createdCount, 0)
    }

    func testAStaleCreationKeepsANewerCreationsRecord() throws {
        let id = 9_004_997
        let putioFile = try makePutioFile(id: id, fileType: "VIDEO")
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: String(id)) }
        var createdCount = 0

        XCTAssertTrue(createVideoRecord(id: id, file: putioFile) { createdCount += 1 })
        DownloadSupport.recordQueue.sync {}
        DownloadQueueController.sharedInstance.invalidateRecordCreations(id: id)
        XCTAssertTrue(createVideoRecord(id: id, file: putioFile) { createdCount += 1 })
        DownloadSupport.recordQueue.sync {}
        drainMainQueue()
        DownloadSupport.recordQueue.sync {}

        realm.refresh()
        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: id)?.state, .queued)
        XCTAssertEqual(createdCount, 1)
    }

    func testDeletingAStaleCreationKeepsARedownloadCommittedBeforeTheDeleteRuns() throws {
        let id = 9_005_000
        let putioFile = try makePutioFile(id: id, fileType: "VIDEO")
        let existing = try XCTUnwrap(Download(file: putioFile, url: ""))
        existing.state = .failed
        try realm.write { realm.add(existing) }
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: String(id)) }
        var createdCount = 0

        XCTAssertTrue(createVideoRecord(id: id, file: putioFile) { createdCount += 1 })
        DownloadSupport.recordQueue.sync {}
        let deletionMayRun = DispatchSemaphore(value: 0)
        DownloadSupport.deletionQueue.async { deletionMayRun.wait() }
        let deleted = expectation(description: "deletion finished")
        var didDelete = false
        VideoDownloadManager.sharedInstance.deleteDownload(id: id) {
            didDelete = $0
            deleted.fulfill()
        }
        XCTAssertTrue(createVideoRecord(id: id, file: putioFile) { createdCount += 1 })
        DownloadSupport.recordQueue.sync {}
        deletionMayRun.signal()
        wait(for: [deleted], timeout: 10)
        drainMainQueue()
        DownloadSupport.recordQueue.sync {}

        realm.refresh()
        XCTAssertTrue(didDelete)
        XCTAssertEqual(realm.object(ofType: Download.self, forPrimaryKey: id)?.state, .queued)
        XCTAssertEqual(createdCount, 1)
    }

    func testARecordFallsBackToTheFileSizeWhenTheMP4SizeIsMissing() throws {
        let cases: [(fields: [String: Any], size: Int64)] = [
            (["is_mp4_available": true], 1024),
            (["is_mp4_available": true, "mp4_size": 512], 512),
            (["is_mp4_available": false, "mp4_size": 512], 1024)
        ]
        for (fields, size) in cases {
            let file = try makePutioFile(id: 9_004_990, fileType: "VIDEO", fields: fields)
            XCTAssertEqual(Download(file: file, url: "")?.size, size, "\(fields)")
        }
    }

    private func createVideoRecord(id: Int, file: PutioFile, didCreate: @escaping () -> Void) -> Bool {
        DownloadSupport.createRecord(
            id: id,
            context: "DownloadCreationTests",
            makeDownload: { Download(file: file, url: "") },
            didCreate: didCreate
        )
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 10)
    }

    private func makePutioFile(id: Int, fileType: String, fields: [String: Any] = [:]) throws -> PutioFile {
        try JSONDecoder().decode(PutioFile.self, from: JSONSerialization.data(withJSONObject: ([
            "id": id,
            "name": "Episode",
            "icon": "file",
            "parent_id": 1,
            "file_type": fileType,
            "size": 1024,
            "created_at": "2026-04-20T00:00:00Z",
            "updated_at": "2026-04-20T00:00:00Z",
            "is_shared": false,
            "start_from": 0
        ] as [String: Any]).merging(fields) { _, new in new }))
    }
}

private enum WriteLockHolderOutcome {
    case openFailed
    case released
    case timedOut
}

private final class StubAudioURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let contentType = query.first(where: { $0.name == "content_type" })?.value,
              let statusCode = query.first(where: { $0.name == "status_code" })?.value.flatMap(Int.init),
              let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": contentType]
              )
        else { return }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("audio".utf8))
        if query.contains(URLQueryItem(name: "finishes", value: "true")) {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

final class BackgroundDownloadSessionEventsTests: XCTestCase {
    func testFinishBeforeRegistrationStillCompletes() {
        let identifier = "BackgroundSessionTests-\(UUID().uuidString)"
        let completed = expectation(description: "completion handler called")

        BackgroundDownloadSessionEvents.finish(identifier: identifier, applicationState: .background)
        BackgroundDownloadSessionEvents.register(identifier: identifier) { completed.fulfill() }

        wait(for: [completed], timeout: 1)
    }
}

final class LegacyInstallCleanupTests: XCTestCase {
    func testFirstLaunchDropsTheLegacyURLCache() throws {
        let suiteName = "LegacyInstallCleanupTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let directory = FileManager.default.temporaryDirectory.appending(path: suiteName)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
        // On disk only, as 2.58.0 left it, with the token in the URL as 2.58.0 sent it.
        let cache = URLCache(memoryCapacity: 0, diskCapacity: 10_000_000, directory: directory)
        let token = "synthetic-token-\(UUID().uuidString)"
        let url = try XCTUnwrap(URL(string: "https://api.put.io/v2/files/list?oauth_token=\(token)"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Cache-Control": "max-age=3600"]))
        let request = URLRequest(url: url)
        cache.storeCachedResponse(CachedURLResponse(response: response, data: Data("{}".utf8)), for: request)
        let tokenOnDisk = {
            let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
            return files.contains { (try? Data(contentsOf: $0))?.range(of: Data(token.utf8)) != nil }
        }
        wait(for: [eventually("the response reaches disk", tokenOnDisk)], timeout: 10)

        LegacyInstallCleanup.runOnce(defaults: defaults, urlCache: cache)

        wait(for: [
            eventually("the response is gone") { cache.cachedResponse(for: request) == nil },
            eventually("the token is gone from disk") { !tokenOnDisk() },
            eventually("the cleanup is marked done") { defaults.bool(forKey: LegacyInstallCleanup.didRunKey) }
        ], timeout: 10)
    }

    private func eventually(_ description: String, _ condition: @escaping () -> Bool) -> XCTestExpectation {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        expectation.expectationDescription = description
        return expectation
    }
}

final class DownloadRestartTests: XCTestCase {
    func testRestartAnswerIgnoresDownloadDeletedWhileFileLookupRuns() throws {
        let realm = try Realm(configuration: Realm.Configuration(inMemoryIdentifier: #function))
        let download = Download()
        download.id = 112
        download.state = .stopped
        try realm.write { realm.add(download) }

        var requestedID: Int?
        var answer: ((Result<PutioFile, PutioSDKError>) -> Void)?
        RestartingDownloadPresenter().restartDownload(download) { id, completion in
            requestedID = id
            answer = completion
        }
        try realm.write { realm.delete(download) }

        let file = try JSONDecoder().decode(PutioFile.self, from: JSONSerialization.data(withJSONObject: [
            "id": 112,
            "name": "Episode",
            "icon": "file",
            "parent_id": 1,
            "file_type": "VIDEO",
            "size": 1024,
            "created_at": "2026-04-20T00:00:00Z",
            "updated_at": "2026-04-20T00:00:00Z",
            "is_shared": false
        ]))
        answer?(.success(file))

        XCTAssertEqual(requestedID, 112)
        XCTAssertTrue(download.isInvalidated)
    }
}

private final class RestartingDownloadPresenter: UIViewController, DownloadedFilePresenter {}

final class DownloadDeletionFlowTests: XCTestCase {
    private var realm: Realm!
    private var viewController: DeletingDownloadsViewController!
    private var rows: SingleRowDataSource!
    private var window: UIWindow!

    override func setUpWithError() throws {
        realm = try Realm(configuration: Realm.Configuration(inMemoryIdentifier: name))
        viewController = DeletingDownloadsViewController()
        rows = SingleRowDataSource()
        let tableView = UITableView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        tableView.dataSource = rows
        viewController.view.addSubview(tableView)
        viewController.tableView = tableView
        viewController.downloads = realm.objects(Download.self).sorted(byKeyPath: "createdAt")
        window = UIWindow(frame: tableView.frame)
        window.rootViewController = viewController
        window.isHidden = false
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        super.tearDown()
    }

    func testSwipeDeletionSurvivesRowRemovalWhileConfirmationIsPending() throws {
        let download = try addCompletedDownload(id: 301, name: "Pending Episode")
        var confirmedResults = [Bool]()
        let confirmation = try presentConfirmation { confirmedResults.append($0) }
        try realm.write { realm.delete(download) }

        try tap(NSLocalizedString("Delete", comment: ""), in: confirmation)

        XCTAssertEqual(confirmation.title, String(
            format: NSLocalizedString("Are you sure you want to delete %@?", comment: ""),
            "Pending Episode"
        ))
        XCTAssertEqual(confirmedResults, [true])
        XCTAssertEqual(viewController.presentedAlerts.count, 1)

        let cancelled = try addCompletedDownload(id: 302, name: "Cancelled Episode")
        var cancelledResults = [Bool]()
        let cancellation = try presentConfirmation { cancelledResults.append($0) }
        try realm.write { realm.delete(cancelled) }

        try tap(NSLocalizedString("Cancel", comment: ""), in: cancellation)

        XCTAssertEqual(cancelledResults, [false])
    }

    func testSwipeDeletionReturnsBeforeDiskWorkAndFinishesOnce() throws {
        try addCompletedDownload(id: 303, name: "Slow Episode")
        var pendingDeletion: ((Bool) -> Void)?
        viewController.deleteDownload = { id, fileType, completion in
            XCTAssertEqual(id, 303)
            XCTAssertEqual(fileType, .video)
            pendingDeletion = completion
        }
        var results = [Bool]()
        let confirmation = try presentConfirmation { results.append($0) }

        try tap(NSLocalizedString("Delete", comment: ""), in: confirmation)

        XCTAssertTrue(results.isEmpty)
        pendingDeletion?(false)
        XCTAssertEqual(results, [false])
        XCTAssertEqual(
            viewController.presentedAlerts.last?.title,
            NSLocalizedString("Couldn't Delete 1 Download", comment: "")
        )
    }

    func testBulkDeletionCallsManagersOnMainAndFinishes() {
        let items = [
            DownloadDeletionItem(id: 304, name: "First", fileType: .video),
            DownloadDeletionItem(id: 305, name: "Second", fileType: .audio)
        ]
        var calledOnMain = [Bool]()
        viewController.deleteDownload = { _, _, completion in
            calledOnMain.append(Thread.isMainThread)
            DispatchQueue.main.async { completion(true) }
        }

        viewController.deleteSelectedDownloads(items)

        let finished = expectation(for: NSPredicate { _, _ in
            self.viewController.isDeletingSelectedDownloads == false
        }, evaluatedWith: nil)
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(calledOnMain, [true, true])
        XCTAssertTrue(viewController.tableView.isUserInteractionEnabled)
    }

    @discardableResult
    private func addCompletedDownload(id: Int, name: String) throws -> Download {
        let download = Download()
        download.id = id
        download.name = name
        download.state = .completed
        download.fileType = .video
        download.createdAt = Date()
        try realm.write { realm.add(download) }
        viewController.tableView.reloadData()
        viewController.tableView.layoutIfNeeded()
        return download
    }

    private func presentConfirmation(_ handler: @escaping (Bool) -> Void) throws -> UIAlertController {
        let action = viewController.contextualDeleteAction(forRowAtIndexPath: IndexPath(row: 0, section: 0))
        let presentedCount = viewController.presentedAlerts.count
        action.handler(action, UIView()) { handler($0) }
        XCTAssertEqual(viewController.presentedAlerts.count, presentedCount + 1)
        return try XCTUnwrap(viewController.presentedAlerts.last)
    }

    private func tap(_ title: String, in alert: UIAlertController) throws {
        typealias AlertHandler = @convention(block) (UIAlertAction) -> Void
        let action = try XCTUnwrap(alert.actions.first { $0.title == title })
        let block = try XCTUnwrap(action.value(forKey: "handler") as AnyObject?)
        unsafeBitCast(block, to: AlertHandler.self)(action)
    }
}

private final class DeletingDownloadsViewController: DownloadsViewController {
    var presentedAlerts = [UIAlertController]()

    override func viewDidLoad() {}

    override func present(
        _ viewControllerToPresent: UIViewController,
        animated flag: Bool,
        completion: (() -> Void)? = nil
    ) {
        if let alert = viewControllerToPresent as? UIAlertController {
            presentedAlerts.append(alert)
        }
        completion?()
    }
}

private final class SingleRowDataSource: NSObject, UITableViewDataSource {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        UITableViewCell()
    }
}
