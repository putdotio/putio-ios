import Foundation
import XCTest

@testable import PutioDomain

final class FileMenuTests: XCTestCase {
  private let everything = PutioFileMenu.Capabilities(
    canEdit: true, canDownload: true, vlcInstalled: true, playedActions: .all)

  func testRowsFollowTheIssueOrderPerItemKind() {
    XCTAssertEqual(
      PutioFileMenu(item: item(.video, resume: 0), capabilities: everything).sections,
      [
        [.play, .download, .openInVLC], [.select, .markWatched], [.rename, .move], [.trash],
      ])
    XCTAssertEqual(
      PutioFileMenu(item: item(.other("iso")), capabilities: everything).sections,
      [[.select], [.rename, .move], [.trash]])
    XCTAssertEqual(
      PutioFileMenu(item: item(.folder), capabilities: everything).sections,
      [[.select], [.rename, .move], [.trash]])
  }

  func testSearchResultsDropSelectRenameAndTrash() {
    let video = PutioFileMenu.searchResult(
      item: item(.video, resume: 1),
      capabilities: .init(
        canEdit: true, canDownload: true, vlcInstalled: false, playedActions: .all, pinned: false))
    XCTAssertEqual(video.sections, [[.play, .download], [.pin, .markUnwatched], [.move]])
    XCTAssertEqual(video.trailingSwipe, [.download])
    let folder = PutioFileMenu.searchResult(
      item: item(.folder),
      capabilities: .init(
        canEdit: true, canDownload: true, vlcInstalled: true, playedActions: .all, pinned: true))
    XCTAssertEqual(folder.sections, [[.unpin], [.move]])
  }

  func testTheOtherMethodSitsAfterPlayAndAfterDownloadForVideosOnly() {
    var capabilities = everything
    capabilities.otherPlaybackMethod = .directPlay
    XCTAssertEqual(
      PutioFileMenu(item: item(.video, resume: 0), capabilities: capabilities).sections.first,
      [.play, .playWithOtherMethod, .download, .downloadWithOtherMethod, .openInVLC])
    capabilities.otherPlaybackMethod = .standard
    XCTAssertTrue(
      PutioFileMenu(item: item(.video, resume: 0), capabilities: capabilities)
        .contains(.downloadWithOtherMethod))
    XCTAssertFalse(
      PutioFileMenu(item: item(.audio, resume: 0), capabilities: capabilities)
        .contains(.playWithOtherMethod))
    XCTAssertFalse(
      PutioFileMenu(item: item(.audio, resume: 0), capabilities: capabilities)
        .contains(.downloadWithOtherMethod))
    XCTAssertFalse(
      PutioFileMenu(item: item(.video, resume: 0), capabilities: everything)
        .contains(.playWithOtherMethod))
    XCTAssertFalse(
      PutioFileMenu(item: item(.video, resume: 0), capabilities: everything)
        .contains(.downloadWithOtherMethod))
    capabilities.canDownload = false
    XCTAssertFalse(
      PutioFileMenu(item: item(.video, resume: 0), capabilities: capabilities)
        .contains(.downloadWithOtherMethod))
    capabilities.canDownload = true
    capabilities.otherPlaybackMethod = .directPlay
    XCTAssertEqual(
      PutioFileMenu.searchResult(item: item(.video, resume: 0), capabilities: capabilities)
        .sections.first,
      [.play, .playWithOtherMethod, .download, .downloadWithOtherMethod, .openInVLC])
  }

  func testPlayAndDownloadFoldTheirOtherMethodIntoSubmenus() {
    var capabilities = everything
    capabilities.otherPlaybackMethod = .directPlay
    let menu = PutioFileMenu(item: item(.video, resume: 0), capabilities: capabilities)
    let actions = Dictionary(
      uniqueKeysWithValues: menu.sections.joined().map { ($0, action($0.rawValue)) })
    let grouped = menu.itemMenu(actions).sections.first ?? []
    XCTAssertEqual(grouped.map(\.id), ["play-menu", "download-menu", "openInVLC"])
    XCTAssertEqual(grouped.map(\.title), ["play", "download", "openInVLC"])
    XCTAssertEqual(grouped[0].children.map(\.id), ["play", "playWithOtherMethod"])
    XCTAssertEqual(grouped[1].children.map(\.id), ["download", "downloadWithOtherMethod"])
    XCTAssertTrue(grouped[2].children.isEmpty)

    var withoutDownload = actions
    withoutDownload[.download] = nil
    withoutDownload[.playWithOtherMethod] = nil
    XCTAssertEqual(
      menu.itemMenu(withoutDownload).sections.first?.map(\.id),
      ["play", "downloadWithOtherMethod", "openInVLC"])
  }

  func testASubmenuIsDisabledOnlyWhenEveryChildIs() {
    let submenu = { (disabled: [Bool]) in
      PutioItemAction(
        submenu: "play-menu", title: "Play", icon: .play,
        children: disabled.enumerated().map {
          self.action("\($0.offset)", isDisabled: $0.element)
        })
    }
    XCTAssertFalse(submenu([true, false]).isDisabled)
    XCTAssertTrue(submenu([true, true]).isDisabled)
  }

  func testPlayedVideoOffersUnplayedAndAStartedOneOffersPlayed() {
    let played = PutioFileMenu(item: item(.video, resume: 1), capabilities: everything)
    XCTAssertTrue(played.contains(.markUnwatched))
    XCTAssertFalse(played.contains(.markWatched))
    let started = PutioFileMenu(item: item(.video, resume: 1_260), capabilities: everything)
    XCTAssertTrue(started.contains(.markWatched))
    XCTAssertFalse(started.contains(.markUnwatched))
  }

  func testAnUnpaidAccountOnlyMarksUnplayed() {
    let capabilities = PutioFileMenu.Capabilities(
      canEdit: true, canDownload: true, vlcInstalled: false, playedActions: .unplayedOnly)
    XCTAssertFalse(
      PutioFileMenu(item: item(.video, resume: 0), capabilities: capabilities)
        .contains(.markWatched))
    XCTAssertTrue(
      PutioFileMenu(item: item(.video, resume: 1), capabilities: capabilities)
        .contains(.markUnwatched))
  }

  func testOptionalRowsHideWithoutTheirCapability() {
    let menu = PutioFileMenu(
      item: item(.video, resume: 0),
      capabilities: .init(
        canEdit: true, canDownload: false, vlcInstalled: false, playedActions: .hidden))
    XCTAssertEqual(menu.sections, [[.play], [.select], [.rename, .move], [.trash]])
    XCTAssertEqual(menu.trailingSwipe, [.trash])
  }

  func testPlayedStateCoversAudioButNotOtherFiles() {
    let audio = PutioFileMenu(item: item(.audio, resume: 0), capabilities: everything)
    XCTAssertTrue(audio.contains(.markWatched))
    let pdf = PutioFileMenu(item: item(.other("pdf")), capabilities: everything)
    XCTAssertFalse(pdf.contains(.markWatched))
    XCTAssertFalse(pdf.contains(.markUnwatched))
  }

  func testSwipesMatchTheBoard() {
    let video = PutioFileMenu(item: item(.video, resume: 0), capabilities: everything)
    XCTAssertEqual(video.trailingSwipe, [.trash, .download])
    XCTAssertEqual(video.leadingSwipe, [.move])
    let folder = PutioFileMenu(item: item(.folder), capabilities: everything)
    XCTAssertEqual(folder.trailingSwipe, [.trash])
  }

  func testReadOnlyListsOfferOnlyPlayback() {
    let menu = PutioFileMenu(
      item: item(.video, resume: 0),
      capabilities: .init(
        canEdit: false, canDownload: true, vlcInstalled: false, playedActions: .all))
    XCTAssertEqual(menu.sections, [[.play, .download]])
    XCTAssertEqual(menu.leadingSwipe, [])
  }

  func testSharedItemsOfferNoActions() {
    let shared = item(.video, resume: 0, shared: true)
    XCTAssertEqual(
      PutioFileMenu(item: shared, capabilities: everything).sections,
      [[.play, .download, .openInVLC]])
    XCTAssertEqual(
      PutioFileMenu(item: item(.folder, shared: true), capabilities: everything).sections, [])
  }

  func testSharedFilesAddMakeACopyAndSharedFoldersStayEmpty() {
    let copying = PutioFileMenu.Capabilities(
      canEdit: true, canDownload: true, vlcInstalled: false, playedActions: .all,
      canShare: true, canCopy: true)
    XCTAssertEqual(
      PutioFileMenu(item: item(.video, shared: true), capabilities: copying, isDownloaded: true)
        .sections,
      [[.play, .download, .share], [.makeCopy]])
    XCTAssertEqual(
      PutioFileMenu(item: item(.folder, shared: true), capabilities: copying).sections, [])
    XCTAssertFalse(PutioFileMenu(item: item(.video), capabilities: copying).contains(.makeCopy))
    var unpinned = copying
    unpinned.pinned = false
    XCTAssertFalse(
      PutioFileMenu(item: item(.video, shared: true), capabilities: unpinned).contains(.pin))
  }

  func testSelectionRequiresOwnershipForEveryMutationButAllowsDownloads() {
    let shared = item(.video, shared: true)
    XCTAssertEqual(selectionBar([shared]), [.download])
    XCTAssertEqual(selectionBar([item(.video), shared]), [.download])
    XCTAssertEqual(selectionBar([item(.folder, shared: true)]), [])
    let root = PutioFileItem(
      id: PutioFileID(rawValue: -2), parentID: .root, name: "Items shared with you",
      kind: .folder, sizeBytes: 0, createdAt: .distantPast, updatedAt: .distantPast,
      resumePositionSeconds: 0, isSharedRoot: true)
    XCTAssertEqual(selectionBar([root]), [])
    XCTAssertEqual(selectionBar([item(.folder), root]), [])
  }

  func testSelectionBarFollowsTheIssueTable() {
    let videos = [item(.video, resume: 0), item(.video, resume: 90)]
    XCTAssertEqual(selectionBar(videos), [.move, .download, .markWatched, .trash])
    XCTAssertEqual(selectionBar(videos + [item(.folder)]), [.move, .trash])
    XCTAssertEqual(selectionBar([item(.video), item(.other("pdf"))]), [.move, .trash])
    XCTAssertEqual(selectionBar([]), [.move, .trash])
  }

  func testSelectionOffersUnplayedOnlyWhenEveryFileIsPlayed() {
    XCTAssertEqual(
      selectionBar([item(.video, resume: 1), item(.video, resume: 90)]),
      [.move, .download, .markWatched, .trash])
    XCTAssertEqual(
      selectionBar([item(.video, resume: 1), item(.audio, resume: 1)]),
      [.move, .download, .markUnwatched, .trash])
  }

  func testSelectionPlayedStateIsForMediaOnlyWithResumeTrackingOn() {
    XCTAssertEqual(
      selectionBar([item(.video), item(.audio)]), [.move, .download, .markWatched, .trash])
    XCTAssertEqual(selectionBar([item(.video), item(.other("pdf"))]), [.move, .trash])
    XCTAssertEqual(
      PutioFileSelectionMenu(selected: [item(.video)], canDownload: false, playedActions: .hidden)
        .actions,
      [.move, .trash])
  }

  private func selectionBar(_ items: [PutioFileItem]) -> [PutioFileSelectionAction] {
    PutioFileSelectionMenu(selected: items, canDownload: true, playedActions: .all).actions
  }

  func testShareFollowsDownloadForFilesUnderThePreviewCap() {
    let sharing = PutioFileMenu.Capabilities(
      canEdit: true, canDownload: true, vlcInstalled: false, playedActions: .hidden,
      canShare: true)
    let cap = PutioPreviewRoute.maximumBytes
    func rows(_ kind: PutioFileKind, size: Int64 = 1, downloaded: Bool = false)
      -> [PutioFileMenuRow]
    {
      PutioFileMenu(
        item: item(kind, size: size), capabilities: sharing, isDownloaded: downloaded
      ).sections.first ?? []
    }
    XCTAssertEqual(rows(.image), [.share])
    XCTAssertEqual(rows(.pdf, size: cap), [.share])
    XCTAssertEqual(rows(.text), [.share])
    XCTAssertEqual(rows(.video, downloaded: true), [.play, .download, .share])
    XCTAssertEqual(rows(.audio, downloaded: true), [.play, .download, .share])
    XCTAssertEqual(rows(.video), [.play, .download])
    XCTAssertEqual(rows(.audio), [.play, .download])
    XCTAssertEqual(rows(.image, size: cap + 1), [.select])
    XCTAssertEqual(rows(.video, size: cap + 1, downloaded: true), [.play, .download])
    XCTAssertEqual(rows(.other("iso")), [.select])
    XCTAssertFalse(
      PutioFileMenu(item: item(.folder), capabilities: sharing, isDownloaded: true)
        .contains(.share))
    XCTAssertFalse(PutioFileMenu(item: item(.image), capabilities: everything).contains(.share))
  }

  func testPinFollowsSelectAndUnpinShowsOnPinnedItems() {
    var capabilities = everything
    capabilities.pinned = false
    XCTAssertEqual(
      PutioFileMenu(item: item(.video, resume: 0), capabilities: capabilities).sections,
      [
        [.play, .download, .openInVLC], [.select, .pin, .markWatched], [.rename, .move],
        [.trash],
      ])
    capabilities.pinned = true
    XCTAssertEqual(
      PutioFileMenu(item: item(.folder), capabilities: capabilities).sections,
      [[.select, .unpin], [.rename, .move], [.trash]])
    XCTAssertEqual(
      PutioFileMenu(item: item(.folder, shared: true), capabilities: capabilities).sections,
      [[.unpin]])
  }

  func testPinnedRowsOfferUnpinThenMove() {
    let menu = PutioFileMenu.pinnedRow(item: item(.folder), canEdit: true)
    XCTAssertEqual(menu.sections, [[.unpin], [.move]])
    XCTAssertEqual(
      PutioFileMenu.pinnedRow(item: item(.folder, shared: true), canEdit: true).sections,
      [[.unpin]])
    XCTAssertEqual(
      PutioFileMenu.pinnedRow(item: item(.video), canEdit: false).sections, [[.unpin]])
  }

  func testExclusiveLinkFollowsMoveOnOwnItemsOnly() {
    var linking = everything
    linking.canLink = true
    XCTAssertEqual(
      PutioFileMenu(item: item(.other("iso")), capabilities: linking).sections,
      [[.select], [.rename, .move, .exclusiveLink], [.trash]])
    XCTAssertEqual(
      PutioFileMenu(item: item(.folder), capabilities: linking).sections,
      [[.select], [.rename, .move, .exclusiveLink], [.trash]])
    XCTAssertFalse(
      PutioFileMenu(item: item(.folder, shared: true), capabilities: linking)
        .contains(.exclusiveLink))
    XCTAssertFalse(
      PutioFileMenu(item: item(.folder), capabilities: everything).contains(.exclusiveLink))
    XCTAssertEqual(
      PutioFileMenu.pinnedRow(item: item(.folder), canEdit: true, canLink: true).sections,
      [[.unpin], [.move, .exclusiveLink]])
    XCTAssertEqual(
      PutioFileMenu.pinnedRow(item: item(.folder, shared: true), canEdit: true, canLink: true)
        .sections,
      [[.unpin]])
  }

  private func item(
    _ kind: PutioFileKind, resume: Int = 0, shared: Bool = false, size: Int64 = 1
  ) -> PutioFileItem {
    PutioFileItem(
      id: PutioFileID(rawValue: 7), parentID: .root, name: "Item", kind: kind, sizeBytes: size,
      createdAt: .distantPast, updatedAt: .distantPast, resumePositionSeconds: resume,
      isShared: shared)
  }

  private func action(_ id: String, isDisabled: Bool = false) -> PutioItemAction {
    PutioItemAction(id: id, title: id, icon: .play, isDisabled: isDisabled) {}
  }
}
