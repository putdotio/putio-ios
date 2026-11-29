import PutioCore
import SwiftUI
import XCTest

@testable import PutioTV

@MainActor
final class TVRowFocusRenderingTests: XCTestCase {
  func testFocusedDestructiveRowMatchesBaseline() throws {
    _ = try assertRenderingSnapshot(
      name: "tv-row-destructive-focused",
      view: Button {
      } label: {
        Text(verbatim: "Sign out")
          .putioFont(PutioTVTypeScale.rowTitle)
          .foregroundStyle(.putioRowDestructive)
          .tvRowPadding()
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(TVRowButtonStyle())
      .environment(\.putioTVRowState, .focused)
      .padding(PutioTheme.TV.Spacing.large)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(PutioTheme.Colors.background),
      size: CGSize(width: 960, height: 240)
    )
  }

  func testFocusedHomeCardMatchesBaseline() throws {
    _ = try assertRenderingSnapshot(
      name: "tv-home-card-focused",
      view: TVHomeCardChrome(isFocused: true) {
        TVContinueWatchingCard(
          entry: PutioContinueWatchingEntry(
            fileID: PutioFileID(rawValue: 1), parentID: .root, name: "Big Buck Bunny",
            positionSeconds: 1_260, durationSeconds: 3_127, watchedAt: .distantPast))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(PutioTheme.Colors.background),
      size: CGSize(width: 640, height: 400)
    )
  }
}
