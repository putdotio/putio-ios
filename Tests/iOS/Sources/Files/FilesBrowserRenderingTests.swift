import SnapshotTesting
import SwiftUI
import UIKit
import XCTest

@testable import Putio
@testable import PutioCore
@testable import PutioDomain

final class FilesBrowserRenderingTests: XCTestCase {
  @MainActor
  func testLargeFolderRendersOnlyItsVisibleRows() throws {
    let contents = BrowserTestFixtures.contents(
      items: (1...2_000).map { BrowserTestFixtures.item(id: $0) })
    let controller = UIHostingController(
      rootView: NavigationStack {
        PutioFolderScreen(
          route: .root, load: { _ in contents }, initialContents: contents,
          relativeTo: BrowserTestFixtures.referenceDate,
          locale: Locale(identifier: "en_US"), onFileSelected: { _ in })
      })
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    controller.view.frame = window.bounds
    window.layoutIfNeeded()

    let list = try XCTUnwrap(
      Self.descendants(of: controller.view).compactMap { $0 as? UICollectionView }.first,
      "the folder list is not backed by a collection view")
    let rowCount = (0..<list.numberOfSections).reduce(0) {
      $0 + list.numberOfItems(inSection: $1)
    }
    XCTAssertGreaterThanOrEqual(rowCount, 2_000)
    XCTAssertFalse(list.visibleCells.isEmpty, "no rows rendered")
    XCTAssertLessThan(list.visibleCells.count, 50, "the list laid out rows past the viewport")
  }

  @MainActor
  func testSplitColumnsDrawADividerBesideTheList() async throws {
    let controller = UIHostingController(
      rootView: PutioListDetail(selection: .constant(Int?.none)) { _ in
        List { Text("Row") }
      } detail: { _ in
        Text("Detail")
      })
    controller.traitOverrides.horizontalSizeClass = .regular
    controller.additionalSafeAreaInsets.top = 54
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1210, height: 834))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    controller.view.frame = window.bounds

    let deadline = ContinuousClock.now + .seconds(5)
    var divider: UIView?
    while divider == nil, ContinuousClock.now < deadline {
      window.layoutIfNeeded()
      divider = Self.descendants(of: window).first {
        $0.accessibilityIdentifier == "putio.list-detail.divider"
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    let line = try XCTUnwrap(divider, "the split columns have no divider")
    let frame = line.convert(line.bounds, to: window)
    XCTAssertFalse(line.isHidden)
    XCTAssertGreaterThan(frame.height, window.bounds.height / 2)
    XCTAssertEqual(frame.minY, 0, accuracy: 0.5, "the divider starts below the column top")
    XCTAssertGreaterThan(frame.minX, 0)
    XCTAssertLessThan(frame.maxX, window.bounds.width / 2)
  }

  @MainActor
  func testSplitColumnSeparatorsReachTheColumnEdge() throws {
    let controller = UIHostingController(
      rootView: List {
        ForEach(1...3, id: \.self) { row in
          Text("Row \(row)")
            .frame(maxWidth: .infinity, alignment: .leading)
            .putioFilesRowPitch()
        }
      }
      .listStyle(.plain))
    controller.traitOverrides.horizontalSizeClass = .regular
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    controller.view.frame = window.bounds
    window.layoutIfNeeded()

    let separators = Self.descendants(of: controller.view).filter {
      String(describing: type(of: $0)).localizedCaseInsensitiveContains("separator")
        && !$0.isHidden && $0.bounds.width > 0
    }
    let frames = separators.map { $0.convert($0.bounds, to: window) }
    XCTAssertFalse(frames.isEmpty, "the rows draw no separators")
    for frame in frames {
      XCTAssertLessThanOrEqual(frame.minX, 0, "a separator starts inside the column")
      XCTAssertGreaterThanOrEqual(frame.maxX, window.bounds.width, "a separator stops short")
    }
  }

  @MainActor
  func testStackFoldersInsetRowsInRegularWidth() async throws {
    let contents = BrowserTestFixtures.contents(
      items: (1...4).map { BrowserTestFixtures.item(id: $0) })
    let controller = UIHostingController(
      rootView: NavigationStack {
        PutioFolderScreen(
          route: .root, load: { _ in contents }, initialContents: contents,
          relativeTo: BrowserTestFixtures.referenceDate,
          locale: Locale(identifier: "en_US"), onFileSelected: { _ in }
        )
        .putioStackFilesList()
      })
    controller.traitOverrides.horizontalSizeClass = .regular
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1210))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    controller.view.frame = window.bounds

    let frames = try await Self.separatorFrames(in: window)
    for frame in frames {
      XCTAssertGreaterThan(frame.minX, 44, "a separator starts before the row name")
      XCTAssertLessThanOrEqual(
        frame.maxX, window.bounds.width - 44, "a separator passes the margin")
    }
  }

  @MainActor
  func testWideSearchRowsKeepTheMarginBesideASideTabBar() async throws {
    let sideBar: CGFloat = 84
    let controller = UIHostingController(
      rootView: List {
        ForEach(1...4, id: \.self) { row in
          Text(verbatim: "Row \(row)")
            .frame(maxWidth: .infinity, alignment: .leading)
            .putioCompactFilesRowPitch()
        }
      }
      .listStyle(.plain)
      .putioFilesListMargins()
      .putioStackFilesList())
    controller.traitOverrides.horizontalSizeClass = .regular
    controller.additionalSafeAreaInsets.right = sideBar
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 951, height: 669))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    controller.view.frame = window.bounds

    let frames = try await Self.separatorFrames(in: window, atLeast: 3)
    for frame in frames {
      XCTAssertEqual(frame.minX, 44, accuracy: 1, "a separator misses the leading margin")
      XCTAssertEqual(
        frame.maxX, window.bounds.width - sideBar - 44, accuracy: 1,
        "a separator misses the trailing margin")
    }
  }

  @MainActor
  private static func separatorFrames(in window: UIWindow, atLeast count: Int = 1) async throws
    -> [CGRect]
  {
    let deadline = ContinuousClock.now + .seconds(10)
    var frames: [CGRect] = []
    while frames.count < count, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
      window.layoutIfNeeded()
      frames = descendants(of: window).filter {
        String(describing: type(of: $0)).localizedCaseInsensitiveContains("separator")
          && !$0.isHidden && $0.alpha > 0 && $0.bounds.width > 0 && $0.window != nil
      }
      .map { $0.convert($0.bounds, to: window) }
    }
    XCTAssertGreaterThanOrEqual(frames.count, count, "the rows draw no separators")
    return frames
  }

  @MainActor
  func testSelectedRowsDrawNoSeparatorsBetweenThem() async throws {
    let box = SelectionBox()
    let ids = Array(1...5)
    let controller = UIHostingController(rootView: SelectableRows(box: box, ids: ids))
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    controller.view.frame = window.bounds
    window.layoutIfNeeded()
    XCTAssertEqual(Self.drawnSeparators(in: controller.view).count, 4)

    box.selection.toggle(2)
    box.selection.toggle(3)
    try await Task.sleep(for: .milliseconds(300))
    window.layoutIfNeeded()

    XCTAssertEqual(
      Self.drawnSeparators(in: controller.view).count, 1,
      "only the rows after the selection keep a separator")
  }

  private static func drawnSeparators(in view: UIView) -> [UIView] {
    descendants(of: view).filter { view in
      let colors = [view.backgroundColor?.cgColor, view.layer.backgroundColor].compactMap { $0 }
      return String(describing: type(of: view)).localizedCaseInsensitiveContains("separator")
        && !view.isHidden && view.alpha > 0 && view.bounds.width > 0
        && view.bounds.height < 2 && colors.contains { $0.alpha > 0 }
    }
  }

  @MainActor
  func testPreviewPlayCircleLetsThePreviewShowThrough() throws {
    let side: CGFloat = 200
    let renderer = ImageRenderer(
      content: ZStack {
        Color.black
        PutioPreviewPlayButton(identifier: "play") {}
      }
      .frame(width: side, height: side)
      .environment(\.colorScheme, .dark))
    renderer.scale = 1
    let image = try XCTUnwrap(renderer.uiImage)
    let backdrop = try XCTUnwrap(Self.red(of: image, at: CGPoint(x: 4, y: 4)))
    let circle = try XCTUnwrap(
      Self.red(
        of: image,
        at: CGPoint(x: side / 2, y: side / 2 - PutioPreviewPlayLayout.control / 2 + 4)))
    XCTAssertEqual(circle, backdrop * 0.88 + 0.12, accuracy: 0.02, "the play circle is opaque")
  }

  private static func red(of image: UIImage, at point: CGPoint) -> CGFloat? {
    guard let cgImage = image.cgImage,
      let cropped = cgImage.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1)))
    else { return nil }
    var pixel = [UInt8](repeating: 0, count: 4)
    guard
      let context = CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return CGFloat(pixel[0]) / 255
  }

  private static func descendants(of view: UIView) -> [UIView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
  }

  @MainActor
  func testMovePickerLoadsDestinationsPastTheFirstPage() async throws {
    // Neither of the first two pages holds a folder, so the row must chain
    // through a continuation that adds no rows to reach one.
    let firstPage = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 1, kind: .video)], hasMore: true)
    let secondPage = PutioFolderContents(
      folder: nil, items: [BrowserTestFixtures.item(id: 4, kind: .video)], nextCursor: "third")
    let thirdPage = BrowserTestFixtures.contents(
      items: [BrowserTestFixtures.item(id: 2, name: "Later Folder", kind: .folder)])
    var cursors: [String] = []
    let picker = PutioMovePicker(
      items: [BrowserTestFixtures.item(id: 3, parentID: 7)],
      load: { _ in firstPage },
      continueLoad: { cursor in
        cursors.append(cursor)
        return cursor == "next" ? secondPage : thirdPage
      },
      actions: nil,
      refreshRequests: PutioFolderRefreshRequests(),
      onMove: { _ in .closed }
    )
    let controller = UIHostingController(rootView: picker)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    controller.view.frame = window.bounds

    let deadline = ContinuousClock.now + .seconds(5)
    while cursors.count < 2, ContinuousClock.now < deadline {
      window.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(cursors, ["next", "third"], "the picker stopped before the folder page")
  }

  @MainActor
  func testUpNextCardMatchesBaseline() throws {
    let card = PutioVideoUpNextAccessory(
      upNext: PutioVideoUpNext(
        offer: .card(name: "Blue.Lights.S04E02.1080p.HDTV.H264-ORGANiC.mkv", secondsLeft: 10),
        onPlay: {}, onCancel: {}),
      iconOnly: false
    )
    .padding(PutioTheme.Spacing.space3)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    .background(Color.black)

    let viewport = CGSize(width: 520, height: 160)
    let image = try assertRenderingSnapshot(
      name: "video-up-next-card",
      view: card,
      size: viewport
    )

    XCTAssertEqual(image.size, viewport)
  }

  @MainActor
  func testLoadedBrowserMatchesDefaultAndAccessibilityBaselines() throws {
    let contents = BrowserTestFixtures.contents(
      items: [
        BrowserTestFixtures.item(id: 410, name: "Harness Folder", kind: .folder),
        BrowserTestFixtures.item(
          id: 411,
          name: "Nested Movie.mkv",
          kind: .video,
          sizeBytes: 4_682_500_000,
          resumePositionSeconds: 120
        ),
      ],
      hasMore: true
    )
    let screen = NavigationStack {
      PutioFolderScreen(
        route: .root,
        load: { _ in contents },
        actions: PutioFileActions(
          createFolder: { _, _ in BrowserTestFixtures.item(id: 999, kind: .folder) },
          renameFile: { _, _ in },
          deleteFile: { _ in },
          moveFile: { _, _ in }
        ),
        initialContents: contents,
        relativeTo: BrowserTestFixtures.referenceDate,
        locale: Locale(identifier: "en_US"),
        onFileSelected: { _ in }
      )
    }
    .tint(PutioTheme.Colors.accent)
    let viewport = CGSize(width: 390, height: 844)

    let defaultImage = try assertRenderingSnapshot(
      name: "browser-root-default",
      view: screen,
      size: viewport
    )
    let accessibilityImage = try assertRenderingSnapshot(
      name: "browser-root-accessibility3",
      view: screen,
      size: viewport,
      dynamicTypeSize: .accessibility3
    )

    XCTAssertEqual(defaultImage.size, viewport)
    XCTAssertEqual(accessibilityImage.size, viewport)
    XCTAssertNotNil(SnapshotRenderer.comparison.diffing.diffV2(defaultImage, accessibilityImage))
  }
}

@MainActor @Observable
private final class SelectionBox {
  var selection = PutioSelection<Int>(isActive: true)
}

private struct SelectableRows: View {
  let box: SelectionBox
  let ids: [Int]

  var body: some View {
    let breaks = box.selection.separatorBreaks(among: ids)
    List {
      ForEach(ids, id: \.self) { id in
        PutioSelectableRow(isSelected: box.selection.contains(id), toggle: {}) {
          Text("Row \(id)").frame(maxWidth: .infinity, alignment: .leading)
        }
        .putioFilesRowPitch()
        .putioSelectionSeparators(breaks, for: id, hidesBottom: id == ids.last)
      }
    }
    .listStyle(.plain)
  }
}
