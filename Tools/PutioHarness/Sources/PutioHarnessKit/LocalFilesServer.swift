import Darwin
import Foundation

func putemuMinimumVersion(in root: URL) throws -> String {
  let file = root.appending(path: ".putemu-version")
  let minimum = try String(contentsOf: file, encoding: .utf8)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  guard !minimum.isEmpty else { throw HarnessFailure(".putemu-version is empty") }
  return minimum
}

func putemuVersionSupported(_ output: String, minimum: String) -> Bool {
  let fields = output.split(whereSeparator: \.isWhitespace).map(String.init)
  guard fields.count == 2, fields[0] == "putemu" else { return false }
  let found = fields[1].split(separator: ".").compactMap { Int(String($0)) }
  let required = minimum.split(separator: ".").compactMap { Int(String($0)) }
  guard found.count == 3, required.count == 3 else { return false }
  for (lhs, rhs) in zip(found, required) where lhs != rhs {
    return lhs > rhs
  }
  return true
}

func withLocalFilesServer<T>(
  runner: ProcessRunner, root: URL, run: (UInt16) throws -> T
) throws -> T {
  let minimum = try putemuMinimumVersion(in: root)
  let version = try runner.run("putemu", ["--version"])
  let found = version.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  let detail =
    version.status == 0
    ? found : version.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
  guard version.status == 0 && putemuVersionSupported(found, minimum: minimum) else {
    throw HarnessFailure(
      "putemu \(minimum) or newer required; found \(detail.isEmpty ? "putemu not found" : detail)"
    )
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
    let startup = try? JSONDecoder().decode(Startup.self, from: output.availableData),
    let port = startup.url.port,
    let localPort = UInt16(exactly: port), localPort > 0
  else {
    throw HarnessFailure(
      "putemu did not announce a port; check putemu \(minimum) or newer is on PATH")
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
  let method: String
  let operation: String?
  let status: Int?
  let fault: Fault?
  let unknown: Bool
  let unknownOptions: [String]

  enum CodingKeys: String, CodingKey {
    case method, operation, status, fault, unknown
    case unknownOptions = "unknown_options"
  }

  /// GET requests that still change something: a position, a saved copy, a new device code.
  private static let getWrites: Set = [
    "files.start-from.delete", "files.put-mp4-to-my-folders", "auth.code.create",
  ]

  /// Later pages are read with POST.
  private var isWrite: Bool {
    guard let operation else { return false }
    if operation.hasSuffix(".continue") { return false }
    return Self.getWrites.contains(operation) || !["GET", "HEAD"].contains(method)
  }

  private var outcome: String {
    "\(operation ?? "?"):\(status ?? 0)" + (fault.map { " (fault \($0.status))" } ?? "")
  }

  static func check(_ requests: [Self]) throws {
    let unexpected = requests.filter {
      $0.unknown || !$0.unknownOptions.isEmpty || $0.operation == nil
    }
    guard unexpected.isEmpty else {
      let names = unexpected.map { "\($0.operation ?? "unknown operation") \($0.unknownOptions)" }
      throw HarnessFailure("unknown putemu traffic: \(names)")
    }
    // Reads may repeat. Every write, refused or not, belongs to one step of the journey.
    let writes = requests.filter(\.isWrite).map(\.outcome)
    guard
      writes == [
        "files.move:200", "files.delete:200", "trash.restore:503 (fault 503)", "trash.restore:200",
      ]
    else {
      throw HarnessFailure(
        "expected only move, trash, refused restore and successful retry, in order; saw \(writes)")
    }
  }
}
