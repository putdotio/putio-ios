import Foundation

public enum HarnessPlatform: String, CaseIterable, Codable, Sendable {
  case ios
  case watchos
  case tvos

  public var configuration: PlatformConfiguration {
    switch self {
    case .ios:
      PlatformConfiguration(
        scheme: "Putio",
        bundleIdentifier: "io.put.dev.ios",
        sdk: "iphonesimulator",
        destination: "generic/platform=iOS Simulator",
        productDirectory: "Debug-iphonesimulator",
        appName: "Putio.app",
        runtimePlatform: "iOS",
        deviceFamily: "iPhone",
        testPlan: TestPlan(
          name: "Putio", targets: ["PutioSnapshotTests", "PutioFeatureTests", "PutioUITests"]),
        journeyTestPlan: "PutioJourneys"
      )
    case .watchos:
      PlatformConfiguration(
        scheme: "PutioWatch",
        bundleIdentifier: "io.put.dev.ios.watchkitapp",
        sdk: "watchsimulator",
        destination: "generic/platform=watchOS Simulator",
        productDirectory: "Debug-watchsimulator",
        appName: "PutioWatch.app",
        runtimePlatform: "watchOS",
        deviceFamily: "Apple Watch"
      )
    case .tvos:
      PlatformConfiguration(
        scheme: "PutioTV",
        bundleIdentifier: "io.put.dev.tvos",
        sdk: "appletvsimulator",
        destination: "generic/platform=tvOS Simulator",
        productDirectory: "Debug-appletvsimulator",
        appName: "PutioTV.app",
        runtimePlatform: "tvOS",
        deviceFamily: "Apple TV",
        testPlan: TestPlan(
          name: "PutioTV", targets: ["PutioTVSnapshotTests", "PutioTVFeatureTests"]),
        journeyTestPlan: "PutioTVJourneys"
      )
    }
  }
}

public struct TestPlan: Equatable, Sendable {
  public let name: String
  public let targets: [String]

  public init(name: String, targets: [String]) {
    self.name = name
    self.targets = targets
  }
}

public struct PlatformConfiguration: Equatable, Sendable {
  public let scheme: String
  public let bundleIdentifier: String
  public let sdk: String
  public let destination: String
  public let productDirectory: String
  public let appName: String
  public let runtimePlatform: String
  public let deviceFamily: String
  public let testPlan: TestPlan?
  public let journeyTestPlan: String?

  public init(
    scheme: String,
    bundleIdentifier: String,
    sdk: String,
    destination: String,
    productDirectory: String,
    appName: String,
    runtimePlatform: String,
    deviceFamily: String,
    testPlan: TestPlan? = nil,
    journeyTestPlan: String? = nil
  ) {
    self.scheme = scheme
    self.bundleIdentifier = bundleIdentifier
    self.sdk = sdk
    self.destination = destination
    self.productDirectory = productDirectory
    self.appName = appName
    self.runtimePlatform = runtimePlatform
    self.deviceFamily = deviceFamily
    self.testPlan = testPlan
    self.journeyTestPlan = journeyTestPlan
  }
}

public enum PlatformSelection: Equatable, Sendable {
  case one(HarnessPlatform)
  case all

  public var platforms: [HarnessPlatform] {
    switch self {
    case .one(let platform): [platform]
    case .all: HarnessPlatform.allCases
    }
  }
}

public enum OutputFormat: String, Equatable, Sendable {
  case text
  case json
}

public enum CaptureScenario: String, CaseIterable, Equatable, Sendable {
  case signedOut = "signed-out"
  case gallery
  case signedIn = "signed-in"
}

public enum JourneyScenario: String, CaseIterable, Equatable, Sendable {
  case localFiles = "local-files"
  case filesBrowser = "files-browser"
  case deviceSignIn = "device-sign-in"
  case liveFilesBrowser = "live-files-browser"
  case liveDownloads = "live-downloads"
  case liveDeviceSignIn = "live-device-sign-in"

  var fixtureSet: String {
    switch self {
    case .localFiles: "putilator-local-files-v1"
    case .filesBrowser: "seeded-runtime-loop-v5"
    case .deviceSignIn: "seeded-device-sign-in-v4"
    case .liveFilesBrowser: "live-devs-auto-fixture-folder-v1"
    case .liveDownloads: "live-devs-auto-downloads-v1"
    case .liveDeviceSignIn: "live-devs-auto-device-code-v1"
    }
  }

  public var platforms: [HarnessPlatform] {
    switch self {
    case .localFiles: [.ios, .tvos]
    case .filesBrowser, .liveFilesBrowser, .liveDownloads: [.ios]
    case .deviceSignIn, .liveDeviceSignIn: [.tvos]
    }
  }

  /// Live scenarios sign in to the devs-auto account; the rest are seeded.
  public var isLive: Bool {
    self == .liveFilesBrowser || self == .liveDownloads || self == .liveDeviceSignIn
  }
}

public enum SurfaceCommand: String, CaseIterable, Equatable, Sendable {
  case build
  case boot
  case launch
  case exercise
  case screenshot
  case record
  case proof
}

public enum HarnessInvocation: Equatable, Sendable {
  case help
  case doctor(output: OutputFormat)
  case surface(
    command: SurfaceCommand,
    platforms: PlatformSelection,
    runID: String?,
    recordSeconds: Int,
    scenario: CaptureScenario,
    output: OutputFormat,
    device: String? = nil
  )
  case test(
    platform: HarnessPlatform,
    recordSnapshots: Bool,
    output: OutputFormat
  )
  case journey(
    platform: HarnessPlatform,
    scenario: JourneyScenario,
    runID: String?,
    only: [String] = [],
    simulators: Int = 1,
    output: OutputFormat
  )
  case boards(
    platform: HarnessPlatform = .ios, ids: [String], xxl: Bool = false,
    device: BoardDevice? = nil,
    orientation: BoardOrientation? = nil, runID: String?, output: OutputFormat)
  case authStatus(output: OutputFormat)
  case liveFixture(output: OutputFormat)
}

enum LiveFixtureContract {
  static let profile = "devs-auto"
  static let rootFolder = "putio-ios-harness"
  static let previewFile = "live-fixture.png"
  static let previewFileType = "IMAGE"
  /// Repository path of the image uploaded as `previewFile`.
  static let previewSource = "Tests/HarnessMedia/previews/runtime-proof-image.png"
}

/// The DEBUG-only contract between a live harness run and the app it drives,
/// mirrored by `HarnessLiveSession` in Apps/Shared. Both files live in the
/// app's data container `tmp` directory.
enum LiveSessionContract {
  static let scenario = "live"
  static let signOutArgument = "--putio-harness-live-sign-out"
  static let deviceCodeFile = "tmp/putio-harness-device-code"
  static let outcomeFile = "tmp/putio-harness-live-session"
  static let revokedFile = "tmp/putio-harness-live-revoked"
  static let testEnvironment = "TEST_RUNNER_PUTIO_HARNESS_LIVE"
  static let folderEnvironment = "TEST_RUNNER_PUTIO_HARNESS_LIVE_FOLDER_ID"
  static let fileEnvironment = "TEST_RUNNER_PUTIO_HARNESS_LIVE_FILE_ID"

  /// A put.io activation code as the app displays it. Anything else in the
  /// probe file is refused before it reaches the CLI.
  static func deviceCode(from data: Data) -> String? {
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    let code = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard code.range(of: #"^[A-Za-z0-9]{4,16}$"#, options: .regularExpression) != nil else {
      return nil
    }
    return code
  }

  enum Outcome: String, Equatable, Sendable {
    /// The cleanup launch found no saved token. On its own this proves
    /// nothing: the token may never have been saved, or lived only in the
    /// killed process.
    case noSession = "no-session"
    /// The cleanup launch restored a saved token and revoked it.
    case signedOut = "signed-out"
    /// put.io rejected the saved token.
    case expired
    case restoreFailed = "restore-failed"
    case signOutFailed = "sign-out-failed"

    /// Failures that leave the token in the keychain, so another launch can retry.
    var isRetryable: Bool { self == .restoreFailed || self == .signOutFailed }
  }

  static func outcome(from data: Data) -> Outcome? {
    String(data: data, encoding: .utf8).flatMap {
      Outcome(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }
}

/// What the cleanup launch established about the run's grant.
struct LiveCleanup: Equatable, Sendable {
  let outcome: LiveSessionContract.Outcome
  /// The app wrote its revocation marker, which it does only after put.io
  /// revoked or rejected the token, in this or an earlier launch.
  let revocationRecorded: Bool

  /// Only positive evidence counts: an absent token is not a revoked one.
  var isRevoked: Bool {
    switch outcome {
    case .signedOut, .expired: true
    case .noSession: revocationRecorded
    case .restoreFailed, .signOutFailed: false
    }
  }

  var summary: String {
    let detail =
      outcome != .noSession
      ? "" : revocationRecorded ? " after a recorded revocation" : " with no recorded revocation"
    let base = "cleanup launch reported \(outcome.rawValue)\(detail)"
    return isRevoked ? base : "\(base); \(Self.possiblyLive)"
  }

  static let possiblyLive =
    "the run's grant may still be live on the \(LiveFixtureContract.profile) account. "
    + "Revoke put.io iOS from that account's apps in put.io settings; this also signs out "
    + "its other put.io iOS and Apple TV sessions"
}

/// Repeats a cleanup launch while the token may still be saved: after a
/// failed launch, a timed-out report, or a failed restore or sign-out. Stops
/// once revocation is proven or the app reports it has no token.
func retryLiveCleanup(
  attempts: Int, delay: TimeInterval, _ attempt: () throws -> LiveCleanup
) throws -> LiveCleanup {
  var failures: [String] = []
  var last: LiveCleanup?
  for number in 1...attempts {
    if number > 1 { Thread.sleep(forTimeInterval: delay) }
    do {
      let cleanup = try attempt()
      last = cleanup
      if cleanup.isRevoked || !cleanup.outcome.isRetryable { return cleanup }
      failures.append("attempt \(number): \(cleanup.outcome.rawValue)")
    } catch {
      failures.append("attempt \(number): \(error)")
    }
  }
  if let last { return last }
  throw HarnessFailure(
    "live cleanup launch failed \(attempts) times\n" + failures.joined(separator: "\n"))
}

/// One live run's grant, shared by the journey and the interrupt handler.
/// Every transition happens under one lock:
///
///     idle ── approve ──▶ approved ── revoke ──▶ finished
///       └──── revoke ───▶ cancelled
///
/// The approval write runs inside `approve`, so revocation either waits for
/// it or has already cancelled it; no approval can start once revocation has.
/// Revocation runs once, with its own retries, and later callers reuse its
/// result, so the interrupt handler never retries alongside a teardown.
final class LiveGrant: @unchecked Sendable {
  private enum State {
    case idle
    case approved
    case cancelled
    case finished(Result<LiveCleanup, Error>)
  }

  private let lock = NSLock()
  private let revokeAttempts: () throws -> LiveCleanup
  private var state = State.idle

  init(revoke: @escaping () throws -> LiveCleanup) {
    revokeAttempts = revoke
  }

  /// Runs the approval write unless cleanup has already started. A failed
  /// write still counts as approved: put.io may have linked the grant.
  func approve(_ write: () throws -> Void) throws {
    try lock.withLock {
      guard case .idle = state else {
        throw HarnessFailure("live approval refused: harness cleanup already started")
      }
      state = .approved
      try write()
    }
  }

  /// The cleanup result, or nil when no approval write ever started.
  func revoke() throws -> LiveCleanup? {
    try lock.withLock {
      switch state {
      case .idle, .cancelled:
        state = .cancelled
        return nil
      case .finished(let result):
        return try result.get()
      case .approved:
        let result = Result { try revokeAttempts() }
        state = .finished(result)
        return try result.get()
      }
    }
  }

  /// Interrupt-time cleanup: fails loudly unless nothing was approved or
  /// revocation is proven.
  func requireRevoked() throws {
    let cleanup: LiveCleanup?
    do {
      cleanup = try revoke()
    } catch {
      throw HarnessFailure("live revocation failed: \(error); \(LiveCleanup.possiblyLive)")
    }
    if let cleanup, !cleanup.isRevoked {
      throw HarnessFailure("live session: \(cleanup.summary)")
    }
  }
}

enum LiveFilesJourneyContract {
  static let testIdentifier =
    "PutioUITests/LiveFilesJourneyTests/testSignInOpenFixtureFolderPreviewAndSignOut"
  static let attachmentNames = [
    "live-signed-in", "live-fixture-folder", "live-preview", "live-authorized-apps",
    "live-signed-out",
  ]
}

enum LiveDownloadsJourneyContract {
  static let testIdentifier =
    "PutioUITests/LiveDownloadsJourneyTests/testDownloadsPlayOfflineAndASharedFileCopies"
  static let attachmentNames = [
    "live-downloads-signed-in", "live-downloads-finished", "live-downloads-info",
    "live-downloads-offline-list", "live-downloads-offline-video",
    "live-downloads-offline-audio", "live-downloads-offline-direct-play",
    "live-downloads-copied", "live-downloads-signed-out",
  ]
  static let resultsAttachmentName = "live-downloads-results"
  static let multiAudioVideo = ["playback-method-proof-1609", "qa1609-1794499787-5-multi.mkv"]
  static let mp3 = ["test-files", "audio", "music", "smoke.mp3"]
  static let flac = ["Demo Library", "Static Bloom – Main Theme.flac"]
  static let sharedRootID = -2
  static let sharedFile = "putio-typescript-sdk-shared-friend-fixture.txt"
  static let videoEnvironment = "TEST_RUNNER_PUTIO_HARNESS_LIVE_VIDEO_PATH"
  static let videoBytesEnvironment = "TEST_RUNNER_PUTIO_HARNESS_LIVE_VIDEO_BYTES"
  static let mp3Environment = "TEST_RUNNER_PUTIO_HARNESS_LIVE_MP3_PATH"
  static let flacEnvironment = "TEST_RUNNER_PUTIO_HARNESS_LIVE_FLAC_PATH"
  static let sharedEnvironment = "TEST_RUNNER_PUTIO_HARNESS_LIVE_SHARED_PATH"
  static let sharedNameEnvironment = "TEST_RUNNER_PUTIO_HARNESS_LIVE_SHARED_NAME"
  static let sharedBytesEnvironment = "TEST_RUNNER_PUTIO_HARNESS_LIVE_SHARED_BYTES"
}

enum LiveDeviceSignInJourneyContract {
  static let testIdentifier =
    "PutioTVUITests/LiveDeviceSignInJourneyTests/testApprovedCodeSignsInAndSignOutRevokes"
  static let attachmentNames = ["live-tv-sign-in-code", "live-tv-account", "live-tv-signed-out"]
}

public struct HarnessResult: Codable, Sendable {
  public let status: String
  public let command: String
  public let platforms: [String]
  public let artifacts: [String]
  public let message: String

  public init(
    status: String = "ok",
    command: String,
    platforms: [String] = [],
    artifacts: [String] = [],
    message: String
  ) {
    self.status = status
    self.command = command
    self.platforms = platforms
    self.artifacts = artifacts
    self.message = message
  }
}

public struct DoctorCheck: Codable, Sendable {
  public enum Status: String, Codable, Sendable {
    case ok
    case warning
    case failed
  }

  public let name: String
  public let status: Status
  public let required: Bool
  public let detail: String

  public init(name: String, status: Status, required: Bool, detail: String) {
    self.name = name
    self.status = status
    self.required = required
    self.detail = detail
  }
}

public struct DoctorReport: Codable, Sendable {
  public let status: String
  public let checks: [DoctorCheck]

  public init(checks: [DoctorCheck]) {
    self.checks = checks
    status = checks.contains { $0.required && $0.status == .failed } ? "failed" : "ok"
  }
}

public struct ProofArtifact: Codable, Equatable, Sendable {
  public let kind: String
  public let path: String
  public let bytes: Int
  public let sha256: String

  public init(kind: String, path: String, bytes: Int, sha256: String) {
    self.kind = kind
    self.path = path
    self.bytes = bytes
    self.sha256 = sha256
  }
}

public struct ProofManifest: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let runID: String
  public let commit: String
  public let createdAt: String
  public let command: String
  public let platform: HarnessPlatform
  public let scheme: String
  public let bundleIdentifier: String
  public let runtime: String
  public let deviceType: String
  /// Absent from schema 2 physical-device manifests, whose hardware is
  /// `deviceType`; schema 1 simulator manifests always carry it.
  public let simulatorName: String?
  public let fixtureSet: String
  public let artifacts: [ProofArtifact]

  public init(
    schemaVersion: Int = 1,
    runID: String,
    commit: String,
    createdAt: String,
    command: String,
    platform: HarnessPlatform,
    scheme: String,
    bundleIdentifier: String,
    runtime: String,
    deviceType: String,
    simulatorName: String?,
    fixtureSet: String,
    artifacts: [ProofArtifact]
  ) {
    self.schemaVersion = schemaVersion
    self.runID = runID
    self.commit = commit
    self.createdAt = createdAt
    self.command = command
    self.platform = platform
    self.scheme = scheme
    self.bundleIdentifier = bundleIdentifier
    self.runtime = runtime
    self.deviceType = deviceType
    self.simulatorName = simulatorName
    self.fixtureSet = fixtureSet
    self.artifacts = artifacts
  }
}

public enum BoardDevice: String, CaseIterable, Codable, Sendable {
  case iphone
  case ipad
  case duoFolded = "duo-folded"
  case duoOpen = "duo-open"
  case storeIphone = "store-iphone"
  case storeIpad = "store-ipad"

  var deviceFamily: String {
    switch self {
    case .iphone, .duoFolded, .duoOpen, .storeIphone: "iPhone"
    case .ipad, .storeIpad: "iPad"
    }
  }

  var isStoreSized: Bool { self == .storeIphone || self == .storeIpad }

  var layoutName: String {
    switch self {
    case .storeIphone: BoardDevice.iphone.rawValue
    case .storeIpad: BoardDevice.ipad.rawValue
    default: rawValue
    }
  }

  var deviceType: String {
    switch self {
    case .iphone: "iPhone 17 Pro"
    case .ipad: "iPad Pro 11-inch (M5)"
    case .duoFolded, .duoOpen: "iPhone Duo"
    case .storeIphone: "iPhone 17 Pro Max"
    case .storeIpad: "iPad Pro 13-inch (M5)"
    }
  }

  var requiredDeviceTypeIdentifier: String? {
    switch self {
    case .iphone, .ipad: nil
    case .duoFolded, .duoOpen: foldableDeviceTypeIdentifier
    case .storeIphone: "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max"
    case .storeIpad: "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB"
    }
  }
}

public enum BoardOrientation: String, CaseIterable, Codable, Sendable {
  case portrait
  case landscape
}

struct BoardCapture: Equatable, Sendable {
  let id: String
  private(set) var device: BoardDevice
  private(set) var orientation: BoardOrientation?
  let testIdentifier: String
  let isScreenBase: Bool
  let environment: [String: String]

  init(
    _ id: String, _ device: BoardDevice, _ testIdentifier: String, screenBase: Bool = true,
    environment: [String: String] = [:]
  ) {
    self.id = id
    self.device = device
    self.testIdentifier = "PutioUITests/BoardCaptureTests/" + testIdentifier
    isScreenBase = screenBase
    self.environment = environment
  }

  static func gallery(_ page: String, _ device: BoardDevice) -> BoardCapture {
    let id = device == .iphone ? "gallery-\(page)" : "gallery-\(page)-\(device.rawValue)"
    return BoardCapture(
      id, device, "testGalleryPage",
      environment: ["PUTIO_BOARD_ID": id, "PUTIO_GALLERY_PAGE": page])
  }

  var layoutAttachmentName: String { "\(id)-layout" }

  var captureName: String { orientation.map { "\(id)-\($0.rawValue)" } ?? id }

  var testEnvironment: [String: String] {
    var posture = ["PUTIO_BOARD_ID": id, "PUTIO_BOARD_DEVICE": device.layoutName]
    posture["PUTIO_BOARD_ORIENTATION"] = orientation?.rawValue
    if device.isStoreSized { posture["PUTIO_BOARD_CAPTURE_ONLY"] = "1" }
    return environment.merging(posture) { declared, _ in declared }
  }

  func on(_ device: BoardDevice) -> BoardCapture {
    var capture = self
    capture.device = device
    return capture
  }

  func held(_ orientation: BoardOrientation) -> BoardCapture {
    var capture = self
    capture.orientation = orientation
    return capture
  }
}

enum BoardCaptureContract {
  static let fixtureSet = "seeded-runtime-loop-v5"

  static let boards: [BoardCapture] =
    [
      BoardCapture("rd-ios-02-folder", .iphone, "testFolder"),
      BoardCapture("rd-ios-05-more", .iphone, "testMoreMenu"),
      BoardCapture("rd-ios-20-rename", .iphone, "testRename"),
      BoardCapture("rd-ios-21-new-folder", .iphone, "testNewFolder"),
      BoardCapture("rd-ios-77-rename-failed-toast", .iphone, "testRenameFailedToast"),
      BoardCapture("rd-ios-81-new-folder-failed-toast", .iphone, "testNewFolderFailedToast"),
      BoardCapture("rd-ios-04-sort", .iphone, "testSortMenu"),
      BoardCapture("rd-ios-72-sorting", .iphone, "testSortingUpdate"),
      BoardCapture("rd-ios-12-ipad-split", .ipad, "testIPadSplit"),
      BoardCapture(
        "rd-ios-33-ipad-detail-not-downloaded", .ipad, "testIPadDetailNotDownloaded"),
      BoardCapture("rd-ios-29-ipad-detail-more", .ipad, "testIPadDetailMore"),
      BoardCapture("rd-ios-30-ipad-detail-image", .ipad, "testIPadDetailImage"),
      BoardCapture("rd-ios-31-ipad-detail-text", .ipad, "testIPadDetailText"),
      BoardCapture("rd-ios-08-empty", .iphone, "testEmptyFolder"),
      BoardCapture("rd-ios-32-load-more-failed", .iphone, "testFolderLoadMoreFailed"),
      BoardCapture("rd-ios-40-loading", .iphone, "testFolderLoading"),
      BoardCapture("rd-ios-41-loading-more", .iphone, "testFolderLoadingMore"),
      BoardCapture("rd-ios-09-error", .iphone, "testFolderLoadFailed"),
      BoardCapture("rd-ios-43-offline", .iphone, "testFolderOffline"),
      BoardCapture("rd-ios-44-no-access", .iphone, "testFolderNoAccess"),
      BoardCapture("rd-ios-74-rate-limited", .iphone, "testFolderRateLimited"),
      BoardCapture("rd-ios-75-unavailable", .iphone, "testFolderUnavailable"),
      BoardCapture("rd-ios-03-row-actions", .iphone, "testRowActions"),
      BoardCapture(
        "row-actions-play-submenu", .iphone, "testRowActions",
        environment: ["PUTIO_ROW_ACTIONS_SUBMENU": "play"]),
      BoardCapture(
        "row-actions-download-submenu", .iphone, "testRowActions",
        environment: ["PUTIO_ROW_ACTIONS_SUBMENU": "download"]),
      BoardCapture("rd-ios-11-swipe", .iphone, "testSwipeActions"),
      BoardCapture(
        "rd-ios-11-swipe-leading", .iphone, "testSwipeLeading", screenBase: false),
      BoardCapture("rd-ios-17-folder-long-press", .iphone, "testFolderLongPress"),
      BoardCapture("rd-ios-63-file-menu", .iphone, "testFileMenu"),
      BoardCapture("rd-ios-18-pinned", .iphone, "testPinned"),
      BoardCapture("rd-ios-34-pinned-long-press", .iphone, "testPinnedLongPress"),
      BoardCapture("rd-ios-66-pinned-see-all", .iphone, "testPinnedSeeAll", screenBase: false),
      BoardCapture("rd-ios-67-pinned-list", .iphone, "testPinnedList"),
      BoardCapture("rd-ios-64-vlc-menu", .iphone, "testVLCMenu"),
      BoardCapture("rd-ios-10-trashed", .iphone, "testTrashed"),
      BoardCapture("rd-ios-22-delete-permanently", .iphone, "testDeletePermanently"),
      BoardCapture("rd-ios-51-trash-off-menu", .iphone, "testTrashOffMenu"),
      BoardCapture("rd-ios-52-trash-unknown-menu", .iphone, "testTrashUnknownMenu"),
      BoardCapture("rd-ios-53-trash-limit", .iphone, "testTrashLimit"),
      BoardCapture("rd-ios-54-shared-root", .iphone, "testSharedRoot"),
      BoardCapture("rd-ios-55-shared-long-press", .iphone, "testSharedLongPress"),
      BoardCapture("rd-ios-56-copy", .iphone, "testCopy"),
      BoardCapture("rd-ios-57-copied", .iphone, "testCopied"),
      BoardCapture("rd-ios-19-move", .iphone, "testMove"),
      BoardCapture("rd-ios-78-link-create", .iphone, "testExclusiveLinkCreating"),
      BoardCapture("rd-ios-79-link-created", .iphone, "testExclusiveLinkCreated"),
      BoardCapture("rd-ios-80-link-refused", .iphone, "testExclusiveLinkRefused"),
      BoardCapture("rd-ios-35-move-folder", .iphone, "testMoveFolder", screenBase: false),
      BoardCapture("rd-ios-36-move-loading", .iphone, "testMoveLoading", screenBase: false),
      BoardCapture(
        "rd-ios-37-move-current-folder", .iphone, "testMoveCurrentFolder", screenBase: false),
      BoardCapture("rd-ios-38-move-failed", .iphone, "testMoveNameTaken"),
      BoardCapture("rd-ios-39-moved", .iphone, "testMoved"),
      BoardCapture(
        "rd-ios-69-move-into-itself", .iphone, "testMoveIntoItself", screenBase: false),
      BoardCapture("rd-ios-06-selection", .iphone, "testSelection"),
      BoardCapture(
        "rd-ios-58-selection-mixed", .iphone, "testSelectionMixed", screenBase: false),
      BoardCapture("rd-ios-59-selection-none", .iphone, "testSelectionNone", screenBase: false),
      BoardCapture(
        "rd-ios-68-selection-trash-off", .iphone, "testSelectionTrashOff", screenBase: false),
      BoardCapture("rd-ios-70-selection-all", .iphone, "testSelectionAll", screenBase: false),
      BoardCapture("rd-ios-24-ipad-selection", .ipad, "testIPadSelection"),
      BoardCapture(
        "rd-ios-60-selection-trashed", .iphone, "testSelectionTrashed"),
      BoardCapture(
        "rd-ios-61-selection-failed", .iphone, "testSelectionFailed"),
      BoardCapture("Main", .iphone, "testFilesRoot"),
      BoardCapture(
        "rd-ios-25-continue-watching-menu", .iphone, "testContinueWatchingMenu",
        screenBase: false),
      BoardCapture("rd-ios-26-ipad-root", .ipad, "testIPadRoot"),
      BoardCapture("rd-ios-07-search", .iphone, "testSearch"),
      BoardCapture("rd-ios-42-search-loading", .iphone, "testSearchLoading"),
      BoardCapture("rd-ios-48-search-filter", .iphone, "testSearchFilter"),
      BoardCapture("rd-ios-49-search-long-press", .iphone, "testSearchLongPress"),
      BoardCapture("rd-ios-27-search-recent", .iphone, "testSearchRecent"),
      BoardCapture("rd-ios-45-search-start", .iphone, "testSearchStart"),
      BoardCapture("rd-ios-50-ipad-search", .ipad, "testSearch"),
      BoardCapture("rd-ios-28-search-none", .iphone, "testSearchNone"),
      BoardCapture("rd-ios-search-filtered-empty", .iphone, "testSearchFilteredEmpty"),
      BoardCapture("rd-ios-46-search-failed", .iphone, "testSearchFailed"),
      BoardCapture("rd-ios-47-search-more-failed", .iphone, "testSearchMoreFailed"),
      BoardCapture("rd-ios-71-search-long-query", .iphone, "testSearchLongQuery"),
      BoardCapture("rd-ios-hist-01-list", .iphone, "testHistoryList"),
      BoardCapture("rd-ios-hist-12-ipad", .ipad, "testHistoryList"),
      BoardCapture("rd-ios-hist-14-duo-closed", .duoFolded, "testHistoryList"),
      BoardCapture("rd-ios-hist-15-duo-open", .duoOpen, "testHistoryList"),
      BoardCapture("ipad-history-folder", .ipad, "testHistoryFolderFullWidth"),
      BoardCapture("rd-ios-hist-03-more", .iphone, "testHistoryMore"),
      BoardCapture("rd-ios-hist-04-clear", .iphone, "testHistoryClearConfirm"),
      BoardCapture("rd-ios-hist-11-clear-failed", .iphone, "testHistoryClearFailed"),
      BoardCapture("rd-ios-hist-05-swipe", .iphone, "testHistorySwipe", screenBase: false),
      BoardCapture("rd-ios-hist-09-loading-more", .iphone, "testHistoryLoadingMore"),
      BoardCapture("rd-ios-hist-10-load-more-failed", .iphone, "testHistoryLoadMoreFailed"),
      BoardCapture("rd-ios-hist-02-empty", .iphone, "testHistoryEmpty"),
      BoardCapture("rd-ios-hist-06-loading", .iphone, "testHistoryLoading", screenBase: false),
      BoardCapture("rd-ios-hist-07-error", .iphone, "testHistoryLoadFailed"),
      BoardCapture(
        "rd-ios-hist-13-tab-hidden", .iphone, "testHistoryTabHidden", screenBase: false),
      BoardCapture("rd-ios-13-ipad-sidebar", .ipad, "testIPadSidebar"),
      BoardCapture("rd-ios-14-ipad-portrait", .ipad, "testIPadPortrait"),
      BoardCapture(
        "gallery-split-ipad-none", .ipad, "testListDetailNothingSelected", screenBase: false),
      BoardCapture(
        "gallery-split-ipad-detail", .ipad, "testListDetailKeepsSelectionAcrossRotation",
        screenBase: false),
      BoardCapture("rd-ios-duo-01-folded-folder", .duoFolded, "testFolder"),
      BoardCapture("rd-ios-duo-02-open-folder", .duoOpen, "testFolder"),
      BoardCapture("rd-ios-15-duo-open", .duoOpen, "testDuoOpen"),
      BoardCapture("rd-ios-16-duo-nothing", .duoOpen, "testDuoNothingSelected"),
      BoardCapture("rd-ios-duo-02-closed-files", .duoFolded, "testDuoFoldKeepsScroll"),
      BoardCapture("rd-ios-duo-03-closed-search", .duoFolded, "testSearch"),
      BoardCapture("rd-ios-duo-04-closed-selection", .duoFolded, "testSelection"),
      BoardCapture("rd-ios-duo-05-open-files", .duoOpen, "testIPadRoot"),
      BoardCapture("rd-ios-duo-06-open-search", .duoOpen, "testSearch"),
      BoardCapture(
        "rd-ios-dl-01-list", .iphone, "testDownloadsFixture",
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "list"]),
      BoardCapture(
        "rd-ios-dl-02-empty", .iphone, "testDownloadsFixture", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "empty"]),
      BoardCapture(
        "rd-ios-dl-03-long-press", .iphone, "testDownloadsMenu",
        environment: ["PUTIO_DOWNLOADS_MENU": "finished"]),
      BoardCapture(
        "rd-ios-dl-04-long-press-active", .iphone, "testDownloadsMenu", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_MENU": "active"]),
      BoardCapture(
        "rd-ios-dl-05-more", .iphone, "testDownloadsMenu", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_MENU": "more"]),
      BoardCapture(
        "rd-ios-dl-11-downloading-states", .iphone, "testDownloadsFixture", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "downloading-states"]),
      BoardCapture(
        "rd-ios-dl-12-attention-states", .iphone, "testDownloadsFixture", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "attention-states"]),
      BoardCapture(
        "rd-ios-dl-13-long-press-paused", .iphone, "testDownloadsMenu", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_MENU": "paused"]),
      BoardCapture(
        "rd-ios-dl-14-long-press-failed", .iphone, "testDownloadsMenu", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_MENU": "failed"]),
      BoardCapture(
        "downloads-long-press-missing", .iphone, "testDownloadsMenu", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_MENU": "missing"]),
      BoardCapture(
        "rd-ios-dl-19-offline", .iphone, "testDownloadsFixture", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "offline"]),
      BoardCapture(
        "rd-ios-dl-27-info", .iphone, "testDownloadsMenu",
        environment: ["PUTIO_DOWNLOADS_MENU": "info"]),
      BoardCapture(
        "rd-ios-dl-28-notifications-off", .iphone, "testDownloadsFixture", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "list", "PUTIO_NOTIFICATIONS_DENIED": "1"]),
      BoardCapture(
        "rd-ios-dl-29-more-resume-all", .iphone, "testDownloadsMenu", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_MENU": "resume-all"]),
      BoardCapture(
        "rd-ios-dl-07-remove", .iphone, "testDownloadsSwipe",
        environment: ["PUTIO_DOWNLOADS_SWIPE": "remove"]),
      BoardCapture(
        "rd-ios-dl-07-remove-ipad", .ipad, "testDownloadsSwipe",
        environment: ["PUTIO_DOWNLOADS_SWIPE": "remove"]
      ).held(.portrait),
      BoardCapture(
        "rd-ios-dl-08-swipe", .iphone, "testDownloadsSwipe", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_SWIPE": "finished"]),
      BoardCapture(
        "rd-ios-dl-15-swipe-downloading", .iphone, "testDownloadsSwipe", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_SWIPE": "downloading"]),
      BoardCapture(
        "rd-ios-dl-16-swipe-failed", .iphone, "testDownloadsSwipe", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_SWIPE": "failed"]),
      BoardCapture(
        "rd-ios-dl-06-selection", .iphone, "testDownloadsSelection",
        environment: ["PUTIO_DOWNLOADS_SELECTION": "selection"]),
      BoardCapture(
        "rd-ios-dl-17-remove-many", .iphone, "testDownloadsSelection", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_SELECTION": "remove-many"]),
      BoardCapture(
        "rd-ios-dl-18-remove-failed", .iphone, "testDownloadsSelection", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_SELECTION": "remove-failed"]),
      BoardCapture(
        "rd-ios-dl-21-ipad-none", .ipad, "testDownloadsFixture",
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "list"]),
      BoardCapture(
        "rd-ios-dl-10-ipad", .ipad, "testDownloadsDetail",
        environment: ["PUTIO_DOWNLOADS_DETAIL": "finished"]),
      BoardCapture(
        "rd-ios-dl-22-ipad-downloading", .ipad, "testDownloadsDetail",
        environment: ["PUTIO_DOWNLOADS_DETAIL": "downloading"]),
      BoardCapture(
        "rd-ios-dl-23-ipad-failed", .ipad, "testDownloadsDetail",
        environment: ["PUTIO_DOWNLOADS_DETAIL": "failed"]),
      BoardCapture(
        "ipad-downloads-detail", .ipad, "testDownloadsDetail", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_DETAIL": "journey"]),
      BoardCapture(
        "rd-ios-dl-24-ipad-empty", .ipad, "testDownloadsFixture", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "empty"]),
      BoardCapture(
        "rd-ios-dl-25-ipad-selection", .ipad, "testDownloadsDetail",
        environment: ["PUTIO_DOWNLOADS_DETAIL": "selection"]),
      BoardCapture(
        "rd-ios-dl-26-duo-open", .duoOpen, "testDownloadsDetail",
        environment: ["PUTIO_DOWNLOADS_DETAIL": "duo"]),
      BoardCapture(
        "duo-downloads-selection", .duoOpen, "testDownloadsDetail",
        environment: ["PUTIO_DOWNLOADS_DETAIL": "duo-selection"]),
      BoardCapture(
        "rd-ios-dl-30-duo-folded", .duoFolded, "testDownloadsFixture",
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "list"]),
      BoardCapture(
        "ipad-downloads-long-press", .ipad, "testDownloadsMenu", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_MENU": "finished"]),
      BoardCapture(
        "ipad-downloads-more", .ipad, "testDownloadsMenu", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_MENU": "more"]),
      BoardCapture(
        "rd-ios-23-download-states", .iphone, "testDownloadFileRows",
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "file-states"]),
      BoardCapture(
        "rd-ios-65-download-waiting", .iphone, "testDownloadFileRows", screenBase: false,
        environment: ["PUTIO_DOWNLOADS_FIXTURE": "file-waiting"]),
      BoardCapture("rd-ios-ses-01-welcome", .iphone, "testWelcome"),
      BoardCapture(
        "rd-ios-ses-02-welcome-frame-2", .iphone, "testWelcomeSecondFrame", screenBase: false),
      BoardCapture("rd-ios-ses-04-waiting", .iphone, "testCheckingSession", screenBase: false),
      BoardCapture("rd-ios-ses-05-failed", .iphone, "testSignInFailed"),
      BoardCapture("rd-ios-ses-06-expired", .iphone, "testSessionExpired"),
      BoardCapture("rd-ios-ses-07-storage", .iphone, "testSecureStorageUnavailable"),
      BoardCapture("rd-ios-ses-13-restoring", .iphone, "testRestoring"),
      BoardCapture(
        "rd-ios-ses-14-check-failed", .iphone, "testSessionCheckFailed", screenBase: false),
      BoardCapture("rd-ios-ses-15-signing-out", .iphone, "testSigningOut", screenBase: false),
      BoardCapture("rd-ios-ses-08-sign-out", .iphone, "testSignOutWithDownloads"),
      BoardCapture(
        "rd-ios-ses-16-sign-out-no-downloads", .iphone, "testSignOutWithoutDownloads"),
      BoardCapture("rd-ios-ses-24-ipad-sign-out", .ipad, "testSignOutWithDownloads"),
      BoardCapture("rd-ios-ses-11-ipad-welcome", .ipad, "testWelcome"),
      BoardCapture("rd-ios-ses-12-ipad-failed", .ipad, "testSignInFailed", screenBase: false),
      BoardCapture(
        "rd-ios-ses-22-ipad-check-failed", .ipad, "testSessionCheckFailed", screenBase: false),
      BoardCapture(
        "rd-ios-ses-23-ipad-storage", .ipad, "testSecureStorageUnavailable", screenBase: false),
      BoardCapture("rd-ios-ses-27-duo-closed-welcome", .duoFolded, "testWelcome"),
      BoardCapture(
        "rd-ios-ses-28-duo-closed-waiting", .duoFolded, "testCheckingSession", screenBase: false),
      BoardCapture("rd-ios-ses-29-duo-open-welcome", .duoOpen, "testWelcome"),
      BoardCapture("rd-ios-pv-01-image", .iphone, "testPreviewImage"),
      BoardCapture("rd-ios-pv-02-more", .iphone, "testPreviewMoreMenu"),
      BoardCapture("rd-ios-pv-03-pdf", .iphone, "testPreviewDocument"),
      BoardCapture("rd-ios-pv-04-text", .iphone, "testPreviewText"),
      BoardCapture("rd-ios-pv-05-unsupported", .iphone, "testPreviewCannotShow"),
      BoardCapture("rd-ios-pv-06-vlc", .iphone, "testPreviewVLCNotInstalled"),
      BoardCapture("rd-ios-pv-07-loading", .iphone, "testPreviewLoading", screenBase: false),
      BoardCapture("rd-ios-pv-08-error", .iphone, "testPreviewError"),
      BoardCapture("rd-ios-pv-09-position", .iphone, "testPreviewPosition"),
      BoardCapture("rd-ios-pv-10-text-truncated", .iphone, "testPreviewTextTruncated"),
      BoardCapture("rd-ios-pv-13-landscape-image", .iphone, "testPreviewLandscapeImage"),
      BoardCapture("rd-ios-pv-20-rename", .iphone, "testPreviewRename"),
      BoardCapture("rd-ios-pv-21-vlc-failed-toast", .iphone, "testPreviewVLCFailedToast"),
      BoardCapture("rd-ios-pv-11-trashed", .iphone, "testPreviewTrashed"),
      BoardCapture("rd-ios-pv-18-more-trash-off", .iphone, "testPreviewMoreTrashOff"),
      BoardCapture("rd-ios-pv-19-delete-confirm", .iphone, "testPreviewDeleteConfirm"),
      BoardCapture("rd-ios-pv-22-duo-folded-image", .duoFolded, "testDuoPreviewImage"),
      BoardCapture("rd-ios-pv-16-duo-image", .duoOpen, "testDuoPreviewImage"),
      BoardCapture("rd-ios-pv-14-ipad-image", .ipad, "testIPadPreviewImage"),
      BoardCapture("rd-ios-pv-15-ipad-pdf", .ipad, "testIPadPreviewDocument"),
      BoardCapture("rd-ios-pv-17-ipad-detail-pdf", .ipad, "testIPadDetailDocument"),
      BoardCapture("rd-ios-pb-04-now-playing", .iphone, "testNowPlaying"),
      BoardCapture("rd-ios-pb-25-preparing-audio", .iphone, "testPreparingAudio"),
      BoardCapture("rd-ios-pb-37-audio-error", .iphone, "testAudioError"),
      BoardCapture("rd-ios-pb-39-single-audio", .iphone, "testSingleAudio"),
      BoardCapture("rd-ios-pb-12-up-next", .iphone, "testUpNext"),
      BoardCapture("rd-ios-pb-40-ipad-now-playing", .ipad, "testNowPlaying"),
      BoardCapture("rd-ios-pb-34-now-playing-casting", .iphone, "testNowPlayingCasting"),
      BoardCapture(
        "ipad-now-playing-casting", .ipad, "testNowPlayingCasting", screenBase: false),
      BoardCapture(
        "duo-folded-now-playing-casting", .duoFolded, "testNowPlayingCasting",
        screenBase: false),
      BoardCapture(
        "duo-open-now-playing-casting", .duoOpen, "testNowPlayingCasting", screenBase: false),
      BoardCapture("rd-ios-pb-05-mini", .iphone, "testMiniPlayer"),
      BoardCapture("rd-ios-pb-41-ipad-mini", .ipad, "testMiniPlayer"),
      BoardCapture("rd-ios-pb-46-duo-closed-now-playing", .duoFolded, "testNowPlaying"),
      BoardCapture("rd-ios-pb-47-duo-closed-mini", .duoFolded, "testMiniPlayer"),
      BoardCapture("rd-ios-pb-11-sleep", .iphone, "testSleepTimerMenu"),
      BoardCapture("rd-ios-pb-36-sleep-running", .iphone, "testSleepTimerRunning"),
      BoardCapture("rd-ios-acc-01-downloads", .iphone, "testAccountDownloads"),
      BoardCapture("rd-ios-acc-02-account", .iphone, "testAccountTop"),
      BoardCapture(
        "rd-ios-acc-03-account-middle", .iphone, "testAccountPlayback", screenBase: false),
      BoardCapture(
        "rd-ios-acc-22-account-security", .iphone, "testAccountSecurityTwoFactorOn",
        screenBase: false),
      BoardCapture(
        "rd-ios-acc-43-two-factor-off", .iphone, "testAccountSecurity", screenBase: false),
      BoardCapture("rd-ios-acc-17-destroy", .iphone, "testAccountDestroy"),
      BoardCapture("rd-ios-acc-04-account-end", .iphone, "testAccountEnd", screenBase: false),
      BoardCapture("rd-ios-ses-10-analytics", .iphone, "testAnalyticsPrompt"),
      BoardCapture(
        "rd-ios-ses-17-analytics-saving", .iphone, "testAnalyticsPromptSaving", screenBase: false),
      BoardCapture(
        "rd-ios-ses-18-analytics-failed", .iphone, "testAnalyticsPromptFailed", screenBase: false),
      BoardCapture("rd-ios-ses-25-ipad-analytics", .ipad, "testIPadAnalyticsPrompt"),
      BoardCapture(
        "rd-ios-ses-19-inactive", .iphone, "testInactiveNotice",
        environment: ["PUTIO_INACTIVE_ACCOUNT": "owner"]),
      BoardCapture(
        "rd-ios-ses-20-inactive-no-date", .iphone, "testInactiveNotice", screenBase: false,
        environment: ["PUTIO_INACTIVE_ACCOUNT": "owner-no-date"]),
      BoardCapture(
        "rd-ios-ses-21-inactive-family", .iphone, "testInactiveNotice", screenBase: false,
        environment: ["PUTIO_INACTIVE_ACCOUNT": "family"]),
      BoardCapture(
        "rd-ios-ses-26-ipad-inactive", .ipad, "testIPadInactiveNotice",
        environment: ["PUTIO_INACTIVE_ACCOUNT": "owner"]),
      BoardCapture("rd-ios-acc-26-settings-loading", .iphone, "testAccountSettingsLoading"),
      BoardCapture("rd-ios-acc-27-settings-failed", .iphone, "testAccountSettingsFailed"),
      BoardCapture("rd-ios-acc-21-save-failed", .iphone, "testAccountSaveFailed"),
      BoardCapture("rd-ios-acc-28-storage-full", .iphone, "testAccountStorageFull"),
      BoardCapture("rd-ios-acc-05-default-sort", .iphone, "testAccountDefaultSort"),
      BoardCapture("rd-ios-acc-23-reset-sort", .iphone, "testAccountResetSort"),
      BoardCapture("rd-ios-acc-24-trash-off", .iphone, "testAccountTrashOff"),
      BoardCapture("rd-ios-acc-59-trash-off-account", .iphone, "testAccountWithTrashOff"),
      BoardCapture("rd-ios-acc-60-resume-off-confirm", .iphone, "testAccountResumeOff"),
      BoardCapture("rd-ios-acc-65-played-after", .iphone, "testAccountPlayedAfter"),
      BoardCapture(
        "rd-ios-acc-66-played-after-picker", .iphone, "testAccountPlayedAfterPicker"),
      BoardCapture(
        "rd-ios-acc-67-played-after-resume-off", .iphone, "testAccountPlayedAfterResumeOff",
        screenBase: false),
      BoardCapture("rd-ios-acc-08-privacy", .iphone, "testAccountPrivacy"),
      BoardCapture("rd-ios-acc-25-history-off", .iphone, "testAccountHistoryOff"),
      BoardCapture("rd-ios-acc-09-app-info", .iphone, "testAccountAppInfo"),
      BoardCapture(
        "rd-ios-acc-34-app-info-copied", .iphone, "testAccountAppInfoCopied"),
      BoardCapture("rd-ios-acc-10-licenses", .iphone, "testAccountLicenses"),
      BoardCapture("rd-ios-acc-63-license-text", .iphone, "testAccountLicenseText"),
      BoardCapture("rd-ios-acc-13-apps", .iphone, "testAccountApps"),
      BoardCapture("rd-ios-acc-40-apps-swipe", .iphone, "testAccountAppsSwipe"),
      BoardCapture("rd-ios-acc-41-apps-revoke-failed", .iphone, "testAccountAppsRevokeFailed"),
      BoardCapture("rd-ios-acc-13b-apps-confirm", .iphone, "testAccountAppsSignOutOthers"),
      BoardCapture("rd-ios-acc-49-link-device", .iphone, "testAccountLinkDevice"),
      BoardCapture(
        "rd-ios-acc-50-link-device-linking", .iphone, "testAccountLinkDeviceLinking",
        screenBase: false),
      BoardCapture(
        "rd-ios-acc-51-link-device-failed", .iphone, "testAccountLinkDeviceFailed",
        screenBase: false),
      BoardCapture(
        "rd-ios-acc-52-link-device-linked", .iphone, "testAccountLinkDeviceLinked",
        screenBase: false),
      BoardCapture("rd-ios-acc-15-clear", .iphone, "testAccountClearData"),
      BoardCapture(
        "rd-ios-acc-16-clear-confirm", .iphone, "testAccountClearDataConfirm", screenBase: false),
      BoardCapture(
        "rd-ios-acc-53-clear-none", .iphone, "testAccountClearDataNone", screenBase: false),
      BoardCapture(
        "rd-ios-acc-54-clear-progress", .iphone, "testAccountClearDataProgress",
        screenBase: false),
      BoardCapture(
        "rd-ios-acc-55-clear-done", .iphone, "testAccountClearDataDone", screenBase: false),
      BoardCapture(
        "rd-ios-acc-56-clear-failed", .iphone, "testAccountClearDataFailed", screenBase: false),
      BoardCapture("rd-ios-acc-06-playback-method", .iphone, "testAccountPlaybackMethod"),
      BoardCapture("rd-ios-acc-07-proxy", .iphone, "testAccountProxy"),
      BoardCapture("rd-ios-pb-01-resume", .iphone, "testPlaybackResume"),
      BoardCapture("rd-ios-acc-31-proxy-loading", .iphone, "testAccountProxyLoading"),
      BoardCapture("rd-ios-acc-32-proxy-failed", .iphone, "testAccountProxyFailed"),
      BoardCapture("rd-ios-acc-33-proxy-unavailable", .iphone, "testAccountProxyUnavailable"),
      BoardCapture("rd-ios-acc-12-links", .iphone, "testAccountPublicLinks"),
      BoardCapture("rd-ios-acc-11-links-empty", .iphone, "testAccountPublicLinksEmpty"),
      BoardCapture("rd-ios-acc-38-links-loading", .iphone, "testAccountPublicLinksLoading"),
      BoardCapture("rd-ios-acc-39-links-failed", .iphone, "testAccountPublicLinksFailed"),
      BoardCapture(
        "rd-ios-acc-35-links-menu", .iphone, "testAccountPublicLinkMenu", screenBase: false),
      BoardCapture(
        "rd-ios-acc-36-links-swipe", .iphone, "testAccountPublicLinkSwipe", screenBase: false),
      BoardCapture(
        "rd-ios-acc-37-links-revoke", .iphone, "testAccountPublicLinkRevoke", screenBase: false),
      BoardCapture("rd-ios-acc-57-ipad-account", .ipad, "testIPadAccount"),
      BoardCapture(
        "rd-ios-acc-18-ipad-privacy", .ipad, "testIPadAccountPrivacy", screenBase: false),
      BoardCapture(
        "rd-ios-acc-20-ipad-proxy", .ipad, "testIPadAccountProxyKeepsScreenAcrossRotation",
        screenBase: false),
      BoardCapture(
        "rd-ios-acc-58-ipad-danger", .ipad, "testIPadAccountClearData", screenBase: false),
      BoardCapture("rd-ios-acc-61-duo-closed", .duoFolded, "testAccountTop"),
      BoardCapture("rd-ios-acc-62-duo-open", .duoOpen, "testIPadAccount"),
      BoardCapture(
        "rd-ios-acc-29-inactive", .iphone, "testAccountInactive",
        environment: ["PUTIO_INACTIVE_ACCOUNT": "owner"]),
      BoardCapture(
        "rd-ios-acc-30-inactive-family", .iphone, "testAccountInactive", screenBase: false,
        environment: ["PUTIO_INACTIVE_ACCOUNT": "family"]),
      BoardCapture("rd-ios-pb-02-video", .iphone, "testVideoPlayer"),
      BoardCapture("rd-ios-pb-13-ipad-video", .ipad, "testVideoPlayer"),
      BoardCapture("rd-ios-pb-48-duo-closed-video", .duoFolded, "testDuoVideoPlayer"),
      BoardCapture("rd-ios-pb-49-duo-open-video", .duoOpen, "testDuoVideoPlayer"),
      BoardCapture("rd-ios-pb-45-no-cast-device", .iphone, "testVideoNoCastDevice"),
      BoardCapture("rd-ios-pb-23-airplay", .iphone, "testVideoAirPlay"),
      BoardCapture(
        "ipad-video-no-cast-device", .ipad, "testVideoNoCastDevice", screenBase: false),
      BoardCapture("ipad-video-airplay", .ipad, "testVideoAirPlay", screenBase: false),
      BoardCapture("rd-ios-pb-06-audio", .iphone, "testVideoAudioMenu"),
      BoardCapture("rd-ios-pb-07-speed", .iphone, "testVideoSpeedMenu"),
      BoardCapture("ipad-video-audio", .ipad, "testVideoAudioMenu", screenBase: false),
      BoardCapture("ipad-video-speed", .ipad, "testVideoSpeedMenu", screenBase: false),
      BoardCapture("rd-ios-pb-03-subtitles", .iphone, "testSubtitlesMenu"),
      BoardCapture("rd-ios-pb-14-ipad-subtitles", .ipad, "testSubtitlesMenu"),
      BoardCapture("rd-ios-pb-20-no-subtitles", .iphone, "testNoSubtitles"),
      BoardCapture("rd-ios-pb-22-size-and-timing", .iphone, "testSubtitleSizeAndTiming"),
      BoardCapture(
        "ipad-size-and-timing", .ipad, "testSubtitleSizeAndTiming", screenBase: false),
      BoardCapture("rd-ios-pb-38-subtitles-failed", .iphone, "testSubtitlesFailed"),
      BoardCapture("rd-ios-pb-21-up-next", .iphone, "testVideoUpNext"),
      BoardCapture("rd-ios-pb-35-next-episode", .iphone, "testVideoNextEpisode"),
      BoardCapture("ipad-video-up-next", .ipad, "testVideoUpNext", screenBase: false),
      BoardCapture("ipad-video-next-episode", .ipad, "testVideoNextEpisode", screenBase: false),
      BoardCapture("video-next-not-found", .iphone, "testVideoNextNotFound"),
      BoardCapture("rd-ios-pb-32-cast-loading", .iphone, "testCastLoading"),
      BoardCapture("rd-ios-pb-08-casting", .iphone, "testCasting"),
      BoardCapture("rd-ios-pb-09-cast-failed", .iphone, "testCastFailed"),
      BoardCapture("ipad-cast-loading", .ipad, "testCastLoading", screenBase: false),
      BoardCapture("ipad-casting", .ipad, "testCasting"),
      BoardCapture("ipad-cast-failed", .ipad, "testCastFailed", screenBase: false),
      BoardCapture("rd-ios-pb-31-cast-picker", .iphone, "testCastPicker"),
      BoardCapture("rd-ios-pb-33-local-network-off", .iphone, "testCastLocalNetworkOff"),
      BoardCapture("ipad-cast-picker", .ipad, "testCastPicker"),
      BoardCapture(
        "ipad-local-network-off", .ipad, "testCastLocalNetworkOff", screenBase: false),
      BoardCapture("rd-ios-pb-18-link-expired", .iphone, "testVideoAccessExpired"),
      BoardCapture("rd-ios-pb-19-connection-lost", .iphone, "testVideoConnectionLost"),
      BoardCapture("rd-ios-pb-24-preparing-video", .iphone, "testPreparingVideo"),
      BoardCapture("rd-ios-pb-10-buffering", .iphone, "testBuffering"),
      BoardCapture("rd-ios-pb-26-buffering-long", .iphone, "testBufferingLong"),
      BoardCapture("rd-ios-pb-27-stalled", .iphone, "testStalled"),
      BoardCapture("rd-ios-pb-28-conversion-queued", .iphone, "testConversionQueued"),
      BoardCapture("rd-ios-pb-15-converting", .iphone, "testConversionConverting"),
      BoardCapture("rd-ios-pb-16-conversion-failed", .iphone, "testConversionFailed"),
      BoardCapture(
        "rd-ios-pb-29-conversion-status-failed", .iphone, "testConversionStatusFailed"),
      BoardCapture("rd-ios-pb-30-cannot-convert", .iphone, "testCannotConvert"),
      BoardCapture("rd-ios-pb-17-cant-play", .iphone, "testCantPlayTheOriginal"),
      BoardCapture("cant-play-ipad", .ipad, "testCantPlayTheOriginal"),
      BoardCapture("rd-ios-pb-42-ipad-converting", .ipad, "testConversionConverting"),
      BoardCapture("direct-play-video", .iphone, "testDirectPlayVideo"),
      BoardCapture("direct-play-video-ipad", .ipad, "testDirectPlayVideo"),
      BoardCapture("direct-play-audio", .iphone, "testDirectPlayAudioMenu", screenBase: false),
      BoardCapture(
        "direct-play-audio-ipad", .ipad, "testDirectPlayAudioMenu", screenBase: false),
      BoardCapture("rd-ios-pb-43-portrait-video", .iphone, "testPortraitVideoPlayer"),
      BoardCapture(
        "rd-ios-pb-44-portrait-converting", .iphone, "testPortraitConversionConverting"),
      BoardCapture("rd-ios-trash-01-list", .iphone, "testTrashList"),
      BoardCapture("rd-ios-trash-23-duo-closed", .duoFolded, "testTrashList"),
      BoardCapture("rd-ios-trash-06-empty", .iphone, "testTrashEmpty"),
      BoardCapture("rd-ios-trash-12-loading", .iphone, "testTrashLoading"),
      BoardCapture("rd-ios-trash-13-error", .iphone, "testTrashLoadFailed"),
      BoardCapture("rd-ios-trash-14-loading-more", .iphone, "testTrashLoadingMore"),
      BoardCapture("rd-ios-trash-15-load-more-failed", .iphone, "testTrashLoadMoreFailed"),
      BoardCapture("rd-ios-trash-02-long-press", .iphone, "testTrashLongPress"),
      BoardCapture("rd-ios-trash-03-swipe", .iphone, "testTrashSwipeRestore"),
      BoardCapture("rd-ios-trash-05-restored", .iphone, "testTrashRestored"),
      BoardCapture("rd-ios-trash-16-restore-failed", .iphone, "testTrashRestoreFailed"),
      BoardCapture("rd-ios-trash-18-still-moving", .iphone, "testTrashStillMoving"),
      BoardCapture("rd-ios-trash-03-swipe-trailing", .iphone, "testTrashSwipeTrailing"),
      BoardCapture("rd-ios-trash-07-delete-confirm", .iphone, "testTrashDeleteConfirm"),
      BoardCapture("rd-ios-trash-17-delete-failed", .iphone, "testTrashDeleteFailed"),
      BoardCapture("rd-ios-trash-21-deleted", .iphone, "testTrashDeleted"),
      BoardCapture("rd-ios-trash-04-more", .iphone, "testTrashMoreMenu"),
      BoardCapture("rd-ios-trash-08-empty-confirm", .iphone, "testTrashEmptyConfirm"),
      BoardCapture("rd-ios-trash-22-emptied", .iphone, "testTrashEmptied"),
      BoardCapture("rd-ios-trash-09-selection", .iphone, "testTrashSelection"),
      BoardCapture("rd-ios-trash-10-delete-selected", .iphone, "testTrashDeleteSelected"),
      BoardCapture(
        "rd-ios-trash-11-restore-partly-failed", .iphone, "testTrashRestorePartlyFailed"),
      BoardCapture("rd-ios-trash-19-ipad", .ipad, "testIPadTrash"),
      BoardCapture("rd-ios-trash-24-duo-open", .duoOpen, "testIPadTrash"),
      BoardCapture("rd-ios-trash-20-ipad-selection", .ipad, "testIPadTrashSelection"),
      BoardCapture("ipad-trash-long-press", .ipad, "testIPadTrashLongPress"),
      BoardCapture("ipad-trash-more", .ipad, "testIPadTrashMore"),
      BoardCapture("ipad-trash-delete-confirm", .ipad, "testIPadTrashDeleteConfirm"),
      BoardCapture("ipad-trash-empty-confirm", .ipad, "testIPadTrashEmptyConfirm"),
      BoardCapture("ipad-trash-empty", .ipad, "testIPadTrashEmpty"),
      BoardCapture("ipad-trash-size-follows", .ipad, "testIPadTrashSizeFollowsEveryMutation"),
      BoardCapture("ipad-trash-off", .ipad, "testIPadTrashOffClosesDetail"),
    ] + galleryPages.flatMap { page in galleryDevices.map { .gallery(page, $0) } }
    + iPadAccountScreens.map { screen, row in
      BoardCapture(
        "ipad-account-\(screen)", .ipad, "testIPadAccountScreen", screenBase: false,
        environment: ["PUTIO_IPAD_ACCOUNT_ROW": row])
    }

  static let iPadAccountScreens: KeyValuePairs<String, String> = [
    "public-links": "account.public-links", "trash": "account.trash",
    "playback-method": "playback-settings.method",
    "downloads": "account.downloads", "logged-in-apps": "security.apps",
    "link-device": "security.link-device",
    "app-info": "account.about", "licenses": "account.licenses",
    "destroy-account": "account.destroy-account",
  ]

  static let galleryDevices: [BoardDevice] = [.iphone, .ipad]

  static let galleryPages = [
    "buttons", "files", "states", "feedback", "forms", "sheets", "shell", "menus", "text-alert",
    "confirm-alert", "selection-none", "selection-some", "selection-all", "split",
  ]

  static func command(
    ids: [String], device: BoardDevice?, orientation: BoardOrientation?, xxl: Bool
  ) -> String {
    [
      "journey --boards \(ids.joined(separator: ","))",
      device.map { "--device \($0.rawValue)" },
      orientation.map { "--orientation \($0.rawValue)" },
      xxl ? "--xxl" : nil,
    ].compactMap { $0 }.joined(separator: " ")
  }

  static func resolve(
    _ ids: [String], device: BoardDevice? = nil, orientation: BoardOrientation? = nil
  ) throws -> [BoardCapture] {
    try requireListed(ids, in: boards.map(\.id))
    let resolved = ids.compactMap { id in boards.first { $0.id == id } }.map { capture in
      device.map(capture.on) ?? capture
    }
    guard let orientation else { return resolved }
    if let open = resolved.first(where: { $0.device == .duoOpen }) {
      throw HarnessFailure(
        "--orientation cannot pose \(open.id): the open iPhone Duo is never rotated")
    }
    if orientation == .landscape,
      let folded = resolved.first(where: { $0.device == .duoFolded })
    {
      throw HarnessFailure(
        "--orientation landscape cannot pose \(folded.id): "
          + "the folded iPhone Duo needs a compact width")
    }
    return resolved.map { $0.held(orientation) }
  }

  static func requireListed(_ ids: [String], in known: [String]) throws {
    guard !ids.isEmpty else { throw HarnessFailure("--boards needs at least one board id") }
    let unknown = ids.filter { !known.contains($0) }
    guard unknown.isEmpty else {
      throw HarnessFailure(
        "no board table entry for \(unknown.joined(separator: ", ")); known boards: "
          + known.joined(separator: ", "))
    }
    guard Set(ids).count == ids.count else {
      throw HarnessFailure("--boards lists a board id twice")
    }
  }
}

struct TVBoardCaptureTest: Equatable, Sendable {
  let testIdentifier: String
  let boards: [String]

  init(_ testIdentifier: String, _ boards: [String]) {
    self.testIdentifier = testIdentifier
    self.boards = boards
  }

  var name: String {
    testIdentifier.split(separator: "/").dropFirst().joined(separator: "-")
  }
}

enum TVBoardCaptureContract {
  static let fixtureSet = JourneyScenario.deviceSignIn.fixtureSet
  static let allowance = (default: 300, maximum: 420)

  static let tests = [
    test(
      "TVHomeBoardCaptureTests/testCardBoards",
      [
        "rd-tvos-home-01-launch", "rd-tvos-home-02-card", "rd-tvos-home-03-card-menu",
        "rd-tvos-home-04-pinned-menu",
      ]),
    test("TVHomeBoardCaptureTests/testNothingPinnedBoard", ["rd-tvos-home-05-nothing-pinned"]),
    test("TVHomeBoardCaptureTests/testEmptyBoard", ["rd-tvos-home-06-empty"]),
    test("TVHomeBoardCaptureTests/testHistoryOffBoard", ["rd-tvos-home-07-history-off"]),
    test(
      "TVFilesBoardCaptureTests/testFilesListPanelSortAndTrashBoards",
      [
        "rd-tvos-files-01-root", "rd-tvos-files-03-panel-focus", "rd-tvos-files-08-more-failed",
        "rd-tvos-files-04-sort", "rd-tvos-files-09-trashed", "rd-tvos-files-02-folder",
        "rd-tvos-files-06-empty", "rd-tvos-files-07-error",
      ]),
    test("TVFilesBoardCaptureTests/testFilesLoadingBoard", ["rd-tvos-files-05-loading"]),
    test("TVFilesBoardCaptureTests/testFilesPermanentDeleteBoard", ["rd-tvos-files-10-delete"]),
    test(
      "TVFilesBoardCaptureTests/testFilesMoveBoards",
      [
        "rd-tvos-files-11-move", "rd-tvos-files-14-move-error", "rd-tvos-files-12-move-inside",
        "rd-tvos-files-13-move-empty", "rd-tvos-files-15-moved",
      ]),
    test(
      "TVSearchBoardCaptureTests/testSearchStartBoard",
      ["rd-tvos-srch-01-start", "rd-tvos-srch-07-none", "rd-tvos-srch-09-long-query"]),
    test(
      "TVSearchBoardCaptureTests/testSearchRecentAndResultBoards",
      [
        "rd-tvos-srch-02-recent", "rd-tvos-srch-03-recent-menu", "rd-tvos-srch-05-results",
        "rd-tvos-srch-06-result-actions",
      ]),
    test("TVSearchBoardCaptureTests/testSearchingBoard", ["rd-tvos-srch-04-searching"]),
    test("TVSearchBoardCaptureTests/testOfflineBoard", ["rd-tvos-srch-08-offline"]),
    test("TVSessionBoardCaptureTests/testOfflineBoard", ["rd-tvos-ses-06-offline"]),
    test("TVSessionBoardCaptureTests/testWaitingBoard", ["rd-tvos-ses-02-waiting"]),
    test("TVSessionBoardCaptureTests/testCodeExpiredBoard", ["rd-tvos-ses-04-code-expired"]),
    test("TVPlaybackBoardCaptureTests/testPlayerBoard", ["rd-tvos-pb-01-player"]),
    test("TVPlaybackBoardCaptureTests/testConvertingBoard", ["rd-tvos-pb-11-converting"]),
    test("TVPlaybackBoardCaptureTests/testPlaybackErrorBoard", ["rd-tvos-pb-17-error"]),
    test(
      "TVHistoryBoardCaptureTests/testHistoryListPanelAndFileGoneBoards",
      [
        "rd-tvos-hist-01-list", "rd-tvos-hist-02-panel-focus", "rd-tvos-hist-03-transfer",
        "rd-tvos-hist-04-failed-event", "rd-tvos-hist-11-file-gone",
      ]),
    test(
      "TVHistoryBoardCaptureTests/testHistoryClearBoards",
      ["rd-tvos-hist-05-clear", "rd-tvos-hist-10-clear-failed"]),
    test("TVHistoryBoardCaptureTests/testHistoryEmptyBoard", ["rd-tvos-hist-06-empty"]),
    test("TVHistoryBoardCaptureTests/testHistoryLoadingBoard", ["rd-tvos-hist-07-loading"]),
    test("TVHistoryBoardCaptureTests/testHistoryErrorBoard", ["rd-tvos-hist-08-error"]),
    test("TVHistoryBoardCaptureTests/testHistoryMoreFailedBoard", ["rd-tvos-hist-09-more-failed"]),
    test(
      "TVTrashBoardCaptureTests/testTrashListPanelAndDeleteBoards",
      ["rd-tvos-trash-01-list", "rd-tvos-trash-02-panel-focus", "rd-tvos-trash-04-delete"]),
    test("TVTrashBoardCaptureTests/testTrashRestoredBoard", ["rd-tvos-trash-03-restored"]),
    test("TVTrashBoardCaptureTests/testTrashEmptyConfirmBoard", ["rd-tvos-trash-05-empty-confirm"]),
    test("TVTrashBoardCaptureTests/testTrashRestoreAllBoard", ["rd-tvos-trash-06-restore-all"]),
    test("TVTrashBoardCaptureTests/testTrashEmptyBoard", ["rd-tvos-trash-07-empty"]),
    test("TVTrashBoardCaptureTests/testTrashLoadingBoard", ["rd-tvos-trash-08-loading"]),
    test("TVTrashBoardCaptureTests/testTrashErrorBoard", ["rd-tvos-trash-09-error"]),
    test(
      "TVTrashBoardCaptureTests/testTrashRestoreFailedBoard", ["rd-tvos-trash-10-restore-failed"]),
    test("TVTrashBoardCaptureTests/testTrashMoreFailedBoard", ["rd-tvos-trash-11-more-failed"]),
    test(
      "AccountBoardCaptureTests/testAccountBoards",
      [
        "rd-tvos-acc-01-account", "rd-tvos-acc-02-trash-toggle", "rd-tvos-acc-03-default-sort",
        "rd-tvos-acc-04-playback", "rd-tvos-acc-05-resume-off", "rd-tvos-acc-06-proxy",
        "rd-tvos-acc-07-subtitles", "rd-tvos-acc-08-privacy", "rd-tvos-acc-09-app-info",
        "rd-tvos-acc-10-manage", "rd-tvos-acc-11-sign-out", "rd-tvos-acc-14-show-home-off",
      ]),
    test("AccountBoardCaptureTests/testSaveFailure", ["rd-tvos-acc-12-save-failed"]),
    test("AccountBoardCaptureTests/testLoadFailureBoard", ["rd-tvos-acc-15-error"]),
    test(
      "AccountBoardCaptureTests/testPlayedThresholdBoards",
      ["rd-tvos-acc-18-played-after", "rd-tvos-acc-19-played-after-menu"]),
    test("AccountBoardCaptureTests/testAlmostFullStorage", ["rd-tvos-acc-13-storage-full"]),
    test(
      "AccountBoardCaptureTests/testLicenseTextBoard",
      ["rd-tvos-acc-17-licenses", "rd-tvos-acc-16-license-text"]),
  ]

  static var boards: [String] { tests.flatMap(\.boards) }

  static func resolve(_ ids: [String]) throws -> [TVBoardCaptureTest] {
    try BoardCaptureContract.requireListed(ids, in: boards)
    return tests.compactMap { test in
      let requested = ids.filter(test.boards.contains)
      return requested.isEmpty ? nil : TVBoardCaptureTest(test.testIdentifier, requested)
    }
  }

  private static func test(_ testIdentifier: String, _ boards: [String]) -> TVBoardCaptureTest {
    TVBoardCaptureTest("PutioTVUITests/" + testIdentifier, boards)
  }
}

struct BoardLayout: Codable, Equatable, Sendable {
  let width: Double
  let height: Double
  let scale: Double
}

public enum BoardTextSize: String, Codable, Sendable {
  case standard
  case xxl

  var contentSizeCategory: String {
    switch self {
    case .standard: "large"
    case .xxl: "extra-extra-large"
    }
  }
}

public struct BoardArtifact: Codable, Equatable, Sendable {
  public let board: String
  public let device: BoardDevice?
  public let orientation: BoardOrientation?
  public let textSize: BoardTextSize
  public let deviceType: String
  public let pointWidth: Double?
  public let pointHeight: Double?
  public let path: String
  public let sha256: String
}

public struct BoardManifest: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let runID: String
  public let commit: String
  public let createdAt: String
  public let command: String
  public let runtime: String
  public let fixtureSet: String
  public let boards: [BoardArtifact]
}

enum DeviceSignInJourneyContract {
  static let testIdentifier =
    "PutioTVUITests/DeviceSignInJourneyTests/testCodeExpiryApprovalRelaunchAndSignOut"
  static let attachmentNames = [
    "runtime-tv-sign-in-code", "runtime-tv-sign-in-expired", "runtime-tv-account",
    "runtime-tv-sign-in-offline",
  ]
  static let sessionRecoveryTestIdentifier =
    "PutioTVUITests/DeviceSignInJourneyTests/testOfflineLaunchRestoresOnItsOwnAndAnExpiredSessionAsksToSignIn"
  static let sessionRecoveryAttachmentNames = [
    "runtime-tv-session-checking", "runtime-tv-session-offline", "runtime-tv-session-expired",
  ]
}

/// The signed-in TV surfaces: Home, History, Account, and Trash, each with
/// its modal, empty, and recovery states.
enum TVAccountJourneyContract {
  static let historyTrashTestIdentifier =
    "PutioTVUITests/AccountHistoryTrashJourneyTests/testHistoryAndTrashModalsEmptyStatesAndRecovery"
  static let historyTrashAttachmentNames = [
    "runtime-tv-home", "runtime-tv-history-recovery", "runtime-tv-history-open-failure",
    "runtime-tv-history-clear-modal", "runtime-tv-history-empty", "runtime-tv-home-history-off",
    "runtime-tv-account-settings", "runtime-tv-trash", "runtime-tv-trash-recovery",
    "runtime-tv-trash-modal", "runtime-tv-trash-empty",
  ]
  static let settingsTestIdentifier =
    "PutioTVUITests/AccountHistoryTrashJourneyTests/testSettingsCycleProxyChooserAndTrashToggle"
  static let settingsAttachmentNames = [
    "runtime-tv-proxy-failure", "runtime-tv-proxy-chooser", "runtime-tv-account-subtitles-off",
    "runtime-tv-trash-off-modal", "runtime-tv-account-about",
  ]
}

/// Your Files and Search on TV: browse, sort, paging, the Files panel, system
/// search and its long-press menu, and their empty, error, and recovery
/// states.
enum TVBrowseJourneyContract {
  static let browseTestIdentifier =
    "PutioTVUITests/FilesSearchJourneyTests/testBrowseSortMenuAndRecovery"
  static let browseAttachmentNames = [
    "runtime-tv-home-files", "runtime-tv-files", "runtime-tv-files-more-recovery",
    "runtime-tv-files-sort", "runtime-tv-files-panel", "runtime-tv-files-vlc-missing",
    "runtime-tv-files-action-failure",
    "runtime-tv-files-trashed", "runtime-tv-folder", "runtime-tv-file-unsupported",
    "runtime-tv-files-empty", "runtime-tv-files-error", "runtime-tv-files-recovered",
  ]
  static let searchTestIdentifier =
    "PutioTVUITests/FilesSearchJourneyTests/testSystemSearchEmptyErrorResultsAndMenu"
  static let searchAttachmentNames = [
    "runtime-tv-search-keyboard", "runtime-tv-search-recent-menu", "runtime-tv-search-empty",
    "runtime-tv-search-error", "runtime-tv-search-results", "runtime-tv-search-menu",
    "runtime-tv-search-recent", "runtime-tv-search-start", "runtime-tv-search-offline",
  ]
}

/// TV playback: the pre-play resume decision, episodic continuation,
/// subtitle and speed controls in the system player, and the conversion
/// gate, against loopback HLS fixtures.
enum TVPlaybackJourneyContract {
  static let continuationTestIdentifier =
    "PutioTVUITests/PlaybackJourneyTests/testResumeChoicesAndEpisodicContinuation"
  static let continuationAttachmentNames = [
    "runtime-tv-playback-resume", "runtime-tv-playback-resume-start-over",
    "runtime-tv-playback-up-next", "runtime-tv-playback-successor-resume",
    "runtime-tv-playback-playing", "runtime-tv-playback-watched-start",
  ]
  static let controlsTestIdentifier =
    "PutioTVUITests/PlaybackJourneyTests/testSubtitleAndSpeedControlsKeepTheAudioTrack"
  static let controlsAttachmentNames = [
    "runtime-tv-playback-subtitles", "runtime-tv-playback-subtitle-selected",
    "runtime-tv-playback-speed",
  ]
  static let conversionTestIdentifier =
    "PutioTVUITests/PlaybackJourneyTests/testConversionGateThenResume"
  static let conversionAttachmentNames = [
    "runtime-tv-playback-conversion-failure", "runtime-tv-playback-converting",
    "runtime-tv-playback-converted-resume",
  ]
  static let directPlayTestIdentifier =
    "PutioTVUITests/PlaybackJourneyTests/testDirectPlayEngineWithPutioControls"
  static let directPlayAttachmentNames = [
    "runtime-tv-playback-direct-controls", "runtime-tv-playback-direct-up-next",
  ]
  static let audioTestIdentifier =
    "PutioTVUITests/AudioJourneyTests/testNowPlayingSleepTimerAndMiniPlayer"
  static let audioAttachmentNames = [
    "runtime-tv-audio-now-playing", "runtime-tv-audio-paused", "runtime-tv-audio-sleep-menu",
    "runtime-tv-audio-mini-player",
  ]
  static let audioBackgroundTestIdentifier =
    "PutioTVUITests/AudioJourneyTests/testAudioKeepsPlayingInTheBackgroundUntilStopped"
  static let audioBackgroundAttachmentNames = [
    "runtime-tv-audio-background", "runtime-tv-audio-stopped",
  ]
}

/// TV Home: playback feeds Continue playing, cards resume and leave through
/// their menus, pins open and unpin, and sign-out clears the cards.
enum TVHomeJourneyContract {
  static let feedTestIdentifier =
    "PutioTVUITests/HomeJourneyTests/testPlaybackFeedsContinueWatchingAndSignOutClearsIt"
  static let feedAttachmentNames = [
    "runtime-tv-home-empty", "runtime-tv-home-fed", "runtime-tv-home-direct-fed",
  ]
  static let cardsTestIdentifier =
    "PutioTVUITests/HomeJourneyTests/testCardsMenusPinsAndEmptyStates"
  static let cardsAttachmentNames = [
    "runtime-tv-home-cards", "runtime-tv-home-card-menu", "runtime-tv-home-pinned-menu",
    "runtime-tv-home-emptied",
  ]
}

enum TVInactiveAccountJourneyContract {
  static let ownerTestIdentifier =
    "PutioTVUITests/InactiveAccountJourneyTests/testInactiveOwnerSeesTheNoticeAndPlaybackSaysWhyUntilRenewal"
  static let ownerAttachmentNames = [
    "runtime-tv-inactive-home", "runtime-tv-inactive-account", "runtime-tv-inactive-playback",
    "runtime-tv-inactive-renewed",
  ]
  static let familyTestIdentifier =
    "PutioTVUITests/InactiveAccountJourneyTests/testInactiveFamilyMemberSeesTheFamilyNoticeWithoutADate"
  static let familyAttachmentNames = ["runtime-tv-inactive-family"]
  static let activeTestIdentifier =
    "PutioTVUITests/InactiveAccountJourneyTests/testActiveAccountSeesNoNotice"
}

struct TVJourneyStep: Equatable, Sendable {
  let name: String
  let testIdentifier: String
  let attachmentNames: [String]
  let defaultAllowance: Int
  let maximumAllowance: Int
  let playsMedia: Bool
  let checksWholeFrame: Bool

  init(
    _ name: String, _ testIdentifier: String, _ attachmentNames: [String],
    allowance: (Int, Int), playsMedia: Bool = false, checksWholeFrame: Bool = false
  ) {
    self.name = name
    self.testIdentifier = testIdentifier
    self.attachmentNames = attachmentNames
    (defaultAllowance, maximumAllowance) = allowance
    self.playsMedia = playsMedia
    self.checksWholeFrame = checksWholeFrame
  }
}

enum TVJourneyContract {
  static let steps = [
    TVJourneyStep(
      "sign-in", DeviceSignInJourneyContract.testIdentifier,
      DeviceSignInJourneyContract.attachmentNames, allowance: (120, 180)),
    TVJourneyStep(
      "session-recovery", DeviceSignInJourneyContract.sessionRecoveryTestIdentifier,
      DeviceSignInJourneyContract.sessionRecoveryAttachmentNames, allowance: (120, 180)),
    TVJourneyStep(
      "history-trash", TVAccountJourneyContract.historyTrashTestIdentifier,
      TVAccountJourneyContract.historyTrashAttachmentNames, allowance: (300, 420)),
    TVJourneyStep(
      "settings", TVAccountJourneyContract.settingsTestIdentifier,
      TVAccountJourneyContract.settingsAttachmentNames, allowance: (180, 300)),
    TVJourneyStep(
      "browse", TVBrowseJourneyContract.browseTestIdentifier,
      TVBrowseJourneyContract.browseAttachmentNames, allowance: (360, 480)),
    TVJourneyStep(
      "search", TVBrowseJourneyContract.searchTestIdentifier,
      TVBrowseJourneyContract.searchAttachmentNames, allowance: (300, 420)),
    TVJourneyStep(
      "playback-continuation", TVPlaybackJourneyContract.continuationTestIdentifier,
      TVPlaybackJourneyContract.continuationAttachmentNames, allowance: (300, 420),
      playsMedia: true),
    TVJourneyStep(
      "playback-controls", TVPlaybackJourneyContract.controlsTestIdentifier,
      TVPlaybackJourneyContract.controlsAttachmentNames, allowance: (300, 420), playsMedia: true),
    TVJourneyStep(
      "playback-conversion", TVPlaybackJourneyContract.conversionTestIdentifier,
      TVPlaybackJourneyContract.conversionAttachmentNames, allowance: (300, 420),
      playsMedia: true),
    TVJourneyStep(
      "playback-direct-play", TVPlaybackJourneyContract.directPlayTestIdentifier,
      TVPlaybackJourneyContract.directPlayAttachmentNames, allowance: (180, 300),
      playsMedia: true, checksWholeFrame: true),
    TVJourneyStep(
      "audio", TVPlaybackJourneyContract.audioTestIdentifier,
      TVPlaybackJourneyContract.audioAttachmentNames, allowance: (300, 420), playsMedia: true),
    TVJourneyStep(
      "audio-background", TVPlaybackJourneyContract.audioBackgroundTestIdentifier,
      TVPlaybackJourneyContract.audioBackgroundAttachmentNames, allowance: (300, 420),
      playsMedia: true),
    TVJourneyStep(
      "inactive-owner", TVInactiveAccountJourneyContract.ownerTestIdentifier,
      TVInactiveAccountJourneyContract.ownerAttachmentNames, allowance: (300, 420),
      playsMedia: true),
    TVJourneyStep(
      "inactive-family", TVInactiveAccountJourneyContract.familyTestIdentifier,
      TVInactiveAccountJourneyContract.familyAttachmentNames, allowance: (300, 420),
      playsMedia: true),
    TVJourneyStep(
      "active-account", TVInactiveAccountJourneyContract.activeTestIdentifier, [],
      allowance: (300, 420), playsMedia: true),
    TVJourneyStep(
      "home-feed", TVHomeJourneyContract.feedTestIdentifier,
      TVHomeJourneyContract.feedAttachmentNames, allowance: (420, 540), playsMedia: true),
    TVJourneyStep(
      "home-cards", TVHomeJourneyContract.cardsTestIdentifier,
      TVHomeJourneyContract.cardsAttachmentNames, allowance: (360, 480), playsMedia: true),
  ]
}

/// One XCUITest the iOS journey runs on its own before the recorded walk.
struct JourneyPreflight: Equatable, Sendable {
  /// Names the test's result bundle, `.<name>.xcresult`.
  let name: String
  let testIdentifier: String
  let attachmentNames: [String]
  /// XCTest's per-test execution allowance, in seconds.
  let timeAllowance: Int

  init(
    _ name: String, _ testIdentifier: String, attachmentNames: [String] = [],
    timeAllowance: Int = 60
  ) {
    self.name = name
    self.testIdentifier = "PutioUITests/" + testIdentifier
    self.attachmentNames = attachmentNames
    self.timeAllowance = timeAllowance
  }
}

enum BrowserJourneyContract {
  /// Simulators a run boots: no more than the selected preflights can use,
  /// and one for the walk when none are selected.
  static func simulatorCount(requested: Int, preflights: Int) -> Int {
    max(1, min(requested, preflights))
  }

  /// Run in order on one simulator; each launches the app from a clean state.
  static let preflights = [
    JourneyPreflight(
      "accessibility-files",
      "AccessibilityJourneyTests/testLongNamesSelectionAndDownloadsAtLargestTextSize",
      attachmentNames: [
        "runtime-accessibility-files", "runtime-accessibility-selection",
        "runtime-accessibility-downloads",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "accessibility-audio",
      "AccessibilityJourneyTests/testAudioSliderAndControlsAtLargestTextSizeInBothOrientations",
      attachmentNames: [
        "runtime-accessibility-audio-portrait", "runtime-accessibility-audio-landscape",
        "runtime-accessibility-audio-portrait-controls",
        "runtime-accessibility-audio-landscape-controls",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "file-row-gallery", "FileRowGalleryTests/testTrailingControlsReportTheActionForTheirState"),
    JourneyPreflight(
      "item-menus", "ItemActionsGalleryTests/testLongPressAndSwipeMoreListTheSameItemsInOrder",
      attachmentNames: ["item-menu-long-press", "item-menu-swipe-more"]),
    JourneyPreflight(
      "shared-copy",
      "SharedItemsJourneyTests/testSharedFoldersOfferNothingAndASharedFileCopiesIntoAnyFolder",
      attachmentNames: [
        "shared-root", "shared-file-menu", "shared-copy-sheet", "shared-copied",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "text-alert-retry",
      "ItemActionsGalleryTests/testTextAlertFailureClosesAndTryAgainResendsTheSameName",
      attachmentNames: ["text-alert-failure-toast"]),
    JourneyPreflight(
      "selection-mode",
      "SelectionGalleryTests/testSelectionHeaderAndBarReplaceTheTabBarUntilClosed",
      attachmentNames: ["selection-mode-some", "selection-mode-all"], timeAllowance: 90),
    JourneyPreflight(
      "session-welcome-motion",
      "SessionWelcomeJourneyTests/testFramesRollAndReduceMotionHoldsFrameOne",
      attachmentNames: [
        "runtime-session-welcome-rolled", "runtime-session-welcome-reduce-motion",
      ],
      timeAllowance: 120),
    JourneyPreflight(
      "session-welcome-sign-in", "SessionWelcomeJourneyTests/testCancelFailRetryAndExpiry",
      attachmentNames: [
        "runtime-session-welcome", "runtime-session-cancelled", "runtime-session-sign-in-failed",
        "runtime-session-checking", "runtime-session-expired",
      ],
      timeAllowance: 120),
    JourneyPreflight(
      "session-restore-storage",
      "SessionRecoveryJourneyTests/testUnreadableCredentialRetriesKeepsItOnFailedResetAndResets",
      attachmentNames: ["runtime-session-storage"], timeAllowance: 150),
    JourneyPreflight(
      "session-restore-check",
      "SessionRecoveryJourneyTests/testFailedSessionCheckRetriesAndSignInAgainRemovesTheCredential",
      attachmentNames: ["runtime-session-restoring", "runtime-session-check-failed"],
      timeAllowance: 150),
    JourneyPreflight(
      "session-offline-launch",
      "DownloadsJourneyTests/testAColdLaunchThatCannotReachPutioOpensTheShellAndPlaysADownload",
      attachmentNames: ["runtime-session-offline-files", "runtime-session-offline-downloads"],
      timeAllowance: 300),
    JourneyPreflight(
      "shell-tabs", "ShellJourneyTests/testEveryTabKeepsTheOpenFolder",
      attachmentNames: ["shell-folder-open"]),
    JourneyPreflight(
      "shell-history-off", "ShellJourneyTests/testHistoryOffHidesTheHistoryTab",
      attachmentNames: ["shell-history-off"], timeAllowance: 90),
    JourneyPreflight(
      "shell-history-toggle", "ShellJourneyTests/testHistorySettingTogglesTheTabWithoutRequests",
      attachmentNames: ["shell-history-toggle-off", "shell-history-toggle-on"],
      timeAllowance: 150),
    JourneyPreflight(
      "shell-history-off-while-open",
      "ShellJourneyTests/testHistoryTurnedOffWhileOpenLandsOnFiles",
      attachmentNames: ["shell-history-off-while-open"], timeAllowance: 90),
    JourneyPreflight(
      "account-rating", "AccountJourneyTests/testRatingAndContactLinksOpenOnlyAfterExplicitTaps",
      attachmentNames: ["runtime-account-rating"], timeAllowance: 120),
    JourneyPreflight(
      "sign-out-interrupted",
      "AccountJourneyTests/testInterruptedDownloadRemovalFinishesOnOfflineLaunch",
      attachmentNames: [
        "runtime-removal-unsaved", "runtime-removal-retry", "runtime-removal-interrupted",
        "runtime-removal-offline",
        "runtime-removal-recovered",
      ], timeAllowance: 180),
    JourneyPreflight(
      "sign-out-downloads",
      "AccountJourneyTests/testSignOutKeepsOrRemovesDownloadsAndDismissChangesNothing",
      attachmentNames: ["runtime-sign-out-downloads", "runtime-sign-out-no-downloads"],
      timeAllowance: 180),
    JourneyPreflight(
      "account-rows", "AccountJourneyTests/testEveryAccountRowOpensAndClosesFromTopToEnd",
      timeAllowance: 180),
    JourneyPreflight(
      "app-info",
      "AccountJourneyTests/testAppInfoCopiesFiveAnonymousFieldsAndLicensesListEveryBundledPackage",
      attachmentNames: ["runtime-app-info-copied", "runtime-open-source-licenses"],
      timeAllowance: 120),
    JourneyPreflight(
      "public-links", "PublicLinksJourneyTests/testRowsCopyShareAndRevokeByMenuAndSwipe",
      attachmentNames: [
        "runtime-public-links", "runtime-public-link-revoke-failed", "runtime-public-links-empty",
      ],
      timeAllowance: 240),
    JourneyPreflight(
      "public-links-slow", "PublicLinksJourneyTests/testLeavingMidLoadLeavesNothingBehind",
      attachmentNames: ["runtime-public-links-loading"], timeAllowance: 90),
    JourneyPreflight(
      "public-links-failed", "PublicLinksJourneyTests/testFailedLoadRetries",
      attachmentNames: ["runtime-public-links-failed"]),
    JourneyPreflight(
      "account-settings-loading", "AccountJourneyTests/testSettingsLoadSlowly",
      attachmentNames: ["runtime-account-settings-loading"]),
    JourneyPreflight(
      "account-settings-states",
      "AccountJourneyTests/testSettingsLoadFailureRetriesAndFailedSavesRevertOnlineAndOffline",
      attachmentNames: [
        "runtime-account-settings-failed", "runtime-account-save-failed-unavailable",
        "runtime-account-save-failed-offline",
      ],
      timeAllowance: 120),
    JourneyPreflight(
      "analytics-prompt",
      "ProductAnalyticsPromptJourneyTests/testPromptRetriesAndSavesTheChoiceOnce",
      attachmentNames: [
        "runtime-analytics-prompt", "runtime-analytics-prompt-saving",
        "runtime-analytics-prompt-failed",
      ], timeAllowance: 180),
    JourneyPreflight(
      "analytics-prompt-swipe",
      "ProductAnalyticsPromptJourneyTests/testSwipingThePromptAwayStoresNoAnswer"),
    JourneyPreflight(
      "audio", "AudioJourneyTests/testAudioPlaysPausesChangesSpeedAndAdvancesToTheNextTrack",
      attachmentNames: [
        "runtime-audio-player", "runtime-audio-error", "runtime-audio-single",
        "runtime-audio-up-next", "runtime-audio-sleep-menu", "runtime-audio-sleep-running",
      ],
      timeAllowance: 420),
    JourneyPreflight(
      "downloads", "DownloadsJourneyTests/testMultiAudioDownloadOfflinePlaybackAndPositionSync",
      attachmentNames: [
        "runtime-downloads-queue", "runtime-downloads-info", "runtime-downloads-selection",
        "runtime-downloads-remove",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "download-retry", "PlaybackErrorsJourneyTests/testRetryDownloadedVideo",
      attachmentNames: ["runtime-download-retry-offline", "runtime-download-retry-online"],
      timeAllowance: 120),
    JourneyPreflight(
      "original-retry", "PlaybackErrorsJourneyTests/testRetryDownloadedOriginalAtLargeText",
      attachmentNames: ["runtime-original-retry-offline", "runtime-original-retry-online"],
      timeAllowance: 120),
    JourneyPreflight(
      "downloads-offline", "DownloadsJourneyTests/testDownloadsTabWorksOffline",
      attachmentNames: ["runtime-downloads-offline"], timeAllowance: 120),
    JourneyPreflight(
      "unsaved-downloads",
      "DownloadsJourneyTests/testAnUnsavedDownloadIsReportedOutsideDownloads",
      timeAllowance: 90),
    JourneyPreflight(
      "download-start-failed", "DownloadsJourneyTests/testADownloadThatCannotStartIsReported",
      attachmentNames: ["runtime-downloads-start-failed"], timeAllowance: 90),
    JourneyPreflight(
      "downloads-method",
      "DownloadsJourneyTests/testDownloadsFollowThePlaybackMethodUnlessTheMenuNamesTheOther",
      attachmentNames: ["runtime-downloads-direct-play-original"], timeAllowance: 240),
    JourneyPreflight(
      "download-notifications-off",
      "DownloadsJourneyTests/testADownloadFinishesWithNotificationsOff",
      attachmentNames: ["runtime-downloads-notifications-off"], timeAllowance: 120),
    JourneyPreflight(
      "download-file-rows",
      "DownloadsJourneyTests/testFileRowsControlDownloadsAndFollowTheDownloadsTab",
      timeAllowance: 90),
    JourneyPreflight(
      "downloads-direct-play-offline",
      "DownloadsJourneyTests/testADirectPlayDownloadPlaysOfflineWithItsSubtitlesAndSyncsItsPosition",
      attachmentNames: [
        "runtime-downloads-offline-direct-play-subtitles",
        "runtime-downloads-offline-direct-play-audio",
      ],
      timeAllowance: 300),
    JourneyPreflight(
      "cast",
      "ChromecastJourneyTests/testCastingLoadsFailsRetriesPlaysAndHandsBackTheReceiverPosition",
      attachmentNames: [
        "runtime-cast-failed", "runtime-cast-playing", "runtime-cast-tracks",
        "runtime-cast-signed-out",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "cast-audio",
      "ChromecastJourneyTests/testAudioCastsFromNowPlayingAdvancesOnTheReceiverAndHandsBackPaused",
      attachmentNames: [
        "runtime-audio-cast-failed", "runtime-audio-casting", "runtime-audio-cast-stopped",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "cast-routes", "ChromecastJourneyTests/testRouteGroupFollowsCastDiscoveryAndLocalNetwork",
      attachmentNames: [
        "runtime-cast-routes", "runtime-cast-routes-no-device", "runtime-cast-local-network-off",
      ],
      timeAllowance: 240),
    JourneyPreflight(
      "cast-picker",
      "ChromecastJourneyTests/testPickerListsDevicesWhilePlaybackContinuesAndConnects",
      attachmentNames: ["runtime-cast-picker"],
      timeAllowance: 240),
    JourneyPreflight(
      "cast-conversion",
      "ChromecastJourneyTests/testAVideoConvertedAfterCastConnectsPlaysOnTheReceiver",
      timeAllowance: 120),
    JourneyPreflight(
      "previews", "PreviewJourneyTests/testImagePDFUnsupportedAndTextPreviews",
      attachmentNames: [
        "runtime-preview-loading", "runtime-preview-error", "runtime-preview-image",
        "runtime-preview-image-landscape", "runtime-preview-document",
        "runtime-preview-document-middle", "runtime-preview-document-landscape",
        "runtime-preview-cannot-show", "runtime-preview-text", "runtime-preview-text-truncated",
        "runtime-preview-share-image", "runtime-preview-share-document",
        "runtime-preview-share-text",
      ],
      timeAllowance: 300),
    JourneyPreflight(
      "preview-routing", "PreviewJourneyTests/testSearchAndHistoryOpenPreviewsAndVLCHandsOff",
      timeAllowance: 180),
    JourneyPreflight(
      "preview-vlc-retry", "PreviewJourneyTests/testVLCFailureToastsAndTheNextTapHandsOff",
      timeAllowance: 120),
    JourneyPreflight(
      "share", "PreviewJourneyTests/testShareFetchesCancelsRetriesAndSharesDownloads",
      attachmentNames: [
        "runtime-share-menu-image", "runtime-share-sheet-image", "runtime-share-menu-document",
        "runtime-share-sheet-document", "runtime-share-menu-over-cap", "runtime-share-preparing",
        "runtime-share-failed", "runtime-share-menu-downloaded", "runtime-share-sheet-downloaded",
      ],
      timeAllowance: 240),
    JourneyPreflight(
      "preview-more", "PreviewJourneyTests/testMoreMenuRenamesAndMovesTheShownFile",
      attachmentNames: [
        "runtime-preview-more-pdf", "runtime-preview-more-image", "runtime-preview-rename",
        "runtime-preview-rename-failed", "runtime-preview-moved", "runtime-preview-exclusive-link",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "preview-vlc", "PreviewJourneyTests/testVLCNotInstalledOffersTheAppStore",
      attachmentNames: ["runtime-preview-vlc-missing"],
      timeAllowance: 120),
    JourneyPreflight(
      "preview-vlc-failed", "PreviewJourneyTests/testVLCFailureToastNamesTheCause",
      attachmentNames: ["runtime-preview-vlc-failed"],
      timeAllowance: 180),
    JourneyPreflight(
      "preview-trash", "PreviewJourneyTests/testTrashShowsTheNextFileAndUndoBringsItBack",
      attachmentNames: ["runtime-preview-trashed", "runtime-preview-trashed-last"],
      timeAllowance: 180),
    JourneyPreflight(
      "preview-delete", "PreviewJourneyTests/testTrashOffDeletesTheShownFileAfterAsking",
      attachmentNames: ["runtime-preview-more-trash-off", "runtime-preview-delete-confirm"],
      timeAllowance: 180),
    JourneyPreflight(
      "preview-trash-limit", "PreviewJourneyTests/testTrashLimitAsksBeforeDeletingTheShownFile",
      attachmentNames: ["runtime-preview-trash-limit"],
      timeAllowance: 180),
    JourneyPreflight(
      "preview-trash-limit-late",
      "PreviewJourneyTests/testLateTrashLimitShowsTheFailureToastOverTheFolder",
      attachmentNames: ["runtime-preview-trash-limit-late"],
      timeAllowance: 180),
    JourneyPreflight(
      "preview-paging", "PreviewJourneyTests/testSwipesBetweenFilesOfTheSameKind",
      attachmentNames: ["runtime-preview-position"],
      timeAllowance: 180),
    JourneyPreflight(
      "deep-links", "DeepLinkJourneyTests/testColdWarmAndSignedOutLinksUseExistingScreens",
      attachmentNames: [
        "runtime-deep-link-loading", "runtime-deep-link-error", "runtime-deep-link-folder",
        "runtime-deep-link-restoring", "runtime-deep-link-restored",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "folder-header",
      "FilesBrowserJourneyTests/testFolderHeadersCountItemsAndBackKeepsTheParentPlace",
      attachmentNames: ["runtime-folder-header"]),
    JourneyPreflight(
      "row-menus", "FilesBrowserJourneyTests/testItemMenusSwipesAndWatchStatus",
      attachmentNames: [
        "runtime-item-swipe-left", "runtime-item-menu-folder", "runtime-item-swipe-right",
        "runtime-item-menu-vlc",
      ],
      timeAllowance: 120),
    JourneyPreflight(
      "sign-out-recovery",
      "FilesBrowserJourneyTests/testFailedSignOutLandsOnWelcomeAndNeverRestoresOnRelaunch",
      attachmentNames: ["runtime-signing-out", "runtime-sign-out-failure"], timeAllowance: 120),
    JourneyPreflight(
      "file-actions", "FilesBrowserJourneyTests/testFileActionsCreateRenameRollbackRetryAndTrash",
      attachmentNames: ["runtime-rename-failed-toast", "runtime-file-actions"],
      timeAllowance: 300),
    JourneyPreflight(
      "move-sheet", "FilesBrowserJourneyTests/testMoveSheetLevelsNameTakenNewFolderAndIntoItself",
      attachmentNames: ["runtime-move-name-taken"], timeAllowance: 120),
    JourneyPreflight(
      "selection-bar",
      "FilesBrowserJourneyTests/testSelectionBarFollowsTheSelectionAndSelectAllTakesLoadedRows",
      attachmentNames: ["runtime-selection-mixed", "runtime-selection-all-loaded"],
      timeAllowance: 180),
    JourneyPreflight(
      "selection-trash-off",
      "FilesBrowserJourneyTests/testSelectionBarWithTrashOffDeletesAndReportsPartialWatchedFailures",
      attachmentNames: ["runtime-selection-trash-off"], timeAllowance: 120),
    JourneyPreflight(
      "pinned", "FilesBrowserJourneyTests/testPinnedFilesPinUnpinSeeAllGoneFailureAndRelaunch",
      attachmentNames: ["runtime-pinned", "runtime-pinned-list"], timeAllowance: 180),
    JourneyPreflight(
      "bulk-results", "FilesBrowserJourneyTests/testBulkTrashUndoAndWatchedLeaveSelection",
      attachmentNames: ["runtime-bulk-trashed"], timeAllowance: 120),
    JourneyPreflight(
      "exclusive-link",
      "ExclusiveLinkJourneyTests/testLinksForAFileAndAFolderCopyShareAndShowUpInAccount",
      attachmentNames: ["runtime-exclusive-link-created", "runtime-exclusive-link-account"],
      timeAllowance: 180),
    JourneyPreflight(
      "exclusive-link-refused",
      "ExclusiveLinkJourneyTests/testEveryRefusalNamesItsReasonAndCreateLinkTriesAgain",
      attachmentNames: ["runtime-exclusive-link-refused"], timeAllowance: 120),
    JourneyPreflight(
      "exclusive-link-failed", "ExclusiveLinkJourneyTests/testAFailureOffersTryAgain",
      attachmentNames: ["runtime-exclusive-link-failed"]),
    JourneyPreflight(
      "exclusive-link-reopen",
      "ExclusiveLinkJourneyTests/testReopeningWhileCreatingKeepsTheRequest",
      attachmentNames: ["runtime-exclusive-link-creating"]),
    JourneyPreflight(
      "exclusive-link-existing",
      "ExclusiveLinkJourneyTests/testReopeningTheFolderShowsTheLinkTheFileAlreadyHas",
      attachmentNames: ["runtime-exclusive-link-existing"], timeAllowance: 120),
    JourneyPreflight(
      "trash-disabled",
      "FilesBrowserJourneyTests/testTrashDisabledUsesPermanentDeleteCopyInContextMenu"),
    JourneyPreflight(
      "trash-undo", "FilesBrowserJourneyTests/testTrashUndoSwipeAndFailedTrashKeepRowsInPlace",
      attachmentNames: ["runtime-trash-undo", "runtime-trash-failed"], timeAllowance: 120),
    JourneyPreflight(
      "trash-limit",
      "FilesBrowserJourneyTests/testTrashLimitAsksBeforeDeletingAndUnknownSettingBlocksTrash",
      attachmentNames: ["runtime-trash-limit", "runtime-trash-unknown"], timeAllowance: 120),
    JourneyPreflight(
      "trash-management", "FilesBrowserJourneyTests/testTrashManagementRestoreRetryDeleteAndEmpty",
      attachmentNames: [
        "runtime-trash-refresh-error", "runtime-trash-loaded", "runtime-trash-selection",
        "runtime-trash-empty",
      ],
      timeAllowance: 120),
    JourneyPreflight(
      "trash-restore-all", "FilesBrowserJourneyTests/testTrashRestoreAllReturnsItemsToFiles",
      attachmentNames: ["runtime-trash-restore-all"], timeAllowance: 90),
    JourneyPreflight(
      "trash-offline", "FilesBrowserJourneyTests/testOfflineTrashRetriesOnItsOwn",
      attachmentNames: ["runtime-trash-offline"], timeAllowance: 90),
    JourneyPreflight(
      "trash-paging",
      "FilesBrowserJourneyTests/testTrashPagingRetriesTheFailedPageAndRefreshRestarts",
      attachmentNames: ["runtime-trash-more-failed", "runtime-trash-more-loaded"],
      timeAllowance: 90),
    JourneyPreflight(
      "trash-paging-usable",
      "FilesBrowserJourneyTests/testTrashRowsStayUsableWhileAPageLoads",
      attachmentNames: ["runtime-trash-more-loading"], timeAllowance: 90),
    JourneyPreflight(
      "trash-row-actions", "FilesBrowserJourneyTests/testTrashRowsRestoreFromMenuAndSwipe",
      attachmentNames: ["runtime-trash-row-menu"], timeAllowance: 90),
    JourneyPreflight(
      "trash-restore-refused", "FilesBrowserJourneyTests/testTrashRestoreRefusalsKeepTheRow",
      timeAllowance: 120),
    JourneyPreflight("trash-failed", "FilesBrowserJourneyTests/testFailedTrashLoadTriesAgain"),
    JourneyPreflight(
      "trash-selection", "FilesBrowserJourneyTests/testTrashSelectionRestoresAndDeletes",
      attachmentNames: ["runtime-trash-selection-partial"], timeAllowance: 150),
    JourneyPreflight(
      "sort-continuation",
      "FilesBrowserJourneyTests/testSortRoundTripAndContinuationAppendsTheSecondPage",
      attachmentNames: ["runtime-sorted-root"], timeAllowance: 90),
    JourneyPreflight(
      "sort-menu",
      "FilesBrowserJourneyTests/testSortMenuSectionsFailureRelaunchAndAccountDefault",
      attachmentNames: [
        "runtime-sort-account-default", "runtime-sort-failed", "runtime-sort-unwatched-first",
        "runtime-sort-other-folder-default",
      ],
      timeAllowance: 240),
    JourneyPreflight(
      "search-return-matching",
      "DeepSearchReturnJourneyTests/testReturnAfterMatchingFolderCreation",
      attachmentNames: [
        "matching-deep-before", "matching-deep-control", "matching-deep-after",
        "matching-deep-fresh",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "search-return-unrelated",
      "DeepSearchReturnJourneyTests/testReturnAfterUnrelatedFolderCreation",
      attachmentNames: [
        "unrelated-deep-before", "unrelated-deep-control", "unrelated-deep-after",
        "unrelated-deep-fresh",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "search-restoration",
      "FilesBrowserJourneyTests/testSearchPaginationRetryAndFolderRestoration",
      attachmentNames: ["runtime-search-results"], timeAllowance: 180),
    JourneyPreflight(
      "search-filters", "FilesBrowserJourneyTests/testSearchFiltersGroupsAndResultMenu",
      attachmentNames: ["runtime-search-grouped"], timeAllowance: 120),
    JourneyPreflight(
      "search-filtered-empty", "FilteredSearchJourneyTests/testShowAllResultsKeepsQuery",
      attachmentNames: ["runtime-search-filtered-empty", "runtime-search-all-results"],
      timeAllowance: 120),
    JourneyPreflight(
      "search-filtered-retry",
      "FilteredSearchJourneyTests/testFilterFailureRetriesBeforeOfferingAllResults"),
    JourneyPreflight(
      "search-states", "FilesBrowserJourneyTests/testSearchEmptyAndFailureStates",
      attachmentNames: [
        "runtime-search-none", "runtime-search-long-query", "runtime-search-failed",
        "runtime-search-offline",
      ], timeAllowance: 150),
    JourneyPreflight(
      "recent-searches",
      "FilesBrowserJourneyTests/testRecentSearchesRecordRunRemoveClearTurnedOffAndFailedWrite",
      attachmentNames: [
        "runtime-search-start", "runtime-search-recent", "runtime-search-recent-failed",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "folder-states", "FilesBrowserJourneyTests/testEmptyFolderRefreshesAndCreatesAFolder",
      attachmentNames: ["runtime-folder-empty"], timeAllowance: 120),
    JourneyPreflight(
      "folder-paging", "FilesBrowserJourneyTests/testFolderPagingFailedPageAndPullToRefresh",
      attachmentNames: ["runtime-folder-load-more-failed"], timeAllowance: 240),
    JourneyPreflight(
      "folder-errors", "FilesBrowserJourneyTests/testFolderFailuresNameTheirReasonAndRecover",
      attachmentNames: ["runtime-folder-forbidden", "runtime-folder-offline"],
      timeAllowance: 180),
    JourneyPreflight(
      "folder-reconciliation",
      "FilesBrowserJourneyTests/testRenamingAndDeletingOpenFolderReconcilesOtherTabs",
      timeAllowance: 120),
    JourneyPreflight(
      "history", "HistoryJourneyTests/testHistoryPagingNavigationMutationsAndSettingGate",
      attachmentNames: [
        "runtime-history-loaded", "runtime-history-error",
        "runtime-history-navigation-blocked", "runtime-history-delete-failed",
        "runtime-history-empty",
      ],
      timeAllowance: 180),
    JourneyPreflight(
      "history-folder-actions",
      "HistoryJourneyTests/testFoldersFromHistoryAndSearchOfferTheActionsFilesDoes",
      attachmentNames: ["runtime-history-folder-actions"], timeAllowance: 150),
    JourneyPreflight(
      "history-states", "HistoryJourneyTests/testHistoryFirstLoadStates",
      attachmentNames: [
        "runtime-history-loading", "runtime-history-first-empty", "runtime-history-first-error",
        "runtime-history-offline",
      ],
      timeAllowance: 120),
    JourneyPreflight(
      "file-preferences",
      "FilePreferencesJourneyTests/testFilePreferencesFailureRecoveryResetAndPersistence",
      attachmentNames: ["runtime-file-preferences", "runtime-file-preferences-refresh"],
      timeAllowance: 240),
    JourneyPreflight(
      "privacy-controls",
      "FilePreferencesJourneyTests/testPrivacyControlsRevertAFailedSaveAndPersist",
      attachmentNames: ["runtime-privacy-save-failed", "runtime-privacy-controls"],
      timeAllowance: 180),
    JourneyPreflight(
      "playback-preferences",
      "PlaybackPreferencesJourneyTests/testProxySubtitlesAndAutoplayRetryAndPersistAcrossRelaunch",
      attachmentNames: [
        "runtime-playback-preferences", "runtime-rotate-off-portrait",
        "runtime-rotate-off-converting",
      ], timeAllowance: 420),
    JourneyPreflight(
      "proxy",
      "PlaybackPreferencesJourneyTests/testProxyListWaitsOnASlowLoadAndARefusedRouteKeepsTheCheckedOne",
      attachmentNames: ["runtime-proxy-refused"], timeAllowance: 180),
    JourneyPreflight(
      "playback-method",
      "PlaybackPreferencesJourneyTests/testPlaybackMethodAppliesOnTapRevertsAFailedSaveAndPersistsAcrossRelaunch",
      attachmentNames: ["runtime-playback-method"], timeAllowance: 180),
    JourneyPreflight(
      "resume-setting",
      "PlaybackPreferencesJourneyTests/testResumeOffAsksFirstAndSavedVideosStartAtZeroInPortrait",
      attachmentNames: ["runtime-resume-off-confirm"], timeAllowance: 180),
    JourneyPreflight(
      "subtitles",
      "SubtitlesJourneyTests/testPlayerMenuSelectsSubtitlesWithoutChangingAudioAndFollowsPreferences",
      attachmentNames: ["runtime-subtitles-menu", "runtime-subtitles-selected"],
      timeAllowance: 360),
    JourneyPreflight(
      "subtitle-menu",
      "SubtitlesJourneyTests/testMenuListsManifestNamesRemembersTheLanguageAndTurnsAFailedTrackOff",
      attachmentNames: [
        "runtime-subtitles-sources", "runtime-subtitles-none", "runtime-subtitles-failed",
      ],
      timeAllowance: 420),
    JourneyPreflight(
      "subtitle-size-timing",
      "SubtitlesJourneyTests/testSizeAndTimingScaleTheCaptionShiftItsCuesAndResetForTheNextFile",
      attachmentNames: ["runtime-size-and-timing"], timeAllowance: 300),
    JourneyPreflight(
      "video-chips",
      "SubtitlesJourneyTests/testChipsShowTheChoicesAndStayUpWithAMenuBesidePictureInPicture",
      attachmentNames: ["runtime-video-chips", "runtime-video-chips-changed"],
      timeAllowance: 180),
    JourneyPreflight(
      "direct-play",
      "DirectPlayJourneyTests/testDirectPlayPlaysTheOriginalSeeksSwitchesAudioAndResumes",
      attachmentNames: [
        "runtime-direct-play-menu", "runtime-direct-play-controls", "runtime-direct-play-audio",
      ],
      timeAllowance: 300),
    JourneyPreflight(
      "audio-speed",
      "AudioSpeedJourneyTests/testAudioSwitchesTrackAndSpeedCarriesToTheNextFileAndTheNextLaunch",
      attachmentNames: ["runtime-audio-menu", "runtime-speed-kept"], timeAllowance: 300),
    JourneyPreflight(
      "speed-landscape", "AudioSpeedJourneyTests/testSpeedMenuScrollsInsideTheSafeAreaInLandscape",
      attachmentNames: ["runtime-speed-menu-scrolled"], timeAllowance: 180),
    JourneyPreflight(
      "audio-tracks",
      "AudioSpeedJourneyTests/testOneTrackDisablesTheAudioChipAndAFailedSwitchKeepsThePreviousTrack",
      attachmentNames: ["runtime-audio-one-track", "runtime-audio-switch-failed"],
      timeAllowance: 240),
    JourneyPreflight(
      "direct-play-fallback",
      "DirectPlayFallbackJourneyTests/"
        + "testAFailingOriginalPlaysConvertedWhereItStoodAndStartsConvertedNextTime",
      attachmentNames: ["runtime-direct-play-fallback"], timeAllowance: 180),
    JourneyPreflight(
      "direct-play-cant-play",
      "DirectPlayFallbackJourneyTests/"
        + "testAFailingOriginalWithNoConvertedVersionSaysItCannotPlayAndOffersVLC",
      attachmentNames: ["runtime-direct-play-cant-play"], timeAllowance: 120),
    JourneyPreflight(
      "account-security", "AccountSecurityJourneyTests/testAppsAndLinking",
      attachmentNames: ["runtime-security-apps"], timeAllowance: 180),
    JourneyPreflight(
      "clear-data",
      "AccountSecurityJourneyTests/testClearDataAsksFirstAndKeepsTheSelectionOnFailure",
      attachmentNames: ["runtime-danger-clear-failed", "runtime-danger-clear-data"],
      timeAllowance: 150),
    JourneyPreflight(
      "clear-data-leave", "AccountSecurityJourneyTests/testLeavingMidClearFinishesCleanly",
      timeAllowance: 120),
    JourneyPreflight(
      "browser-handoffs",
      "AccountSecurityJourneyTests/testTwoFactorAndDestroyOpenTheBrowserAndRefreshOnReturn",
      timeAllowance: 120),
    JourneyPreflight(
      "destroyed-account",
      "AccountSecurityJourneyTests/testAccountDestroyedInTheBrowserSignsOutOnReturn",
      timeAllowance: 90),
    JourneyPreflight(
      "link-device-cancel", "AccountSecurityJourneyTests/testLeavingMidLinkCancelsCleanly",
      timeAllowance: 90),
    JourneyPreflight(
      "link-device-prefill",
      "AccountSecurityJourneyTests/testAWebLinkWithACodePrefillsWithoutSubmitting",
      timeAllowance: 90),
    JourneyPreflight(
      "sign-out-other-apps",
      "AccountSecurityJourneyTests/testSignOutOfAllOtherAppsAsksFirstAndKeepsFailedApps",
      attachmentNames: [
        "runtime-security-sign-out-others-partial", "runtime-security-sign-out-others-done",
      ],
      timeAllowance: 120),
    JourneyPreflight(
      "inactive-account",
      "InactiveAccountJourneyTests/testNoticeShowsWhileInactiveAndClearsAfterRenewalOnReturn",
      attachmentNames: [
        "runtime-inactive-notice", "runtime-inactive-account-tab", "runtime-inactive-renewed",
      ], timeAllowance: 90),
    JourneyPreflight(
      "inactive-playback",
      "InactiveAccountJourneyTests/testPlaybackOnAnInactiveAccountShowsTheAccountNotice",
      attachmentNames: ["runtime-inactive-playback"], timeAllowance: 90),
    JourneyPreflight(
      "inactive-corrupt-download",
      "InactiveAccountJourneyTests/testACorruptDownloadOnAnInactiveAccountKeepsTryAgain",
      attachmentNames: ["runtime-inactive-corrupt-download"], timeAllowance: 90),
    JourneyPreflight(
      "inactive-family",
      "InactiveAccountJourneyTests/testFamilyMemberSeesTheFamilyPlanNoticeWithoutADate"),
    JourneyPreflight(
      "inactive-no-date",
      "InactiveAccountJourneyTests/testOwnerWithoutADeletionDateSeesNoDaysLeft"),
    JourneyPreflight(
      "storage-full", "InactiveAccountJourneyTests/testFullStorageSaysSoOnAccount",
      attachmentNames: ["runtime-storage-full"]),
    JourneyPreflight(
      "active-account", "InactiveAccountJourneyTests/testActiveAccountSeesNoNotice",
      timeAllowance: 90),
    JourneyPreflight(
      "video-wait",
      "VideoWaitJourneyTests/testPlayerSaysWhatItWaitsForAndRecovers",
      attachmentNames: [
        "runtime-video-preparing", "runtime-video-buffering", "runtime-video-buffering-long",
        "runtime-video-stalled", "runtime-video-stall-retried",
      ],
      timeAllowance: 420),
    JourneyPreflight(
      "resume-persistence", "FilesBrowserJourneyTests/testPlaybackPositionPersistsAcrossReopen",
      attachmentNames: [
        "runtime-resume-prompt", "runtime-video-controls", "runtime-video-controls-hidden",
      ],
      timeAllowance: 150),
    JourneyPreflight(
      "video-errors",
      "PlaybackErrorsJourneyTests/testExpiredAccessAndALostConnectionRecoverWithTryAgainAtTheSavedPosition",
      attachmentNames: [
        "runtime-video-access-expired", "runtime-video-connection-lost", "runtime-video-recovered",
      ],
      timeAllowance: 150),
    JourneyPreflight(
      "conversion-gate",
      "ConversionGateJourneyTests/testCancelLeavesTheConversionRunningAndReopeningShowsWhereItStands",
      attachmentNames: ["runtime-conversion-converting", "runtime-conversion-reopened"],
      timeAllowance: 120),
    JourneyPreflight(
      "conversion-completed",
      "ConversionGateJourneyTests/testCompletedConversionPlaysWithoutATap",
      attachmentNames: ["runtime-conversion-completed"], timeAllowance: 90),
    JourneyPreflight(
      "conversion-failed", "ConversionGateJourneyTests/testFailedConversionConvertsAgain",
      attachmentNames: ["runtime-conversion-failed"], timeAllowance: 90),
    JourneyPreflight(
      "conversion-unavailable", "ConversionGateJourneyTests/testCannotConvertOffersOnlyVLC",
      timeAllowance: 90),
    JourneyPreflight(
      "conversion-status",
      "ConversionGateJourneyTests/testLostStatusCheckNeverReadsAsFailedAndRetries",
      timeAllowance: 90),
    JourneyPreflight(
      "continue-watching",
      "ContinueWatchingJourneyTests/testStartedVideoIsListedRemovedFinishedAndTrashed",
      attachmentNames: [
        "continue-watching-card", "continue-watching-menu", "continue-watching-none",
      ],
      timeAllowance: 210),
  ]
  static let walkName = "walk"
  static let testIdentifier =
    "PutioUITests/FilesBrowserJourneyTests/testRunnableAlphaLoop"
  static let timeAllowance = 120
  static let attachmentNames = [
    "runtime-sign-in",
    "runtime-playback",
    "runtime-signed-out",
  ]

  static func artifactFileName(for attachmentName: String) -> String {
    "\(attachmentName).png"
  }
}

private struct XCResultAttachmentGroup: Decodable {
  let attachments: [XCResultAttachment]
}

private struct XCResultAttachment: Decodable {
  let exportedFileName: String
  let suggestedHumanReadableName: String
}

struct XCResultTestSummary: Decodable, Equatable, Sendable {
  let result: String
  let totalTestCount: Int
  let passedTests: Int
  let failedTests: Int
  let skippedTests: Int
  let expectedFailures: Int
}

func selectJourneyAttachmentFiles(
  from manifestData: Data,
  expectedNames: [String] = BrowserJourneyContract.attachmentNames,
  fileExtension: String = "png"
) throws -> [String: String] {
  let groups: [XCResultAttachmentGroup]
  do {
    groups = try JSONDecoder().decode([XCResultAttachmentGroup].self, from: manifestData)
  } catch {
    throw HarnessFailure("decode XCUITest attachment manifest: \(error)")
  }
  let attachments = groups.flatMap(\.attachments)
  var selected: [String: String] = [:]
  for name in expectedNames {
    let matches = attachments.filter {
      matchesJourneyAttachmentName(
        suggestedName: $0.suggestedHumanReadableName,
        expectedName: name,
        fileExtension: fileExtension
      )
    }
    guard matches.count == 1, let match = matches.first else {
      throw HarnessFailure(
        "XCUITest attachment \(name) must appear exactly once; found \(matches.count)"
      )
    }
    let exportedName = match.exportedFileName
    guard !exportedName.isEmpty,
      URL(fileURLWithPath: exportedName).lastPathComponent == exportedName,
      URL(fileURLWithPath: exportedName).pathExtension.lowercased() == fileExtension
    else {
      throw HarnessFailure(
        "XCUITest attachment \(name) has an invalid exported .\(fileExtension) filename")
    }
    selected[name] = exportedName
  }
  return selected
}

private func matchesJourneyAttachmentName(
  suggestedName: String,
  expectedName: String,
  fileExtension: String
) -> Bool {
  if suggestedName == expectedName { return true }
  let prefix = expectedName + "_"
  let suffix = "." + fileExtension
  guard suggestedName.hasPrefix(prefix), suggestedName.lowercased().hasSuffix(suffix) else {
    return false
  }
  let metadataStart = suggestedName.index(suggestedName.startIndex, offsetBy: prefix.count)
  let metadataEnd = suggestedName.index(suggestedName.endIndex, offsetBy: -suffix.count)
  let metadata = suggestedName[metadataStart..<metadataEnd]
  let components = metadata.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: false)
  guard components.count == 2,
    let ordinal = Int(components[0]),
    ordinal >= 0,
    UUID(uuidString: String(components[1])) != nil
  else {
    return false
  }
  return true
}

@discardableResult
func requirePassingJourneySummary(_ summaryData: Data) throws -> XCResultTestSummary {
  let summary: XCResultTestSummary
  do {
    summary = try JSONDecoder().decode(XCResultTestSummary.self, from: summaryData)
  } catch {
    throw HarnessFailure("decode XCUITest result summary: \(error)")
  }
  guard summary.result == "Passed",
    summary.totalTestCount == 1,
    summary.passedTests == 1,
    summary.failedTests == 0,
    summary.skippedTests == 0,
    summary.expectedFailures == 0
  else {
    throw HarnessFailure(
      "browser journey must pass exactly 1 of 1 tests with no failures or skips; "
        + "result=\(summary.result), total=\(summary.totalTestCount), "
        + "passed=\(summary.passedTests), failed=\(summary.failedTests), "
        + "skipped=\(summary.skippedTests), expectedFailures=\(summary.expectedFailures)"
    )
  }
  return summary
}

struct XCResultTestNode: Decodable, Sendable {
  let nodeType: String
  let name: String
  let result: String?
  let children: [XCResultTestNode]?

  var testCases: [XCResultTestNode] {
    nodeType == "Test Case" ? [self] : (children ?? []).flatMap(\.testCases)
  }

  var testBundles: [XCResultTestNode] {
    nodeType.hasSuffix("test bundle") ? [self] : (children ?? []).flatMap(\.testBundles)
  }
}

private struct XCResultTests: Decodable {
  let testNodes: [XCResultTestNode]
}

/// A test plan run must report exactly the plan's bundles, each with at least
/// one test, and fail none. Skips are allowed only while brand fonts are
/// optional: without them every font-gated test skips.
@discardableResult
func requirePassingTestPlan(
  summary summaryData: Data,
  tests testsData: Data,
  plan: TestPlan,
  allowsSkips: Bool
) throws -> String {
  let summary: XCResultTestSummary
  let bundles: [XCResultTestNode]
  do {
    summary = try JSONDecoder().decode(XCResultTestSummary.self, from: summaryData)
    bundles = try JSONDecoder().decode(XCResultTests.self, from: testsData).testNodes
      .flatMap(\.testBundles)
  } catch {
    throw HarnessFailure("decode \(plan.name) test plan results: \(error)")
  }
  let acceptable =
    allowsSkips
    ? ["Passed", "Skipped"].contains(summary.result)
    : summary.result == "Passed" && summary.skippedTests == 0
  guard acceptable, summary.totalTestCount > 0, summary.failedTests == 0 else {
    throw HarnessFailure(
      "\(plan.name) must run at least one test with no failures\(allowsSkips ? "" : " or skips"); "
        + "result=\(summary.result), total=\(summary.totalTestCount), "
        + "passed=\(summary.passedTests), failed=\(summary.failedTests), "
        + "skipped=\(summary.skippedTests), expectedFailures=\(summary.expectedFailures)"
    )
  }
  let ran = bundles.filter { !$0.testCases.isEmpty }.map(\.name)
  guard ran.sorted() == plan.targets.sorted() else {
    throw HarnessFailure(
      "\(plan.name) must run tests in exactly \(plan.targets.joined(separator: ", ")); "
        + "ran \(ran.isEmpty ? "none" : ran.joined(separator: ", "))"
    )
  }
  return plan.targets.map { target in
    let cases = bundles.filter { $0.name == target }.flatMap(\.testCases)
    let passed = cases.filter { $0.result == "Passed" }.count
    let skipped = cases.filter { $0.result == "Skipped" }.count
    return "\(target) passed \(passed)" + (skipped > 0 ? " and skipped \(skipped)" : "")
  }.joined(separator: "; ")
}

/// `simctl bootstatus` prints a status line every second; keep each status
/// change and the non-status lines.
func bootProgressSummary(_ output: String) -> String {
  var lastStatus: Substring?
  return output.split(separator: "\n").filter { line in
    guard !line.allSatisfy(\.isWhitespace) else { return false }
    guard let range = line.range(of: "Status=") else { return true }
    let status = line[range.upperBound...].prefix { $0 != "," }
    defer { lastStatus = status }
    return status != lastStatus
  }.joined(separator: "\n")
}

public struct HarnessFailure: Error, CustomStringConvertible, Sendable {
  public let message: String

  public init(_ message: String) {
    self.message = message
  }

  public var description: String { message }
}
