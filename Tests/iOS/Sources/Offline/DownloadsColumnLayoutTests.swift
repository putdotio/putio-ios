import PutioCore
import SwiftUI
import XCTest

@testable import Putio

@MainActor
final class DownloadsColumnLayoutTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appending(
      path: "downloads-column-\(UUID().uuidString)")
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  func testColumnRowsSitAtTheBoardMargin() async throws {
    let accountID = 1
    HarnessDownloadsFixture.list.writeStore(
      at: directory, accountID: accountID, now: .now, locked: false)
    let queue = PutioOfflineQueue(
      store: PutioOfflineStore(directory: directory, accountID: accountID),
      engine: HarnessFrozenOfflineEngine(transferring: []),
      availableStorage: { 144_900_000_000 },
      resolve: { _, _ in throw CancellationError() },
      startConversion: { _ in },
      conversionStatus: { _ in .queued },
      reportPosition: { _, _ in })
    let controller = UIHostingController(
      rootView: NavigationStack {
        PutioOfflineDownloadsView(queue: queue, onOpen: { _ in }, onSelect: { _ in })
      }
      .environment(\.colorScheme, .dark))
    controller.traitOverrides.horizontalSizeClass = UIUserInterfaceSizeClass.regular
    let column: CGFloat = 334
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: column, height: 900))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    controller.view.frame = window.bounds

    let frames = try await separatorFrames(in: window)
    let margin = PutioOfflineColumnLayout.rowInset
    let textLeading =
      margin + PutioTheme.Spacing.space4 + PutioTheme.Spacing.space2 + PutioTheme.Spacing.space1
    for frame in frames {
      XCTAssertEqual(
        frame.minX, textLeading, accuracy: 1,
        "a separator misses the row text \(margin) pt from the column edge: \(frames)")
      XCTAssertGreaterThanOrEqual(
        frame.maxX, column - 0.5, "a separator stops short of the column edge: \(frames)")
    }
  }

  private func separatorFrames(in window: UIWindow) async throws -> [CGRect] {
    let deadline = ContinuousClock.now + .seconds(10)
    var frames: [CGRect] = []
    while frames.count < 2, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
      window.layoutIfNeeded()
      frames = Self.descendants(of: window).filter {
        String(describing: type(of: $0)).localizedCaseInsensitiveContains("separator")
          && !$0.isHidden && $0.alpha > 0 && $0.bounds.width > 0 && $0.bounds.height < 2
          && $0.window != nil && Self.isDrawn($0)
      }
      .map { $0.convert($0.bounds, to: window) }
    }
    XCTAssertGreaterThanOrEqual(frames.count, 2, "the rows draw no separators")
    return frames
  }

  private static func isDrawn(_ view: UIView) -> Bool {
    [view.backgroundColor?.cgColor, view.layer.backgroundColor].compactMap { $0 }
      .contains { $0.alpha > 0 }
  }

  private static func descendants(of view: UIView) -> [UIView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
  }
}
