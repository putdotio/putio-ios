import Darwin
import Foundation

func withLocalFilesServer<T>(
  runner: ProcessRunner, root: URL, run: (UInt16) throws -> T
) throws -> T {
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
    let startup = try? JSONDecoder().decode(Startup.self, from: output.availableData),
    let port = startup.url.port,
    let localPort = UInt16(exactly: port), localPort > 0
  else {
    throw HarnessFailure("putemu did not announce a port; check putemu 0.10.1 or later is on PATH")
  }
  output.readabilityHandler = { handle in
    if handle.availableData.isEmpty { handle.readabilityHandler = nil }
  }
  return try finishLocalFilesJourney(Result { try run(localPort) }) {
    try runner.checked(
      "putemu", ["log", "--port", String(localPort), "--json"], context: "read local files traffic")
  }
}

func finishLocalFilesJourney<T>(
  _ result: Result<T, Error>, readLog: () throws -> ProcessOutput
) throws -> T {
  do {
    let log = try readLog()
    guard log.stderr.isEmpty else { throw HarnessFailure("incomplete putemu log") }
    let requests = try log.stdout.split(separator: "\n").map {
      try JSONDecoder().decode(LocalFilesRequest.self, from: Data($0.utf8))
    }
    try LocalFilesRequest.check(requests)
  } catch {
    if case .failure(let failure) = result {
      throw HarnessFailure("\(failure)\nputemu log: \(error)")
    }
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
  let unknownOptions: [String]

  enum CodingKeys: String, CodingKey {
    case operation, status, fault, unknown
    case unknownOptions = "unknown_options"
  }

  static func check(_ requests: [Self]) throws {
    let unexpected = requests.filter {
      $0.unknown || !$0.unknownOptions.isEmpty || $0.operation == nil
    }
    guard unexpected.isEmpty else {
      let names = unexpected.map { "\($0.operation ?? "unknown operation") \($0.unknownOptions)" }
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
