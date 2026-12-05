import XCTest

@testable import PutioDomain

final class FileNamePartsTests: XCTestCase {
  func testEpisodeLeadKeepsTheEpisodeAndTheTailKeepsTheReleaseGroup() throws {
    let parts = try XCTUnwrap(
      PutioFileNameParts("Low.Tide.S04E01.1080p.HDTV.H264-PUTIO.mkv"))
    XCTAssertEqual(parts.lead, "Low.Tide.S04E01")
    XCTAssertEqual(parts.middle, ".1080p.HDTV.H264-")
    XCTAssertEqual(parts.tail, "PUTIO.mkv")
  }

  func testWithoutAReleaseGroupTheTailIsTheExtension() throws {
    let parts = try XCTUnwrap(PutioFileNameParts("Low.Tide.S04E01.en.srt"))
    XCTAssertEqual(parts.lead, "Low.Tide.S04E01")
    XCTAssertEqual(parts.middle, ".en")
    XCTAssertEqual(parts.tail, ".srt")
  }

  func testShorteningsDropTheReleaseDetailsBeforeTheReleaseGroup() throws {
    let parts = try XCTUnwrap(
      PutioFileNameParts("Low.Tide.S04E01.1080p.HDTV.H264-PUTIO.mkv"))
    let shortenings = parts.shortenings
    XCTAssertEqual(shortenings.first, "Low.Tide.S04E01.1080p.HDTV.H264-PUTIO.mkv")
    XCTAssertTrue(shortenings.contains("Low.Tide.S04E01.1080p…PUTIO.mkv"))
    XCTAssertTrue(shortenings.contains("Low.Tide.S04E01…PUTIO.mkv"))
    XCTAssertTrue(shortenings.contains("Low.Tide.S04E01…"))
    XCTAssertTrue(shortenings.contains("Low.T…S04E01"))
    XCTAssertTrue(shortenings.contains("L…S04E01"))
    XCTAssertEqual(shortenings.last, "…S04E01")
    XCTAssertTrue(shortenings.allSatisfy { $0.contains("S04E01") })
    XCTAssertEqual(shortenings.count, Set(shortenings).count)
    XCTAssertEqual(shortenings, shortenings.sorted { $0.count > $1.count })
  }

  func testShorteningsOfANameEndingInTheEpisodeStayUnique() throws {
    for name in ["Low Tide S04E01 1080p", "Low.Tide.S04E01"] {
      let shortenings = try XCTUnwrap(PutioFileNameParts(name)).shortenings
      XCTAssertEqual(shortenings.count, Set(shortenings).count, name)
    }
  }

  func testNamesWithoutAnEpisodeAreNotSplit() {
    XCTAssertNil(PutioFileNameParts("FFTT Tree Rings Oct 23, 2026.mp3"))
    XCTAssertNil(PutioFileNameParts("Northbound.2019.1080p.mkv"))
  }
}
