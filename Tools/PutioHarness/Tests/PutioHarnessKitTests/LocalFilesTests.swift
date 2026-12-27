import Testing

@testable import PutioHarnessKit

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

@Test func localFilesRequiresTheFaultAndExactlyOneSuccessfulRetry() throws {
  func request(_ operation: String?, status: Int = 200, fault: Int? = nil, options: [String] = [])
    -> LocalFilesRequest
  {
    LocalFilesRequest(
      operation: operation, status: status, fault: fault.map { .init(status: $0) },
      unknown: operation == nil, unknownOptions: options)
  }
  let moved = [request("files.move"), request("files.delete")]
  let refused = moved + [request("trash.restore", status: 503, fault: 503)]
  let retry = request("trash.restore")
  let restored = refused + [retry]
  try LocalFilesRequest.check(restored)
  for broken in [
    refused, restored + [retry], refused + [request("trash.restore", status: 503)],
    moved + [request("trash.restore", status: 503), retry], restored + [request(nil)],
    restored + [request("files.list", options: ["unexpected"])],
  ] {
    #expect(throws: HarnessFailure.self) { try LocalFilesRequest.check(broken) }
  }
}
