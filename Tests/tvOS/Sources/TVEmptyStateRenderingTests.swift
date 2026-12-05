import PutioCore
import SwiftUI
import XCTest

@testable import PutioDomain
@testable import PutioTV

@MainActor
final class TVEmptyStateRenderingTests: XCTestCase {
  private let viewport = CGSize(width: 1920, height: 1080)
  private let locale = Locale(identifier: "en_US")
  private let now = ISO8601DateFormatter().date(from: "2026-09-10T12:00:00Z")!

  func testSearchStartMatchesBaseline() throws {
    let start = PutioSearchResultPresentation.start
    _ = try assertRenderingSnapshot(
      name: "tv-search-start",
      view: screen(
        PutioEmptyStateView(
          kaomoji: start.kaomoji ?? .curious, title: start.title, message: start.message)),
      size: viewport
    )
  }

  func testSearchWithNoMatchesMatchesBaseline() throws {
    let nothing = PutioSearchResultPresentation.nothingMatches("elephants dream 4k")
    _ = try assertRenderingSnapshot(
      name: "tv-search-none",
      view: screen(
        PutioEmptyStateView(
          kaomoji: nothing.copy.kaomoji ?? .uneasy, title: nothing.copy.title,
          message: nothing.copy.message.replacingOccurrences(
            of: PutioSearchResultPresentation.termMark, with: "“\(nothing.term)”"))),
      size: viewport
    )
  }

  func testEmptyFolderMatchesBaseline() async throws {
    let folder = PutioFileItem(
      id: PutioFileID(rawValue: 423), parentID: .root, name: "Empty Folder", kind: .folder,
      sizeBytes: 0, createdAt: now, updatedAt: now, resumePositionSeconds: 0)
    let model = PutioFolderModel(
      folderID: folder.id,
      load: { _ in PutioFolderContents(folder: folder, items: []) },
      continueLoad: { _ in throw PutioRuntimeError.unknown })
    _ = await model.loadIfNeeded()

    let rendered = try assertRenderingSnapshot(
      name: "tv-files-empty",
      view: TVFolderView(
        route: PutioFolderRoute(id: folder.id, title: folder.name), model: model,
        account: Self.account, now: now, locale: locale, loadsOnAppear: false
      ) { _ in },
      size: viewport
    )
    let kaomoji = try XCTUnwrap(rendered.cgImage?.cropping(to: Self.folderKaomojiLine))
    try assertBaseline(UIImage(cgImage: kaomoji), named: "tv-files-empty-kaomoji")
  }

  func testEmptyHistoryMatchesBaseline() async throws {
    let model = PutioHistoryModel(
      actions: PutioHistoryActions(
        list: { _ in PutioHistoryPage(items: [], nextBefore: nil) },
        delete: { _ in throw PutioRuntimeError.unknown },
        clear: { throw PutioRuntimeError.unknown },
        file: { _ in throw PutioRuntimeError.unknown }))
    await model.refresh()

    _ = try assertRenderingSnapshot(
      name: "tv-history-empty",
      view: TVHistoryView(model: model, now: now, locale: locale) { _ in },
      size: viewport
    )
  }

  func testEmptyTrashMatchesBaseline() async throws {
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { _ in PutioTrashPage(items: [], nextCursor: nil, totalCount: 0, sizeBytes: 0) },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in throw PutioRuntimeError.unknown },
        empty: { throw PutioRuntimeError.unknown }))
    await model.refresh()

    _ = try assertRenderingSnapshot(
      name: "tv-trash-empty",
      view: TVTrashView(model: model, now: now, locale: locale, loadsOnAppear: false),
      size: viewport
    )
  }

  func testLoadingTrashMatchesBaseline() throws {
    let model = PutioTrashModel(
      actions: PutioTrashActions(
        load: { _ in throw PutioRuntimeError.unknown },
        restore: { _ in throw PutioRuntimeError.unknown },
        permanentlyDelete: { _ in throw PutioRuntimeError.unknown },
        empty: { throw PutioRuntimeError.unknown }))

    _ = try assertRenderingSnapshot(
      name: "tv-trash-loading",
      view: TVTrashView(model: model, now: now, locale: locale, loadsOnAppear: false),
      size: viewport
    )
  }

  func testEmptyHomeMatchesBaseline() throws {
    _ = try assertRenderingSnapshot(
      name: "tv-home-empty",
      view: TVHomeEmptyState()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tvOverscanPadding()
        .background(PutioTheme.Colors.background.ignoresSafeArea()),
      size: viewport
    )
  }

  private func screen(_ content: some View) -> some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .tvOverscanPadding()
      .background(PutioTheme.Colors.background.ignoresSafeArea())
  }

  private static let folderKaomojiLine = CGRect(x: 660, y: 360, width: 600, height: 110)

  private static let account = PutioAccountSnapshot(
    id: 1001, username: "moviebuff", email: "moviebuff@example.com", suggestNextVideo: true,
    rememberVideoTime: true, defaultSort: nil, historyEnabled: true, trashEnabled: true,
    storage: PutioAccountSnapshot.Storage(
      availableBytes: 1_069_000_000_000, totalBytes: 1_099_511_627_776,
      usedBytes: 30_511_627_776),
    routeName: "edge", hideSubtitles: false, dontAutoSelectSubtitles: false,
    twoFactorEnabled: false, trashSizeBytes: 0)
}
