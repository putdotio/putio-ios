import Foundation
import PutioCore
import XCTest

@testable import Putio

@MainActor
final class SignOutRemovalTests: XCTestCase {
  func testRecoveryCancelsAndDrainsOnlyTheOriginalAccountsTasks() async throws {
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let url = try XCTUnwrap(URL(string: "https://download.test/file"))
    let a = session.dataTask(with: url)
    let b = session.dataTask(with: url)
    a.taskDescription = "7:412"
    b.taskDescription = "8:412"
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appending(path: "first.movpkg")
    let second = root.appending(path: "second.movpkg")
    for path in [first, second] {
      try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    }
    let prior = PutioOfflineEventJournal.load()
    defer { try? PutioOfflineEventJournal.save(prior) }
    try PutioOfflineEventJournal.save([])
    try PutioOfflineEventJournal.append([
      .location(task: b, second)
    ])
    let relay = PutioOfflineDownloadRelay()
    let engine = PutioSystemOfflineDownloadEngine(
      accountID: 7, relay: relay,
      allTasks: {
        Task { @MainActor in
          try PutioOfflineEventJournal.append([.location(task: a, first)])
          relay.urlSession(session, task: a, didCompleteWithError: URLError(.cancelled))
        }
        return [a, b]
      })
    try await engine.cancelForSignOut()
    XCTAssertNotEqual(a.state, .suspended)
    XCTAssertEqual(b.state, .suspended)
    XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    XCTAssertEqual(PutioOfflineEventJournal.load().map(\.description), ["8:412"])
  }

  func testInterruptedPurgeKeepsTheOtherAccountsQueueAndPackage() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let first = PutioOfflineStore(directory: root.appending(path: "first"))
    let second = PutioOfflineStore(directory: root.appending(path: "second"))
    let a = root.appending(path: "a.movpkg")
    let b = root.appending(path: "b.movpkg")
    for (store, package) in [(first, a), (second, b)] {
      try manager.createDirectory(at: package, withIntermediateDirectories: true)
      try store.save(items: [], concurrencyLimit: 1)
      try store.recordPackages(at: [PutioOfflineQueue.relativePath(for: package)])
    }

    try await first.removePackagesForSignOut()
    XCTAssertFalse(manager.fileExists(atPath: a.path))
    XCTAssertTrue(manager.fileExists(atPath: first.directory.path))
    let reopened = PutioOfflineStore(directory: first.directory)
    for _ in 0..<2 {
      try await reopened.removePackagesForSignOut()
      try await reopened.removeQueueForSignOut()
    }
    XCTAssertFalse(manager.fileExists(atPath: first.directory.path))
    XCTAssertTrue(manager.fileExists(atPath: b.path))
    XCTAssertEqual(second.loadPackages(), [PutioOfflineQueue.relativePath(for: b)])
  }

  func testUnreadablePackageIndexPreservesTheQueueForRetry() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let store = PutioOfflineStore(directory: root)
    try store.save(items: [], concurrencyLimit: 1)
    try Data("invalid".utf8).write(to: root.appending(path: "packages.json"))
    do {
      try await store.removePackagesForSignOut()
      XCTFail("lost the record of a package that could not be removed")
    } catch is DecodingError {
      XCTAssertTrue(manager.fileExists(atPath: root.appending(path: "queue.json").path))
    }
  }
}
