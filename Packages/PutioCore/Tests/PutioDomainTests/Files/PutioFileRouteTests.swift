import Foundation
import XCTest

@testable import PutioDomain

final class PutioFileRouteTests: XCTestCase {
  func testSortMenuChecksOneFieldAndOneOrderAndVideosClearsTheField() {
    let inherited = PutioFolderSortChoices(current: nil)
    XCTAssertNil(inherited.checkedField)
    XCTAssertEqual(inherited.orders.map(\.orderTitle), ["A to Z", "Z to A"])
    XCTAssertEqual(inherited.selecting(.size), .sizeAscending)

    let largest = PutioFolderSortChoices(current: .sizeDescending)
    XCTAssertEqual(largest.checkedField, .size)
    XCTAssertEqual(largest.orders.map(\.orderTitle), ["Smallest first", "Largest first"])
    XCTAssertTrue(largest.isChecked(.sizeDescending))
    XCTAssertEqual(largest.selecting(.dateAdded), .dateAddedDescending)
    XCTAssertEqual(
      PutioFolderSortChoices(current: .dateModifiedAscending).orders.map(\.orderTitle),
      ["Oldest first", "Newest first"])

    let watched = PutioFolderSortChoices(current: .watchStatusDescending)
    XCTAssertNil(watched.checkedField)
    XCTAssertEqual(watched.orders, [.nameAscending, .nameDescending])
    XCTAssertFalse(watched.orders.contains(where: watched.isChecked))
    XCTAssertEqual(
      PutioFolderSortChoices.videoOrders.map(\.orderTitle), ["Unwatched first", "Watched first"])
    XCTAssertEqual(watched.selecting(.type), .typeAscending)
    XCTAssertEqual(
      PutioFolderSortChoices.fields.map(\.menuTitle),
      ["Name", "Size", "Date added", "Date modified", "Type"])
  }

  func testSortSummaryNamesTheMenuFieldAndOrder() {
    let androidSummaries: [(PutioFolderSort, String)] = [
      (.nameAscending, "Name, A to Z"),
      (.nameDescending, "Name, Z to A"),
      (.sizeAscending, "Size, smallest first"),
      (.sizeDescending, "Size, largest first"),
      (.dateAddedAscending, "Date added, oldest first"),
      (.dateAddedDescending, "Date added, newest first"),
      (.dateModifiedAscending, "Date modified, oldest first"),
      (.dateModifiedDescending, "Date modified, newest first"),
      (.typeAscending, "Type, A to Z"),
      (.typeDescending, "Type, Z to A"),
      (.watchStatusAscending, "Unwatched first"),
      (.watchStatusDescending, "Watched first"),
    ]
    XCTAssertEqual(androidSummaries.count, PutioFolderSortKey.allCases.count * 2)
    for (sort, summary) in androidSummaries {
      XCTAssertEqual(sort.menuLabel, summary)
      let menuWording =
        sort.key == .watchStatus ? sort.orderTitle : "\(sort.key.menuTitle), \(sort.orderTitle)"
      XCTAssertEqual(sort.menuLabel.lowercased(), menuWording.lowercased(), "\(sort)")
    }
  }

  func testDeletionPresentationDistinguishesTrashFromPermanentDeletion() {
    let trash = PutioFileDeletionPresentation(trashEnabled: true)
    XCTAssertEqual(trash.actionTitle, "Move to trash")
    XCTAssertEqual(
      trash.progressTitle(currentItem: 1, totalItems: 2), "Moving item 1 of 2 to Trash…")
    XCTAssertEqual(
      trash.failureTitle(allItemsFailed: false), "Some items couldn’t be moved to Trash")
    XCTAssertEqual(
      trash.outcomeMessage(succeeded: 1, failed: 1),
      "Moved 1 item to Trash. 1 couldn’t be moved to Trash.")

    let permanentDelete = PutioFileDeletionPresentation(trashEnabled: false)
    XCTAssertEqual(permanentDelete.actionTitle, "Delete permanently")
    let alert = PutioFileDeletionPresentation.permanentDeleteAlert(itemCount: 1) {}
    XCTAssertEqual(alert.title, "Delete 1 item permanently?")
    XCTAssertEqual(alert.message, "Trash is off for this account, so this can’t be undone.")
    XCTAssertEqual(alert.confirmTitle, "Delete")
    XCTAssertEqual(
      permanentDelete.progressTitle(currentItem: 1, totalItems: 2),
      "Deleting item 1 of 2…"
    )
    XCTAssertEqual(
      permanentDelete.failureTitle(allItemsFailed: false),
      "Some items couldn’t be deleted"
    )
    XCTAssertEqual(
      permanentDelete.outcomeMessage(succeeded: 1, failed: 1),
      "Deleted 1 item. 1 couldn’t be deleted."
    )
  }

  func testFolderRouteIdentityAndHashUseOnlyStableID() {
    let original = PutioFolderRoute(id: PutioFileID(rawValue: 42), title: "Original")
    let renamed = PutioFolderRoute(id: PutioFileID(rawValue: 42), title: "Renamed")
    let other = PutioFolderRoute(id: PutioFileID(rawValue: 43), title: "Original")

    XCTAssertEqual(original, renamed)
    XCTAssertEqual(Set([original, renamed]).count, 1)
    XCTAssertNotEqual(original, other)
  }

  func testFolderAndFileRoutesRemainSeparate() throws {
    let folder = BrowserTestFixtures.item(id: 10, name: "Shows", kind: .folder)
    let file = BrowserTestFixtures.item(id: 11, name: "Episode.mkv", kind: .video)

    let folderPresentation = PutioBrowserItemPresentation(item: folder)
    XCTAssertEqual(folderPresentation.folderRoute?.id, folder.id)
    XCTAssertEqual(folderPresentation.folderRoute?.title, folder.name)
    XCTAssertNil(folderPresentation.fileRoute)

    let filePresentation = PutioBrowserItemPresentation(item: file)
    XCTAssertNil(filePresentation.folderRoute)
    XCTAssertEqual(try XCTUnwrap(filePresentation.fileRoute).item, file)
  }

  func testRowPresentationMapsEveryRuntimeKind() {
    let cases: [(PutioFileKind, PutioFileRowModel.Kind)] = [
      (.folder, .folder),
      (.video, .video),
      (.audio, .audio),
      (.image, .image),
      (.pdf, .pdf),
      (.text, .text),
      (.other("ARCHIVE"), .archive),
      (.other("SWF"), .file),
    ]

    for (index, testCase) in cases.enumerated() {
      let item = BrowserTestFixtures.item(id: index, kind: testCase.0)
      XCTAssertEqual(PutioBrowserItemPresentation(item: item).row.kind, testCase.1)
    }
  }

  func testRowsMarkStartedAndPlayedVideoAndAudio() {
    let cases: [(PutioFileKind, Int, Int, PutioIcon?, Double?)] = [
      (.video, 0, 90, nil, nil),
      (.video, 300, 90, .eye, 0.55),
      (.video, 1, 90, .eye, 1),
      (.video, 300, 0, .eye, 1),
      (.video, 300, -5, .eye, 0.55),
      (.audio, 300, 150, .headphones, 0.55),
      (.audio, 0, 90, nil, nil),
      (.audio, 300, 95, .headphones, 0.55),
      (.audio, 1, 95, .headphones, 1),
      (.audio, 3, 80, .headphones, 0.55),
      (.image, 300, 90, nil, nil),
      (.folder, 1, 90, nil, nil),
    ]

    for (kind, startFrom, threshold, icon, opacity) in cases {
      let item = PutioFileItem(
        id: PutioFileID(rawValue: 1), parentID: .root, name: "file", kind: kind, sizeBytes: 1,
        createdAt: .distantPast, updatedAt: .distantPast, resumePositionSeconds: startFrom,
        playedRule: PutioPlayedRule(thresholdPercent: threshold))
      let mark = PutioBrowserItemPresentation(item: item).row.playbackMark
      let context = "\(kind) start_from \(startFrom) threshold \(threshold)"
      XCTAssertEqual(mark?.icon, icon, context)
      XCTAssertEqual(mark?.opacity, opacity, context)
    }
  }

  func testOnlyVideoRoutesRefineIntoPlaybackRoutes() throws {
    let video = PutioFileRoute(item: BrowserTestFixtures.item(id: 20, kind: .video))
    let videoRoute = try XCTUnwrap(video.videoPlaybackRoute)
    XCTAssertEqual(videoRoute.id, video.item.id)
    XCTAssertEqual(videoRoute.parentID, video.item.parentID)
    XCTAssertEqual(videoRoute.title, video.item.name)

    let nonVideoKinds: [PutioFileKind] = [
      .audio,
      .image,
      .pdf,
      .other("ARCHIVE"),
    ]
    for (index, kind) in nonVideoKinds.enumerated() {
      let route = PutioFileRoute(
        item: BrowserTestFixtures.item(id: 21 + index, kind: kind)
      )
      XCTAssertNil(route.videoPlaybackRoute, "\(kind) unexpectedly opened the video player")
    }
  }

  func testNextVideoMapsIntoPlaybackRoute() {
    let nextVideo = PutioNextVideo(
      id: PutioFileID(rawValue: 22),
      parentID: PutioFileID(rawValue: 10),
      name: "Episode 2.mkv"
    )
    let resolution = PutioPlaybackResolution.ready(
      PutioPlaybackSource(
        url: URL(fileURLWithPath: "/episode-2.m3u8"),
        startFromSeconds: 37
      )
    )
    let playableNextVideo = PutioPlayableNextVideo(
      video: nextVideo,
      initialResolution: resolution
    )

    let route = PutioVideoRoute(nextVideo: playableNextVideo)

    XCTAssertEqual(route.id, nextVideo.id)
    XCTAssertEqual(route.parentID, nextVideo.parentID)
    XCTAssertEqual(route.title, nextVideo.name)
    XCTAssertEqual(route.initialResolution, resolution)
  }

  func testRowPresentationUsesRawNameSizeRelativeDateAndWatchedState() throws {
    let item = BrowserTestFixtures.item(
      id: 12,
      name: "The.Wire.S03E04.Back.Burners.mkv",
      kind: .video,
      sizeBytes: 4_682_500_000,
      resumePositionSeconds: 1
    )

    let presentation = PutioBrowserItemPresentation(
      item: item,
      relativeTo: BrowserTestFixtures.referenceDate,
      locale: Locale(identifier: "en_US")
    )

    XCTAssertEqual(presentation.row.name, item.name)
    XCTAssertEqual(presentation.row.kind, .video)
    XCTAssertEqual(presentation.row.playbackState, .played)
    XCTAssertEqual(presentation.row.sizeText, "4.7 GB")
    XCTAssertNotNil(presentation.row.dateText)
  }

  func testRowDateShowsWhenAddedOnlyUnderDateAddedSort() {
    // The fixture was added two days and last changed one day before now.
    let item = BrowserTestFixtures.item(id: 15, kind: .video)
    func relativeDate(_ sort: PutioFolderSort?) -> String? {
      PutioBrowserItemPresentation(
        item: item,
        relativeTo: BrowserTestFixtures.referenceDate,
        locale: Locale(identifier: "en_US"),
        sort: sort
      ).row.dateText
    }

    XCTAssertEqual(relativeDate(.dateAddedDescending), "2 days ago")
    XCTAssertEqual(relativeDate(.dateAddedAscending), "2 days ago")
    XCTAssertEqual(relativeDate(.dateModifiedDescending), "yesterday")
    XCTAssertEqual(relativeDate(.nameAscending), "yesterday")
    XCTAssertEqual(relativeDate(nil), "yesterday")
  }

  func testSortKeysUseTheSharedProductLabels() {
    XCTAssertEqual(
      PutioFolderSortKey.allCases.map(\.title),
      ["Name", "Size", "Date Added", "Date Modified", "Type", "Watch Status"])
  }

  func testRowRelativeDateFollowsEachRequestedLocale() {
    let item = BrowserTestFixtures.item(id: 14, kind: .video)
    func relativeDate(_ identifier: String) -> String? {
      PutioBrowserItemPresentation(
        item: item,
        relativeTo: BrowserTestFixtures.referenceDate,
        locale: Locale(identifier: identifier)
      ).row.dateText
    }

    XCTAssertEqual(relativeDate("en_US"), "yesterday")
    XCTAssertEqual(relativeDate("de_DE"), "gestern")
    XCTAssertEqual(relativeDate("en_US"), "yesterday")
  }

  func testFolderRowShowsSizeAndRelativeDate() {
    let folder = BrowserTestFixtures.item(
      id: 13,
      name: "Films",
      kind: .folder,
      sizeBytes: 4_682_500_000
    )

    let row = PutioBrowserItemPresentation(
      item: folder,
      relativeTo: BrowserTestFixtures.referenceDate,
      locale: Locale(identifier: "en_US")
    ).row
    XCTAssertEqual(row.sizeText, "4.7 GB")
    XCTAssertEqual(row.dateText, "yesterday")
  }

  func testFoldersUnderAFriendNameTheFriendWhoSharedThem() {
    func folder(_ id: Int, _ name: String, sharedRoot: Bool = false) -> PutioFileItem {
      PutioFileItem(
        id: PutioFileID(rawValue: id), parentID: .root, name: name, kind: .folder, sizeBytes: 0,
        createdAt: .distantPast, updatedAt: .distantPast, resumePositionSeconds: 0,
        isShared: true, isSharedRoot: sharedRoot)
    }
    let shared = folder(1, "Items shared with you", sharedRoot: true)
    let sharedRoute = PutioFolderRoute.root.child(shared, in: nil)
    XCTAssertNil(sharedRoute.sharedBy)
    let friend = sharedRoute.child(folder(2, "deniz"), in: shared)
    XCTAssertEqual(friend.sharedBy, "deniz")
    XCTAssertEqual(
      friend.child(folder(3, "Holiday 2026"), in: folder(2, "deniz")).sharedBy, "deniz")
  }
}
