import Foundation
import XCTest

@testable import PutioCore

final class LicenseTextTests: XCTestCase {
  private let licenses = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Config/Licenses")

  private func paragraphs(_ paths: String...) throws -> [PutioLicenseParagraph] {
    try PutioLicenseText.paragraphs(
      paths.map { try String(contentsOf: licenses.appending(path: $0), encoding: .utf8) })
  }

  func testSentryReflowsLikeTheIOSBoard() throws {
    let text = try paragraphs("SentrySDK/LICENSE.md")
    XCTAssertEqual(
      text.map(\.isHeading), [true, false, false, false, false])
    XCTAssertEqual(text[0].text, "The MIT License (MIT)")
    XCTAssertEqual(text[1].text, "Copyright (c) 2015 Sentry")
    XCTAssertEqual(
      text[3].text,
      "The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software."
    )
  }

  func testFFmpegOpensWithTheLGPLLikeTheTVBoard() throws {
    let text = try paragraphs(
      "ffmpegbuild-spm/LGPL-2.1.txt", "ffmpegbuild-spm/dav1d.BSD-2-Clause.txt",
      "ffmpegbuild-spm/zimg.WTFPL.txt", "ffmpegbuild-spm/libzvbi-ure.MIT.txt")
    XCTAssertEqual(
      Array(text.prefix(6)).map { "\($0.isHeading ? "# " : "")\($0.text)" },
      [
        "# GNU LESSER GENERAL PUBLIC LICENSE",
        "# Version 2.1, February 1999",
        "Copyright (C) 1991, 1999 Free Software Foundation, Inc. 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA Everyone is permitted to copy and distribute verbatim copies of this license document, but changing it is not allowed.",
        "[This is the first released version of the Lesser GPL. It also counts as the successor of the GNU Library Public License, version 2, hence the version number 2.1.]",
        "# Preamble",
        "The licenses for most software are designed to take away your freedom to share and change it. By contrast, the GNU General Public Licenses are intended to guarantee your freedom to share and change free software--to make sure the software is free for all its users.",
      ])
    XCTAssertTrue(
      text.contains { $0.text.hasPrefix("Copyright © 2018-2019, VideoLAN and dav1d authors") })
    XCTAssertEqual(text.map(\.id), Array(text.indices))
  }

  func testListItemsAndUnderlinedTitlesKeepTheirOwnParagraphs() {
    let text = PutioLicenseText.paragraphs([
      "Title\n=====\n\nIntro that\nwraps:\n\n  - first item\n    wraps\n  - second item\n\n---\n\n"
        + "          (a) You must give any\n              other recipients; and\n"
    ])
    XCTAssertEqual(
      text.map(\.text),
      [
        "Title", "Intro that wraps:", "- first item wraps", "- second item",
        "(a) You must give any other recipients; and",
      ])
    XCTAssertEqual(text.map(\.isHeading), [true, false, false, false, false])
  }

  func testLoadReadsEachBundledFileInOrder() throws {
    let bundle = try XCTUnwrap(Bundle(path: licenses.deletingLastPathComponent().path))
    let notice = PutioLicenseNotice(
      name: "libdovi", version: nil, license: "MIT", copyright: "quietvoid",
      source: nil, licenseText: URL(string: "https://example.com")!,
      texts: ["Licenses/libdovi/LICENSE", "Licenses/smbclient/LICENSE"])
    let text = try XCTUnwrap(PutioLicenseText.load(notice, bundle: bundle))
    XCTAssertEqual(text.filter { $0.text == "MIT License" }.count, 2)
  }
}
