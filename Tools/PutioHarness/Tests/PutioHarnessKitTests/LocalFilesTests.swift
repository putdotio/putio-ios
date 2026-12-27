import Testing

@testable import PutioHarnessKit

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
      unknown: operation == nil, unknown_options: options)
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
