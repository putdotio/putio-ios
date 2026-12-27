import AVFoundation
import Darwin
import Foundation
import ImageIO

public struct SurfaceRun: Sendable {
  public let platform: HarnessPlatform
  public let artifacts: [URL]
  public let message: String
}

func shouldBuildIOSCompanion(
  for platform: HarnessPlatform,
  iosCompanionAvailable: Bool
) -> Bool {
  platform == .watchos && !iosCompanionAvailable
}

// Published proof runs 22–30 s; the ceiling leaves headroom for a slower
// simulator without admitting a runaway recording.
let maximumJourneyRecordingDuration: TimeInterval = 90
let minimumJourneyRecordingFrameCount = 12
let maximumJourneyFrameDifference = 10.0
let maximumStableJourneyFrameDifference = 1.0
let minimumStableJourneyFrameCount = 3
/// Screen recordings are variable frame rate: a fully static screen is one
/// held sample, so stability is also satisfied by settled frames that together
/// stay on screen this long. Held time is measured between presentation
/// timestamps; decoder sample durations are not reliable for these files.
let minimumStableJourneyFrameDuration: TimeInterval = 0.25

/// How long `frames[index]` stayed on screen, measured to the next sample's
/// timestamp. The final sample has no successor and its decoder duration is
/// not trusted, so it contributes nothing: a lone terminal frame never proves
/// a hold on its own.
func journeyFrameHeldDuration(_ frames: [JourneyVideoFrame], _ index: Int) -> TimeInterval {
  let next = frames.index(after: index)
  guard next < frames.endIndex else { return 0 }
  return max(frames[next].presentationTime - frames[index].presentationTime, 0)
}

struct JourneyFrameFingerprint: Equatable, Sendable {
  let samples: [UInt8]
}

struct JourneyVideoFrame: Sendable {
  let presentationTime: TimeInterval
  let duration: TimeInterval
  let fingerprint: JourneyFrameFingerprint
}

struct JourneyRecordingWindow: Equatable, Sendable {
  let start: TimeInterval
  let duration: TimeInterval
  let frameCount: Int
}

func journeyFrameDifference(
  _ lhs: JourneyFrameFingerprint,
  _ rhs: JourneyFrameFingerprint
) -> Double {
  guard lhs.samples.count == rhs.samples.count, !lhs.samples.isEmpty else {
    return .infinity
  }
  let squaredDifference = zip(lhs.samples, rhs.samples).reduce(0) { partial, channels in
    let difference = Int(channels.0) - Int(channels.1)
    return partial + difference * difference
  }
  return sqrt(Double(squaredDifference) / Double(lhs.samples.count))
}

func journeyRecordingWindow(
  frames: [JourneyVideoFrame],
  root: JourneyFrameFingerprint,
  nested: JourneyFrameFingerprint,
  back: JourneyFrameFingerprint,
  maximumDifference: Double = maximumJourneyFrameDifference
) throws -> JourneyRecordingWindow {
  guard frames.count >= minimumJourneyRecordingFrameCount else {
    throw HarnessFailure(
      "raw browser journey recording has \(frames.count) frames; expected at least \(minimumJourneyRecordingFrameCount)"
    )
  }

  func matchingIndices(for reference: JourneyFrameFingerprint) throws -> [Int] {
    let differences = frames.map { journeyFrameDifference($0.fingerprint, reference) }
    guard let best = differences.min(), best <= maximumDifference else {
      throw HarnessFailure(
        "browser journey recording has no frame matching an XCTest screenshot; best root-mean-square channel difference is \(differences.min() ?? .infinity)"
      )
    }
    let threshold = min(maximumDifference, max(4, best + 2))
    return differences.indices.filter { differences[$0] <= threshold }
  }

  let rootIndices = try matchingIndices(for: root)
  guard !rootIndices.isEmpty else {
    throw HarnessFailure("browser journey recording is missing its root frame")
  }
  guard
    let nestedIndex = try matchingIndices(for: nested).first(where: { nestedIndex in
      rootIndices.contains(where: { $0 < nestedIndex })
    })
  else {
    throw HarnessFailure("browser journey recording is missing its nested frame after root")
  }
  guard let lastRootIndex = rootIndices.last(where: { $0 < nestedIndex }) else {
    throw HarnessFailure("browser journey recording is missing its root frame before nested")
  }
  let rootIndexSet = Set(rootIndices)
  var rootRunStartIndex = lastRootIndex
  while rootRunStartIndex > 0, rootIndexSet.contains(rootRunStartIndex - 1) {
    rootRunStartIndex -= 1
  }
  let rootDepartureTime = frames[lastRootIndex + 1].presentationTime
  let start = max(
    frames[rootRunStartIndex].presentationTime,
    rootDepartureTime - 1
  )
  let rootIndex =
    (rootRunStartIndex...lastRootIndex).first(where: { index in
      let nextPresentationTime = frames[index + 1].presentationTime
      let visibleEnd = max(
        frames[index].presentationTime + frames[index].duration,
        nextPresentationTime
      )
      return visibleEnd > start
    }) ?? lastRootIndex
  let backDifferences = frames.map { journeyFrameDifference($0.fingerprint, back) }
  guard let bestBackDifference = backDifferences.dropFirst(nestedIndex + 1).min(),
    bestBackDifference <= maximumDifference
  else {
    throw HarnessFailure("browser journey recording is missing its returned-root frame")
  }
  let settledBackThreshold = min(
    maximumDifference,
    bestBackDifference + maximumStableJourneyFrameDifference
  )
  var stableBackFrameCount = 0
  var stableBackDuration: TimeInterval = 0
  var backIndex: Int?
  for index in frames.indices.dropFirst(nestedIndex + 1) {
    let followsStableFrame =
      stableBackFrameCount > 0
      && journeyFrameDifference(
        frames[index - 1].fingerprint,
        frames[index].fingerprint
      ) <= maximumStableJourneyFrameDifference
    if backDifferences[index] <= settledBackThreshold {
      stableBackFrameCount = followsStableFrame ? stableBackFrameCount + 1 : 1
      stableBackDuration =
        (followsStableFrame ? stableBackDuration : 0) + journeyFrameHeldDuration(frames, index)
    } else {
      stableBackFrameCount = 0
      stableBackDuration = 0
    }
    if stableBackFrameCount >= minimumStableJourneyFrameCount
      || stableBackDuration >= minimumStableJourneyFrameDuration
    {
      backIndex = index
      break
    }
  }
  guard let backIndex else {
    let tail = frames.indices.dropFirst(nestedIndex + 1).suffix(12).map { index in
      let time = String(format: "%.3f", frames[index].presentationTime)
      let held = String(format: "%.3f", journeyFrameHeldDuration(frames, index))
      let difference = String(format: "%.2f", backDifferences[index])
      return "\(time)s held \(held)s diff \(difference)"
    }
    throw HarnessFailure(
      "browser journey recording is missing a settled returned-root frame: "
        + "\(minimumStableJourneyFrameCount) samples or \(minimumStableJourneyFrameDuration)s held "
        + "within \(settledBackThreshold) of the screenshot (best \(bestBackDifference)). "
        + "Trailing frames after nested:\n" + tail.joined(separator: "\n")
    )
  }

  // The proof keeps the whole settled hold. Only the final frame, which has
  // no successor timestamp, falls back to its decoder duration.
  let end =
    frames[backIndex].presentationTime
    + (backIndex == frames.indices.last
      ? frames[backIndex].duration : journeyFrameHeldDuration(frames, backIndex))
  let duration = end - start
  let frameCount = backIndex - rootIndex + 1
  guard duration.isFinite, duration > 0, duration <= maximumJourneyRecordingDuration else {
    throw HarnessFailure(
      "browser journey recording would be \(duration) seconds; maximum is \(maximumJourneyRecordingDuration)"
    )
  }
  guard frameCount >= minimumJourneyRecordingFrameCount else {
    throw HarnessFailure(
      "browser journey recording would have \(frameCount) frames; expected at least \(minimumJourneyRecordingFrameCount)"
    )
  }
  return JourneyRecordingWindow(
    start: start,
    duration: duration,
    frameCount: frameCount
  )
}

func performJourneyRecordingTrim(
  source: URL,
  output: URL,
  root: JourneyFrameFingerprint,
  nested: JourneyFrameFingerprint,
  back: JourneyFrameFingerprint,
  readFrames: (URL) throws -> [JourneyVideoFrame],
  convert: (URL, URL, JourneyRecordingWindow) throws -> Void,
  readDuration: (URL) throws -> TimeInterval
) throws {
  let frames = try readFrames(source)
  let window = try journeyRecordingWindow(
    frames: frames,
    root: root,
    nested: nested,
    back: back
  )
  try convert(source, output, window)
  let outputDuration = try readDuration(output)
  guard outputDuration.isFinite,
    outputDuration >= max(2, window.duration - 1),
    outputDuration <= min(maximumJourneyRecordingDuration, window.duration + 1)
  else {
    throw HarnessFailure(
      "trimmed browser journey recording is \(outputDuration) seconds; expected about \(window.duration)"
    )
  }
  let outputFrames = try readFrames(output)
  let firstDifference =
    outputFrames.first.map { journeyFrameDifference($0.fingerprint, root) }
    ?? .infinity
  let lastDifference =
    outputFrames.last.map { journeyFrameDifference($0.fingerprint, back) }
    ?? .infinity
  let nestedDifference =
    outputFrames.map { journeyFrameDifference($0.fingerprint, nested) }.min()
    ?? .infinity
  guard outputFrames.count >= minimumJourneyRecordingFrameCount,
    firstDifference <= maximumJourneyFrameDifference,
    lastDifference <= maximumJourneyFrameDifference,
    nestedDifference <= maximumJourneyFrameDifference
  else {
    throw HarnessFailure(
      "trimmed browser journey recording does not preserve root, nested, and returned-root frame boundaries; frames=\(outputFrames.count), root=\(firstDifference), nested=\(nestedDifference), back=\(lastDifference)"
    )
  }
}

enum HostLoad {
  static let timeoutScaleEnvironment = "TEST_RUNNER_PUTIO_UI_TIMEOUT_SCALE"

  static func timeoutScale(
    loadAverage: Double?, processors: Int = ProcessInfo.processInfo.activeProcessorCount
  ) -> Double {
    guard let loadAverage, processors > 0 else { return 1 }
    return min(1 + loadAverage / Double(processors), 4)
  }

  static func timeoutScale() -> Double {
    var load = [0.0]
    return timeoutScale(loadAverage: getloadavg(&load, 1) == 1 ? load[0] : nil)
  }
}

private func cleanupSimulatorIdentifiers(_ identifiers: [String], runner: ProcessRunner) throws {
  var diagnostics: [String] = []
  for identifier in identifiers {
    do {
      let output = try runner.run("xcrun", ["simctl", "shutdown", identifier])
      if output.status != 0 { diagnostics.append(output.combinedOutput) }
    } catch {
      diagnostics.append("shutdown \(identifier): \(error)")
    }
    do {
      let output = try runner.run("xcrun", ["simctl", "delete", identifier])
      if output.status != 0 { diagnostics.append(output.combinedOutput) }
    } catch {
      diagnostics.append("delete \(identifier): \(error)")
    }
  }
  let devices = try runner.checked(
    "xcrun", ["simctl", "list", "devices", "-j"], context: "verify Simulator cleanup")
  let remaining = identifiers.filter { devices.stdout.contains($0) }
  guard remaining.isEmpty else {
    let detail = diagnostics.filter { !$0.isEmpty }.joined(separator: "\n")
    throw HarnessFailure(
      "Simulator cleanup left devices behind: \(remaining.joined(separator: ", "))\n\(detail)")
  }
}

/// One Simulator this run owns. Before `claim`, only the verified-unowned name
/// identifies it; afterwards cleanup uses the exact UDID.
final class OwnedSimulator: @unchecked Sendable {
  private let name: String
  private let lock = NSLock()
  private var identifier: String?

  init(name: String) {
    self.name = name
  }

  func claim(_ identifier: String) {
    lock.withLock { self.identifier = identifier }
  }

  func cleanup(
    runner: ProcessRunner, attempts: Int = 10, retryDelay: TimeInterval = 0.2
  ) throws {
    if let identifier = lock.withLock({ identifier }) {
      try cleanupSimulatorIdentifiers([identifier], runner: runner)
    } else {
      try cleanupSimulators(
        named: [name], runner: runner, attempts: attempts, retryDelay: retryDelay)
    }
  }
}

/// iOS Simulator jobs for features the apps and tests never touch: Siri and
/// intelligence, Health and Fitness, Mail and Calendar sync, widgets, the App
/// Store, Home, Wallet, Find My, and Watch pairing.
///
/// Game Center's `com.apple.gamed` stays loaded: Xcode's DTServiceHub looks it
/// up on every app launch, and without it each `XCUIApplication.launch()`
/// waits about 10 seconds before the app starts.
///
/// `com.apple.sleepd` stays loaded: SpringBoard retries its XPC service without
/// backoff, logging about 9,000 messages a second that keep `diagnosticd` busy.
let unusedSimulatorJobs = [
  "com.apple.activityawardsd",
  "com.apple.activitysharingd",
  "com.apple.addressbooksyncd",
  "com.apple.amsengagementd",
  "com.apple.ap.adprivacyd",
  "com.apple.ap.promotedcontentd",
  "com.apple.appstored",
  "com.apple.assistant_cdmd",
  "com.apple.assistantd",
  "com.apple.avatarsd",
  "com.apple.biomesyncd",
  "com.apple.brook.brookcompaniond",
  "com.apple.calaccessd",
  "com.apple.carkitd",
  "com.apple.chronod",
  "com.apple.ClipServices.clipserviced",
  "com.apple.cloudd",
  "com.apple.companionappd",
  "com.apple.corespeechd",
  "com.apple.dataaccess.dataaccessd",
  "com.apple.diagnosticextensionsd",
  "com.apple.email.maild",
  "com.apple.eventkitsyncd",
  "com.apple.familycircled",
  "com.apple.FamilyControlsAgent",
  "com.apple.fileindexerd",
  "com.apple.financed",
  "com.apple.findmy.findmylocated",
  "com.apple.fitcore",
  "com.apple.fitnesscoachingd",
  "com.apple.fitnessintelligenced",
  "com.apple.generativeexperiencesd",
  "com.apple.geoanalyticsd",
  "com.apple.healthd",
  "com.apple.homed",
  "com.apple.homeeventsd",
  "com.apple.icloudmailagent",
  "com.apple.identityservicesd",
  "com.apple.intelligencecontextd",
  "com.apple.intelligenceflowd",
  "com.apple.itunescloudd",
  "com.apple.itunesstored",
  "com.apple.linkd",
  "com.apple.MapKit.SnapshotService",
  "com.apple.mediaanalysisd",
  "com.apple.mobiletimerd",
  "com.apple.modelcatalogd",
  "com.apple.modelmanagerd",
  "com.apple.nanoprefsyncd.2",
  "com.apple.nanoregistryd",
  "com.apple.nanotimekitcompaniond",
  "com.apple.navd",
  "com.apple.newsd",
  "com.apple.NPKCompanionAgent",
  "com.apple.parsecd",
  "com.apple.passd",
  "com.apple.peopled",
  "com.apple.photoanalysisd",
  "com.apple.remindd",
  "com.apple.replicatord",
  "com.apple.routined",
  "com.apple.SafariBookmarksSyncAgent",
  "com.apple.ScreenTimeAgent",
  "com.apple.ScreenTimeSettingsAgent",
  "com.apple.searchd",
  "com.apple.siri.context.service",
  "com.apple.siriactionsd",
  "com.apple.siriinferenced",
  "com.apple.siriknowledged",
  "com.apple.sirittsd",
  "com.apple.sociallayerd",
  "com.apple.spotlightknowledged.updater",
  "com.apple.suggestd",
  "com.apple.textunderstandingd",
  "com.apple.triald",
  "com.apple.voicebankingd",
  "com.apple.weatherd",
  "com.apple.WebBookmarks.webbookmarksd",
]

/// Finished template devices keep this prefix; CI caches them and local runs
/// reuse them. One still being made has another name until its first boot ends.
let simulatorTemplatePrefix = "putio-template-"

struct SimulatorToolchain: Equatable, Sendable {
  let xcodeBuild: String
  let coreSimulatorVersion: String

  var fingerprint: String { "xcode-\(xcodeBuild)-cs-\(coreSimulatorVersion)" }
}

let coreSimulatorInfoPlist = URL(
  fileURLWithPath:
    "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Resources/Info.plist")

func xcodeBuildVersion(fromVersionOutput output: String) -> String? {
  let marker = "Build version "
  return output.split(whereSeparator: \.isNewline)
    .first { $0.hasPrefix(marker) }
    .map { $0.dropFirst(marker.count).trimmingCharacters(in: .whitespaces) }
    .flatMap { $0.isEmpty ? nil : $0 }
}

private func simulatorTemplateRuntimeStem(runtime: String, runtimeBuild: String) -> String {
  let runtimeName = runtime.split(separator: ".").last ?? Substring(runtime)
  return "\(simulatorTemplatePrefix)\(runtimeName)-\(runtimeBuild)-"
}

func simulatorTemplateName(
  runtime: String, runtimeBuild: String, deviceType: String, toolchain: SimulatorToolchain
) -> String {
  let deviceTypeName = deviceType.split(separator: ".").last ?? Substring(deviceType)
  let stem = simulatorTemplateRuntimeStem(runtime: runtime, runtimeBuild: runtimeBuild)
  return "\(stem)\(deviceTypeName)-\(toolchain.fingerprint)"
}

func isStaleSimulatorTemplate(
  name: String, listedUnder listedRuntime: String, isAvailable: Bool?,
  runtime: String, runtimeBuild: String, toolchain: SimulatorToolchain
) -> Bool {
  guard name.hasPrefix(simulatorTemplatePrefix) else { return false }
  if isAvailable != true || !name.hasSuffix("-\(toolchain.fingerprint)") { return true }
  guard listedRuntime == runtime else { return false }
  return !name.hasPrefix(simulatorTemplateRuntimeStem(runtime: runtime, runtimeBuild: runtimeBuild))
}

private struct SimulatorDeviceList: Decodable {
  let devices: [String: [SimulatorDevice]]
}

private struct SimulatorDevice: Decodable {
  let name: String
  let udid: String
  let state: String?
  let isAvailable: Bool?

  var isUsableTemplate: Bool { state == "Shutdown" && isAvailable == true }
}

private func listSimulatorDevices(
  runner: ProcessRunner, context: String
) throws -> [String: [SimulatorDevice]] {
  let output = try runner.checked("xcrun", ["simctl", "list", "devices", "-j"], context: context)
  return try JSONDecoder().decode(SimulatorDeviceList.self, from: Data(output.stdout.utf8)).devices
}

private func environmentFlag(_ value: String?) -> Bool? {
  switch (value ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
  case "1", "true", "yes", "on": true
  case "0", "false", "no", "off": false
  default: nil
  }
}

let simulatorTemplateLock = FileManager.default.homeDirectoryForCurrentUser
  .appending(path: "Library/Developer/CoreSimulator/putio-simulator-template.lock")

private func withExclusiveLock<T>(at url: URL, _ body: () throws -> T) throws -> T {
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
  guard descriptor >= 0 else {
    throw HarnessFailure("open \(url.path) failed: \(String(cString: strerror(errno)))")
  }
  defer { close(descriptor) }
  while flock(descriptor, LOCK_EX) != 0 {
    guard errno == EINTR else {
      throw HarnessFailure("lock \(url.path) failed: \(String(cString: strerror(errno)))")
    }
  }
  defer { flock(descriptor, LOCK_UN) }
  return try body()
}

/// A terminated `simctl create` client does not abort the request already
/// accepted by CoreSimulatorService, and the device can appear a moment after
/// the client died. The lookup is retried within a short bound so that window
/// cannot leak the device; the names were verified unowned, so a late match is
/// ours.
private func cleanupSimulators(
  named names: [String], runner: ProcessRunner, attempts: Int = 10,
  retryDelay: TimeInterval = 0.2
) throws {
  for attempt in 1...max(1, attempts) {
    let devices = try listSimulatorDevices(runner: runner, context: "locate owned Simulators")
    let identifiers = devices.values.flatMap { $0 }.filter { names.contains($0.name) }
      .map(\.udid)
    if !identifiers.isEmpty {
      try cleanupSimulatorIdentifiers(identifiers, runner: runner)
      return
    }
    if attempt < attempts { Thread.sleep(forTimeInterval: retryDelay) }
  }
}

public final class SimulatorLifecycle: @unchecked Sendable {
  public static let shared = SimulatorLifecycle()

  private let condition = NSCondition()
  private var cleanupActions: [() throws -> Void] = []
  private var cleanupFailure: String?
  private var cleanupInProgress = false
  private var cleanupRequested = false
  private var sessionTeardownInProgress = false

  init() {}

  /// Actions run in registration order, except that `beforeSimulatorTeardown`
  /// actions run first: they still need the simulators the others delete.
  func register(
    beforeSimulatorTeardown: Bool = false, cleanup action: @escaping () throws -> Void
  ) throws {
    condition.lock()
    let runImmediately: Bool
    if cleanupRequested {
      runImmediately = true
    } else {
      if beforeSimulatorTeardown {
        cleanupActions.insert(action, at: 0)
      } else {
        cleanupActions.append(action)
      }
      runImmediately = false
    }
    condition.unlock()
    if runImmediately {
      try action()
      throw HarnessFailure("harness termination requested")
    }
  }

  /// Tears down a finished session unless an interrupt's cleanup already
  /// owns it. That cleanup revokes live grants before deleting the same
  /// simulators, so deleting them here could race its revocation.
  /// Interrupt cleanup waits for a teardown that already claimed the session.
  func endSession(_ teardown: () throws -> Void) throws {
    condition.lock()
    guard !cleanupRequested else {
      condition.unlock()
      return
    }
    sessionTeardownInProgress = true
    condition.unlock()
    defer {
      condition.lock()
      sessionTeardownInProgress = false
      condition.broadcast()
      condition.unlock()
    }
    try teardown()
    release()
  }

  func release() {
    condition.lock()
    cleanupActions.removeAll()
    cleanupFailure = nil
    cleanupRequested = false
    condition.unlock()
  }

  public func cleanup() throws {
    condition.lock()
    while cleanupInProgress || sessionTeardownInProgress { condition.wait() }
    if let cleanupFailure {
      condition.unlock()
      throw HarnessFailure(cleanupFailure)
    }
    cleanupRequested = true
    let actions = cleanupActions
    cleanupActions.removeAll()
    guard !actions.isEmpty else {
      condition.unlock()
      return
    }
    cleanupInProgress = true
    condition.unlock()

    var failures: [String] = []
    for action in actions {
      do {
        try action()
      } catch {
        failures.append(String(describing: error))
      }
    }
    let failure = failures.isEmpty ? nil : failures.joined(separator: "\n")
    condition.lock()
    cleanupFailure = failure
    cleanupInProgress = false
    condition.broadcast()
    condition.unlock()
    if let failure {
      throw HarnessFailure(failure)
    }
  }
}

private final class SimulatorSession {
  let deviceIdentifier: String
  let deviceName: String
  let runtime: RuntimeRecord
  let deviceType: DeviceTypeRecord
  let companionIdentifier: String?
  private let runner: ProcessRunner

  init(
    deviceIdentifier: String,
    deviceName: String,
    runtime: RuntimeRecord,
    deviceType: DeviceTypeRecord,
    companionIdentifier: String?,
    runner: ProcessRunner
  ) {
    self.deviceIdentifier = deviceIdentifier
    self.deviceName = deviceName
    self.runtime = runtime
    self.deviceType = deviceType
    self.companionIdentifier = companionIdentifier
    self.runner = runner
  }

  func cleanup() throws {
    try cleanupSimulatorIdentifiers(
      [deviceIdentifier, companionIdentifier].compactMap { $0 }, runner: runner)
  }
}

public struct SimulatorHarness {
  private let context: RepositoryContext
  private let runner: ProcessRunner
  private let fileManager: FileManager
  private let lifecycle: SimulatorLifecycle

  public init(
    context: RepositoryContext,
    runner: ProcessRunner = ProcessRunner(),
    fileManager: FileManager = .default,
    lifecycle: SimulatorLifecycle = .shared
  ) {
    self.context = context
    self.runner = runner
    self.fileManager = fileManager
    self.lifecycle = lifecycle
  }

  public func build(_ platform: HarnessPlatform, iosCompanionAvailable: Bool = false) throws
    -> SurfaceRun
  {
    try requireGeneratedWorkspace()
    try fileManager.createDirectory(at: context.derivedData, withIntermediateDirectories: true)
    if platform == .watchos {
      if shouldBuildIOSCompanion(
        for: platform, iosCompanionAvailable: iosCompanionAvailable)
      {
        try buildProduct(.ios)
      } else {
        try requireNonemptyDirectory(
          appURL(for: .ios), context: "reused iOS companion build product")
      }
    }
    try buildProduct(platform)
    let config = platform.configuration
    let app = appURL(for: platform)
    guard fileManager.fileExists(atPath: app.path) else {
      throw HarnessFailure(
        "build \(platform.rawValue) succeeded but product is missing at \(app.path)")
    }
    return SurfaceRun(platform: platform, artifacts: [], message: "built \(config.scheme)")
  }

  // Simulators run the host architecture, so the second slice would only
  // double compile time.
  private func buildProduct(_ platform: HarnessPlatform) throws {
    let config = platform.configuration
    _ = try runner.checked(
      "xcodebuild",
      [
        "build",
        "-workspace", "Putio.xcworkspace",
        "-scheme", config.scheme,
        "-configuration", "Debug",
        "-destination", config.destination,
        "-derivedDataPath", context.derivedData.path,
        "ARCHS=$(NATIVE_ARCH_ACTUAL)",
      ],
      currentDirectory: context.root,
      context: "build \(platform.rawValue) scheme \(config.scheme)"
    )
  }

  public func launch(_ platform: HarnessPlatform) throws -> SurfaceRun {
    try runInstalledApp(platform, shouldExercise: false)
  }

  public func boot(_ platform: HarnessPlatform, runID: String? = nil) throws -> SurfaceRun {
    try withSession(platform: platform, runID: runID ?? UUID().uuidString.lowercased()) { _ in
      SurfaceRun(
        platform: platform,
        artifacts: [],
        message: "boot confirmed ephemeral \(platform.rawValue) Simulator"
      )
    }
  }

  public func exercise(_ platform: HarnessPlatform) throws -> SurfaceRun {
    try runInstalledApp(platform, shouldExercise: true)
  }

  private func runInstalledApp(_ platform: HarnessPlatform, shouldExercise: Bool) throws
    -> SurfaceRun
  {
    _ = try build(platform)
    let scratch = context.root.appending(path: "build/harness/\(UUID().uuidString.lowercased())")
    try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: scratch) }
    return try withSession(platform: platform, runID: UUID().uuidString.lowercased()) { session in
      try install(platform: platform, session: session)
      let screenshot = scratch.appending(path: "ready.png")
      let pid = try launchAndWait(
        platform: platform, session: session, screenshot: screenshot, logsDirectory: scratch)
      if shouldExercise {
        let exercisedScreenshot = scratch.appending(path: "exercised.png")
        _ = try performExercise(
          platform: platform,
          session: session,
          pid: pid,
          baseline: screenshot,
          screenshot: exercisedScreenshot,
          logsDirectory: scratch
        )
      }
      return SurfaceRun(
        platform: platform,
        artifacts: [],
        message: shouldExercise
          ? "exercise confirmed \(platform.configuration.bundleIdentifier) completed its visible harness scenario"
          : "launch confirmed \(platform.configuration.bundleIdentifier) stayed running"
      )
    }
  }

  public func capture(
    _ platform: HarnessPlatform,
    command: SurfaceCommand,
    runID: String,
    recordSeconds: Int,
    scenario: CaptureScenario = .signedOut,
    iosCompanionAvailable: Bool = false,
    sourceRevision: String
  ) throws -> SurfaceRun {
    try requireCleanSource()
    try requireRevision(sourceRevision)
    try regenerateWorkspace()
    try requireCleanSource()
    try requireRevision(sourceRevision)
    _ = try build(platform, iosCompanionAvailable: iosCompanionAvailable)
    let platformDirectory = context.proofRoot.appending(path: runID).appending(
      path: platform.rawValue)
    guard !fileManager.fileExists(atPath: platformDirectory.path) else {
      throw HarnessFailure(
        "proof path already exists: \(platformDirectory.path); choose a new --run-id")
    }
    try fileManager.createDirectory(at: platformDirectory, withIntermediateDirectories: true)

    do {
      return try withSession(platform: platform, runID: runID) { session in
        try install(platform: platform, session: session)

        let wantsScreenshot = command == .screenshot || command == .proof
        let wantsRecording = command == .record || command == .proof
        let screenshot = platformDirectory.appending(
          path: command == .proof ? "exercised.png" : "\(scenario.rawValue).png")
        let readinessScreenshot =
          command == .proof
          ? platformDirectory.appending(path: ".signed-out-readiness.png")
          : wantsScreenshot ? screenshot : platformDirectory.appending(path: ".readiness.png")
        let recording = platformDirectory.appending(path: "launch.mp4")
        let recordingProcess =
          wantsRecording ? try startRecording(session: session, output: recording) : nil
        defer {
          if let recordingProcess { _ = recordingProcess.interruptAndWait() }
        }

        var pid = try launchAndWait(
          platform: platform,
          session: session,
          screenshot: readinessScreenshot,
          logsDirectory: platformDirectory,
          scenario: scenario.rawValue
        )
        if command == .proof {
          pid = try performExercise(
            platform: platform,
            session: session,
            pid: pid,
            baseline: readinessScreenshot,
            screenshot: screenshot,
            logsDirectory: platformDirectory
          )
          try? fileManager.removeItem(at: readinessScreenshot)
        }

        if wantsRecording {
          try waitForLiveness(
            pid: pid,
            seconds: TimeInterval(recordSeconds),
            bundleIdentifier: platform.configuration.bundleIdentifier
          )
          guard let recordingProcess else {
            throw HarnessFailure("recording process was not created")
          }
          let output = recordingProcess.interruptAndWait()
          guard output.status == 0 else {
            throw HarnessFailure("record \(platform.rawValue) failed\n\(output.combinedOutput)")
          }
          try requireNonemptyFile(recording, context: "recording")
          guard processIsRunning(pid) else {
            throw HarnessFailure(
              "\(platform.configuration.bundleIdentifier) exited before proof capture completed")
          }
        }
        if !wantsScreenshot { try? fileManager.removeItem(at: readinessScreenshot) }

        let artifactURLs = [wantsScreenshot ? screenshot : nil, wantsRecording ? recording : nil]
          .compactMap { $0 }
        try requireCleanSource()
        try requireRevision(sourceRevision)
        let manifest = try writeManifest(
          platform: platform,
          command: command.rawValue,
          runID: runID,
          commit: sourceRevision,
          session: session,
          artifactURLs: artifactURLs,
          directory: platformDirectory,
          fixtureSet: fixtureSet(command: command, scenario: scenario, platform: platform)
        )
        return SurfaceRun(
          platform: platform,
          artifacts: artifactURLs + [manifest],
          message:
            "captured \(command.rawValue) for \(platform.rawValue) in \(context.relativePath(for: platformDirectory))"
        )
      }
    } catch {
      let diagnostics = failureDiagnostics(in: platformDirectory)
      try? fileManager.removeItem(at: platformDirectory)
      guard !diagnostics.isEmpty else { throw error }
      throw HarnessFailure("\(error)\n\(diagnostics)")
    }
  }

  public func journey(
    _ platform: HarnessPlatform,
    scenario: JourneyScenario,
    runID: String,
    sourceRevision: String,
    only: [String] = [],
    simulators: Int = 1
  ) throws -> SurfaceRun {
    guard scenario.platforms.contains(platform) else {
      throw HarnessFailure(
        "journey \(scenario.rawValue) does not support \(platform.rawValue)")
    }
    if scenario.isLive {
      return try liveJourney(
        scenario, platform: platform, runID: runID, sourceRevision: sourceRevision)
    }
    if scenario == .deviceSignIn {
      return try deviceSignInJourney(runID: runID, sourceRevision: sourceRevision, only: only)
    }
    try requireCleanSource()
    try requireRevision(sourceRevision)
    try regenerateWorkspace()
    try requireCleanSource()
    try requireRevision(sourceRevision)
    try requireGeneratedWorkspace()
    try fileManager.createDirectory(at: context.derivedData, withIntermediateDirectories: true)

    let platformDirectory = context.proofRoot.appending(path: runID).appending(
      path: platform.rawValue)
    guard !fileManager.fileExists(atPath: platformDirectory.path) else {
      throw HarnessFailure(
        "proof path already exists: \(platformDirectory.path); choose a new --run-id")
    }
    try fileManager.createDirectory(at: platformDirectory, withIntermediateDirectories: true)

    if scenario == .localFiles {
      return try withSession(platform: platform, runID: runID) { session in
        try buildJourneyTests(platform: platform, session: session)
        let test =
          platform == .ios
          ? "PutioUITests/FilesBrowserJourneyTests" : "PutioTVUITests/FilesSearchJourneyTests"
        let bundle = platformDirectory.appending(path: ".local-files.xcresult")
        let screenshots = try withLocalFilesServer(runner: runner, root: context.root) { port in
          try runJourneyPreflightTest(
            identifier: "\(test)/testLocalFiles", platform: platform, session: session,
            environment: ["TEST_RUNNER_PUTIO_LOCAL_PORT": String(port)], resultBundle: bundle,
            attachmentNames: ["local-refused", "local-restored"],
            artifactDirectory: platformDirectory,
            defaultExecutionTimeAllowance: 180, maximumExecutionTimeAllowance: 240)
        }
        for screenshot in screenshots {
          _ = try requireMeaningfulScreenshot(screenshot, context: "local files")
        }
        try requireCleanSource()
        try requireRevision(sourceRevision)
        try fileManager.removeItem(at: bundle)
        let manifest = try writeManifest(
          platform: platform, command: "journey --scenario local-files", runID: runID,
          commit: sourceRevision, session: session, artifactURLs: screenshots,
          directory: platformDirectory, fixtureSet: scenario.fixtureSet)
        return SurfaceRun(
          platform: platform, artifacts: screenshots + [manifest],
          message:
            "local files restored after refusal in \(context.relativePath(for: platformDirectory))")
      }
    }

    // Every selected preflight runs, so one journey reports every failing test.
    let preflights = BrowserJourneyContract.preflights.filter {
      only.isEmpty || only.contains($0.name)
    }
    let simulatorCount = BrowserJourneyContract.simulatorCount(
      requested: simulators, preflights: preflights.count)
    do {
      return try withSessions(platform: platform, runID: runID, count: simulatorCount) { sessions in
        let session = sessions[0]
        try buildJourneyTests(platform: platform, session: session)
        let mediaDirectory = appURL(for: platform).appending(path: "HarnessMedia")
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof.m3u8"),
          context: "runtime-proof HLS playlist"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-invalid.m3u8"),
          context: "invalid runtime-proof HLS playlist"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-000.ts"),
          context: "runtime-proof HLS segment"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-audio.m4a"),
          context: "runtime-proof audio fixture"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-image.png"),
          context: "runtime-proof image fixture"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-poster.jpg"),
          context: "runtime-proof poster fixture"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-document.pdf"),
          context: "runtime-proof document fixture"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-subtitles.srt"),
          context: "runtime-proof subtitle fixture"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-long.srt"),
          context: "runtime-proof long text fixture"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "multi-audio/runtime-proof-multi.m3u8"),
          context: "runtime-proof multi-audio playlist"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "multi-audio/multi-subtitle-English.vtt"),
          context: "runtime-proof WebVTT subtitle"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-direct.mkv"),
          context: "runtime-proof Direct play original"
        )
        try requireNonemptyFile(
          mediaDirectory.appending(path: "runtime-proof-undecodable.mkv"),
          context: "runtime-proof undecodable original"
        )
        let mediaServer = try HarnessMediaServer(mediaDirectory: mediaDirectory)
        defer { mediaServer.stop() }
        try lifecycle.register {
          mediaServer.stop()
        }
        let mediaBaseURL = try mediaServer.start()

        var preflightScreenshots: [URL] = []
        var preflightFailures: [(name: String, failure: Error)] = []
        let outcomes = runJourneyPreflights(
          preflights, sessions: sessions, platform: platform, mediaBaseURL: mediaBaseURL,
          directory: platformDirectory)
        for (preflight, outcome) in zip(preflights, outcomes) {
          switch outcome {
          case .success(let screenshots): preflightScreenshots += screenshots
          case .failure(let error): preflightFailures.append((preflight.name, error))
          }
        }
        guard preflightFailures.isEmpty else {
          throw HarnessFailure(
            "\(preflightFailures.count) of \(preflights.count) journey "
              + "preflights failed: \(preflightFailures.map(\.name).joined(separator: ", "))\n\n"
              + preflightFailures.map { "[\($0.name)] \($0.failure)" }.joined(separator: "\n\n"))
        }
        for screenshot in preflightScreenshots {
          _ = try requireMeaningfulScreenshot(screenshot, context: "journey preflight attachment")
        }
        // A blank screenshot needs its bundle for diagnosis, so bundles
        // outlive the checks above.
        for preflight in preflights {
          try? fileManager.removeItem(
            at: platformDirectory.appending(path: ".\(preflight.name).xcresult"))
        }
        if !only.isEmpty && !only.contains(BrowserJourneyContract.walkName) {
          try requireCleanSource()
          try requireRevision(sourceRevision)
          let manifest = try writeManifest(
            platform: platform,
            command: "journey --only \(only.joined(separator: ","))",
            runID: runID,
            commit: sourceRevision,
            session: session,
            artifactURLs: preflightScreenshots,
            directory: platformDirectory,
            fixtureSet: scenario.fixtureSet
          )
          return SurfaceRun(
            platform: platform,
            artifacts: preflightScreenshots + [manifest],
            message:
              "\(preflights.count) journey preflights passed in \(context.relativePath(for: platformDirectory))"
          )
        }

        try resetAppState(platform: platform, session: session)
        let resultBundle = platformDirectory.appending(path: "runtime-proof.xcresult")
        let rawRecording = platformDirectory.appending(path: ".runtime-proof-walk.raw.mp4")
        let recording = platformDirectory.appending(path: "runtime-proof-walk.mp4")
        let recordingProcess = try startRecording(session: session, output: rawRecording)
        var recordingFinished = false
        defer {
          if !recordingFinished { _ = recordingProcess.interruptAndWait() }
        }

        let testProcess = try runner.start(
          "xcodebuild",
          [
            "test-without-building",
            "-quiet",
            "-workspace", "Putio.xcworkspace",
            "-scheme", platform.configuration.scheme,
            "-testPlan", try journeyTestPlan(platform),
            "-destination", "id=\(session.deviceIdentifier)",
            "-derivedDataPath", context.derivedData.path,
            "-resultBundlePath", resultBundle.path,
            "-parallel-testing-enabled", "NO",
            "-collect-test-diagnostics", "never",
            "-test-timeouts-enabled", "YES",
            "-default-test-execution-time-allowance",
            String(BrowserJourneyContract.timeAllowance),
            "-maximum-test-execution-time-allowance",
            String(BrowserJourneyContract.timeAllowance),
            "-only-testing:\(BrowserJourneyContract.testIdentifier)",
          ],
          environment: [
            "TEST_RUNNER_PUTIO_HARNESS_MEDIA_BASE_URL": mediaBaseURL.absoluteString
          ],
          currentDirectory: context.root
        )
        var testFinished = false
        defer {
          if !testFinished { _ = testProcess.interruptAndWait() }
        }

        let testOutput = testProcess.wait()
        testFinished = true
        let recordingOutput = recordingProcess.interruptAndWait()
        recordingFinished = true

        guard recordingOutput.status == 0 else {
          throw HarnessFailure(
            "record ios runtime-proof journey failed\n\(recordingOutput.combinedOutput)")
        }
        try requireNonemptyFile(rawRecording, context: "raw runtime-proof recording")
        guard testOutput.status == 0 else {
          let details = journeyFailureDetails(resultBundle: resultBundle)
          throw HarnessFailure(
            "run ios runtime-proof journey failed\n\(testOutput.combinedOutput)\n\(details)"
          )
        }
        let summary = platformDirectory.appending(path: "runtime-proof-test-summary.json")
        let screenshots = try extractJourneyResults(
          resultBundle: resultBundle,
          summary: summary,
          directory: platformDirectory
        )

        let rootPixels = try requireMeaningfulScreenshot(
          screenshots[0], context: "runtime sign-in attachment")
        let nestedPixels = try requireMeaningfulScreenshot(
          screenshots[1], context: "runtime playback attachment")
        let backPixels = try requireMeaningfulScreenshot(
          screenshots[2], context: "runtime signed-out attachment")
        guard rootPixels.differsMeaningfully(from: nestedPixels) else {
          throw HarnessFailure(
            "runtime sign-in and playback screenshots do not differ meaningfully")
        }

        try trimJourneyRecording(
          source: rawRecording,
          output: recording,
          root: rootPixels,
          nested: nestedPixels,
          back: backPixels
        )
        try fileManager.removeItem(at: rawRecording)
        try requireNonemptyFile(recording, context: "runtime-proof recording")

        try requireCleanSource()
        try requireRevision(sourceRevision)
        // The XCTest bundle is diagnostic evidence for every check above; it
        // goes only once the run is proven good.
        try fileManager.removeItem(at: resultBundle)
        let artifactURLs =
          preflightScreenshots + screenshots + [recording, summary]
        let manifest = try writeManifest(
          platform: platform,
          command: only.isEmpty ? "journey" : "journey --only \(only.joined(separator: ","))",
          runID: runID,
          commit: sourceRevision,
          session: session,
          artifactURLs: artifactURLs,
          directory: platformDirectory,
          fixtureSet: scenario.fixtureSet
        )
        return SurfaceRun(
          platform: platform,
          artifacts: artifactURLs + [manifest],
          message:
            "\(preflights.count) journey preflights and the walk passed in \(context.relativePath(for: platformDirectory))"
        )
      }
    } catch {
      try? fileManager.removeItem(at: platformDirectory.appending(path: "manifest.json"))
      throw error
    }
  }

  /// Drives the tvOS device-code sign-in against the seeded API: code display,
  /// expiry recovery, approval, relaunch persistence, and sign-out. Screenshots
  /// come from the recorded XCUITest attachments.
  private func deviceSignInJourney(
    runID: String, sourceRevision: String, only: [String]
  ) throws -> SurfaceRun {
    let platform = HarnessPlatform.tvos
    try requireCleanSource()
    try requireRevision(sourceRevision)
    try regenerateWorkspace()
    try requireCleanSource()
    try requireRevision(sourceRevision)
    try requireGeneratedWorkspace()
    try fileManager.createDirectory(at: context.derivedData, withIntermediateDirectories: true)

    let platformDirectory = context.proofRoot.appending(path: runID).appending(
      path: platform.rawValue)
    guard !fileManager.fileExists(atPath: platformDirectory.path) else {
      throw HarnessFailure(
        "proof path already exists: \(platformDirectory.path); choose a new --run-id")
    }
    try fileManager.createDirectory(at: platformDirectory, withIntermediateDirectories: true)

    do {
      return try withSession(platform: platform, runID: runID) { session in
        try buildJourneyTests(platform: platform, session: session)
        let steps = TVJourneyContract.steps.filter { only.isEmpty || only.contains($0.name) }
        var mediaBaseURL: URL?
        var mediaServer: HarnessMediaServer?
        defer { mediaServer?.stop() }
        if steps.contains(where: \.playsMedia) {
          let mediaDirectory = appURL(for: platform).appending(path: "HarnessMedia")
          for (path, fixture) in [
            ("runtime-proof.m3u8", "runtime-proof HLS playlist"),
            ("runtime-proof-000.ts", "runtime-proof HLS segment"),
            ("runtime-proof-audio.m4a", "runtime-proof audio file"),
            ("multi-audio/runtime-proof-multi.m3u8", "runtime-proof multi-audio playlist"),
            ("multi-audio/multi-subtitles.m3u8", "runtime-proof subtitled playlist"),
            ("multi-audio/multi-subtitle-English.vtt", "runtime-proof WebVTT subtitle"),
            ("runtime-proof-direct.mkv", "runtime-proof Direct play original"),
            ("runtime-proof-subtitles.srt", "runtime-proof SRT subtitle"),
          ] {
            try requireNonemptyFile(mediaDirectory.appending(path: path), context: fixture)
          }
          let server = try HarnessMediaServer(mediaDirectory: mediaDirectory)
          mediaServer = server
          try lifecycle.register {
            server.stop()
          }
          mediaBaseURL = try server.start()
        }
        var bundles: [URL] = []
        var artifacts: [URL] = []
        for step in steps {
          let bundle = platformDirectory.appending(path: ".tv-\(step.name).xcresult")
          bundles.append(bundle)
          let screenshots = try runJourneyPreflightTest(
            identifier: step.testIdentifier,
            platform: platform,
            session: session,
            mediaBaseURL: step.playsMedia ? mediaBaseURL : nil,
            resultBundle: bundle,
            attachmentNames: step.attachmentNames,
            artifactDirectory: platformDirectory,
            defaultExecutionTimeAllowance: step.defaultAllowance,
            maximumExecutionTimeAllowance: step.maximumAllowance
          )
          let pixels = try zip(step.attachmentNames, screenshots).map {
            try requireMeaningfulScreenshot(
              $1, context: "\($0) attachment", wholeFrame: step.checksWholeFrame)
          }
          if step.name == "sign-in" {
            guard pixels[0].differsMeaningfully(from: pixels[1]),
              pixels[0].differsMeaningfully(from: pixels[2])
            else {
              throw HarnessFailure("device sign-in screenshots do not differ meaningfully")
            }
          }
          artifacts += screenshots
        }
        try requireCleanSource()
        try requireRevision(sourceRevision)
        for bundle in bundles where fileManager.fileExists(atPath: bundle.path) {
          try fileManager.removeItem(at: bundle)
        }
        let manifest = try writeManifest(
          platform: platform,
          command: only.isEmpty ? "journey" : "journey --only \(only.joined(separator: ","))",
          runID: runID,
          commit: sourceRevision,
          session: session,
          artifactURLs: artifacts,
          directory: platformDirectory,
          fixtureSet: JourneyScenario.deviceSignIn.fixtureSet
        )
        return SurfaceRun(
          platform: platform,
          artifacts: artifacts + [manifest],
          message:
            "device sign-in journey passed \(steps.count)/\(steps.count) tests in \(context.relativePath(for: platformDirectory))"
        )
      }
    } catch {
      try? fileManager.removeItem(at: platformDirectory.appending(path: "manifest.json"))
      throw error
    }
  }

  /// Signs the app in to the devs-auto account: the UI test waits on the app
  /// while the harness approves the activation code the app reports, so no
  /// credential crosses the simulator boundary. Whenever approval was
  /// attempted, a cleanup launch revokes any session the test left behind.
  private func liveJourney(
    _ scenario: JourneyScenario, platform: HarnessPlatform, runID: String, sourceRevision: String
  ) throws -> SurfaceRun {
    let live = LiveAdapters(context: context, runner: runner)
    // The account and fixtures are checked before anything is built.
    var testEnvironment = [LiveSessionContract.testEnvironment: "1"]
    let fixture = scenario == .liveFilesBrowser ? try live.provisionLiveFixture() : nil
    let downloads = scenario == .liveDownloads ? try live.resolveDownloadsFixture() : nil
    let knownCopies = downloads == nil ? [] : try live.sharedFileCopies()
    if let fixture {
      testEnvironment[LiveSessionContract.folderEnvironment] = String(fixture.folderID)
      testEnvironment[LiveSessionContract.fileEnvironment] = String(fixture.fileID)
    } else if let downloads {
      testEnvironment.merge(downloads.environment) { _, new in new }
    } else {
      _ = try live.authStatus()
    }
    let testIdentifier: String
    let attachmentNames: [String]
    var dataAttachmentNames: [String] = []
    var timeAllowance = (default: 300, maximum: 360)
    switch scenario {
    case .liveDownloads:
      testIdentifier = LiveDownloadsJourneyContract.testIdentifier
      attachmentNames = LiveDownloadsJourneyContract.attachmentNames
      dataAttachmentNames = [LiveDownloadsJourneyContract.resultsAttachmentName]
      timeAllowance = (default: 2_400, maximum: 2_700)
    case .liveDeviceSignIn:
      testIdentifier = LiveDeviceSignInJourneyContract.testIdentifier
      attachmentNames = LiveDeviceSignInJourneyContract.attachmentNames
    default:
      testIdentifier = LiveFilesJourneyContract.testIdentifier
      attachmentNames = LiveFilesJourneyContract.attachmentNames
    }

    try requireCleanSource()
    try requireRevision(sourceRevision)
    try regenerateWorkspace()
    try requireCleanSource()
    try requireRevision(sourceRevision)
    try requireGeneratedWorkspace()
    try fileManager.createDirectory(at: context.derivedData, withIntermediateDirectories: true)

    let platformDirectory = context.proofRoot.appending(path: runID).appending(
      path: platform.rawValue)
    guard !fileManager.fileExists(atPath: platformDirectory.path) else {
      throw HarnessFailure(
        "proof path already exists: \(platformDirectory.path); choose a new --run-id")
    }
    try fileManager.createDirectory(at: platformDirectory, withIntermediateDirectories: true)

    do {
      return try withSession(platform: platform, runID: runID) { session in
        try buildJourneyTests(platform: platform, session: session)
        let resultBundle = platformDirectory.appending(path: ".\(scenario.rawValue).xcresult")
        let grant = LiveGrant { try revokeLiveSession(platform, session) }
        // Registered before any approval, so an interrupt from here on either
        // cancels the approval or revokes it before the simulator, and the
        // keychain holding the token, is deleted.
        try lifecycle.register(beforeSimulatorTeardown: true) {
          try grant.requireRevoked()
        }
        let journey = Result {
          try runJourneyPreflightTest(
            identifier: testIdentifier,
            platform: platform,
            session: session,
            environment: testEnvironment,
            resultBundle: resultBundle,
            attachmentNames: attachmentNames,
            dataAttachmentNames: dataAttachmentNames,
            artifactDirectory: platformDirectory,
            defaultExecutionTimeAllowance: timeAllowance.default,
            maximumExecutionTimeAllowance: timeAllowance.maximum
          ) { process in
            try approveDisplayedDeviceCode(
              platform: platform, session: session, process: process, live: live, grant: grant)
          }
        }
        let cleanup = Result { try grant.revoke() }
        let cleanupSummary: String
        switch cleanup {
        case .success(nil):
          cleanupSummary = "no activation code was approved"
        case .success(let result?):
          cleanupSummary = result.summary
        case .failure(let error):
          cleanupSummary = "cleanup launch failed: \(error); \(LiveCleanup.possiblyLive)"
        }
        var copySummary = ""
        var copyFailure: String?
        if downloads != nil {
          switch Result(catching: { try live.removeSharedFileCopies(notIn: knownCopies) }) {
          case .success(let removed) where removed.isEmpty:
            copySummary = "; no copy of the shared file reached the account"
            copyFailure = "the shared file copy never reached the account"
          case .success(let removed):
            copySummary =
              "; removed shared file copies \(removed.map(String.init).joined(separator: ", "))"
          case .failure(let error):
            copySummary = "; shared file copies were not removed: \(error)"
            copyFailure = "shared file copies were not removed: \(error)"
          }
        }
        let artifacts: [URL]
        switch journey {
        case .success(let urls): artifacts = urls
        case .failure(let error):
          throw HarnessFailure("\(error)\nlive session: \(cleanupSummary)\(copySummary)")
        }
        guard case .success(let result?) = cleanup, result.isRevoked else {
          throw HarnessFailure("live session: \(cleanupSummary)\(copySummary)")
        }
        if let copyFailure { throw HarnessFailure(copyFailure) }
        let screenshots = Array(artifacts.prefix(attachmentNames.count))

        let pixels = try zip(attachmentNames, screenshots).map {
          try requireMeaningfulScreenshot($1, context: "\($0) attachment")
        }
        guard let signedIn = pixels.dropFirst().first,
          pixels[0].differsMeaningfully(from: signedIn)
        else {
          throw HarnessFailure("live journey screenshots do not differ meaningfully")
        }
        try requireCleanSource()
        try requireRevision(sourceRevision)
        try fileManager.removeItem(at: resultBundle)
        let manifest = try writeManifest(
          platform: platform,
          command: "journey",
          runID: runID,
          commit: sourceRevision,
          session: session,
          artifactURLs: artifacts,
          directory: platformDirectory,
          fixtureSet: scenario.fixtureSet
        )
        return SurfaceRun(
          platform: platform,
          artifacts: artifacts + [manifest],
          message:
            "\(scenario.rawValue) journey passed 1/1 tests against \(LiveFixtureContract.profile)"
            + "\((fixture?.summary ?? downloads?.summary).map { " (\($0))" } ?? ""); "
            + "\(cleanupSummary)\(copySummary) in "
            + context.relativePath(for: platformDirectory)
        )
      }
    } catch {
      try? fileManager.removeItem(at: platformDirectory.appending(path: "manifest.json"))
      throw error
    }
  }

  /// Polls the app's data container for the activation code it displays and
  /// approves the first one. Returns without approving if the test ends first,
  /// so its own failure explains why no code appeared.
  private func approveDisplayedDeviceCode(
    platform: HarnessPlatform,
    session: SimulatorSession,
    process: RunningProcess,
    live: LiveAdapters,
    grant: LiveGrant
  ) throws {
    let deadline = Date().addingTimeInterval(180)
    while process.isRunning {
      if let data = appContainerFile(
        LiveSessionContract.deviceCodeFile, platform: platform, session: session),
        let code = LiveSessionContract.deviceCode(from: data)
      {
        try live.approveDeviceCode(code) { write in try grant.approve(write) }
        return
      }
      guard Date() < deadline else {
        throw HarnessFailure(
          "\(platform.configuration.bundleIdentifier) did not report an activation code within 180 seconds"
        )
      }
      Thread.sleep(forTimeInterval: 0.5)
    }
  }

  /// Relaunches the app in its live sign-out mode, which restores any saved
  /// or pending-revocation token and signs it out, then reports what it found.
  /// Retries while the token is still saved and revocation failed.
  private func revokeLiveSession(_ platform: HarnessPlatform, _ session: SimulatorSession) throws
    -> LiveCleanup
  {
    let bundleIdentifier = platform.configuration.bundleIdentifier
    return try retryLiveCleanup(attempts: 3, delay: 5) {
      if let container = appDataContainer(platform: platform, session: session) {
        try? fileManager.removeItem(
          at: container.appending(path: LiveSessionContract.outcomeFile))
      }
      _ = try runner.checked(
        "xcrun",
        [
          "simctl", "launch", "--terminate-running-process", session.deviceIdentifier,
          bundleIdentifier, "--putio-harness-scenario", LiveSessionContract.scenario,
          LiveSessionContract.signOutArgument,
        ],
        context: "launch \(platform.rawValue) app to revoke its live session"
      )
      defer {
        _ = try? runner.run(
          "xcrun", ["simctl", "terminate", session.deviceIdentifier, bundleIdentifier])
      }
      let outcome = try waitForLiveOutcome(platform: platform, session: session)
      return LiveCleanup(
        outcome: outcome,
        revocationRecorded: appContainerFile(
          LiveSessionContract.revokedFile, platform: platform, session: session) != nil)
    }
  }

  private func waitForLiveOutcome(platform: HarnessPlatform, session: SimulatorSession) throws
    -> LiveSessionContract.Outcome
  {
    let deadline = Date().addingTimeInterval(60)
    repeat {
      if let data = appContainerFile(
        LiveSessionContract.outcomeFile, platform: platform, session: session),
        let outcome = LiveSessionContract.outcome(from: data)
      {
        return outcome
      }
      Thread.sleep(forTimeInterval: 0.5)
    } while Date() < deadline
    throw HarnessFailure(
      "\(platform.configuration.bundleIdentifier) did not report its live session within 60 seconds"
    )
  }

  private func appDataContainer(platform: HarnessPlatform, session: SimulatorSession) -> URL? {
    guard
      let output = try? runner.run(
        "xcrun",
        [
          "simctl", "get_app_container", session.deviceIdentifier,
          platform.configuration.bundleIdentifier, "data",
        ]),
      output.status == 0
    else { return nil }
    let path = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    return path.isEmpty ? nil : URL(fileURLWithPath: path)
  }

  private func appContainerFile(
    _ relativePath: String, platform: HarnessPlatform, session: SimulatorSession
  ) -> Data? {
    appDataContainer(platform: platform, session: session).flatMap {
      try? Data(contentsOf: $0.appending(path: relativePath))
    }
  }

  public func test(
    _ platform: HarnessPlatform,
    recordSnapshots: Bool,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> SurfaceRun {
    guard let plan = platform.configuration.testPlan else {
      throw HarnessFailure("test supports only platforms with a test plan: ios, tvos")
    }
    guard !(recordSnapshots && environment["CI"] == "true") else {
      throw HarnessFailure(
        "--snapshots record runs only locally; CI compares against the committed baselines")
    }
    // CI provisions the brand fonts, so a missing face fails there instead of skipping.
    let requiresBrandFonts = environment["PUTIO_REQUIRE_BRAND_FONTS"] == "1"
    try requireGeneratedWorkspace()
    // Logs/Test is where CI uploads result bundles from a failed run.
    let resultsDirectory = context.derivedData.appending(path: "Logs/Test")
    try fileManager.createDirectory(at: resultsDirectory, withIntermediateDirectories: true)
    func arguments(_ action: String, destination: String) -> [String] {
      [
        action,
        "-workspace", "Putio.xcworkspace",
        "-scheme", platform.configuration.scheme,
        "-testPlan", plan.name,
        "-destination", destination,
        "-derivedDataPath", context.derivedData.path,
      ]
    }
    let runID = UUID().uuidString.lowercased()
    func buildPlan() throws {
      _ = try runner.checked(
        "xcodebuild",
        arguments("build-for-testing", destination: platform.configuration.destination)
          + ["ARCHS=$(NATIVE_ARCH_ACTUAL)"],
        currentDirectory: context.root,
        context: "build \(platform.rawValue) \(plan.name) test plan"
      )
    }
    return try withSession(platform: platform, runID: runID, alongside: buildPlan) {
      session in
      var testEnvironment: [String: String] = [:]
      if recordSnapshots { testEnvironment["TEST_RUNNER_SNAPSHOT_TESTING_RECORD"] = "failed" }
      if requiresBrandFonts { testEnvironment["TEST_RUNNER_PUTIO_REQUIRE_BRAND_FONTS"] = "1" }
      let resultBundle = resultsDirectory.appending(path: "\(plan.name)-\(runID).xcresult")
      _ = try runner.checked(
        "xcodebuild",
        arguments("test-without-building", destination: "id=\(session.deviceIdentifier)")
          // The default collects a 600 s Simulator diagnose even after some passing runs.
          + ["-resultBundlePath", resultBundle.path, "-collect-test-diagnostics", "never"],
        environment: testEnvironment,
        currentDirectory: context.root,
        context: "test \(platform.rawValue) \(plan.name) test plan"
      )
      func results(_ kind: String) throws -> Data {
        let output = try runner.checked(
          "xcrun",
          ["xcresulttool", "get", "test-results", kind, "--path", resultBundle.path, "--compact"],
          context: "read \(plan.name) test \(kind)"
        )
        return Data(output.stdout.utf8)
      }
      let counts = try requirePassingTestPlan(
        summary: try results("summary"), tests: try results("tests"), plan: plan,
        allowsSkips: !requiresBrandFonts)
      return SurfaceRun(
        platform: platform,
        artifacts: [],
        message: recordSnapshots
          ? "recorded and re-asserted \(plan.name) test plan snapshot baselines"
          : counts
      )
    }
  }

  private func journeyTestPlan(_ platform: HarnessPlatform) throws -> String {
    guard let plan = platform.configuration.journeyTestPlan else {
      throw HarnessFailure("\(platform.rawValue) has no journey test plan")
    }
    return plan
  }

  private func buildJourneyTests(
    platform: HarnessPlatform,
    session: SimulatorSession
  ) throws {
    _ = try runner.checked(
      "xcodebuild",
      [
        "build-for-testing",
        "-workspace", "Putio.xcworkspace",
        "-scheme", platform.configuration.scheme,
        "-testPlan", try journeyTestPlan(platform),
        "-destination", "id=\(session.deviceIdentifier)",
        "-derivedDataPath", context.derivedData.path,
        "-parallel-testing-enabled", "NO",
      ],
      currentDirectory: context.root,
      context: "build \(platform.rawValue) journey tests"
    )
  }

  private func extractJourneyResults(
    resultBundle: URL,
    summary: URL,
    directory: URL
  ) throws -> [URL] {
    try requireNonemptyDirectory(resultBundle, context: "browser journey result bundle")
    let summaryOutput = try runner.checked(
      "xcrun",
      [
        "xcresulttool", "get", "test-results", "summary",
        "--path", resultBundle.path,
        "--compact",
      ],
      context: "read browser journey test summary"
    )
    let summaryData = Data(summaryOutput.stdout.utf8)
    _ = try requirePassingJourneySummary(summaryData)
    try summaryData.write(to: summary, options: .atomic)
    try requireNonemptyFile(summary, context: "browser journey test summary")

    let attachmentsDirectory = directory.appending(path: ".xcresult-attachments")
    defer { try? fileManager.removeItem(at: attachmentsDirectory) }
    _ = try runner.checked(
      "xcrun",
      [
        "xcresulttool", "export", "attachments",
        "--path", resultBundle.path,
        "--output-path", attachmentsDirectory.path,
      ],
      context: "export browser journey attachments"
    )
    let attachmentManifest = attachmentsDirectory.appending(path: "manifest.json")
    let selected = try selectJourneyAttachmentFiles(
      from: Data(contentsOf: attachmentManifest)
    )

    return try BrowserJourneyContract.attachmentNames.map { name in
      guard let exportedName = selected[name] else {
        throw HarnessFailure("browser journey attachment selection lost \(name)")
      }
      let source = attachmentsDirectory.appending(path: exportedName)
      try requireNonemptyFile(source, context: "browser journey attachment \(name)")
      let destination = directory.appending(
        path: BrowserJourneyContract.artifactFileName(for: name))
      try fileManager.copyItem(at: source, to: destination)
      try requireNonemptyFile(destination, context: "browser journey screenshot \(name)")
      return destination
    }
  }

  /// Runs one preflight UI test and exports `attachmentNames` as artifacts.
  /// With attachments the result bundle is left for the caller, which deletes
  /// it only after validating the screenshots.
  private func resetKeychain(session: SimulatorSession) throws {
    let output = try runner.run(
      "xcrun", ["simctl", "keychain", session.deviceIdentifier, "reset"])
    guard output.status == 0 else {
      throw HarnessFailure("simulator keychain reset failed: \(output.combinedOutput)")
    }
  }

  private func resetAppState(platform: HarnessPlatform, session: SimulatorSession) throws {
    try resetKeychain(session: session)
    guard appDataContainer(platform: platform, session: session) != nil else { return }
    _ = try runner.checked(
      "xcrun",
      [
        "simctl", "uninstall", session.deviceIdentifier,
        platform.configuration.bundleIdentifier,
      ],
      context: "remove the \(platform.rawValue) app and its data before a journey test"
    )
  }

  private func runJourneyPreflightTest(
    identifier: String,
    platform: HarnessPlatform,
    session: SimulatorSession,
    mediaBaseURL: URL? = nil,
    environment: [String: String] = [:],
    resultBundle: URL,
    attachmentNames: [String] = [],
    dataAttachmentNames: [String] = [],
    artifactDirectory: URL? = nil,
    defaultExecutionTimeAllowance: Int = 30,
    maximumExecutionTimeAllowance: Int = 60,
    whileRunning: ((RunningProcess) throws -> Void)? = nil
  ) throws -> [URL] {
    let timeoutScale = HostLoad.timeoutScale()
    let scaled = { (seconds: Int) in String(Int((Double(seconds) * timeoutScale).rounded(.up))) }
    let testArguments = [
      "test-without-building",
      "-quiet",
      "-workspace", "Putio.xcworkspace",
      "-scheme", platform.configuration.scheme,
      "-testPlan", try journeyTestPlan(platform),
      "-destination", "id=\(session.deviceIdentifier)",
      "-derivedDataPath", context.derivedData.path,
      "-resultBundlePath", resultBundle.path,
      "-parallel-testing-enabled", "NO",
      "-collect-test-diagnostics", "never",
      "-test-timeouts-enabled", "YES",
      "-default-test-execution-time-allowance", scaled(defaultExecutionTimeAllowance),
      "-maximum-test-execution-time-allowance", scaled(maximumExecutionTimeAllowance),
      "-only-testing:\(identifier)",
    ]
    var testEnvironment = environment
    testEnvironment[HostLoad.timeoutScaleEnvironment] = String(timeoutScale)
    if let mediaBaseURL {
      testEnvironment["TEST_RUNNER_PUTIO_HARNESS_MEDIA_BASE_URL"] = mediaBaseURL.absoluteString
    }
    let testOutput: ProcessOutput
    if let whileRunning {
      let process = try runner.start(
        "xcodebuild", testArguments, environment: testEnvironment,
        currentDirectory: context.root)
      do {
        try whileRunning(process)
      } catch {
        let output = process.interruptAndWait()
        throw HarnessFailure("\(error)\n\(output.combinedOutput)")
      }
      testOutput = process.wait()
    } else {
      testOutput = try runner.run(
        "xcodebuild", testArguments, environment: testEnvironment,
        currentDirectory: context.root)
    }
    guard testOutput.status == 0 else {
      if let audioLog = try? runner.run(
        "xcrun",
        [
          "simctl", "spawn", session.deviceIdentifier, "log", "show", "--last", "5m",
          "--style", "compact", "--predicate",
          "subsystem == 'io.put' AND category == 'AudioPlayback'",
        ]
      ), audioLog.status == 0 {
        try? Data(audioLog.stdout.utf8).write(
          to: resultBundle.deletingPathExtension().appendingPathExtension("audio.log"))
      }
      throw HarnessFailure(
        "run \(platform.rawValue) journey test failed\n\(testOutput.combinedOutput)\n"
          + journeyFailureDetails(resultBundle: resultBundle)
      )
    }
    try requireNonemptyDirectory(resultBundle, context: "journey preflight result bundle")
    let summaryOutput = try runner.checked(
      "xcrun",
      [
        "xcresulttool", "get", "test-results", "summary",
        "--path", resultBundle.path,
        "--compact",
      ],
      context: "read journey preflight test summary"
    )
    _ = try requirePassingJourneySummary(Data(summaryOutput.stdout.utf8))
    guard !attachmentNames.isEmpty else {
      try? fileManager.removeItem(at: resultBundle)
      return []
    }
    guard let artifactDirectory else {
      throw HarnessFailure("journey preflight attachments require an artifact directory")
    }

    let attachmentsDirectory = URL(
      fileURLWithPath: resultBundle.deletingPathExtension().path + "-attachments")
    defer { try? fileManager.removeItem(at: attachmentsDirectory) }
    _ = try runner.checked(
      "xcrun",
      [
        "xcresulttool", "export", "attachments",
        "--path", resultBundle.path,
        "--output-path", attachmentsDirectory.path,
      ],
      context: "export journey preflight attachments"
    )
    let selected = try selectJourneyAttachmentFiles(
      from: Data(contentsOf: attachmentsDirectory.appending(path: "manifest.json")),
      expectedNames: attachmentNames
    )
    let artifacts = try attachmentNames.map { attachmentName in
      guard let exportedName = selected[attachmentName] else {
        throw HarnessFailure("journey preflight attachment selection lost \(attachmentName)")
      }
      let source = attachmentsDirectory.appending(path: exportedName)
      try requireNonemptyFile(source, context: "journey preflight attachment \(attachmentName)")
      let destination = artifactDirectory.appending(
        path: BrowserJourneyContract.artifactFileName(for: attachmentName))
      try fileManager.copyItem(at: source, to: destination)
      try requireNonemptyFile(
        destination, context: "journey preflight screenshot \(attachmentName)")
      return destination
    }
    guard !dataAttachmentNames.isEmpty else { return artifacts }
    let selectedData = try selectJourneyAttachmentFiles(
      from: Data(contentsOf: attachmentsDirectory.appending(path: "manifest.json")),
      expectedNames: dataAttachmentNames,
      fileExtension: "json"
    )
    let dataArtifacts = try dataAttachmentNames.map { attachmentName in
      guard let exportedName = selectedData[attachmentName] else {
        throw HarnessFailure("journey preflight attachment selection lost \(attachmentName)")
      }
      let destination = artifactDirectory.appending(path: "\(attachmentName).json")
      try fileManager.copyItem(
        at: attachmentsDirectory.appending(path: exportedName), to: destination)
      try requireNonemptyFile(destination, context: "journey preflight data \(attachmentName)")
      return destination
    }
    return artifacts + dataArtifacts
  }

  func captureBoards(
    _ boards: [BoardCapture], xxl: Bool = false, command: String, runID: String,
    sourceRevision: String
  ) throws -> SurfaceRun {
    let platform = HarnessPlatform.ios
    let platformDirectory = try prepareBoardDirectory(
      platform: platform, runID: runID, sourceRevision: sourceRevision)

    var captured: [BoardArtifact] = []
    var failures: [BoardCaptureFailure] = []
    var runtimeName = ""
    for device in BoardDevice.allCases {
      let group = boards.filter { $0.device == device }
      guard !group.isEmpty else { continue }
      let deviceDirectory = platformDirectory.appending(path: device.rawValue)
      try fileManager.createDirectory(at: deviceDirectory, withIntermediateDirectories: true)
      try withSession(platform: platform, runID: runID, device: device) {
        session in
        runtimeName = session.runtime.name
        if device.isStoreSized { try overrideStoreStatusBar(session: session) }
        try buildJourneyTests(platform: platform, session: session)
        let mediaServer = try HarnessMediaServer(
          mediaDirectory: appURL(for: platform).appending(path: "HarnessMedia"))
        defer { mediaServer.stop() }
        try lifecycle.register { mediaServer.stop() }
        let mediaBaseURL = try mediaServer.start()
        try withPostureTool(device) { postureEnvironment in
          for board in group {
            do {
              captured.append(
                try captureBoard(
                  board, session: session, mediaBaseURL: mediaBaseURL,
                  environment: postureEnvironment, directory: deviceDirectory))
            } catch {
              failures.append(BoardCaptureFailure(boards: [board.captureName], error: error))
            }
          }
          guard xxl else { return }
          try withContentSize(BoardTextSize.xxl.contentSizeCategory, session: session) {
            for board in group where board.isScreenBase {
              do {
                captured.append(
                  try captureBoard(
                    board, textSize: .xxl, session: session, mediaBaseURL: mediaBaseURL,
                    environment: postureEnvironment, directory: deviceDirectory))
              } catch {
                failures.append(
                  BoardCaptureFailure(boards: ["\(board.captureName)-xxl"], error: error))
              }
            }
          }
        }
      }
    }
    return try finishBoards(
      captured, failures: failures, requested: boards.count, platform: platform,
      directory: platformDirectory, command: command, runID: runID,
      sourceRevision: sourceRevision, runtime: runtimeName,
      fixtureSet: BoardCaptureContract.fixtureSet)
  }

  func captureTVBoards(
    _ tests: [TVBoardCaptureTest], command: String, runID: String, sourceRevision: String
  ) throws -> SurfaceRun {
    let platform = HarnessPlatform.tvos
    let platformDirectory = try prepareBoardDirectory(
      platform: platform, runID: runID, sourceRevision: sourceRevision)

    var captured: [BoardArtifact] = []
    var failures: [BoardCaptureFailure] = []
    var runtimeName = ""
    try withSession(platform: platform, runID: runID) { session in
      runtimeName = session.runtime.name
      try buildJourneyTests(platform: platform, session: session)
      let mediaServer = try HarnessMediaServer(
        mediaDirectory: appURL(for: platform).appending(path: "HarnessMedia"))
      defer { mediaServer.stop() }
      try lifecycle.register { mediaServer.stop() }
      let mediaBaseURL = try mediaServer.start()
      for test in tests {
        do {
          captured += try captureTVBoards(
            in: test, session: session, mediaBaseURL: mediaBaseURL, directory: platformDirectory)
        } catch {
          failures.append(BoardCaptureFailure(boards: test.boards, error: error))
        }
      }
    }
    return try finishBoards(
      captured, failures: failures, requested: tests.flatMap(\.boards).count, platform: platform,
      directory: platformDirectory, command: command, runID: runID,
      sourceRevision: sourceRevision, runtime: runtimeName,
      fixtureSet: TVBoardCaptureContract.fixtureSet)
  }

  private func captureTVBoards(
    in test: TVBoardCaptureTest, session: SimulatorSession, mediaBaseURL: URL, directory: URL
  ) throws -> [BoardArtifact] {
    let resultBundle = directory.appending(path: ".\(test.name).xcresult")
    let screenshots = try runJourneyPreflightTest(
      identifier: test.testIdentifier,
      platform: .tvos,
      session: session,
      mediaBaseURL: mediaBaseURL,
      resultBundle: resultBundle,
      attachmentNames: test.boards,
      artifactDirectory: directory,
      defaultExecutionTimeAllowance: TVBoardCaptureContract.allowance.default,
      maximumExecutionTimeAllowance: TVBoardCaptureContract.allowance.maximum
    )
    let artifacts = try zip(test.boards, screenshots).map { board, screenshot in
      _ = try requireBoardPixels(screenshot, board: board)
      let artifact = try artifact(for: screenshot)
      return BoardArtifact(
        board: board,
        device: nil,
        orientation: nil,
        textSize: .standard,
        deviceType: session.deviceType.name,
        pointWidth: nil,
        pointHeight: nil,
        path: artifact.path,
        sha256: artifact.sha256
      )
    }
    try? fileManager.removeItem(at: resultBundle)
    return artifacts
  }

  private func prepareBoardDirectory(
    platform: HarnessPlatform, runID: String, sourceRevision: String
  ) throws -> URL {
    try requireCleanSource()
    try requireRevision(sourceRevision)
    try regenerateWorkspace()
    try requireCleanSource()
    try requireRevision(sourceRevision)
    try requireGeneratedWorkspace()
    try fileManager.createDirectory(at: context.derivedData, withIntermediateDirectories: true)

    let platformDirectory = context.proofRoot.appending(path: runID).appending(
      path: platform.rawValue)
    guard !fileManager.fileExists(atPath: platformDirectory.path) else {
      throw HarnessFailure(
        "proof path already exists: \(platformDirectory.path); choose a new --run-id")
    }
    try fileManager.createDirectory(at: platformDirectory, withIntermediateDirectories: true)
    return platformDirectory
  }

  private func finishBoards(
    _ captured: [BoardArtifact], failures: [BoardCaptureFailure], requested: Int,
    platform: HarnessPlatform, directory platformDirectory: URL, command: String, runID: String,
    sourceRevision: String, runtime: String, fixtureSet: String
  ) throws -> SurfaceRun {
    try requireBoardCaptures(failures, requested: requested)

    try requireCleanSource()
    try requireRevision(sourceRevision)
    let manifest = BoardManifest(
      schemaVersion: 1,
      runID: runID,
      commit: sourceRevision,
      createdAt: ISO8601DateFormatter().string(from: Date()),
      command: command,
      runtime: runtime,
      fixtureSet: fixtureSet,
      boards: captured
    )
    let manifestURL = platformDirectory.appending(path: "manifest.json")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    let screenshots = captured.map { context.root.appending(path: $0.path) }
    return SurfaceRun(
      platform: platform,
      artifacts: screenshots + [manifestURL],
      message:
        "\(captured.count) boards captured in \(context.relativePath(for: platformDirectory))"
    )
  }

  private func withPostureTool(
    _ device: BoardDevice, _ operation: ([String: String]) throws -> Void
  ) throws {
    guard device.requiredDeviceTypeIdentifier == foldableDeviceTypeIdentifier else {
      return try operation([:])
    }
    try DuoPosture(context: context, runner: runner, fileManager: fileManager).withTool { tool in
      try operation([DuoPosture.toolEnvironment: tool.path])
    }
  }

  private func captureBoard(
    _ board: BoardCapture, textSize: BoardTextSize = .standard, session: SimulatorSession,
    mediaBaseURL: URL, environment: [String: String], directory: URL
  ) throws -> BoardArtifact {
    let name = textSize == .xxl ? "\(board.captureName)-xxl" : board.captureName
    let staging = directory.appending(path: ".\(name)")
    try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: staging) }
    let resultBundle = directory.appending(path: ".\(name).xcresult")
    let files = try runJourneyPreflightTest(
      identifier: board.testIdentifier,
      platform: .ios,
      session: session,
      mediaBaseURL: mediaBaseURL,
      environment: board.testEnvironment.reduce(
        into: environment.merging([
          "TEST_RUNNER_PUTIO_BOARD_ID": board.id,
          "TEST_RUNNER_PUTIO_BOARD_TEXT_AUDIT": textSize == .xxl ? "1" : "0",
        ]) { _, board in board }
      ) { environment, entry in environment["TEST_RUNNER_" + entry.key] = entry.value },
      resultBundle: resultBundle,
      attachmentNames: [board.id],
      dataAttachmentNames: [board.layoutAttachmentName],
      artifactDirectory: staging,
      defaultExecutionTimeAllowance: 90,
      maximumExecutionTimeAllowance: 120
    )
    guard files.count == 2 else {
      throw HarnessFailure("board \(name) exported \(files.count) attachments, expected 2")
    }
    let pixels = try requireBoardPixels(files[0], board: name)
    let layout = try JSONDecoder().decode(BoardLayout.self, from: Data(contentsOf: files[1]))
    try requireBoardScreenshot(
      pixelWidth: pixels.width, pixelHeight: pixels.height, matches: layout, board: name)
    try requireBoardOrientation(layout, held: board.orientation, board: name)
    let screenshot = directory.appending(path: "\(name).png")
    try fileManager.moveItem(at: files[0], to: screenshot)
    try? fileManager.removeItem(at: resultBundle)
    let artifact = try artifact(for: screenshot)
    return BoardArtifact(
      board: board.id,
      device: board.device,
      orientation: board.orientation,
      textSize: textSize,
      deviceType: session.deviceType.name,
      pointWidth: layout.width,
      pointHeight: layout.height,
      path: artifact.path,
      sha256: artifact.sha256
    )
  }

  private func overrideStoreStatusBar(session: SimulatorSession) throws {
    _ = try runner.checked(
      "xcrun",
      [
        "simctl", "status_bar", session.deviceIdentifier, "override", "--time", "9:41",
        "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
        "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "charged",
        "--batteryLevel", "100",
      ],
      context: "pin the store Simulator status bar")
  }

  private func withContentSize(
    _ category: String, session: SimulatorSession, operation: () throws -> Void
  ) throws {
    let device = session.deviceIdentifier
    let previous = try runner.checked(
      "xcrun", ["simctl", "ui", device, "content_size"], context: "read Simulator text size"
    ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let restore = { [runner] in
      _ = try runner.checked(
        "xcrun", ["simctl", "ui", device, "content_size", previous],
        context: "restore Simulator text size to \(previous)")
    }
    try lifecycle.register(beforeSimulatorTeardown: true) { try restore() }
    _ = try runner.checked(
      "xcrun", ["simctl", "ui", device, "content_size", category],
      context: "set Simulator text size to \(category)")
    let result = Result { try operation() }
    try restore()
    let restored = try runner.checked(
      "xcrun", ["simctl", "ui", device, "content_size"], context: "read Simulator text size"
    ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard restored == previous else {
      throw HarnessFailure("Simulator text size is \(restored) after the run, expected \(previous)")
    }
    try result.get()
  }

  public func defaultRunID() throws -> String {
    let commit = try runner.checked(
      "git",
      ["rev-parse", "--short", "HEAD"],
      currentDirectory: context.root,
      context: "read git commit"
    ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
    return "\(formatter.string(from: Date()))-\(commit)"
  }

  func pinProofSourceRevision() throws -> String {
    try requireCleanSource()
    return try currentRevision()
  }

  private func withSession<T>(
    platform: HarnessPlatform,
    runID: String,
    device: BoardDevice? = nil,
    alongside preparation: (() throws -> Void)? = nil,
    operation: (SimulatorSession) throws -> T
  ) throws -> T {
    let session =
      try preparation.map { try bootSession(platform: platform, runID: runID, alongside: $0) }
      ?? createSession(platform: platform, runID: runID, device: device)
    let result: Result<T, Error>
    do {
      result = .success(try operation(session))
    } catch {
      result = .failure(error)
    }
    do {
      try lifecycle.endSession { try session.cleanup() }
    } catch {
      switch result {
      case .success:
        throw error
      case .failure(let operationError):
        throw HarnessFailure("\(operationError)\ncleanup failed: \(error)")
      }
    }
    return try result.get()
  }

  private func runJourneyPreflights(
    _ preflights: [JourneyPreflight], sessions: [SimulatorSession], platform: HarnessPlatform,
    mediaBaseURL: URL, directory: URL
  ) -> [Result<[URL], Error>] {
    nonisolated(unsafe) let harness = self
    nonisolated(unsafe) let sessions = sessions
    nonisolated(unsafe) var outcomes = [Result<[URL], Error>?](
      repeating: nil, count: preflights.count)
    nonisolated(unsafe) var next = 0
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: min(sessions.count, preflights.count)) { worker in
      let session = sessions[worker]
      while let index = lock.withLock({ () -> Int? in
        guard next < preflights.count else { return nil }
        defer { next += 1 }
        return next
      }) {
        let preflight = preflights[index]
        let outcome = Result {
          try harness.resetAppState(platform: platform, session: session)
          return try harness.runJourneyPreflightTest(
            identifier: preflight.testIdentifier,
            platform: platform,
            session: session,
            mediaBaseURL: mediaBaseURL,
            resultBundle: directory.appending(path: ".\(preflight.name).xcresult"),
            attachmentNames: preflight.attachmentNames,
            artifactDirectory: directory,
            defaultExecutionTimeAllowance: preflight.timeAllowance,
            maximumExecutionTimeAllowance: preflight.timeAllowance
          )
        }
        lock.withLock { outcomes[index] = outcome }
      }
    }
    return outcomes.map { $0 ?? .failure(HarnessFailure("journey preflight never ran")) }
  }

  private func withSessions<T>(
    platform: HarnessPlatform, runID: String, count: Int,
    operation: ([SimulatorSession]) throws -> T
  ) throws -> T {
    var sessions: [SimulatorSession] = []
    let result: Result<T, Error>
    do {
      for _ in 0..<count {
        sessions.append(try createSession(platform: platform, runID: runID))
      }
      result = .success(try operation(sessions))
    } catch {
      result = .failure(error)
    }
    do {
      try lifecycle.endSession {
        var failures: [String] = []
        for session in sessions {
          do { try session.cleanup() } catch { failures.append(String(describing: error)) }
        }
        guard failures.isEmpty else { throw HarnessFailure(failures.joined(separator: "\n")) }
      }
    } catch {
      switch result {
      case .success:
        throw error
      case .failure(let operationError):
        throw HarnessFailure("\(operationError)\ncleanup failed: \(error)")
      }
    }
    return try result.get()
  }

  private func bootSession(
    platform: HarnessPlatform, runID: String, alongside preparation: () throws -> Void
  ) throws -> SimulatorSession {
    nonisolated(unsafe) let harness = self
    nonisolated(unsafe) var booted: Result<SimulatorSession, Error>?
    let booting = DispatchGroup()
    DispatchQueue.global().async(group: booting) {
      booted = Result {
        try harness.createSession(platform: platform, runID: runID)
      }
    }
    let prepared = Result { try preparation() }
    booting.wait()
    switch (prepared, booted ?? .failure(HarnessFailure("Simulator boot did not finish"))) {
    case (.success, .success(let booted)):
      return booted
    case (.success, .failure(let bootError)):
      throw bootError
    case (.failure(let preparationError), .failure(let bootError)):
      throw HarnessFailure("\(preparationError)\nSimulator boot also failed: \(bootError)")
    case (.failure(let preparationError), .success(let booted)):
      do {
        try lifecycle.endSession { try booted.cleanup() }
      } catch {
        throw HarnessFailure("\(preparationError)\ncleanup failed: \(error)")
      }
      throw preparationError
    }
  }

  func requireGeneratedWorkspace() throws {
    let workspace = context.root.appending(path: "Putio.xcworkspace")
    guard fileManager.fileExists(atPath: workspace.path) else {
      throw HarnessFailure("Putio.xcworkspace is missing; run mise run generate")
    }
  }

  func requireCleanSource() throws {
    let output = try runner.checked(
      "git",
      ["status", "--porcelain=v1", "--untracked-files=all"],
      currentDirectory: context.root,
      context: "inspect proof source state"
    ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard output.isEmpty else {
      let changedPaths = output.split(separator: "\n").prefix(20).joined(separator: "\n")
      throw HarnessFailure(
        "proof requires a clean Git worktree so its manifest can identify the exact source commit\n\(changedPaths)"
      )
    }
  }

  private func currentRevision() throws -> String {
    try runner.checked(
      "git",
      ["rev-parse", "HEAD"],
      currentDirectory: context.root,
      context: "read proof source revision"
    ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func requireRevision(_ expected: String) throws {
    let actual = try currentRevision()
    try requireMatchingProofRevision(expected: expected, actual: actual)
  }

  func regenerateWorkspace() throws {
    _ = try runner.checked(
      "./scripts/generate.sh",
      currentDirectory: context.root,
      context: "regenerate workspace for proof provenance"
    )
  }

  private func appURL(for platform: HarnessPlatform) -> URL {
    let config = platform.configuration
    return context.derivedData
      .appending(path: "Build/Products")
      .appending(path: config.productDirectory)
      .appending(path: config.appName)
  }

  private func createSession(
    platform: HarnessPlatform, runID: String, device: BoardDevice? = nil
  ) throws -> SimulatorSession {
    let runtimes = try availableRuntimes()
    let config = platform.configuration
    let sdkVersion = try runner.checked(
      "xcodebuild",
      ["-version", "-sdk", config.sdk, "ProductVersion"],
      context: "read \(config.sdk) version"
    ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      let (runtime, deviceType) = selectSimulator(
        from: runtimes, platform: config.runtimePlatform,
        family: device?.deviceFamily ?? config.deviceFamily, sdkVersion: sdkVersion,
        preferredDeviceType: device?.deviceType,
        requiredDeviceType: device?.requiredDeviceTypeIdentifier)
    else {
      if let device, let required = device.requiredDeviceTypeIdentifier {
        throw HarnessFailure(
          "no \(config.runtimePlatform) \(sdkVersion) Simulator runtime offers \(required) for \(device.rawValue) boards; install it from Xcode > Settings > Components"
        )
      }
      throw HarnessFailure(
        "\(config.runtimePlatform) \(sdkVersion) Simulator runtime is missing; run xcodebuild -downloadPlatform \(config.runtimePlatform)"
      )
    }

    // The nonce keeps concurrent runs with the same run ID apart; the
    // ownership check below makes the pre-claim name fallback safe.
    let suffix = "\(runID)-\(String(UUID().uuidString.prefix(8)).lowercased())"
    let deviceName = "putio-harness-\(platform.rawValue)-\(suffix)"

    do {
      try requireNoSimulator(named: deviceName)
      let ownedDevice = OwnedSimulator(name: deviceName)
      try lifecycle.register {
        try ownedDevice.cleanup(runner: runner)
      }
      let deviceIdentifier =
        try simulatorTemplate(
          platform: platform, runtime: runtime, deviceType: deviceType, cloneAs: deviceName)
        ?? createDevice(
          name: deviceName, type: deviceType.identifier, runtime: runtime.identifier)
      ownedDevice.claim(deviceIdentifier)
      var companionIdentifier: String?
      if platform == .watchos {
        guard
          let (phoneRuntime, phoneType) = selectSimulator(
            from: runtimes, platform: "iOS", family: "iPhone", sdkVersion: runtime.version)
        else {
          throw HarnessFailure(
            "watchOS \(runtime.version) requires a matching iOS Simulator runtime and iPhone device type"
          )
        }
        let phoneName = "putio-harness-watch-companion-\(suffix)"
        try requireNoSimulator(named: phoneName)
        let ownedPhone = OwnedSimulator(name: phoneName)
        try lifecycle.register {
          try ownedPhone.cleanup(runner: runner)
        }
        let phoneIdentifier = try createDevice(
          name: phoneName,
          type: phoneType.identifier,
          runtime: phoneRuntime.identifier
        )
        ownedPhone.claim(phoneIdentifier)
        companionIdentifier = phoneIdentifier
        let pairIdentifier = try runner.checked(
          "xcrun",
          ["simctl", "pair", deviceIdentifier, phoneIdentifier],
          context: "pair watchOS simulator with iPhone companion"
        ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let activation = try runner.run(
          "xcrun",
          ["simctl", "pair_activate", pairIdentifier]
        )
        guard activation.status == 0 || activation.combinedOutput.contains("already active") else {
          throw HarnessFailure(
            "activate watchOS simulator pair failed\n\(activation.combinedOutput)")
        }
        try boot(phoneIdentifier, label: "iPhone companion")
      }
      try boot(deviceIdentifier, label: platform.rawValue)
      if platform == .ios {
        try unloadUnusedJobs(deviceIdentifier, runtime: runtime)
      }
      if device == .duoOpen {
        try DuoPosture(context: context, runner: runner, fileManager: fileManager)
          .open(simulator: deviceIdentifier)
      }
      if platform == .watchos {
        _ = try runner.checked(
          "xcrun",
          ["simctl", "io", deviceIdentifier, "screenConfig", "power", "on"],
          context: "wake watchOS Simulator display"
        )
      }
      return SimulatorSession(
        deviceIdentifier: deviceIdentifier,
        deviceName: deviceName,
        runtime: runtime,
        deviceType: deviceType,
        companionIdentifier: companionIdentifier,
        runner: runner
      )
    } catch {
      do {
        try lifecycle.cleanup()
        lifecycle.release()
      } catch let cleanupError {
        lifecycle.release()
        throw HarnessFailure("\(error)\ncleanup failed: \(cleanupError)")
      }
      throw error
    }
  }

  private func availableRuntimes() throws -> [RuntimeRecord] {
    let output = try runner.checked(
      "xcrun",
      ["simctl", "list", "-j", "runtimes"],
      context: "list Simulator runtimes"
    )
    return try JSONDecoder().decode(RuntimeList.self, from: Data(output.stdout.utf8)).runtimes
  }

  private func requireNoSimulator(named name: String) throws {
    let devices = try listSimulatorDevices(
      runner: runner, context: "check Simulator name ownership")
    let owners = devices.values.flatMap { $0 }.filter { $0.name == name }
    guard owners.isEmpty else {
      throw HarnessFailure(
        "Simulator \(name) already exists (\(owners.map(\.udid).joined(separator: ", "))); a previous run left it behind. Delete it with xcrun simctl delete <udid>, then retry"
      )
    }
  }

  /// Clones of an iOS device that has already booted once skip first-boot data
  /// migration, which takes one to several minutes and keeps every core busy.
  /// Local runs use templates unless `PUTIO_SIMULATOR_TEMPLATES` is off; CI uses
  /// none unless it is on. A template is named after the runtime build, Xcode
  /// build, and CoreSimulator version it was made with; one made with any other
  /// is deleted, and a missing one is created here and kept.
  /// One lock serializes find-or-create across runs, so a pending device seen
  /// under it belongs to a run that was killed.
  func simulatorTemplate(
    platform: HarnessPlatform,
    runtime: RuntimeRecord,
    deviceType: DeviceTypeRecord,
    cloneAs cloneName: String? = nil,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    toolchain: SimulatorToolchain? = nil,
    lock: URL = simulatorTemplateLock
  ) throws -> String? {
    let onCI = environmentFlag(environment["CI"]) ?? false
    let enabled = environmentFlag(environment["PUTIO_SIMULATOR_TEMPLATES"]) ?? !onCI
    guard platform == .ios, enabled else { return nil }
    guard let runtimeBuild = runtime.buildversion,
      let toolchain = toolchain ?? simulatorToolchain()
    else {
      FileHandle.standardError.write(
        Data(
          "putio-harness: Simulator runtime, Xcode, or CoreSimulator build is unknown; using a fresh device\n"
            .utf8))
      return nil
    }
    let name = simulatorTemplateName(
      runtime: runtime.identifier, runtimeBuild: runtimeBuild,
      deviceType: deviceType.identifier, toolchain: toolchain)
    let pendingPrefix = "putio-pending-\(name)-"
    return try withExclusiveLock(at: lock) {
      let template = try { () throws -> String? in
        let listed = try listSimulatorDevices(runner: runner, context: "list Simulator templates")
        let leftover = listed.values.flatMap { $0 }.filter {
          $0.name.hasPrefix("putio-pending-putio-template-")
        }
        let outdated = listed.flatMap { listedRuntime, devices in
          devices.filter {
            $0.state != "Booted"
              && isStaleSimulatorTemplate(
                name: $0.name, listedUnder: listedRuntime, isAvailable: $0.isAvailable,
                runtime: runtime.identifier, runtimeBuild: runtimeBuild, toolchain: toolchain)
          }
        }
        let doomed = Set((leftover + outdated).map(\.udid))
        if !doomed.isEmpty { try? cleanupSimulatorIdentifiers(doomed.sorted(), runner: runner) }
        let templates = (listed[runtime.identifier] ?? []).filter {
          $0.name == name && !doomed.contains($0.udid)
        }
        if let template = templates.first(where: \.isUsableTemplate) { return template.udid }
        guard templates.isEmpty else {
          FileHandle.standardError.write(
            Data(
              "putio-harness: Simulator template \(name) is booted or unavailable; using a fresh device\n"
                .utf8))
          return nil
        }
        // The device takes the template's name only after its first boot, so no
        // run clones a half-made one; a failed or interrupted one is deleted.
        let pending = "\(pendingPrefix)\(String(UUID().uuidString.prefix(8)).lowercased())"
        try lifecycle.register { [runner] in
          try cleanupSimulators(named: [pending], runner: runner)
        }
        let identifier = try createDevice(
          name: pending, type: deviceType.identifier, runtime: runtime.identifier)
        do {
          try boot(identifier, label: "\(platform.rawValue) template")
          _ = try runner.checked(
            "xcrun", ["simctl", "shutdown", identifier],
            context: "shut down \(platform.rawValue) Simulator template")
          _ = try runner.checked(
            "xcrun", ["simctl", "rename", identifier, name],
            context: "name \(platform.rawValue) Simulator template")
        } catch {
          try? cleanupSimulatorIdentifiers([identifier], runner: runner)
          throw error
        }
        return identifier
      }()
      guard let template, let cloneName else { return template }
      return try cloneDevice(template, name: cloneName)
    }
  }

  private func simulatorToolchain() -> SimulatorToolchain? {
    guard
      let output = try? runner.run("xcodebuild", ["-version"]), output.status == 0,
      let xcodeBuild = xcodeBuildVersion(fromVersionOutput: output.stdout),
      let info = NSDictionary(contentsOf: coreSimulatorInfoPlist),
      let coreSimulatorVersion = info["CFBundleVersion"] as? String
    else { return nil }
    return SimulatorToolchain(xcodeBuild: xcodeBuild, coreSimulatorVersion: coreSimulatorVersion)
  }

  private func cloneDevice(_ template: String, name: String) throws -> String {
    try runner.checked(
      "xcrun", ["simctl", "clone", template, name], context: "clone Simulator template"
    ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A freshly booted iOS Simulator spends its first minutes on about 170
  /// jobs, which keeps a 3-core CI runner saturated through the first test run.
  /// Unloading the ones the apps never use roughly halves that work. One
  /// `bootout` with every plist path is a single spawn; jobs that aren't
  /// loaded only fail their own path, so the result is ignored.
  func unloadUnusedJobs(_ identifier: String, runtime: RuntimeRecord) throws {
    let root =
      try runtime.runtimeRoot
      ?? runner.checked(
        "xcrun", ["simctl", "getenv", identifier, "SIMULATOR_ROOT"],
        context: "read iOS Simulator runtime root"
      ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let plists = unusedSimulatorJobs.compactMap { label in
      ["System/Library/LaunchDaemons", "System/Library/LaunchAgents"]
        .map { "\(root)/\($0)/\(label).plist" }
        .first { fileManager.fileExists(atPath: $0) }
    }
    guard !plists.isEmpty else { return }
    _ = try runner.timed(
      "xcrun", ["simctl", "spawn", identifier, "launchctl", "bootout", "system"] + plists,
      context: "unload unused iOS Simulator jobs")
  }

  private func createDevice(name: String, type: String, runtime: String) throws -> String {
    try runner.checked(
      "xcrun",
      ["simctl", "create", name, type, runtime],
      context: "create Simulator device \(name)"
    ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func boot(_ identifier: String, label: String) throws {
    try pinLocale(ofSimulator: identifier)
    try pinFullScreenApps(ofSimulator: identifier)
    _ = try runner.checked(
      "xcrun", ["simctl", "boot", identifier], context: "boot \(label) Simulator")
    let started = ContinuousClock.now
    let status = try runner.checked(
      "xcrun",
      ["simctl", "bootstatus", identifier, "-b", "-d"],
      context: "wait for \(label) Simulator"
    )
    // First boots on CI range from under a minute to several; the progress
    // lines name the phase a slow one waited on.
    if ContinuousClock.now - started >= .seconds(180) {
      FileHandle.standardError.write(
        Data(
          "putio-harness: \(label) Simulator boot progress\n\(bootProgressSummary(status.combinedOutput))\n"
            .utf8))
    }
  }

  private func pinLocale(ofSimulator identifier: String) throws {
    let device = fileManager.homeDirectoryForCurrentUser
      .appending(path: "Library/Developer/CoreSimulator/Devices")
      .appending(path: identifier)
    guard fileManager.fileExists(atPath: device.path) else { return }
    let preferences = device.appending(path: "data/Library/Preferences")
    try fileManager.createDirectory(at: preferences, withIntermediateDirectories: true)
    let file = preferences.appending(path: ".GlobalPreferences.plist")
    var values =
      (try? PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil))
      as? [String: Any] ?? [:]
    values["AppleLocale"] = simulatorLocale
    values["AppleLanguages"] = simulatorLanguages
    try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
      .write(to: file, options: .atomic)
  }

  private func pinFullScreenApps(ofSimulator identifier: String) throws {
    let preferences = fileManager.homeDirectoryForCurrentUser
      .appending(path: "Library/Developer/CoreSimulator/Devices")
      .appending(path: identifier)
      .appending(path: "data/Library/Preferences")
    guard fileManager.fileExists(atPath: preferences.path) else { return }
    let file = preferences.appending(path: "com.apple.springboard.plist")
    var values =
      (try? PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil))
      as? [String: Any] ?? [:]
    values.merge(fullScreenAppsSpringBoardDefaults) { _, pinned in pinned }
    try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
      .write(to: file, options: .atomic)
  }

  private func install(platform: HarnessPlatform, session: SimulatorSession) throws {
    if platform == .watchos {
      guard let companionIdentifier = session.companionIdentifier else {
        throw HarnessFailure("watchOS session has no paired iPhone companion")
      }
      let companionApp = appURL(for: .ios)
      try requireNonemptyDirectory(companionApp, context: "built iOS companion app")
      _ = try runner.checked(
        "xcrun",
        ["simctl", "install", companionIdentifier, companionApp.path],
        context: "install iOS companion app"
      )
    }
    let app = appURL(for: platform)
    try requireNonemptyDirectory(app, context: "built app")
    _ = try runner.checked(
      "xcrun",
      ["simctl", "install", session.deviceIdentifier, app.path],
      context: "install \(platform.rawValue) app"
    )
  }

  private func launchAndWait(
    platform: HarnessPlatform,
    session: SimulatorSession,
    screenshot: URL,
    logsDirectory: URL,
    scenario: String = "signed-out"
  ) throws -> Int {
    let baseline = logsDirectory.appending(path: ".baseline.png")
    _ = try runner.checked(
      "xcrun",
      ["simctl", "io", session.deviceIdentifier, "screenshot", baseline.path],
      context: "capture pre-launch screen"
    )
    defer { try? fileManager.removeItem(at: baseline) }

    let stdout = logsDirectory.appending(path: "app.stdout.log")
    let stderr = logsDirectory.appending(path: "app.stderr.log")
    let config = platform.configuration
    let output = try runner.checked(
      "xcrun",
      [
        "simctl", "launch",
        "--terminate-running-process",
        "--stdout=\(stdout.path)",
        "--stderr=\(stderr.path)",
        session.deviceIdentifier,
        config.bundleIdentifier,
        "--putio-harness-scenario", scenario,
      ],
      context: "launch \(platform.rawValue) app"
    )
    guard
      let pidText = output.stdout.split(separator: ":").last?.trimmingCharacters(
        in: .whitespacesAndNewlines),
      let pid = Int(pidText)
    else {
      throw HarnessFailure("launch \(platform.rawValue) returned no process id: \(output.stdout)")
    }

    let baselinePixels = try decodedPixels(at: baseline)
    // A just-booted CI Simulator can take well over 12 seconds to draw the first frame.
    let timeout: TimeInterval = 30
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      guard processIsRunning(pid) else {
        throw HarnessFailure("\(config.bundleIdentifier) exited before its first rendered frame")
      }
      let capture = try runner.run(
        "xcrun",
        ["simctl", "io", session.deviceIdentifier, "screenshot", screenshot.path]
      )
      if capture.status == 0,
        let currentPixels = try? decodedPixels(at: screenshot),
        currentPixels.data != baselinePixels.data,
        currentPixels.visibleContentPixelCount >= currentPixels.minimumContentPixelCount
      {
        return pid
      }
      Thread.sleep(forTimeInterval: 0.25)
    } while Date() < deadline

    throw HarnessFailure(
      "\(config.bundleIdentifier) stayed running but its screen did not change within \(Int(timeout)) seconds"
    )
  }

  private func processIsRunning(_ pid: Int) -> Bool {
    Darwin.kill(pid_t(pid), 0) == 0 || errno == EPERM
  }

  private func waitForLiveness(pid: Int, seconds: TimeInterval, bundleIdentifier: String) throws {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
      guard processIsRunning(pid) else {
        throw HarnessFailure("\(bundleIdentifier) exited during proof capture")
      }
      Thread.sleep(forTimeInterval: min(0.25, max(0, deadline.timeIntervalSinceNow)))
    } while Date() < deadline
  }

  private func performExercise(
    platform: HarnessPlatform,
    session: SimulatorSession,
    pid: Int,
    baseline: URL,
    screenshot: URL,
    logsDirectory: URL
  ) throws -> Int {
    guard processIsRunning(pid) else {
      throw HarnessFailure(
        "\(platform.configuration.bundleIdentifier) exited before harness exercise")
    }
    if platform == .tvos {
      _ = try runner.checked(
        "xcrun",
        [
          "simctl", "terminate", session.deviceIdentifier,
          platform.configuration.bundleIdentifier,
        ],
        context: "terminate tvOS app before harness exercise"
      )
      let deadline = Date().addingTimeInterval(4)
      while processIsRunning(pid), Date() < deadline {
        Thread.sleep(forTimeInterval: 0.1)
      }
      guard !processIsRunning(pid) else {
        throw HarnessFailure(
          "\(platform.configuration.bundleIdentifier) did not terminate before harness exercise")
      }
    }
    let exercisedPID = try launchAndWait(
      platform: platform,
      session: session,
      screenshot: screenshot,
      logsDirectory: logsDirectory,
      scenario: "exercised"
    )
    try waitForExerciseSignal(
      platform: platform,
      session: session,
      pid: exercisedPID,
      bundleIdentifier: platform.configuration.bundleIdentifier
    )
    if platform == .tvos {
      try waitForLiveness(
        pid: exercisedPID,
        seconds: 2,
        bundleIdentifier: platform.configuration.bundleIdentifier
      )
    }
    try waitForChangedFrame(
      platform: platform,
      session: session,
      pid: exercisedPID,
      baseline: baseline,
      screenshot: screenshot,
      action: "harness exercise"
    )
    return exercisedPID
  }

  private func waitForExerciseSignal(
    platform: HarnessPlatform,
    session: SimulatorSession,
    pid: Int,
    bundleIdentifier: String
  ) throws {
    let container = try runner.checked(
      "xcrun",
      ["simctl", "get_app_container", session.deviceIdentifier, bundleIdentifier, "data"],
      context: "locate \(platform.rawValue) harness data container"
    ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let marker = URL(fileURLWithPath: container)
      .appending(path: "tmp/putio-harness-exercise-complete")
    let deadline = Date().addingTimeInterval(12)
    repeat {
      guard processIsRunning(pid) else {
        throw HarnessFailure("\(bundleIdentifier) exited before signaling harness exercise")
      }
      if fileManager.fileExists(atPath: marker.path) { return }
      Thread.sleep(forTimeInterval: 0.1)
    } while Date() < deadline
    throw HarnessFailure("\(bundleIdentifier) did not signal harness exercise within 12 seconds")
  }

  private func waitForChangedFrame(
    platform: HarnessPlatform,
    session: SimulatorSession,
    pid: Int,
    baseline: URL,
    screenshot: URL,
    action: String
  ) throws {
    let baselinePixels = try decodedPixels(at: baseline)
    let deadline = Date().addingTimeInterval(12)
    repeat {
      guard processIsRunning(pid) else {
        throw HarnessFailure(
          "\(platform.configuration.bundleIdentifier) exited during \(action)")
      }
      let capture = try runner.run(
        "xcrun", ["simctl", "io", session.deviceIdentifier, "screenshot", screenshot.path])
      if capture.status == 0,
        let currentPixels = try? decodedPixels(at: screenshot),
        currentPixels.data != baselinePixels.data,
        currentPixels.visibleContentPixelCount >= currentPixels.minimumContentPixelCount
      {
        return
      }
      Thread.sleep(forTimeInterval: 0.25)
    } while Date() < deadline
    throw HarnessFailure("\(action) did not produce a visible frame change within 12 seconds")
  }

  private func startRecording(session: SimulatorSession, output: URL) throws -> RunningProcess {
    let process = try runner.start(
      "xcrun",
      [
        "simctl", "io", session.deviceIdentifier, "recordVideo", "--codec=h264", "--force",
        output.path,
      ]
    )
    // Cold recordVideo starts have exceeded 60 seconds on hosted Xcode 27 runners.
    let deadline = Date().addingTimeInterval(180)
    while Date() < deadline {
      if fileManager.fileExists(atPath: output.path) { return process }
      guard process.isRunning else {
        throw HarnessFailure(
          "recording exited before it started\n\(process.wait().combinedOutput)")
      }
      Thread.sleep(forTimeInterval: 0.1)
    }
    let result = process.interruptAndWait()
    throw HarnessFailure("recording did not start within 180 seconds\n\(result.combinedOutput)")
  }

  private func journeyFailureDetails(resultBundle: URL) -> String {
    guard fileManager.fileExists(atPath: resultBundle.path),
      let output = try? runner.run(
        "xcrun",
        [
          "xcresulttool", "get", "test-results", "tests",
          "--path", resultBundle.path,
          "--compact",
        ]
      ), output.status == 0
    else {
      return "journey failure details unavailable"
    }
    return output.stdout.split(separator: "\n", omittingEmptySubsequences: false)
      .suffix(80)
      .joined(separator: "\n")
  }

  private func trimJourneyRecording(
    source: URL,
    output: URL,
    root: DecodedPixels,
    nested: DecodedPixels,
    back: DecodedPixels
  ) throws {
    let references = (
      root: journeyFingerprint(from: root),
      nested: journeyFingerprint(from: nested),
      back: journeyFingerprint(from: back)
    )
    try performJourneyRecordingTrim(
      source: source,
      output: output,
      root: references.root,
      nested: references.nested,
      back: references.back,
      readFrames: { try self.journeyVideoFrames(at: $0) },
      convert: { source, output, window in
        _ = try self.runner.checked(
          "xcrun",
          [
            "avconvert",
            "--source", source.path,
            "--output", output.path,
            "--preset", "PresetHighestQuality",
            "--start", String(window.start),
            "--duration", String(window.duration),
            "--replace",
          ],
          context: "trim browser journey recording"
        )
      },
      readDuration: { try self.mediaDuration(of: $0) }
    )
  }

  private func journeyVideoFrames(at url: URL) throws -> [JourneyVideoFrame] {
    let asset = AVURLAsset(url: url)
    guard let track = try loadVideoTracks(from: asset).first else {
      throw HarnessFailure("browser journey recording has no video track")
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ]
    )
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else {
      throw HarnessFailure("browser journey video track cannot be decoded")
    }
    reader.add(output)
    guard reader.startReading() else {
      throw HarnessFailure("browser journey video reader could not start")
    }

    var frames: [JourneyVideoFrame] = []
    while let sample = output.copyNextSampleBuffer() {
      guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
      let presentationTime = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
      let sampleDuration = CMTimeGetSeconds(CMSampleBufferGetDuration(sample))
      guard presentationTime.isFinite else { continue }
      let duration = sampleDuration.isFinite && sampleDuration > 0 ? sampleDuration : 1.0 / 60.0
      frames.append(
        JourneyVideoFrame(
          presentationTime: presentationTime,
          duration: duration,
          fingerprint: try journeyFingerprint(from: pixelBuffer)
        )
      )
    }
    guard reader.status == .completed else {
      throw HarnessFailure(
        "browser journey video decode failed: \(reader.error?.localizedDescription ?? "unknown error")"
      )
    }
    return frames
  }

  private func loadVideoTracks(from asset: AVURLAsset) throws -> [AVAssetTrack] {
    let semaphore = DispatchSemaphore(value: 0)
    let lock = NSLock()
    nonisolated(unsafe) var result: Result<[AVAssetTrack], Error>?
    Task {
      let loaded: Result<[AVAssetTrack], Error>
      do {
        loaded = .success(try await asset.loadTracks(withMediaType: .video))
      } catch {
        loaded = .failure(error)
      }
      lock.withLock { result = loaded }
      semaphore.signal()
    }
    semaphore.wait()
    guard let loaded = lock.withLock({ result }) else {
      throw HarnessFailure("browser journey video tracks are missing")
    }
    return try loaded.get()
  }

  private func journeyFingerprint(from pixels: DecodedPixels) -> JourneyFrameFingerprint {
    journeyFingerprint(width: pixels.width, height: pixels.height) { x, y, channel in
      pixels.data[(y * pixels.width + x) * 4 + channel]
    }
  }

  private func journeyFingerprint(from pixelBuffer: CVPixelBuffer) throws
    -> JourneyFrameFingerprint
  {
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
      throw HarnessFailure("browser journey video frame has no pixel data")
    }
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    let bytes = baseAddress.assumingMemoryBound(to: UInt8.self)
    return journeyFingerprint(width: width, height: height) { x, y, channel in
      let bgraChannel = channel == 0 ? 2 : channel == 2 ? 0 : channel
      return bytes[y * bytesPerRow + x * 4 + bgraChannel]
    }
  }

  private func journeyFingerprint(
    width: Int,
    height: Int,
    channel: (Int, Int, Int) -> UInt8
  ) -> JourneyFrameFingerprint {
    let columns = 64
    let rows = 128
    let minimumY = height / 10
    let sampledHeight = height * 8 / 10
    var samples: [UInt8] = []
    samples.reserveCapacity(columns * rows * 3)
    for row in 0..<rows {
      let y = minimumY + (row * sampledHeight + sampledHeight / 2) / rows
      for column in 0..<columns {
        let x = (column * width + width / 2) / columns
        for colorChannel in 0..<3 {
          samples.append(channel(min(x, width - 1), min(y, height - 1), colorChannel))
        }
      }
    }
    return JourneyFrameFingerprint(samples: samples)
  }

  private func mediaDuration(of url: URL) throws -> TimeInterval {
    let semaphore = DispatchSemaphore(value: 0)
    let lock = NSLock()
    nonisolated(unsafe) var result: Result<CMTime, Error>?
    Task {
      let loaded: Result<CMTime, Error>
      do {
        loaded = .success(try await AVURLAsset(url: url).load(.duration))
      } catch {
        loaded = .failure(error)
      }
      lock.withLock { result = loaded }
      semaphore.signal()
    }
    semaphore.wait()
    let loaded = lock.withLock { result }
    guard let loaded else { throw HarnessFailure("media duration missing") }
    let duration = try loaded.get()
    return CMTimeGetSeconds(duration)
  }

  private func failureDiagnostics(in directory: URL) -> String {
    ["app.stdout.log", "app.stderr.log"].compactMap { name in
      let url = directory.appending(path: name)
      guard let data = try? Data(contentsOf: url), !data.isEmpty,
        let contents = String(data: data, encoding: .utf8)
      else { return nil }
      let lines = contents.split(separator: "\n", omittingEmptySubsequences: false).suffix(40)
      return "\(name):\n\(lines.joined(separator: "\n"))"
    }.joined(separator: "\n")
  }

  // The tvOS signed-out launch shows a seeded device code; the
  // live-device-sign-in journey is the one that reaches put.io.
  private func fixtureSet(
    command: SurfaceCommand, scenario: CaptureScenario, platform: HarnessPlatform
  ) -> String {
    let seededCode = platform == .tvos
    if command == .proof {
      return seededCode
        ? "seeded-device-code-to-exercised-v1" : "signed-out-to-exercised-placeholder-v1"
    }
    switch scenario {
    case .gallery: return "component-gallery-v1"
    case .signedIn: return "seeded-session-v1"
    case .signedOut: return seededCode ? "seeded-device-code-v1" : "signed-out-placeholder-v1"
    }
  }

  private func writeManifest(
    platform: HarnessPlatform,
    command: String,
    runID: String,
    commit: String,
    session: SimulatorSession,
    artifactURLs: [URL],
    directory: URL,
    fixtureSet: String
  ) throws -> URL {
    let artifacts = try artifactURLs.map { try artifact(for: $0) }
    let manifest = ProofManifest(
      runID: runID,
      commit: commit,
      createdAt: ISO8601DateFormatter().string(from: Date()),
      command: command,
      platform: platform,
      scheme: platform.configuration.scheme,
      bundleIdentifier: platform.configuration.bundleIdentifier,
      runtime: session.runtime.name,
      deviceType: session.deviceType.name,
      simulatorName: session.deviceName,
      fixtureSet: fixtureSet,
      artifacts: artifacts
    )
    return try writeManifest(manifest, directory: directory)
  }

  func writeManifest(_ manifest: ProofManifest, directory: URL) throws -> URL {
    let manifestURL = directory.appending(path: "manifest.json")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    return manifestURL
  }

  func artifact(for url: URL) throws -> ProofArtifact {
    let attributes = try fileManager.attributesOfItem(atPath: url.path)
    let bytes = (attributes[.size] as? NSNumber)?.intValue ?? 0
    let digest =
      try runner.checked(
        "shasum",
        ["-a", "256", url.path],
        context: "hash \(url.lastPathComponent)"
      ).stdout.split(separator: " ").first.map(String.init) ?? ""
    let relative = url.path.replacingOccurrences(of: context.root.path + "/", with: "")
    let kind =
      switch url.pathExtension.lowercased() {
      case "png": "screenshot"
      case "mp4": "recording"
      case "json": "test-summary"
      default: "artifact"
      }
    return ProofArtifact(kind: kind, path: relative, bytes: bytes, sha256: digest)
  }

  func requireNonemptyFile(_ url: URL, context: String) throws {
    let attributes = try fileManager.attributesOfItem(atPath: url.path)
    guard let size = (attributes[.size] as? NSNumber)?.intValue, size > 0 else {
      throw HarnessFailure("\(context) is empty at \(url.path)")
    }
  }

  func requireNonemptyDirectory(_ url: URL, context: String) throws {
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue
    else {
      throw HarnessFailure("\(context) is missing at \(url.path); run the matching build command")
    }
  }

  func decodedPixels(at url: URL, wholeFrame: Bool = false) throws -> DecodedPixels {
    let encoded = try Data(contentsOf: url)
    guard
      let source = CGImageSourceCreateWithData(encoded as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
      throw HarnessFailure("could not decode screenshot pixels at \(url.path)")
    }
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    var rendered = false
    bytes.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress,
          width: image.width,
          height: image.height,
          bitsPerComponent: 8,
          bytesPerRow: image.width * 4,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue
        )
      else { return }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      rendered = true
    }
    guard rendered else {
      throw HarnessFailure("could not rasterize screenshot pixels at \(url.path)")
    }
    let minimumX = wholeFrame ? 0 : image.width / 10
    let maximumX = wholeFrame ? image.width : image.width * 9 / 10
    let minimumY = wholeFrame ? 0 : image.height / 5
    let maximumY = wholeFrame ? image.height : image.height * 4 / 5
    var visibleContentPixelCount = 0
    for y in minimumY..<maximumY {
      for x in minimumX..<maximumX {
        let index = (y * image.width + x) * 4
        if max(bytes[index], bytes[index + 1], bytes[index + 2]) >= 48 {
          visibleContentPixelCount += 1
        }
      }
    }
    let contentArea = (maximumX - minimumX) * (maximumY - minimumY)
    return DecodedPixels(
      width: image.width,
      height: image.height,
      data: Data(bytes),
      visibleContentPixelCount: visibleContentPixelCount,
      minimumContentPixelCount: max(128, contentArea / 1_000)
    )
  }

  func requireMeaningfulScreenshot(_ url: URL, context: String, wholeFrame: Bool = false) throws
    -> DecodedPixels
  {
    try requireNonemptyFile(url, context: context)
    let pixels = try decodedPixels(at: url, wholeFrame: wholeFrame)
    guard pixels.visibleContentPixelCount >= pixels.minimumContentPixelCount else {
      throw HarnessFailure("\(context) has no meaningful visible content at \(url.path)")
    }
    return pixels
  }

  func requireBoardPixels(_ url: URL, board: String) throws -> DecodedPixels {
    try requireMeaningfulScreenshot(url, context: "board \(board)", wholeFrame: true)
  }
}

struct BoardCaptureFailure {
  let boards: [String]
  let error: Error
}

func requireBoardCaptures(_ failures: [BoardCaptureFailure], requested: Int) throws {
  guard !failures.isEmpty else { return }
  let boards = failures.flatMap(\.boards)
  throw HarnessFailure(
    "\(boards.count) of \(requested) boards produced no capture: "
      + boards.joined(separator: ", ") + "\n\n"
      + failures.map { "[\($0.boards.joined(separator: ", "))] \($0.error)" }
      .joined(separator: "\n\n"))
}

func requireBoardScreenshot(
  pixelWidth: Int, pixelHeight: Int, matches layout: BoardLayout, board: String
) throws {
  let expectedWidth = Int((layout.width * layout.scale).rounded())
  let expectedHeight = Int((layout.height * layout.scale).rounded())
  guard layout.width > 0, layout.height > 0, layout.scale > 0,
    abs(pixelWidth - expectedWidth) <= 1, abs(pixelHeight - expectedHeight) <= 1
  else {
    throw HarnessFailure(
      "board \(board) capture is \(pixelWidth)x\(pixelHeight) px, but the app window measured "
        + "\(layout.width)x\(layout.height) pt at \(layout.scale)x")
  }
}

func requireBoardOrientation(
  _ layout: BoardLayout, held orientation: BoardOrientation?, board: String
) throws {
  guard let orientation else { return }
  guard (layout.height > layout.width) == (orientation == .portrait) else {
    throw HarnessFailure(
      "board \(board) was held \(orientation.rawValue), but the app window measured "
        + "\(layout.width)x\(layout.height) pt: its test sets its own orientation")
  }
}

let fullScreenAppsSpringBoardDefaults: [String: Bool] = [
  "SBMedusaMultitaskingEnabled": false,
  "SBChamoisWindowingEnabled": false,
]

let simulatorLocale = "en_US"
let simulatorLanguages = ["en"]

struct DecodedPixels {
  let width: Int
  let height: Int
  let data: Data
  let visibleContentPixelCount: Int
  let minimumContentPixelCount: Int

  func differsMeaningfully(from other: DecodedPixels) -> Bool {
    guard data.count == other.data.count else { return true }
    let minimumDifferentPixels = max(128, data.count / 4_000)
    var differentPixels = 0
    for offset in stride(from: 0, to: data.count, by: 4) {
      let pixelDiffers = (0..<4).contains { channel in
        abs(Int(data[offset + channel]) - Int(other.data[offset + channel])) > 8
      }
      if pixelDiffers {
        differentPixels += 1
        if differentPixels >= minimumDifferentPixels { return true }
      }
    }
    return false
  }
}
