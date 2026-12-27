import Network
import PutioCore
import XCTest

@testable import Putio

final class LocalServerTests: XCTestCase {
  func testLocalRequestsStayOnTheSelectedOrigin() throws {
    let server = LocalServer(origin: "http://127.0.0.1:7888", token: nil)
    XCTAssertTrue(server.allows(try XCTUnwrap(URL(string: "\(server.apiURL)/files/list"))))
    for address in [
      "http://127.0.0.1:7889", "https://127.0.0.1:7888", "http://localhost:7888",
      "http://127.0.0.1:7888@example.org:7888", "https://example.org",
    ] {
      XCTAssertFalse(server.allows(try XCTUnwrap(URL(string: address))), address)
    }
  }

  func testAcceptsOnlyThisMachine() throws {
    func parse(_ address: String?) throws -> LocalServer? {
      try LocalServer.parse(["Putio", LocalServer.addressArgument] + (address.map { [$0] } ?? []))
    }
    XCTAssertNil(try LocalServer.parse(["Putio"]))
    XCTAssertEqual(try parse("http://127.0.0.1:7888")?.apiURL, "http://127.0.0.1:7888/v2")
    XCTAssertEqual(try parse("http://localhost:7888")?.apiURL, "http://localhost:7888/v2")
    for address in [
      nil, "", "http://127.0.0.1", "https://127.0.0.1:7888", "http://example.com:7888",
      "http://127.0.0.1:7888@example.com", "http://127.0.0.1:7888.example.com",
      "http://127.0.0.1.example.com:7888", "http://10.0.0.2:7888", "http://127.0.0.1:7888/v2",
      "http://127.0.0.1:0", "http://127.0.0.1:99999",
    ] {
      XCTAssertThrowsError(try parse(address), address ?? "no address")
    }
  }

  @MainActor
  func testAnInstallNeverServesBothPutioAndALocalServer() async throws {
    let signedIn = try Install()
    defer { signedIn.remove() }
    _ = try signedIn.open([])
    try await assertRefused(signedIn, local: true)

    let olderSignIn = try Install()
    defer { olderSignIn.remove() }
    olderSignIn.defaults.set(true, forKey: "saved by a build without the check")
    try await assertRefused(olderSignIn, local: true)

    let marked = try Install()
    defer { marked.remove() }
    XCTAssertNotNil(try marked.open([LocalServer.addressArgument, "http://127.0.0.1:7888"]))
    XCTAssertNotNil(try marked.open([LocalServer.addressArgument, "http://localhost:7889"]))
    try await assertRefused(marked, local: false)
  }

  @MainActor
  func testAFreshInstallNeverSendsASignInLeftInTheKeychain() async throws {
    let realToken = "real-sign-in-token"
    let keychain = PutioKeychainTokenStore()
    let saved = try keychain.read()
    try keychain.write(realToken)
    defer {
      if let saved { try? keychain.write(saved) } else { try? keychain.clear() }
    }

    for token in ["local-token", nil] {
      let install = try Install()
      defer { install.remove() }
      let recorder = try RequestRecorder()
      let origin = try await recorder.start()
      let server = try XCTUnwrap(
        install.open(
          [LocalServer.addressArgument, origin]
            + (token.map { [LocalServer.tokenArgument, $0] } ?? [])))
      let runtime = PutioRuntimeFactory.makeRuntime(server: server)

      await runtime.session.restore()
      if token == nil {
        XCTAssertEqual(runtime.session.state, .signedOut(nil))
        let signIn = Task { await runtime.session.signInWithDeviceCode() }
        await recorder.waitForRequest()
        signIn.cancel()
      }
      await runtime.session.signOut()

      let requests = recorder.requests
      XCTAssertFalse(requests.isEmpty)
      XCTAssertEqual(requests.contains { $0.contains("local-token") }, token != nil)
      XCTAssertFalse(requests.contains { $0.contains(realToken) })
      XCTAssertEqual(try keychain.read(), realToken)
      recorder.stop()
    }
  }

  /// Starts a session the way the app does. The recorder stands in for put.io
  /// when the start has no local server.
  @MainActor
  private func assertRefused(
    _ install: Install, local: Bool, line: UInt = #line
  ) async throws {
    let recorder = try RequestRecorder()
    let origin = try await recorder.start()
    defer { recorder.stop() }
    let arguments = [LocalServer.addressArgument, origin, LocalServer.tokenArgument, "a-token"]
    let putio = try XCTUnwrap(LocalServer.parse(arguments))
    do {
      let server = try install.open(local ? arguments : [])
      await PutioRuntimeFactory.makeRuntime(server: server ?? putio).session.restore()
      XCTFail("the app started", line: line)
    } catch let refusal as LocalServer.Refusal {
      XCTAssertTrue("\(refusal)".contains("fresh simulator"), line: line)
    }
    XCTAssertEqual(recorder.requests, [], line: line)
  }
}

/// The saved defaults of an app, empty like those of a new install.
private struct Install {
  let name = "local-server-tests.\(UUID().uuidString)"
  let defaults: UserDefaults

  init() throws { defaults = try XCTUnwrap(UserDefaults(suiteName: name)) }

  func open(_ arguments: [String]) throws -> LocalServer? {
    try LocalServer.open(["Putio"] + arguments, install: defaults, name: name)
  }

  func remove() { defaults.removePersistentDomain(forName: name) }
}

/// Answers every request with 503 and keeps its head.
private final class RequestRecorder: @unchecked Sendable {
  private let listener: NWListener
  private let queue = DispatchQueue(label: "request-recorder")
  private var heads: [String] = []

  var requests: [String] { queue.sync { heads } }

  init() throws {
    let parameters = NWParameters.tcp
    parameters.requiredInterfaceType = .loopback
    listener = try NWListener(using: parameters, on: .any)
  }

  func start() async throws -> String {
    listener.newConnectionHandler = { [self] connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
        [self] data, _, _, _ in
        heads.append(String(decoding: data ?? Data(), as: UTF8.self))
        let reply =
          "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(
          content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
      }
    }
    listener.start(queue: queue)
    for _ in 0..<100 {
      if let port = listener.port?.rawValue, port > 0 { return "http://127.0.0.1:\(port)" }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw URLError(.cannotConnectToHost)
  }

  func waitForRequest() async {
    for _ in 0..<100 where requests.isEmpty {
      try? await Task.sleep(for: .milliseconds(50))
    }
  }

  func stop() { listener.cancel() }
}
