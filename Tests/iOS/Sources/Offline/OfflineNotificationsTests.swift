import PutioCore
import UserNotifications
import XCTest

@testable import Putio

@MainActor
final class OfflineNotificationsTests: XCTestCase {
  func testTheRowFollowsTheAuthorizationStatus() async {
    var answers: [UNAuthorizationStatus] = [.denied, .authorized, .notDetermined, .denied]
    let status = PutioOfflineNotificationStatus(readStatus: { answers.removeFirst() })
    XCTAssertFalse(status.showsRow(hasDownloads: true), "the row showed before any check")

    await status.refresh()
    XCTAssertTrue(status.showsRow(hasDownloads: true), "denied permission showed no row")
    XCTAssertFalse(status.showsRow(hasDownloads: false), "the row showed on an empty tab")

    await status.refresh()
    XCTAssertFalse(status.showsRow(hasDownloads: true), "the row stayed after permission")

    await status.refresh()
    XCTAssertFalse(status.showsRow(hasDownloads: true), "an unanswered prompt showed the row")

    await status.refresh()
    XCTAssertTrue(status.showsRow(hasDownloads: true), "the row did not return when denied")
  }

  func testAFailedDownloadPostsTheFileNameAndTheShortReason() {
    let failure = PutioOfflineFailure(
      kind: .resolution, message: "Check your connection and try again.")
    let item = PutioOfflineItem(
      id: PutioFileID(rawValue: 9), parentID: .root, name: "Episode 1.mkv", kind: .video,
      createdAt: .now, stage: .failed(failure), localPath: nil, storedBytes: 0,
      storedAudioTracks: [], storedSubtitleTracks: [], resumePositionSeconds: 0,
      pendingPositionSeconds: nil, estimatedBytes: 4_000)

    let content = PutioOfflineNotifications.failureContent(item, failure)

    XCTAssertEqual(content.title, "Download failed")
    XCTAssertEqual(content.subtitle, "Episode 1.mkv")
    XCTAssertEqual(content.body, "Connection lost")
  }

  func testExitClearsPendingDeliveredAndLegacyWithoutTouchingOtherAlerts() async throws {
    let inbox = Inbox()
    let session = SessionFixture()
    let notifications = try makeNotifications(inbox)
    await session.update(notifications, to: .signedIn(account(1)))
    let origin = session.current
    await notifications.post(item, from: origin)?.value
    let request = try XCTUnwrap(inbox.requests.last)
    XCTAssertEqual(request.content.body, item.name)
    XCTAssertEqual(
      notifications.presentationOptions(identifier: request.identifier), [.banner, .list])
    inbox.pending.formUnion(["offline-412", "support-1"])
    inbox.delivered.formUnion([request.identifier, "offline-17", "offline-news"])
    XCTAssertTrue(notifications.handleTap(identifier: "offline-412"))
    XCTAssertFalse(notifications.handleTap(identifier: "support-1"))
    XCTAssertNil(session.links.pending)

    session.current = .inactive
    XCTAssertNil(notifications.post(item, from: origin))
    XCTAssertEqual(notifications.presentationOptions(identifier: request.identifier), [])
    XCTAssertTrue(notifications.handleTap(identifier: request.identifier))
    XCTAssertNil(session.links.pending)
    await session.update(notifications, to: .signingOut)
    XCTAssertEqual(inbox.pending, ["support-1"])
    XCTAssertEqual(inbox.delivered, ["offline-news"])
    await session.update(notifications, to: .signedOut(.userSignedOut))
    XCTAssertTrue(notifications.handleTap(identifier: request.identifier))
    await session.update(notifications, to: .signedIn(account(1)), generation: 3)
    XCTAssertNil(notifications.post(item, from: origin))
    XCTAssertTrue(notifications.handleTap(identifier: request.identifier))
    XCTAssertNil(session.links.pending)
  }

  func testColdTapWaitsForItsAccountAndSurvivesOfflineRevalidation() async throws {
    let inbox = Inbox()
    let defaults = try makeDefaults()
    let first = PutioOfflineNotifications(center: inbox, defaults: defaults)
    let session = SessionFixture()
    await session.update(first, to: .signedIn(account(1)), generation: 7)
    await first.post(item, from: session.current)?.value
    let identifier = try XCTUnwrap(inbox.requests.last?.identifier)
    inbox.delivered = [identifier, "offline-412", "support-1"]
    let restored = PutioOfflineNotifications(center: inbox, defaults: defaults)
    let launch = SessionFixture()
    XCTAssertTrue(restored.handleTap(identifier: identifier))
    await launch.update(restored, to: .unknown)
    XCTAssertTrue(restored.handleTap(identifier: "offline-\(UUID()).412"))
    XCTAssertNil(launch.links.pending)
    XCTAssertEqual(inbox.delivered, [identifier, "support-1"])
    for cause in [PutioRestoreFailureCause.secureStorage, .sessionCheck] {
      await launch.update(restored, to: .signedOut(.restoreFailed(cause, message: "Retry")))
      XCTAssertNil(launch.links.pending)
      XCTAssertEqual(inbox.delivered, [identifier, "support-1"])
      XCTAssertEqual(restored.presentationOptions(identifier: identifier), [])
    }
    await launch.update(restored, to: .signedInUnconfirmed(account(1)))
    XCTAssertEqual(launch.links.pending, .downloads(item.id))
    await launch.update(restored, to: .signedIn(account(1)))
    XCTAssertEqual(inbox.pending, [identifier])
    XCTAssertEqual(inbox.delivered, [identifier, "support-1"])
    XCTAssertEqual(restored.presentationOptions(identifier: identifier), [.banner, .list])
    await launch.update(restored, to: .signedOut(.sessionExpired))
    XCTAssertNil(launch.links.pending)
    XCTAssertEqual(inbox.delivered, ["support-1"])
    XCTAssertTrue(inbox.pending.isEmpty)
  }

  func testPendingExitOnRelaunchClearsBeforeTheAccountCheckFinishes() async throws {
    let inbox = Inbox()
    let defaults = try makeDefaults()
    let first = PutioOfflineNotifications(center: inbox, defaults: defaults)
    let session = SessionFixture()
    await session.update(first, to: .signedIn(account(1)))
    await first.post(item, from: session.current)?.value
    let identifier = try XCTUnwrap(inbox.requests.last?.identifier)
    inbox.delivered = [identifier, "offline-412", "support-1"]
    let restored = PutioOfflineNotifications(center: inbox, defaults: defaults)
    let launch = SessionFixture()
    XCTAssertTrue(restored.handleTap(identifier: identifier))
    await launch.update(restored, to: .unknown, cleanupPending: true)
    XCTAssertEqual(inbox.delivered, ["support-1"])
    XCTAssertTrue(inbox.pending.isEmpty)
    await launch.update(restored, to: .signedIn(account(1)), generation: 2)
    XCTAssertNil(launch.links.pending)
    XCTAssertEqual(restored.presentationOptions(identifier: identifier), [])
  }

  func testColdRestoreDiscardsAnotherAccountsAlertsAndTap() async throws {
    for state in [PutioSessionState.signedOut(nil), .signedIn(account(2))] {
      let inbox = Inbox()
      let defaults = try makeDefaults()
      let first = PutioOfflineNotifications(center: inbox, defaults: defaults)
      let session = SessionFixture()
      await session.update(first, to: .signedIn(account(1)))
      await first.post(item, from: session.current)?.value
      let identifier = try XCTUnwrap(inbox.requests.last?.identifier)
      inbox.delivered.insert(identifier)
      let restored = PutioOfflineNotifications(center: inbox, defaults: defaults)
      let launch = SessionFixture()
      await launch.update(restored, to: .unknown)
      XCTAssertTrue(restored.handleTap(identifier: identifier))
      await launch.update(restored, to: .signedOut(.restoreFailed(.sessionCheck, message: "Retry")))
      XCTAssertEqual(inbox.pending, [identifier])
      await launch.update(restored, to: state)
      XCTAssertTrue(inbox.pending.isEmpty)
      XCTAssertTrue(inbox.delivered.isEmpty)
      await launch.update(restored, to: .signedIn(account(2)))
      XCTAssertNil(launch.links.pending)
      XCTAssertEqual(restored.presentationOptions(identifier: identifier), [])
    }
  }

  func testLateDeliveryCannotReplaceOrRemoveTheNewSessionsSameFile() async throws {
    for nextAccount in [1, 2] {
      let inbox = Inbox()
      let notifications = try makeNotifications(inbox)
      let session = SessionFixture()
      await session.update(notifications, to: .signedIn(account(1)))
      let old = session.current
      let gate = Gate()
      inbox.nextAdd = gate
      let posting = try XCTUnwrap(notifications.post(item, from: old))
      await fulfillment(of: [gate.entered], timeout: 5)
      let stale = try XCTUnwrap(inbox.requests.first?.identifier)
      await session.update(notifications, to: .signedIn(account(nextAccount)), generation: 2)
      let failure = PutioOfflineFailure(kind: .resolution, message: "Connection lost")
      await notifications.post(item, failure: failure, from: session.current)?.value
      let current = try XCTUnwrap(inbox.requests.last)
      XCTAssertNotEqual(current.identifier, stale)
      XCTAssertEqual(current.content.subtitle, item.name)
      inbox.delivered.insert(current.identifier)
      gate.release()
      await posting.value
      XCTAssertEqual(inbox.pending, [current.identifier])
      XCTAssertEqual(inbox.delivered, [current.identifier])
      XCTAssertNil(notifications.post(item, failure: failure, from: old))
      XCTAssertTrue(notifications.handleTap(identifier: stale))
      XCTAssertNil(session.links.pending)
      XCTAssertTrue(notifications.handleTap(identifier: current.identifier))
      XCTAssertEqual(session.links.pending, .downloads(item.id))
    }
  }

  func testSlowExitSweepPreservesNotificationsPostedAfterSwitch() async throws {
    let inbox = Inbox()
    let notifications = try makeNotifications(inbox)
    let session = SessionFixture()
    await session.update(notifications, to: .signedIn(account(1)))
    await notifications.post(item, from: session.current)?.value
    let gate = Gate()
    inbox.nextPending = gate
    let sweep = Task { await session.update(notifications, to: .signingOut) }
    await fulfillment(of: [gate.entered], timeout: 5)
    await session.update(notifications, to: .signedIn(account(2)), generation: 2)
    await notifications.post(item, from: session.current)?.value
    let current = try XCTUnwrap(inbox.requests.last?.identifier)
    inbox.delivered.insert(current)
    gate.release()
    await sweep.value
    XCTAssertEqual(inbox.pending, [current])
    XCTAssertEqual(inbox.delivered, [current])
  }

  private var item: PutioOfflineItem {
    PutioOfflineItem(
      id: PutioFileID(rawValue: 412), parentID: .root, name: "Quiet Hours (2022).mkv", kind: .video,
      createdAt: .now, stage: .completed, localPath: nil, storedBytes: 0,
      storedAudioTracks: [], storedSubtitleTracks: [], resumePositionSeconds: 0,
      pendingPositionSeconds: nil, estimatedBytes: 4_000)
  }

  private func account(_ id: Int) -> PutioAccountSnapshot {
    PutioAccountSnapshot(
      id: id, username: "fixture", email: "fixture@example.invalid", suggestNextVideo: false,
      rememberVideoTime: false, defaultSort: nil, historyEnabled: true, trashEnabled: true,
      storage: .init(availableBytes: 100, totalBytes: 200, usedBytes: 100))
  }

  private func makeDefaults() throws -> UserDefaults {
    let name = "OfflineNotificationsTests.\(UUID())"
    addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
    return try XCTUnwrap(UserDefaults(suiteName: name))
  }

  private func makeNotifications(_ inbox: Inbox) throws -> PutioOfflineNotifications {
    PutioOfflineNotifications(center: inbox, defaults: try makeDefaults())
  }
}

@MainActor
private final class SessionFixture {
  let links = PutioDeepLinkModel()
  var current = PutioOfflineNotifications.Session.restoring

  func update(
    _ notifications: PutioOfflineNotifications, to state: PutioSessionState, generation: UInt64 = 1,
    cleanupPending: Bool = false
  ) async {
    current = PutioOfflineNotifications.Session(
      state, generation: generation, cleanupPending: cleanupPending)
    links.updateSession(state)
    await notifications.updateSession(deepLinks: links) { self.current }?.value
  }
}

@MainActor
private final class Gate {
  let entered = XCTestExpectation(description: "Notification request started")
  private var continuation: CheckedContinuation<Void, Never>?

  func wait() async {
    await withCheckedContinuation {
      continuation = $0
      entered.fulfill()
    }
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }
}

@MainActor
private final class Inbox: PutioDownloadNotificationCenter {
  var pending: Set<String> = []
  var delivered: Set<String> = []
  var requests: [UNNotificationRequest] = []
  var nextAdd: Gate?
  var nextPending: Gate?

  func add(_ request: UNNotificationRequest) async throws {
    requests.append(request)
    if let gate = nextAdd {
      nextAdd = nil
      await gate.wait()
      delivered.insert(request.identifier)
    }
    pending.insert(request.identifier)
  }

  func pendingIDs() async -> [String] {
    if let gate = nextPending {
      nextPending = nil
      await gate.wait()
    }
    return Array(pending)
  }

  func deliveredIDs() async -> [String] { Array(delivered) }

  func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
    pending.subtract(identifiers)
  }

  func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
    delivered.subtract(identifiers)
  }
}
