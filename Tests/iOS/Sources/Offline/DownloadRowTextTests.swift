import PutioCore
import SwiftUI
import Vision
import XCTest

@testable import Putio

@MainActor
final class DownloadRowTextTests: XCTestCase {
  private let episode = "Night.Ferry.S04E02.1080p.HDTV.H264-PUTIO.mkv"

  func testAnEpisodeNameNarrowerThanItsLeadKeepsTheHeadAndTheEpisode() async throws {
    _ = SnapshotEnvironment.registersBrandFonts
    let width = try idealWidth(name(Text(verbatim: "Night.Ferry.S04E02"))) * 0.75
    let lines = try await read(name(PutioFileName(episode)), width: width, label: "narrow")
    XCTAssertTrue(
      lines.contains { normalized($0).hasPrefix("Night") && normalized($0).hasSuffix("S04E02") },
      "\(Int(width)) pt lost the head or the episode: \(lines)")
  }

  func testAnEpisodeNameNarrowerThanItsShortestHeadKeepsTheWholeEpisode() async throws {
    _ = SnapshotEnvironment.registersBrandFonts
    let width = try idealWidth(name(Text(verbatim: "…S04E02")), size: .xxLarge) + 1
    let lines = try await read(
      name(PutioFileName(episode)), width: width, label: "episode", size: .xxLarge)
    XCTAssertTrue(
      lines.contains { normalized($0).hasSuffix("S04E02") },
      "\(Int(width)) pt cut the episode: \(lines)")
  }

  func testLargeTextDetailsWrapBetweenWords() async throws {
    _ = SnapshotEnvironment.registersBrandFonts
    let row = PutioFileRow(
      PutioFileRowModel(
        name: "Northbound.2019.1080p.mkv", kind: .video, sizeText: "1.1 GB", dateText: "yesterday",
        playbackState: .played, showsDisclosure: false))
    for width in stride(from: CGFloat(200), through: 300, by: 20) {
      let lines = try await read(row, width: width, label: "details", size: .xxLarge)
      XCTAssertTrue(
        lines.contains { $0.contains("yesterday") },
        "\(Int(width)) pt broke yesterday mid-word: \(lines)")
    }
  }

  private func name(_ view: some View) -> some View {
    view.putioFont(PutioTheme.Typography.body)
  }

  private func normalized(_ line: String) -> String {
    line.replacingOccurrences(of: "O", with: "0").replacingOccurrences(of: "...", with: "…")
  }

  private func idealWidth(_ view: some View, size: DynamicTypeSize = .large) throws -> CGFloat {
    let renderer = ImageRenderer(content: view.fixedSize().dynamicTypeSize(size))
    renderer.scale = 1
    return CGFloat(try XCTUnwrap(renderer.cgImage, "the name did not render").width)
  }

  private func read(
    _ view: some View, width: CGFloat, label: String, size: DynamicTypeSize = .large
  ) async throws -> [String] {
    let renderer = ImageRenderer(
      content:
        view
        .frame(width: width, alignment: .leading)
        .padding()
        .background(.black)
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(size))
    renderer.scale = 3
    let image = try XCTUnwrap(renderer.cgImage, "the row did not render")

    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    let lines = try await request.perform(on: image).compactMap {
      $0.topCandidates(1).first?.string
    }

    let attachment = XCTAttachment(image: UIImage(cgImage: image))
    attachment.name = "\(label)-\(Int(width))-\(size)"
    attachment.lifetime = .keepAlways
    add(attachment)
    return lines
  }
}
