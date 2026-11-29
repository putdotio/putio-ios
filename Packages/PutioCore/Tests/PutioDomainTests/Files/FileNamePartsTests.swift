import XCTest

@testable import PutioDomain

final class FileNamePartsTests: XCTestCase {
  func testEpisodeLeadKeepsTheEpisodeAndTheTailKeepsTheReleaseGroup() throws {
    let parts = try XCTUnwrap(PutioFileNameParts("Blue.Lights.S04E01.1080p.HDTV.H264-ORGANiC.mkv"))
    XCTAssertEqual(parts.lead, "Blue.Lights.S04E01")
    XCTAssertEqual(parts.middle, ".1080p.HDTV.H264-")
    XCTAssertEqual(parts.tail, "ORGANiC.mkv")
  }

  func testWithoutAReleaseGroupTheTailIsTheExtension() throws {
    let parts = try XCTUnwrap(PutioFileNameParts("Blue.Lights.S04E01.en.srt"))
    XCTAssertEqual(parts.lead, "Blue.Lights.S04E01")
    XCTAssertEqual(parts.middle, ".en")
    XCTAssertEqual(parts.tail, ".srt")
  }

  func testNamesWithoutAnEpisodeAreNotSplit() {
    XCTAssertNil(PutioFileNameParts("FFTT Tree Rings Oct 23, 2026.mp3"))
    XCTAssertNil(PutioFileNameParts("Sintel.2010.1080p.mkv"))
  }
}
