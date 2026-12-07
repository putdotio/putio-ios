import Testing

@testable import PutioHarnessKit

@Test func parsesAllPlatformProof() throws {
  let invocation = try HarnessArgumentParser.parse([
    "proof", "--platform", "all", "--run-id", "pr-146", "--record-seconds", "4", "--output", "json",
  ])
  #expect(
    invocation
      == .surface(
        command: .proof,
        platforms: .all,
        runID: "pr-146",
        recordSeconds: 4,
        scenario: .signedOut,
        output: .json
      )
  )
}

@Test func parsesStandaloneBoot() throws {
  let invocation = try HarnessArgumentParser.parse([
    "boot", "--platform", "watchos", "--run-id", "owned-boot", "--output", "json",
  ])
  #expect(
    invocation
      == .surface(
        command: .boot,
        platforms: .one(.watchos),
        runID: "owned-boot",
        recordSeconds: 3,
        scenario: .signedOut,
        output: .json
      )
  )
}

@Test func parsesGalleryScreenshot() throws {
  let invocation = try HarnessArgumentParser.parse([
    "screenshot", "--platform", "ios", "--scenario", "gallery", "--output", "json",
  ])
  #expect(
    invocation
      == .surface(
        command: .screenshot,
        platforms: .one(.ios),
        runID: nil,
        recordSeconds: 3,
        scenario: .gallery,
        output: .json
      )
  )
}

@Test func parsesFilesBrowserJourney() throws {
  let invocation = try HarnessArgumentParser.parse([
    "journey", "--platform", "ios", "--scenario", "files-browser", "--run-id", "browser-1",
    "--output", "json",
  ])
  #expect(
    invocation
      == .journey(
        platform: .ios,
        scenario: .filesBrowser,
        runID: "browser-1",
        output: .json
      )
  )
}

@Test func selectsJourneyPreflightsByName() throws {
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--scenario", "files-browser",
      "--only", "accessibility-files,file-actions",
    ])
      == .journey(
        platform: .ios, scenario: .filesBrowser, runID: nil,
        only: ["accessibility-files", "file-actions"], output: .text))
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--scenario", "files-browser", "--only", "walk",
    ])
      == .journey(
        platform: .ios, scenario: .filesBrowser, runID: nil, only: ["walk"], output: .text))
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--scenario", "files-browser", "--only", "file-action",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "tvos", "--scenario", "device-sign-in", "--only", "file-actions",
    ])
  }
}

@Test func splitsTheFilesBrowserJourneyAcrossSimulators() throws {
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--scenario", "files-browser", "--simulators", "2",
    ])
      == .journey(
        platform: .ios, scenario: .filesBrowser, runID: nil, simulators: 2, output: .text))
  for arguments in [
    ["--scenario", "files-browser", "--simulators", "0"],
    ["--scenario", "files-browser", "--simulators", "5"],
    ["--scenario", "files-browser", "--simulators", "two"],
  ] {
    #expect(throws: HarnessFailure.self) {
      try HarnessArgumentParser.parse(["journey", "--platform", "ios"] + arguments)
    }
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "tvos", "--scenario", "device-sign-in", "--simulators", "2",
    ])
  }
}

@Test func selectsTVJourneyStepsByName() throws {
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "tvos", "--scenario", "device-sign-in", "--only", "history-trash",
    ])
      == .journey(
        platform: .tvos, scenario: .deviceSignIn, runID: nil, only: ["history-trash"],
        output: .text))
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "tvos", "--scenario", "device-sign-in", "--only", "walk",
    ])
  }
}

@Test func rejectsGalleryScenarioOutsideCapture() {
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse(["proof", "--platform", "ios", "--scenario", "gallery"])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "screenshot", "--platform", "watchos", "--scenario", "gallery",
    ])
  }
}

@Test func rejectsFilesBrowserScenarioOnOrdinaryCapture() {
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "record", "--platform", "ios", "--scenario", "files-browser",
    ])
  }
}

@Test func parsesDeviceSignInJourney() throws {
  let invocation = try HarnessArgumentParser.parse([
    "journey", "--platform", "tvos", "--scenario", "device-sign-in",
  ])
  #expect(
    invocation
      == .journey(platform: .tvos, scenario: .deviceSignIn, runID: nil, output: .text))
}

@Test func bindsLiveJourneysToTheirPlatform() throws {
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--scenario", "live-files-browser",
    ]) == .journey(platform: .ios, scenario: .liveFilesBrowser, runID: nil, output: .text))
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--scenario", "live-downloads",
    ]) == .journey(platform: .ios, scenario: .liveDownloads, runID: nil, output: .text))
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "tvos", "--scenario", "live-device-sign-in",
    ]) == .journey(platform: .tvos, scenario: .liveDeviceSignIn, runID: nil, output: .text))
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "tvos", "--scenario", "live-files-browser",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--scenario", "live-device-sign-in",
    ])
  }
}

@Test func rejectsUnsupportedFilesBrowserJourneyShapes() {
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "tvos", "--scenario", "files-browser",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--scenario", "device-sign-in",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "watchos", "--scenario", "files-browser",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "all", "--scenario", "files-browser",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--scenario", "signed-in",
    ])
  }
}

@Test func parsesSnapshotTest() throws {
  let invocation = try HarnessArgumentParser.parse(["test", "--platform", "tvos"])
  #expect(invocation == .test(platform: .tvos, recordSnapshots: false, output: .text))
  let record = try HarnessArgumentParser.parse([
    "test", "--platform", "ios", "--snapshots", "record",
  ])
  #expect(record == .test(platform: .ios, recordSnapshots: true, output: .text))
}

@Test func rejectsSnapshotTestOnUnsupportedPlatform() {
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse(["test", "--platform", "watchos"])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse(["test", "--platform", "all"])
  }
}

@Test func rejectsUnknownPlatform() {
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse(["proof", "--platform", "visionos"])
  }
}

@Test func defaultsLiveProfile() throws {
  let invocation = try HarnessArgumentParser.parse(["auth-status", "--output", "json"])
  #expect(invocation == .authStatus(output: .json))
}

@Test func rejectsLiveProfileAndNamespaceOverrides() {
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "auth-status", "--profile", "personal", "--output", "json",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "live-fixture", "--name", "unrelated", "--output", "json",
    ])
  }
}

@Test func errorFormatUsesOnlyOutputOptionValue() {
  #expect(
    HarnessOutput.requestedErrorFormat(arguments: [
      "proof", "--platform", "ios", "--run-id", "json", "--output", "text",
    ]) == .text
  )
  #expect(
    HarnessOutput.requestedErrorFormat(arguments: [
      "live-fixture", "--name", "json",
    ]) == .text
  )
  #expect(
    HarnessOutput.requestedErrorFormat(arguments: [
      "proof", "--platform", "ios", "--output", "json",
    ]) == .json
  )
}

@Test func errorOutputRedactsSecretsAndHomePaths() {
  let environment = [
    "HOME": "/Users/example",
    "PUTIO_CLI_TOKEN": "ambient-secret-value",
  ]
  let message = HarnessOutput.redact(
    "request failed at /Users/example/file: Authorization: Bearer bearer-value token=query-value ambient-secret-value",
    environment: environment
  )
  #expect(!message.contains("ambient-secret-value"))
  #expect(!message.contains("bearer-value"))
  #expect(!message.contains("query-value"))
  #expect(message.contains("$HOME/file"))
  #expect(message.contains("[REDACTED]"))

  let json = HarnessOutput.redact(
    #"{"access_token":"live secret","password":"correct horse","api_key":"abc,def"}"#,
    environment: [:]
  )
  #expect(!json.contains("live secret"))
  #expect(!json.contains("correct horse"))
  #expect(!json.contains("abc,def"))
  #expect(
    json
      == #"{"access_token":"[REDACTED]","password":"[REDACTED]","api_key":"[REDACTED]"}"#
  )

  let escapedJSON = HarnessOutput.redact(
    #"{"secret":"value with \"quote\" and \\ slash"}"#,
    environment: [:]
  )
  #expect(escapedJSON == #"{"secret":"[REDACTED]"}"#)

  let quotedAuthorization = HarnessOutput.redact(
    #"{"Authorization":"Bearer very-secret-token","authorization": "Basic another-secret"}"#,
    environment: [:]
  )
  #expect(!quotedAuthorization.contains("very-secret-token"))
  #expect(!quotedAuthorization.contains("another-secret"))
  #expect(
    quotedAuthorization
      == #"{"Authorization":"[REDACTED]","authorization": "[REDACTED]"}"#
  )

  let equalsAuthorization = HarnessOutput.redact(
    "Authorization=Bearer equals-secret",
    environment: [:]
  )
  #expect(!equalsAuthorization.contains("equals-secret"))
  #expect(equalsAuthorization.contains("[REDACTED]"))

  let basicAuthorization = HarnessOutput.redact(
    "Authorization: Basic basic-secret",
    environment: [:]
  )
  #expect(!basicAuthorization.contains("basic-secret"))
  #expect(basicAuthorization.contains("[REDACTED]"))
}

@Test func resultOutputRedactsSecrets() throws {
  let result = HarnessResult(
    command: "journey",
    artifacts: [#"build/proof/token=artifact-secret.png"#],
    message: #"live smoke failed: {"access_token":"secret with spaces"}"#
  )

  let text = try HarnessOutput.render(.result(result), format: .text)
  let json = try HarnessOutput.render(.result(result), format: .json)
  for output in [text, json] {
    #expect(!output.contains("secret with spaces"))
    #expect(!output.contains("artifact-secret"))
    #expect(output.contains("[REDACTED]"))
  }
}

@Test func doctorOutputRedactsCaughtFailureDetails() throws {
  let report = DoctorReport(checks: [
    DoctorCheck(
      name: "simulator-runtimes",
      status: .failed,
      required: true,
      detail: #"command failed: {"access_token":"secret with spaces"}"#
    )
  ])

  let text = try HarnessOutput.render(.doctor(report), format: .text)
  let json = try HarnessOutput.render(.doctor(report), format: .json)
  #expect(!text.contains("secret with spaces"))
  #expect(!json.contains("secret with spaces"))
  #expect(text.contains("[REDACTED]"))
  #expect(json.contains("[REDACTED]"))
}

@Test func parsesBoardCaptures() throws {
  let invocation = try HarnessArgumentParser.parse([
    "journey", "--platform", "ios", "--boards", "rd-ios-02-folder,rd-ios-12-ipad-split",
    "--run-id", "boards-1",
  ])
  #expect(
    invocation
      == .boards(
        ids: ["rd-ios-02-folder", "rd-ios-12-ipad-split"], xxl: false, runID: "boards-1",
        output: .text))
}

@Test func rejectsBoardsWithoutATableEntry() {
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-02-folder,rd-ios-99-unknown",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-02-folder,rd-ios-02-folder",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "tvos", "--boards", "rd-ios-02-folder",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-02-folder", "--scenario",
      "files-browser",
    ])
  }
}

@Test func parsesTheXXLBoardFlag() throws {
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-02-folder", "--xxl",
    ]) == .boards(ids: ["rd-ios-02-folder"], xxl: true, runID: nil, output: .text))
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-02-folder", "--xxl", "--xxl",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse(["proof", "--platform", "ios", "--xxl"])
  }
}

@Test func parsesTheBoardDeviceOverride() throws {
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-02-folder", "--device", "duo-folded",
    ]) == .boards(ids: ["rd-ios-02-folder"], device: .duoFolded, runID: nil, output: .text))
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-duo-01-folded-folder",
    ]) == .boards(ids: ["rd-ios-duo-01-folded-folder"], runID: nil, output: .text))
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-02-folder", "--device", "duo",
    ])
  }
}

@Test func parsesTheOpenDuoPosture() throws {
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-02-folder", "--device", "duo-open",
    ]) == .boards(ids: ["rd-ios-02-folder"], device: .duoOpen, runID: nil, output: .text))
  #expect(
    try BoardCaptureContract.resolve(["rd-ios-duo-01-folded-folder"], device: .duoOpen).first?
      .device == .duoOpen)
}

@Test func parsesTheBoardOrientation() throws {
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-pv-14-ipad-image", "--orientation",
      "portrait",
    ])
      == .boards(
        ids: ["rd-ios-pv-14-ipad-image"], orientation: .portrait, runID: nil, output: .text))
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-pv-14-ipad-image", "--orientation",
      "upside-down",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-pv-16-duo-image", "--orientation",
      "portrait",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-02-folder", "--device", "duo-open",
      "--orientation", "landscape",
    ])
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-ios-duo-01-folded-folder", "--orientation",
      "landscape",
    ])
  }
}

@Test func parsesTVBoardCaptures() throws {
  #expect(
    try HarnessArgumentParser.parse([
      "journey", "--platform", "tvos", "--boards",
      "rd-tvos-files-04-sort,rd-tvos-acc-01-account", "--run-id", "tv-boards-1",
    ])
      == .boards(
        platform: .tvos, ids: ["rd-tvos-files-04-sort", "rd-tvos-acc-01-account"],
        runID: "tv-boards-1", output: .text))
}

@Test func rejectsTVBoardsWithoutATableEntry() {
  for boards in [
    "rd-tvos-files-01-root,rd-tvos-files-99-unknown",
    "rd-tvos-files-01-root,rd-tvos-files-01-root",
    "rd-ios-02-folder",
  ] {
    #expect(throws: HarnessFailure.self) {
      try HarnessArgumentParser.parse(["journey", "--platform", "tvos", "--boards", boards])
    }
  }
  #expect {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "watchos", "--boards", "rd-tvos-files-01-root",
    ])
  } throws: { error in
    (error as? HarnessFailure)?.message == "journey --boards: --platform must be ios or tvos"
  }
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse([
      "journey", "--platform", "ios", "--boards", "rd-tvos-files-01-root",
    ])
  }
}

@Test func rejectsIOSOnlyBoardOptionsOnTVOS() {
  for (option, arguments) in [
    ("device", ["--device", "ipad"]),
    ("orientation", ["--orientation", "landscape"]),
    ("xxl", ["--xxl"]),
  ] {
    #expect {
      try HarnessArgumentParser.parse(
        ["journey", "--platform", "tvos", "--boards", "rd-tvos-files-01-root"] + arguments)
    } throws: { error in
      (error as? HarnessFailure)?.message
        == "journey --boards: --\(option) is supported only with --platform ios"
    }
  }
}
