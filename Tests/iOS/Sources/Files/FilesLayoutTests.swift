import PutioCore
import XCTest

@testable import Putio

@MainActor
final class FilesLayoutTests: XCTestCase {
  private static let slowRebuild = Duration.milliseconds(600)
  private let folder = [PutioFolderRoute(id: PutioFileID(rawValue: 440), title: "Low Tide")]

  func testRequestedPathSurvivesAnEmptyReportFromASlowRebuild() async throws {
    let layout = PutioFilesLayout()
    let request = UUID()
    layout.replacePath(for: request)
    let stack = PutioFilesStack(showsColumns: false, request: request)

    try await Task.sleep(for: Self.slowRebuild)

    XCTAssertFalse(
      layout.accepts([], from: stack, replacing: folder),
      "a late empty report cleared the requested path")
    layout.rootCovered(in: stack)
    XCTAssertTrue(
      layout.accepts([], from: stack, replacing: folder),
      "Back to the root stayed blocked after the stack showed the path")
  }

  func testPathSurvivesAnEmptyReportFromASlowLayoutSwitch() async throws {
    let layout = PutioFilesLayout()
    layout.show(columns: true)
    let columns = PutioFilesStack(showsColumns: true, request: nil)

    try await Task.sleep(for: Self.slowRebuild)

    XCTAssertFalse(layout.accepts([], from: columns, replacing: folder))
    layout.rootCovered(in: columns)
    XCTAssertTrue(layout.accepts([], from: columns, replacing: folder))
  }

  func testAReplacedStackCannotWriteThePath() {
    let layout = PutioFilesLayout()
    let first = UUID()
    let second = UUID()
    layout.replacePath(for: first)
    let replaced = PutioFilesStack(showsColumns: false, request: first)
    layout.rootCovered(in: replaced)
    layout.replacePath(for: second)
    let current = PutioFilesStack(showsColumns: false, request: second)

    XCTAssertFalse(layout.accepts([], from: replaced, replacing: folder))
    XCTAssertFalse(layout.accepts(folder, from: replaced, replacing: folder))
    layout.rootCovered(in: replaced)
    XCTAssertFalse(
      layout.accepts([], from: current, replacing: folder),
      "the replaced stack's root settled the new stack")

    layout.show(columns: true)
    XCTAssertFalse(layout.accepts(folder, from: current, replacing: folder))
  }

  func testAPresentingStackAcceptsPushesAndAnEmptyPathOverAnEmptyPath() {
    let layout = PutioFilesLayout()
    let request = UUID()
    layout.replacePath(for: request)
    let stack = PutioFilesStack(showsColumns: false, request: request)

    XCTAssertTrue(layout.accepts(folder, from: stack, replacing: []))
    XCTAssertTrue(layout.accepts([], from: stack, replacing: []))
    XCTAssertFalse(layout.accepts([], from: stack, replacing: folder))
  }
}
