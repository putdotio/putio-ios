import Testing

@testable import PutioHarnessKit

@Test func putemuVersionAcceptsMinimumAndLater() {
  #expect(putemuVersionSupported("putemu 1.2.3", minimum: "1.2.3"))
  #expect(putemuVersionSupported("putemu 1.2.4", minimum: "1.2.3"))
  #expect(putemuVersionSupported("putemu 1.3.0", minimum: "1.2.3"))
  #expect(putemuVersionSupported("putemu 2.0.0", minimum: "1.2.3"))
  #expect(!putemuVersionSupported("putemu 1.2.2", minimum: "1.2.3"))
  #expect(!putemuVersionSupported("other 2.0.0", minimum: "1.2.3"))
  #expect(!putemuVersionSupported("", minimum: "1.2.3"))
}

@Test(arguments: [true, false])
func localFilesReportsJourneyAndLogFailures(unreadable: Bool) {
  let journey = Result<Void, Error>.failure(HarnessFailure("restore failed"))
  do {
    try finishLocalFilesJourney(journey) {
      if unreadable { throw HarnessFailure("log unavailable") }
      return ProcessOutput(status: 0, stdout: "invalid json", stderr: "")
    }
    Issue.record("the failed journey passed")
  } catch {
    let message = String(describing: error)
    #expect(message.contains("restore failed"))
    #expect(message.contains("putemu log:"))
    if unreadable { #expect(message.contains("log unavailable")) }
  }
}

@Test(arguments: [HarnessPlatform.ios, .tvos])
func localFilesUsesOneSimulator(_ platform: HarnessPlatform) throws {
  let arguments = ["journey", "--platform", platform.rawValue, "--scenario", "local-files"]
  #expect(
    try HarnessArgumentParser.parse(arguments)
      == .journey(platform: platform, scenario: .localFiles, runID: nil, output: .text))
  #expect(throws: HarnessFailure.self) {
    try HarnessArgumentParser.parse(arguments + ["--simulators", "2"])
  }
}

private func request(
  _ operation: String?, method: String = "POST", status: Int = 200, fault: Int? = nil,
  options: [String] = []
) -> LocalFilesRequest {
  LocalFilesRequest(
    method: method, operation: operation, status: status,
    fault: fault.map { .init(status: $0) }, unknown: operation == nil, unknownOptions: options)
}

private let move = request("files.move")
private let trash = request("files.delete")
private let refusal = request("trash.restore", status: 503, fault: 503)
private let retry = request("trash.restore")

@Test func localFilesRequiresTheFaultAndExactlyOneSuccessfulRetry() throws {
  let moved = [move, trash]
  let refused = moved + [refusal]
  let restored = refused + [retry]
  try LocalFilesRequest.check(restored)
  for broken in [
    refused, restored + [retry], refused + [request("trash.restore", status: 503)],
    moved + [request("trash.restore", status: 503), retry],
    restored + [request(nil, method: "GET")],
    restored + [request("files.list", method: "GET", options: ["unexpected"])],
  ] {
    #expect(throws: HarnessFailure.self) { try LocalFilesRequest.check(broken) }
  }
}

@Test func localFilesAllowsAnyReads() throws {
  let reads = [
    request("account.settings", method: "GET"), request("files.list", method: "GET"),
    request("files.list", method: "GET", status: 404), request("files.list.continue"),
    request("trash.list.continue"), request("files.start-from", method: "GET"),
    request("auth.code.check", method: "GET"),
  ]
  try LocalFilesRequest.check(
    reads + reads + [move] + reads + [trash] + reads + [refusal] + reads + [retry] + reads)
}

@Test(arguments: [
  request("account.settings.save"), request("account.settings.save", status: 400),
  request("config.set", method: "PUT"), request("config.delete", method: "DELETE"),
  request("files.start-from.delete", method: "GET"),
  request("files.put-mp4-to-my-folders", method: "GET"),
  request("auth.code.create", method: "GET"),
])
func localFilesRefusesAnyOtherWrite(_ write: LocalFilesRequest) {
  let journey = [move, trash, refusal, retry]
  for position in 0...journey.count {
    var requests = journey
    requests.insert(write, at: position)
    #expect(throws: HarnessFailure.self) { try LocalFilesRequest.check(requests) }
  }
}

@Test(arguments: [
  [trash, move, refusal, retry], [trash, refusal, retry, move], [move, refusal, trash, retry],
  [move, trash, retry, refusal],
])
func localFilesRefusesStepsOutOfOrder(_ requests: [LocalFilesRequest]) {
  #expect(throws: HarnessFailure.self) { try LocalFilesRequest.check(requests) }
}
