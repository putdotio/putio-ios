import PutioCore
import XCTest

@testable import PutioDomain
@testable import PutioTV

final class TVBoardIconTests: XCTestCase {
  func testAccountRowsAndPanelsUseTheBoardGlyphs() {
    XCTAssertEqual(TVAccountRow.trash.icon, .putio(.trashSimple))
    XCTAssertEqual(TVAccountRow.licenses.icon, .putio(.scroll))
    XCTAssertEqual(TVAccountRow.manageTrash.panelIcon, .putio(.trashFill))
    XCTAssertEqual(TVAccountRow.privacy.panelIcon, .putio(.shieldCheckFill))
    XCTAssertEqual(TVAccountRow.resume.panelIcon, .putio(.playCircleFill))
  }

  func testFileKindsUseFilledGlyphs() {
    XCTAssertEqual(PutioFileRowModel.Kind.video.icon, .fileVideoFill)
    XCTAssertEqual(PutioFileRowModel.Kind.archive.icon, .fileZipFill)
  }
}
