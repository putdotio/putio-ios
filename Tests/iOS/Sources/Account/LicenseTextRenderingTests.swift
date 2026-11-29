import PutioCore
import SwiftUI
import XCTest

@testable import Putio

final class LicenseTextRenderingTests: XCTestCase {
  private let viewport = CGSize(width: 402, height: 874)

  @MainActor
  func testLicenseTextFadesAboveTheBottomEdge() throws {
    let notice = try XCTUnwrap(
      PutioLicenseManifest.load(.main)?.packages.first { $0.name == "Sentry" })
    _ = try assertRenderingSnapshot(
      name: "license-text", view: screen(notice), size: viewport)
  }

  @MainActor
  func testMissingLicenseTextShowsTheErrorState() throws {
    let notice = try JSONDecoder().decode(
      PutioLicenseNotice.self,
      from: Data(
        #"{"name":"Sentry","license":"MIT","copyright":"Sentry","licenseText":"https://example.com","texts":[]}"#
          .utf8))
    _ = try assertRenderingSnapshot(
      name: "license-text-missing", view: screen(notice), size: viewport)
  }

  @MainActor
  private func screen(_ notice: PutioLicenseNotice) -> some View {
    NavigationStack { OpenSourceLicenseTextView(notice: notice) }
      .tint(PutioTheme.Colors.accent)
  }
}
