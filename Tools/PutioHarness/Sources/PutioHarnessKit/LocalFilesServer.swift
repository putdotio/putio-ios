import Darwin
import Foundation

func withLocalFilesServer<T>(
  runner: ProcessRunner, root: URL, run: (UInt16) throws -> T
) throws -> T {
  let version = try runner.checked("putemu", ["--version"], context: "check putemu 0.10.1")
  guard version.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "putemu 0.10.1" else {
    throw HarnessFailure("local-files requires putemu 0.10.1 on PATH")
  }
  let server = Process()
  server.executableURL = URL(filePath: "/usr/bin/env")
  server.arguments = [
    "putemu", "start", "--port", "0", "--json", "--situation", "Tests/LocalFiles.json",
  ]
  server.currentDirectoryURL = root
  let pipe = Pipe()
  server.standardOutput = pipe
  try ChildProcessLifecycle.shared.launch(server)
  let output = pipe.fileHandleForReading
  defer {
    if server.isRunning { server.terminate() }
    server.waitUntilExit()
    output.readabilityHandler = nil
    ChildProcessLifecycle.shared.release(server)
  }

  // Only the port crosses into XCTest. The startup line also contains the control secret.
  var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
  guard poll(&descriptor, 1, 10_000) > 0,
    let port = try JSONDecoder().decode(Startup.self, from: output.availableData).url.port,
    let localPort = UInt16(exactly: port), localPort > 0
  else { throw HarnessFailure("putemu did not announce a port") }
  output.readabilityHandler = { handle in
    if handle.availableData.isEmpty { handle.readabilityHandler = nil }
  }
  let result = Result { try run(localPort) }
  let log = try runner.checked(
    "putemu", ["log", "--port", String(localPort), "--json"], context: "read local files traffic")
  let requests = try log.stdout.split(separator: "\n").map {
    try JSONDecoder().decode(LocalFilesRequest.self, from: Data($0.utf8))
  }
  do {
    guard log.stderr.isEmpty else { throw HarnessFailure("incomplete putemu log") }
    try LocalFilesRequest.check(requests)
  } catch {
    if case .failure(let failure) = result { throw HarnessFailure("\(error)\n\(failure)") }
    throw error
  }
  return try result.get()
}

private struct Startup: Decodable {
  let url: URL
}

struct LocalFilesRequest: Decodable {
  struct Fault: Decodable { let status: Int }
  let operation: String?
  let status: Int?
  let fault: Fault?
  let unknown: Bool
  let unknown_options: [String]

  static func check(_ requests: [Self]) throws {
    let unexpected = requests.filter {
      $0.unknown || !$0.unknown_options.isEmpty || $0.operation == nil
    }
    guard unexpected.isEmpty else {
      let names = unexpected.map { "\($0.operation ?? "unknown operation") \($0.unknown_options)" }
      throw HarnessFailure("unknown putemu traffic: \(names)")
    }
    let moves = requests.filter { $0.operation == "files.move" }
    let deletes = requests.filter { $0.operation == "files.delete" }
    let restores = requests.filter { $0.operation == "trash.restore" }
    guard moves.map(\.status) == [200], deletes.map(\.status) == [200],
      restores.map(\.status) == [503, 200], restores.map(\.fault?.status) == [503, nil]
    else {
      let trace = requests.map { "\($0.operation ?? "?"):\($0.status ?? 0)" }
      throw HarnessFailure(
        "expected move, trash, refused restore and successful retry; saw \(trace)")
    }
  }
}
