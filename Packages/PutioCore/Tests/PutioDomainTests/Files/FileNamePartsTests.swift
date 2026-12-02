import XCTest

@testable import PutioDomain

final class FileNamePartsTests: XCTestCase {
  func testEpisodeLeadKeepsTheEpisodeAndTheTailKeepsTheReleaseGroup() throws {
    let parts = try XCTUnwrap(
      PutioFileNameParts("Blue.Lights.S04E01.1080p.HDTV.H264-ORGANiC.mkv"))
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

  func testShorteningsDropTheReleaseDetailsBeforeTheReleaseGroup() throws {
    let parts = try XCTUnwrap(
      PutioFileNameParts("Blue.Lights.S04E01.1080p.HDTV.H264-ORGANiC.mkv"))
    let shortenings = parts.shortenings
    XCTAssertEqual(shortenings.first, "Blue.Lights.S04E01.1080p.HDTV.H264-ORGANiC.mkv")
    XCTAssertTrue(shortenings.contains("Blue.Lights.S04E01.1080p…ORGANiC.mkv"))
    XCTAssertTrue(shortenings.contains("Blue.Lights.S04E01…ORGANiC.mkv"))
    XCTAssertTrue(shortenings.contains("Blue.Lights.S04E01…"))
    XCTAssertTrue(shortenings.contains("Blue.Li…S04E01"))
    XCTAssertTrue(shortenings.contains("B…S04E01"))
    XCTAssertEqual(shortenings.last, "…S04E01")
    XCTAssertTrue(shortenings.allSatisfy { $0.contains("S04E01") })
    XCTAssertEqual(shortenings.count, Set(shortenings).count)
    XCTAssertEqual(shortenings, shortenings.sorted { $0.count > $1.count })
  }

  func testShorteningsOfANameEndingInTheEpisodeStayUnique() throws {
    for name in ["Blue Lights S04E01 1080p", "Blue.Lights.S04E01"] {
      let shortenings = try XCTUnwrap(PutioFileNameParts(name)).shortenings
      XCTAssertEqual(shortenings.count, Set(shortenings).count, name)
    }
  }

  func testNamesWithoutAnEpisodeAreNotSplit() {
    XCTAssertNil(PutioFileNameParts("FFTT Tree Rings Oct 23, 2026.mp3"))
    XCTAssertNil(PutioFileNameParts("Sintel.2010.1080p.mkv"))
  }
}
