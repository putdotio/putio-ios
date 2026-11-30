import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import PutioHarnessKit

@Test func platformContractsStayExplicit() {
  #expect(HarnessPlatform.ios.configuration.scheme == "Putio")
  #expect(
    HarnessPlatform.ios.configuration.testPlan
      == TestPlan(
        name: "Putio", targets: ["PutioSnapshotTests", "PutioFeatureTests", "PutioUITests"])
  )
  #expect(HarnessPlatform.watchos.configuration.bundleIdentifier == "io.put.dev.ios.watchkitapp")
  #expect(HarnessPlatform.watchos.configuration.testPlan == nil)
  #expect(HarnessPlatform.tvos.configuration.productDirectory == "Debug-appletvsimulator")
  #expect(
    HarnessPlatform.tvos.configuration.testPlan
      == TestPlan(name: "PutioTV", targets: ["PutioTVSnapshotTests", "PutioTVFeatureTests"])
  )
  #expect(HarnessPlatform.ios.configuration.journeyTestPlan == "PutioJourneys")
  #expect(HarnessPlatform.tvos.configuration.journeyTestPlan == "PutioTVJourneys")
}

@Test func browserJourneyArtifactsCannotOverwriteEachOther() {
  let preflights = BrowserJourneyContract.preflights
  #expect(Set(preflights.map(\.name)).count == preflights.count)
  #expect(Set(preflights.map(\.testIdentifier)).count == preflights.count)
  let screenshots =
    preflights.flatMap(\.attachmentNames) + BrowserJourneyContract.attachmentNames
  #expect(Set(screenshots).count == screenshots.count)
}

@Test func browserJourneySelectsAttachmentsBySuggestedName() throws {
  let manifest = Data(
    #"""
    [
      {
        "attachments": [
          {
            "exportedFileName": "opaque-nested.png",
            "suggestedHumanReadableName": "runtime-playback_0_123E4567-E89B-12D3-A456-426614174000.png"
          },
          {
            "exportedFileName": "opaque-root.png",
            "suggestedHumanReadableName": "runtime-sign-in"
          },
          {
            "exportedFileName": "opaque-back.png",
            "suggestedHumanReadableName": "runtime-signed-out_2_123E4567-E89B-12D3-A456-426614174002.png"
          }
        ]
      }
    ]
    """#.utf8
  )

  let selected = try selectJourneyAttachmentFiles(from: manifest)

  #expect(selected["runtime-sign-in"] == "opaque-root.png")
  #expect(selected["runtime-playback"] == "opaque-nested.png")
  #expect(selected["runtime-signed-out"] == "opaque-back.png")
}

@Test func browserJourneyRejectsMissingDuplicateAndUnsafeAttachments() {
  let missing = Data(
    #"[{"attachments":[{"exportedFileName":"root.png","suggestedHumanReadableName":"root"}]}]"#
      .utf8
  )
  #expect(throws: HarnessFailure.self) {
    try selectJourneyAttachmentFiles(from: missing, expectedNames: ["root", "nested"])
  }

  let duplicate = Data(
    #"[{"attachments":[{"exportedFileName":"one.png","suggestedHumanReadableName":"root"},{"exportedFileName":"two.png","suggestedHumanReadableName":"root"}]}]"#
      .utf8
  )
  #expect(throws: HarnessFailure.self) {
    try selectJourneyAttachmentFiles(from: duplicate, expectedNames: ["root"])
  }

  let unsafe = Data(
    #"[{"attachments":[{"exportedFileName":"../root.png","suggestedHumanReadableName":"root"}]}]"#
      .utf8
  )
  #expect(throws: HarnessFailure.self) {
    try selectJourneyAttachmentFiles(from: unsafe, expectedNames: ["root"])
  }
}

@Test func browserJourneyRequiresExactlyOnePassingTest() throws {
  let passing = Data(
    #"{"result":"Passed","totalTestCount":1,"passedTests":1,"failedTests":0,"skippedTests":0,"expectedFailures":0}"#
      .utf8
  )
  #expect(try requirePassingJourneySummary(passing).passedTests == 1)

  let extra = Data(
    #"{"result":"Passed","totalTestCount":2,"passedTests":2,"failedTests":0,"skippedTests":0,"expectedFailures":0}"#
      .utf8
  )
  #expect(throws: HarnessFailure.self) {
    try requirePassingJourneySummary(extra)
  }

  let skipped = Data(
    #"{"result":"Passed","totalTestCount":1,"passedTests":0,"failedTests":0,"skippedTests":1,"expectedFailures":0}"#
      .utf8
  )
  #expect(throws: HarnessFailure.self) {
    try requirePassingJourneySummary(skipped)
  }
}

@Test func testPlanRunRequiresEveryBundleAndRejectsSkipsWhenFontsAreRequired() throws {
  let plan = TestPlan(name: "P", targets: ["A", "B"])
  func run(_ bundles: [String: [String]], allowsSkips: Bool) throws -> String {
    let results = bundles.values.flatMap { $0 }
    let passed = results.filter { $0 == "Passed" }.count
    let failed = results.filter { $0 == "Failed" }.count
    let skipped = results.filter { $0 == "Skipped" }.count
    let result = failed > 0 ? "Failed" : passed == 0 && skipped > 0 ? "Skipped" : "Passed"
    let summary =
      #"{"result":"\#(result)","totalTestCount":\#(results.count),"passedTests":\#(passed),"failedTests":\#(failed),"skippedTests":\#(skipped),"expectedFailures":0}"#
    let nodes = bundles.sorted { $0.key < $1.key }.map { name, cases in
      let children = cases.enumerated().map { index, result in
        #"{"nodeType":"Test Case","name":"t\#(index)()","result":"\#(result)"}"#
      }.joined(separator: ",")
      return
        #"{"nodeType":"Unit test bundle","name":"\#(name)","children":[{"nodeType":"Test Suite","name":"S","children":[\#(children)]}]}"#
    }.joined(separator: ",")
    let tests = #"{"testNodes":[{"nodeType":"Test Plan","name":"P","children":[\#(nodes)]}]}"#
    return try requirePassingTestPlan(
      summary: Data(summary.utf8), tests: Data(tests.utf8), plan: plan, allowsSkips: allowsSkips)
  }
  #expect(
    try run(["A": ["Passed", "Passed"], "B": ["Passed"]], allowsSkips: false)
      == "A passed 2; B passed 1")
  #expect(
    try run(["A": ["Passed", "Skipped"], "B": ["Skipped"]], allowsSkips: true)
      == "A passed 1 and skipped 1; B passed 0 and skipped 1")
  #expect(throws: HarnessFailure.self) {
    try run(["A": ["Passed", "Skipped"], "B": ["Passed"]], allowsSkips: false)
  }
  #expect(throws: HarnessFailure.self) {
    try run(["A": ["Passed"], "B": ["Failed"]], allowsSkips: true)
  }
  #expect(throws: HarnessFailure.self) {
    try run(["A": ["Passed"]], allowsSkips: true)
  }
  #expect(throws: HarnessFailure.self) {
    try run(["A": ["Passed"], "B": []], allowsSkips: true)
  }
  #expect(throws: HarnessFailure.self) {
    try run(["A": ["Passed"], "B": ["Passed"], "C": ["Passed"]], allowsSkips: true)
  }
}

@Test func snapshotRecordingIsRefusedOnCI() {
  let harness = SimulatorHarness(
    context: RepositoryContext(root: FileManager.default.temporaryDirectory))
  let failure = #expect(throws: HarnessFailure.self) {
    try harness.test(.ios, recordSnapshots: true, environment: ["CI": "true"])
  }
  #expect(failure?.message.contains("CI compares against the committed baselines") == true)
}

@Test func proofRevisionRejectsDriftFromPinnedCommit() throws {
  try requireMatchingProofRevision(expected: "abc123", actual: "abc123")
  #expect(throws: HarnessFailure.self) {
    try requireMatchingProofRevision(expected: "abc123", actual: "def456")
  }
}

@Test func repositoryPathsStayRelativeInHarnessOutput() {
  let context = RepositoryContext(root: URL(fileURLWithPath: "/Users/example/putio-ios"))
  #expect(
    context.relativePath(for: context.proofRoot.appending(path: "run/ios"))
      == "build/proof/run/ios"
  )
}

@Test func doctorFailsOnlyForRequiredFailures() {
  let warningOnly = DoctorReport(checks: [
    DoctorCheck(name: "putio", status: .warning, required: false, detail: "missing")
  ])
  let requiredFailure = DoctorReport(checks: [
    DoctorCheck(name: "xcode", status: .failed, required: true, detail: "missing")
  ])
  #expect(warningOnly.status == "ok")
  #expect(requiredFailure.status == "failed")
}

@Test func runtimeMatchingUsesMajorMinorCompatibility() {
  #expect(runtimeMatchesSDK("26.5", "26.5.1"))
  #expect(!runtimeMatchesSDK("26.4.1", "26.5"))
}

@Test func simulatorDeviceSelectionUsesTheRuntimesSupportedCatalog() throws {
  let catalog = #"""
    {"runtimes": [
      {"name":"iOS 26.5","identifier":"ios-26-5","version":"26.5",
       "platform":"iOS","isAvailable":true,"supportedDeviceTypes":[
         {"name":"iPad","identifier":"ipad","productFamily":"iPad"},
         {"name":"iPhone 17 Pro","identifier":"iphone-17","productFamily":"iPhone"}]},
      {"name":"iOS 27.0","identifier":"ios-27-0","version":"27.0",
       "platform":"iOS","isAvailable":true,"supportedDeviceTypes":[
         {"name":"iPhone 18 Pro","identifier":"iphone-18","productFamily":"iPhone"},
         {"name":"iPhone 17 Pro","identifier":"iphone-17","productFamily":"iPhone"}]}
    ]}
    """#
  let runtimes = try JSONDecoder().decode(RuntimeList.self, from: Data(catalog.utf8)).runtimes
  let oldRuntime = try #require(runtimes.first(where: { $0.version == "26.5" }))
  let newRuntime = try #require(runtimes.first(where: { $0.version == "27.0" }))

  #expect(try oldRuntime.deviceType(for: "iPhone").identifier == "iphone-17")
  #expect(try newRuntime.deviceType(for: "iPhone").identifier == "iphone-18")
  #expect(throws: HarnessFailure.self) {
    try oldRuntime.deviceType(for: "Apple Watch")
  }
}

@Test func simulatorSelectionSkipsTheFoldableOnlyRuntime() throws {
  let catalog = #"""
    {"runtimes":[
      {"name":"iOS 27.2","identifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4",
       "version":"27.2","platform":"iOS","isAvailable":true,"supportedDeviceTypes":[
         {"name":"iPhone Duo","identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-Duo",
          "productFamily":"iPhone"}]},
      {"name":"iOS 27.2","identifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2",
       "version":"27.2","platform":"iOS","isAvailable":true,"supportedDeviceTypes":[
         {"name":"iPhone 18 Pro","identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
          "productFamily":"iPhone"}]}
    ]}
    """#
  let runtimes = try JSONDecoder().decode(RuntimeList.self, from: Data(catalog.utf8)).runtimes
  let selection = try #require(
    selectSimulator(from: runtimes, platform: "iOS", family: "iPhone", sdkVersion: "27.2"))

  #expect(selection.runtime.identifier == "com.apple.CoreSimulator.SimRuntime.iOS-27-2")
  #expect(selection.deviceType.name == "iPhone 18 Pro")
  #expect(runtimes[0].supportsFoldableDevice)
  #expect(!runtimes[1].supportsFoldableDevice)
}

@Test func duoBoardsSelectOnlyTheFoldableDeviceType() throws {
  let catalog = #"""
    {"runtimes":[
      {"name":"iOS 27.2","identifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2",
       "version":"27.2","platform":"iOS","isAvailable":true,"supportedDeviceTypes":[
         {"name":"iPhone 17 Pro","identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro",
          "productFamily":"iPhone"}]},
      {"name":"iOS 27.2","identifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4",
       "version":"27.2","platform":"iOS","isAvailable":true,"supportedDeviceTypes":[
         {"name":"iPhone Duo","identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-Duo",
          "productFamily":"iPhone"}]}
    ]}
    """#
  let runtimes = try JSONDecoder().decode(RuntimeList.self, from: Data(catalog.utf8)).runtimes
  let device = BoardDevice.duoFolded
  let selection = try #require(
    selectSimulator(
      from: runtimes, platform: "iOS", family: device.deviceFamily, sdkVersion: "27.2",
      preferredDeviceType: device.deviceType,
      requiredDeviceType: device.requiredDeviceTypeIdentifier))

  #expect(
    selection.runtime.identifier == "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4")
  #expect(selection.deviceType.identifier == "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo")
  #expect(
    selectSimulator(
      from: [runtimes[0]], platform: "iOS", family: device.deviceFamily, sdkVersion: "27.2",
      preferredDeviceType: device.deviceType,
      requiredDeviceType: device.requiredDeviceTypeIdentifier) == nil)
}

@Test func duoFoldedBoardMapsToTheFolderTestOnTheFoldedPosture() throws {
  let board = try #require(
    BoardCaptureContract.resolve(["rd-ios-duo-01-folded-folder"]).first)
  #expect(board.device == .duoFolded)
  #expect(board.testIdentifier == "PutioUITests/BoardCaptureTests/testFolder")
  #expect(board.testEnvironment["PUTIO_BOARD_DEVICE"] == "duo-folded")
  #expect(
    try BoardCaptureContract.resolve(["rd-ios-02-folder"], device: .duoFolded).first?.device
      == .duoFolded)
  try requireBoardScreenshot(
    pixelWidth: 1398, pixelHeight: 2034, matches: BoardLayout(width: 466, height: 678, scale: 3),
    board: "rd-ios-duo-01-folded-folder")
}

@Test func orientedBoardPosesTheTestAndNamesTheCaptureByOrientation() throws {
  let portrait = try #require(
    BoardCaptureContract.resolve(["rd-ios-pv-15-ipad-pdf"], orientation: .portrait).first)
  #expect(portrait.device == .ipad)
  #expect(portrait.testIdentifier == "PutioUITests/BoardCaptureTests/testIPadPreviewDocument")
  #expect(portrait.testEnvironment["PUTIO_BOARD_ORIENTATION"] == "portrait")
  #expect(portrait.testEnvironment["PUTIO_BOARD_ID"] == "rd-ios-pv-15-ipad-pdf")
  #expect(portrait.captureName == "rd-ios-pv-15-ipad-pdf-portrait")
  let posed = try #require(BoardCaptureContract.resolve(["rd-ios-pv-15-ipad-pdf"]).first)
  #expect(posed.testEnvironment["PUTIO_BOARD_ORIENTATION"] == nil)
  #expect(posed.captureName == "rd-ios-pv-15-ipad-pdf")
}

@Test func boardManifestCommandReplaysEveryOverride() throws {
  #expect(
    BoardCaptureContract.command(
      ids: ["rd-ios-02-folder", "rd-ios-04-sort"], device: .ipad, orientation: .portrait,
      xxl: true)
      == "journey --boards rd-ios-02-folder,rd-ios-04-sort --device ipad --orientation portrait --xxl"
  )
  #expect(
    BoardCaptureContract.command(
      ids: ["rd-ios-02-folder"], device: nil, orientation: nil, xxl: false)
      == "journey --boards rd-ios-02-folder")
}

@Test func heldOrientationRejectsAWindowInTheOtherPose() throws {
  let tall = BoardLayout(width: 3, height: 4, scale: 2)
  let wide = BoardLayout(width: 4, height: 3, scale: 2)
  try requireBoardOrientation(tall, held: .portrait, board: "tall")
  try requireBoardOrientation(wide, held: .landscape, board: "wide")
  try requireBoardOrientation(wide, held: nil, board: "posed")
  #expect(throws: HarnessFailure.self) {
    try requireBoardOrientation(wide, held: .portrait, board: "wide")
  }
  #expect(throws: HarnessFailure.self) {
    try requireBoardOrientation(tall, held: .landscape, board: "tall")
  }
}

@Test func duoOpenBoardMapsToTheFolderTestOnTheOpenPosture() throws {
  let board = try #require(BoardCaptureContract.resolve(["rd-ios-duo-02-open-folder"]).first)
  #expect(board.device == .duoOpen)
  #expect(board.testIdentifier == "PutioUITests/BoardCaptureTests/testFolder")
  #expect(board.testEnvironment["PUTIO_BOARD_DEVICE"] == "duo-open")
  #expect(board.device.requiredDeviceTypeIdentifier == foldableDeviceTypeIdentifier)
  try requireBoardScreenshot(
    pixelWidth: 2853, pixelHeight: 2007, matches: BoardLayout(width: 951, height: 669, scale: 3),
    board: "rd-ios-duo-02-open-folder")
}

@Test func xcodeVersionMatchesOnlyThePinnedRelease() {
  #expect(xcodeVersionMatches("Xcode 27.2", required: "27.2"))
  #expect(xcodeVersionMatches("Xcode 27.2.1", required: "27.2"))
  #expect(!xcodeVersionMatches("Xcode 27.1", required: "27.2"))
  #expect(!xcodeVersionMatches("Xcode 27.20", required: "27.2"))
  #expect(!xcodeVersionMatches("Xcode 26.6", required: "27.2"))
}

@Test func simulatorDeviceSelectionRejectsAnEmptySupportedCatalog() {
  let runtime = RuntimeRecord(
    name: "iOS 27.0", identifier: "ios-27-0", version: "27.0", platform: "iOS",
    isAvailable: true, supportedDeviceTypes: [])
  #expect(throws: HarnessFailure.self) {
    try runtime.deviceType(for: "iPhone")
  }
}

@Test func watchBuildPlanReusesOnlyAnAvailableIOSCompanion() {
  #expect(shouldBuildIOSCompanion(for: .watchos, iosCompanionAvailable: false))
  #expect(!shouldBuildIOSCompanion(for: .watchos, iosCompanionAvailable: true))
  #expect(!shouldBuildIOSCompanion(for: .ios, iosCompanionAvailable: false))
}

@Test func watchBuildRejectsMissingReusedIOSCompanion() throws {
  let root = FileManager.default.temporaryDirectory.appending(
    path: "putio-harness-watch-build-\(UUID().uuidString.lowercased())")
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(
    at: root.appending(path: "Putio.xcworkspace"), withIntermediateDirectories: true)

  #expect(throws: HarnessFailure.self) {
    try SimulatorHarness(context: RepositoryContext(root: root)).build(
      .watchos, iosCompanionAvailable: true)
  }
}

@Test func bootProgressKeepsOnlyStatusChanges() {
  let output = """
    Monitoring boot status for putio-harness-ios-run (FC13).
    [2026-10-04 17:35:26 +0000] Status=2, isTerminal=NO, Elapsed=01:03.


    [2026-10-04 17:35:27 +0000] Status=2, isTerminal=NO, Elapsed=01:04.
    [2026-10-04 17:40:31 +0000] Status=4, isTerminal=NO, Elapsed=06:08.
    [2026-10-04 17:40:32 +0000] Status=4, isTerminal=NO, Elapsed=06:09.
    [2026-10-04 17:40:45 +0000] Status=4294967295, isTerminal=YES, Elapsed=06:22.
    Data migration details:
    """
  #expect(
    bootProgressSummary(output) == """
      Monitoring boot status for putio-harness-ios-run (FC13).
      [2026-10-04 17:35:26 +0000] Status=2, isTerminal=NO, Elapsed=01:03.
      [2026-10-04 17:40:31 +0000] Status=4, isTerminal=NO, Elapsed=06:08.
      [2026-10-04 17:40:45 +0000] Status=4294967295, isTerminal=YES, Elapsed=06:22.
      Data migration details:
      """)
}

@Test func boardCaptureMustCoverTheMeasuredWindow() throws {
  let layout = BoardLayout(width: 402, height: 874, scale: 3)
  try requireBoardScreenshot(
    pixelWidth: 1206, pixelHeight: 2622, matches: layout, board: "rd-ios-02-folder")
  #expect(throws: HarnessFailure.self) {
    try requireBoardScreenshot(
      pixelWidth: 1206, pixelHeight: 1200, matches: layout, board: "rd-ios-02-folder")
  }
  #expect(throws: HarnessFailure.self) {
    try requireBoardScreenshot(
      pixelWidth: 0, pixelHeight: 0, matches: BoardLayout(width: 0, height: 0, scale: 0),
      board: "rd-ios-02-folder")
  }
}

@Test func boardCaptureAcceptsASparseLoadingScreenAndRejectsABlankOne() throws {
  let directory = FileManager.default.temporaryDirectory.appending(
    path: "putio-board-pixels-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let harness = SimulatorHarness(context: RepositoryContext(root: directory))
  let width = 3840
  let height = 2160
  let background: UInt8 = 22
  let chrome = [
    BoardPixelRect(x: 160, y: 80, width: 600, height: 110),
    BoardPixelRect(x: 160, y: 300, width: 300, height: 60),
  ]
  let spinner = BoardPixelRect(x: 1897, y: 1057, width: 46, height: 46)

  let loading = directory.appending(path: "loading.png")
  try writeBoardPNG(
    to: loading, width: width, height: height, background: background, lit: chrome + [spinner])
  let pixels = try harness.requireBoardPixels(loading, board: "rd-tvos-files-05-loading")
  #expect(pixels.width == width)
  #expect(pixels.height == height)
  #expect(throws: HarnessFailure.self) {
    try harness.requireMeaningfulScreenshot(loading, context: "centre crop")
  }

  for (name, fill, lit) in [
    ("black", UInt8(0), [BoardPixelRect]()),
    ("background", background, []),
    ("spinner-only", background, [spinner]),
  ] {
    let blank = directory.appending(path: "\(name).png")
    try writeBoardPNG(to: blank, width: width, height: height, background: fill, lit: lit)
    let failure = #expect(throws: HarnessFailure.self) {
      try harness.requireBoardPixels(blank, board: "rd-tvos-files-05-loading")
    }
    #expect(failure?.message.contains("has no meaningful visible content") == true)
  }
}

private struct BoardPixelRect {
  let x: Int
  let y: Int
  let width: Int
  let height: Int
}

private func writeBoardPNG(
  to url: URL, width: Int, height: Int, background: UInt8, lit: [BoardPixelRect]
) throws {
  var bytes = [UInt8](repeating: background, count: width * height * 4)
  for offset in stride(from: 3, to: bytes.count, by: 4) { bytes[offset] = 255 }
  for rect in lit {
    for y in rect.y..<(rect.y + rect.height) {
      for x in rect.x..<(rect.x + rect.width) {
        let index = (y * width + x) * 4
        bytes[index] = 235
        bytes[index + 1] = 235
        bytes[index + 2] = 235
      }
    }
  }
  let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
  let image = try #require(
    CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
  let destination = try #require(
    CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
  CGImageDestinationAddImage(destination, image, nil)
  #expect(CGImageDestinationFinalize(destination))
}

@Test func boardAttachmentsSelectTheLayoutJSON() throws {
  let manifest = Data(
    #"""
    [{"attachments":[
      {"exportedFileName":"a.png","suggestedHumanReadableName":"rd-ios-02-folder_0_6A4A2D1B-1C1E-4F57-9C51-9D1D7D5A9B11.png"},
      {"exportedFileName":"b.json","suggestedHumanReadableName":"rd-ios-02-folder-layout_0_0B2E7F8C-6C2C-4E9F-8E36-1A6A3F0C2D44.json"}
    ]}]
    """#.utf8)
  #expect(
    try selectJourneyAttachmentFiles(from: manifest, expectedNames: ["rd-ios-02-folder"])
      == ["rd-ios-02-folder": "a.png"])
  #expect(
    try selectJourneyAttachmentFiles(
      from: manifest, expectedNames: ["rd-ios-02-folder-layout"], fileExtension: "json")
      == ["rd-ios-02-folder-layout": "b.json"])
}

@Test func filesBrowserBootsOnlyTheSimulatorsItsPreflightsUse() {
  let all = BrowserJourneyContract.preflights.count
  #expect(BrowserJourneyContract.simulatorCount(requested: 1, preflights: all) == 1)
  #expect(BrowserJourneyContract.simulatorCount(requested: 4, preflights: all) == min(4, all))
  #expect(BrowserJourneyContract.simulatorCount(requested: 4, preflights: 1) == 1)
  #expect(BrowserJourneyContract.simulatorCount(requested: 3, preflights: 2) == 2)
  #expect(BrowserJourneyContract.simulatorCount(requested: 4, preflights: 0) == 1)
}

@Test func tvBoardsRunEachNeededTestOnceAndExportOnlyTheRequestedBoards() throws {
  let tests = try TVBoardCaptureContract.resolve([
    "rd-tvos-acc-13-storage-full", "rd-tvos-files-04-sort", "rd-tvos-files-01-root",
  ])
  #expect(
    tests == [
      TVBoardCaptureTest(
        "PutioTVUITests/TVFilesBoardCaptureTests/testFilesListPanelSortAndTrashBoards",
        ["rd-tvos-files-04-sort", "rd-tvos-files-01-root"]),
      TVBoardCaptureTest(
        "PutioTVUITests/AccountBoardCaptureTests/testAlmostFullStorage",
        ["rd-tvos-acc-13-storage-full"]),
    ])
  #expect(tests[0].name == "TVFilesBoardCaptureTests-testFilesListPanelSortAndTrashBoards")
  #expect(throws: HarnessFailure.self) { try TVBoardCaptureContract.resolve([]) }
  #expect(throws: HarnessFailure.self) {
    try TVBoardCaptureContract.resolve(["rd-tvos-home-06-empty", "rd-tvos-home-06-empty"])
  }
  #expect {
    try TVBoardCaptureContract.resolve(["rd-tvos-home-06-empty", "rd-ios-02-folder"])
  } throws: { error in
    (error as? HarnessFailure)?.message.hasPrefix(
      "no board table entry for rd-ios-02-folder; known boards: rd-tvos-home-01-launch, ") == true
  }
}

@Test func tvBoardTableMatchesTheBoardsItsTestsCapture() throws {
  let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Tests/tvOSUITests/Sources")
  var captured: [String: [String]] = [:]
  for file in try FileManager.default.contentsOfDirectory(atPath: sources.path).sorted()
  where file.hasSuffix("BoardCaptureTests.swift") {
    var test = ""
    for line in try String(contentsOf: sources.appending(path: file), encoding: .utf8)
      .split(separator: "\n")
    {
      if let method = line.firstMatch(of: /func (test\w+)\(/) {
        test = "PutioTVUITests/\(file.dropLast(6))/\(method.1)"
      }
      for board in line.matches(of: /"(rd-tvos-[a-z0-9-]+)"/) {
        captured[test, default: []].append(String(board.1))
      }
    }
  }
  #expect(
    Dictionary(
      uniqueKeysWithValues: TVBoardCaptureContract.tests.map { ($0.testIdentifier, $0.boards) })
      == captured)
  #expect(Set(TVBoardCaptureContract.boards).count == TVBoardCaptureContract.boards.count)
  #expect(TVBoardCaptureContract.boards.count == 73)
}

@Test func boardRunFailsNamingEveryBoardWithoutACapture() throws {
  try requireBoardCaptures([], requested: 3)
  #expect {
    try requireBoardCaptures(
      [
        BoardCaptureFailure(
          boards: ["rd-tvos-hist-05-clear", "rd-tvos-hist-10-clear-failed"],
          error: HarnessFailure("test failed"))
      ], requested: 3)
  } throws: { error in
    (error as? HarnessFailure)?.message
      == "2 of 3 boards produced no capture: rd-tvos-hist-05-clear, rd-tvos-hist-10-clear-failed"
      + "\n\n[rd-tvos-hist-05-clear, rd-tvos-hist-10-clear-failed] test failed"
  }
}

@Test func tvBoardArtifactsOmitTheIOSOnlyManifestFields() throws {
  let artifact = BoardArtifact(
    board: "rd-tvos-files-01-root", device: nil, orientation: nil, textSize: .standard,
    deviceType: "Apple TV 4K (3rd generation)", pointWidth: nil, pointHeight: nil,
    path: "build/proof/run/tvos/rd-tvos-files-01-root.png", sha256: "digest")
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  #expect(
    String(decoding: try encoder.encode(artifact), as: UTF8.self)
      == #"{"board":"rd-tvos-files-01-root","deviceType":"Apple TV 4K (3rd generation)","#
      + #""path":"build/proof/run/tvos/rd-tvos-files-01-root.png","sha256":"digest","#
      + #""textSize":"standard"}"#)
}
