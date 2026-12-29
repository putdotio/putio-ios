import Foundation

public enum HarnessArgumentParser {
  public static let usage = """
    Usage:
      putio-harness doctor [--output text|json]
      putio-harness <build|boot|launch|exercise|screenshot|record|proof> --platform <ios|watchos|tvos|all> [--run-id ID] [--record-seconds N] [--scenario signed-out|gallery|signed-in] [--output text|json]
      putio-harness <build|launch|proof> --platform tvos --device <udid|identifier|name> [--run-id ID] [--record-seconds N] [--output text|json]
      putio-harness test --platform <ios|tvos> [--snapshots assert|record] [--output text|json]
      putio-harness journey --platform ios|tvos --scenario local-files [--run-id ID] [--output text|json]
      putio-harness journey --platform ios --scenario files-browser [--only CHECK[,CHECK...]] [--simulators N] [--run-id ID] [--output text|json]
      putio-harness journey --platform ios --boards BOARD[,BOARD...] [--device iphone|ipad|duo-folded|duo-open] [--orientation portrait|landscape] [--xxl] [--run-id ID] [--output text|json]
      putio-harness journey --platform tvos --scenario device-sign-in [--only CHECK[,CHECK...]] [--run-id ID] [--output text|json]
      putio-harness journey --platform tvos --boards BOARD[,BOARD...] [--run-id ID] [--output text|json]
      putio-harness journey --platform ios --scenario live-files-browser|live-downloads [--run-id ID] [--output text|json]
      putio-harness journey --platform tvos --scenario live-device-sign-in [--run-id ID] [--output text|json]
      putio-harness auth-status [--output text|json]
      putio-harness live-fixture [--output text|json]

    Simulator commands are headless. They never open Simulator.app.
    --device targets an Apple TV already paired with Xcode; see .agents/skills/verify-putio-apple/references/apple-tv-device.md.
    live-* journeys sign in to the devs-auto put.io account; see .agents/skills/verify-putio-apple/references/live-account.md.
    """

  public static func parse(_ arguments: [String]) throws -> HarnessInvocation {
    guard let commandName = arguments.first else { return .help }
    if commandName == "help" || commandName == "--help" || commandName == "-h" {
      return .help
    }

    let options = try Options(Array(arguments.dropFirst()))
    let output = try options.outputFormat()

    switch commandName {
    case "doctor":
      try options.rejectUnknown(allowing: ["output"])
      return .doctor(output: output)
    case "auth-status":
      try options.rejectUnknown(allowing: ["output"])
      return .authStatus(output: output)
    case "live-fixture":
      try options.rejectUnknown(allowing: ["output"])
      return .liveFixture(output: output)
    case "test":
      try options.rejectUnknown(allowing: ["platform", "snapshots", "output"])
      guard let platform = HarnessPlatform(rawValue: try options.required("platform")),
        platform.configuration.testPlan != nil
      else {
        throw HarnessFailure("test: --platform must be ios or tvos")
      }
      let snapshotsValue = options.value("snapshots") ?? "assert"
      guard snapshotsValue == "assert" || snapshotsValue == "record" else {
        throw HarnessFailure("--snapshots must be assert or record")
      }
      return .test(platform: platform, recordSnapshots: snapshotsValue == "record", output: output)
    case "journey" where options.value("boards") != nil:
      try options.rejectUnknown(
        allowing: ["platform", "boards", "device", "orientation", "xxl", "run-id", "output"])
      let ids = try options.required("boards").split(separator: ",").map(String.init)
      let runID = options.value("run-id")
      if let runID { try validateIdentifier(runID, label: "run id") }
      guard let platform = HarnessPlatform(rawValue: try options.required("platform")),
        platform == .ios || platform == .tvos
      else {
        throw HarnessFailure("journey --boards: --platform must be ios or tvos")
      }
      if platform == .tvos {
        if let option = ["device", "orientation", "xxl"].first(where: { options.value($0) != nil })
        {
          throw HarnessFailure(
            "journey --boards: --\(option) is supported only with --platform ios")
        }
        _ = try TVBoardCaptureContract.resolve(ids)
        return .boards(platform: .tvos, ids: ids, runID: runID, output: output)
      }
      let device = try options.value("device").map { value in
        guard let device = BoardDevice(rawValue: value) else {
          throw HarnessFailure(
            "journey --boards: --device must be one of: "
              + BoardDevice.allCases.map(\.rawValue).joined(separator: ", "))
        }
        return device
      }
      let orientation = try options.value("orientation").map { value in
        guard let orientation = BoardOrientation(rawValue: value) else {
          throw HarnessFailure(
            "journey --boards: --orientation must be one of: "
              + BoardOrientation.allCases.map(\.rawValue).joined(separator: ", "))
        }
        return orientation
      }
      let boards = try BoardCaptureContract.resolve(ids, device: device, orientation: orientation)
      return .boards(
        ids: boards.map(\.id), xxl: options.flag("xxl"), device: device,
        orientation: orientation, runID: runID, output: output)
    case "journey":
      try options.rejectUnknown(
        allowing: ["platform", "scenario", "only", "simulators", "run-id", "output"])
      guard let platform = HarnessPlatform(rawValue: try options.required("platform")),
        platform == .ios || platform == .tvos
      else {
        throw HarnessFailure("journey: --platform must be ios or tvos")
      }
      guard let scenario = JourneyScenario(rawValue: try options.required("scenario")) else {
        throw HarnessFailure(
          "journey: --scenario must be one of: "
            + JourneyScenario.allCases.map(\.rawValue).joined(separator: ", "))
      }
      guard scenario.platforms.contains(platform) else {
        throw HarnessFailure(
          "journey: --scenario \(scenario.rawValue) runs only on \(scenario.platforms.map(\.rawValue).joined(separator: ", "))"
        )
      }
      let only = try parsePreflights(options.value("only"), scenario: scenario)
      let simulators = try parseSimulators(options.value("simulators"), scenario: scenario)
      let runID = options.value("run-id")
      if let runID { try validateIdentifier(runID, label: "run id") }
      return .journey(
        platform: platform, scenario: scenario, runID: runID, only: only,
        simulators: simulators, output: output)
    default:
      guard let command = SurfaceCommand(rawValue: commandName) else {
        throw HarnessFailure("unknown command: \(commandName)\n\n\(usage)")
      }
      try options.rejectUnknown(
        allowing: ["platform", "run-id", "record-seconds", "scenario", "output", "device"])
      let selection = try parsePlatform(try options.required("platform"))
      if command != .build, case .all = selection, command != .proof {
        throw HarnessFailure(
          "\(command.rawValue): --platform all is supported only by build and proof")
      }
      let runID = options.value("run-id")
      if let runID { try validateIdentifier(runID, label: "run id") }
      let secondsValue = options.value("record-seconds") ?? "3"
      guard let seconds = Int(secondsValue), (1...30).contains(seconds) else {
        throw HarnessFailure("--record-seconds must be between 1 and 30")
      }
      let scenarioValue = options.value("scenario") ?? CaptureScenario.signedOut.rawValue
      guard let scenario = CaptureScenario(rawValue: scenarioValue) else {
        throw HarnessFailure("--scenario must be signed-out, gallery, or signed-in")
      }
      if scenario != .signedOut, command != .screenshot, command != .record {
        throw HarnessFailure("--scenario is supported only by screenshot and record")
      }
      if scenario == .gallery,
        selection.platforms.contains(where: { $0.configuration.testPlan == nil })
      {
        throw HarnessFailure("--scenario gallery is supported only on ios and tvos")
      }
      if scenario == .signedIn, selection != .one(.ios) {
        throw HarnessFailure("--scenario \(scenario.rawValue) is supported only on ios")
      }
      let device = options.value("device")
      if let device {
        guard selection == .one(.tvos) else {
          throw HarnessFailure("--device is supported only with --platform tvos")
        }
        guard PhysicalDeviceHarness.commands.contains(command) else {
          throw HarnessFailure("--device is supported only by build, launch, and proof")
        }
        guard !device.trimmingCharacters(in: .whitespaces).isEmpty, device.count <= 128,
          !device.contains(where: \.isNewline)
        else {
          throw HarnessFailure("--device must be a device UDID, identifier, or name")
        }
      }
      return .surface(
        command: command,
        platforms: selection,
        runID: runID,
        recordSeconds: seconds,
        scenario: scenario,
        output: output,
        device: device
      )
    }
  }

  private static func parsePlatform(_ value: String) throws -> PlatformSelection {
    if value == "all" { return .all }
    guard let platform = HarnessPlatform(rawValue: value) else {
      throw HarnessFailure("--platform must be one of: ios, watchos, tvos, all")
    }
    return .one(platform)
  }

  private static func parsePreflights(_ value: String?, scenario: JourneyScenario) throws
    -> [String]
  {
    guard let value else { return [] }
    let known: [String]
    switch scenario {
    case .filesBrowser:
      known = BrowserJourneyContract.preflights.map(\.name) + [BrowserJourneyContract.walkName]
    case .deviceSignIn:
      known = TVJourneyContract.steps.map(\.name)
    default:
      throw HarnessFailure(
        "--only is supported only by the files-browser and device-sign-in journeys")
    }
    let names = value.split(separator: ",").map(String.init)
    guard !names.isEmpty, names.allSatisfy(known.contains) else {
      throw HarnessFailure("--only takes check names: \(known.joined(separator: ", "))")
    }
    return names
  }

  private static func parseSimulators(_ value: String?, scenario: JourneyScenario) throws -> Int {
    guard let value else { return 1 }
    guard scenario == .filesBrowser else {
      throw HarnessFailure("--simulators is supported only by the files-browser journey")
    }
    guard let count = Int(value), (1...4).contains(count) else {
      throw HarnessFailure("--simulators takes a count from 1 to 4")
    }
    return count
  }

  private static func validateIdentifier(_ value: String, label: String) throws {
    guard value.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#, options: .regularExpression) != nil
    else {
      throw HarnessFailure("\(label) must use 1-64 letters, numbers, dots, underscores, or hyphens")
    }
  }
}

private struct Options {
  private static let flags: Set<String> = ["xxl"]
  private let values: [String: String]

  init(_ arguments: [String]) throws {
    var parsed: [String: String] = [:]
    var index = 0
    while index < arguments.count {
      let argument = arguments[index]
      guard argument.hasPrefix("--") else {
        throw HarnessFailure("unexpected argument: \(argument)")
      }
      let key = String(argument.dropFirst(2))
      if Self.flags.contains(key) {
        guard parsed[key] == nil else { throw HarnessFailure("duplicate option: --\(key)") }
        parsed[key] = "true"
        index += 1
        continue
      }
      guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else {
        throw HarnessFailure("missing value for --\(key)")
      }
      guard parsed[key] == nil else {
        throw HarnessFailure("duplicate option: --\(key)")
      }
      parsed[key] = arguments[index + 1]
      index += 2
    }
    values = parsed
  }

  func value(_ key: String) -> String? { values[key] }

  func flag(_ key: String) -> Bool { values[key] == "true" }

  func required(_ key: String) throws -> String {
    guard let value = values[key] else { throw HarnessFailure("missing required option: --\(key)") }
    return value
  }

  func outputFormat() throws -> OutputFormat {
    let value = values["output"] ?? "text"
    guard let output = OutputFormat(rawValue: value) else {
      throw HarnessFailure("--output must be text or json")
    }
    return output
  }

  func rejectUnknown(allowing allowed: Set<String>) throws {
    if let key = values.keys.first(where: { !allowed.contains($0) }) {
      throw HarnessFailure("unknown option: --\(key)")
    }
  }
}
