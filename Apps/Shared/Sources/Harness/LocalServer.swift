#if DEBUG
  import Foundation

  /// A put.io server on this machine that a Debug app uses instead of put.io.
  /// An installed app belongs to one of the two for good, so downloads, history
  /// and other saved data of a real account never meet the local server.
  /// `scripts/release-metadata.ts` fails a release that carries it.
  struct LocalServer: Equatable {
    static let addressArgument = "--putio-local-server"
    static let tokenArgument = "--putio-local-server-token"

    let origin: String
    let token: String?

    var apiURL: String { "\(origin)/v2" }

    static let current: LocalServer? = {
      do {
        let server = try open(
          HarnessLaunch.arguments, install: .standard, name: Bundle.main.bundleIdentifier!)
        if server != nil { URLProtocol.registerClass(LocalNetworkGuard.self) }
        return server
      } catch {
        fatalError("\(error)")
      }
    }()

    enum Refusal: Error, CustomStringConvertible {
      case invalidAddress, installBelongsToPutio, installBelongsToLocalServer

      var description: String {
        switch self {
        case .invalidAddress:
          "\(addressArgument) takes http://127.0.0.1:PORT or http://localhost:PORT"
        case .installBelongsToPutio:
          "This app already ran with put.io. Delete it or use a fresh simulator, then start it with \(addressArgument)."
        case .installBelongsToLocalServer:
          "This app belongs to a local server. Start it with \(addressArgument), or delete it or use a fresh simulator to use put.io."
        }
      }
    }

    private static let ownerKey = "putio-local-server.owns-install"

    /// The app's saved defaults decide, not the keychain: a keychain item
    /// outlives a deleted app, and a local server never reads it.
    static func open(_ arguments: [String], install: UserDefaults, name: String) throws
      -> LocalServer?
    {
      let server = try parse(arguments)
      let saved = install.persistentDomain(forName: name) ?? [:]
      let ownsInstall = saved[ownerKey] as? Bool
      if server != nil, ownsInstall != true, !saved.isEmpty { throw Refusal.installBelongsToPutio }
      if server == nil, ownsInstall == true { throw Refusal.installBelongsToLocalServer }
      if ownsInstall == nil { install.set(server != nil, forKey: ownerKey) }
      return server
    }

    static func parse(_ arguments: [String]) throws -> LocalServer? {
      guard arguments.contains(addressArgument) else { return nil }
      guard let address = value(of: addressArgument, in: arguments),
        let host = ["127.0.0.1", "localhost"].first(where: { address.hasPrefix("http://\($0):") }),
        let port = UInt16(address.dropFirst("http://\(host):".count)), port > 0
      else { throw Refusal.invalidAddress }
      return LocalServer(
        origin: "http://\(host):\(port)", token: value(of: tokenArgument, in: arguments))
    }

    func allows(_ url: URL) -> Bool {
      url.scheme == "http" && url.user == nil && url.password == nil
        && url.host == URL(string: origin)?.host && url.port == URL(string: origin)?.port
    }

    func session() -> URLSession {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [LocalNetworkGuard.self]
      return URLSession(
        configuration: configuration, delegate: LocalRedirectGuard(server: self), delegateQueue: nil
      )
    }

    private static func value(of name: String, in arguments: [String]) -> String? {
      guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1)
      else { return nil }
      return arguments[index + 1]
    }
  }

  private final class LocalRedirectGuard: NSObject, URLSessionTaskDelegate {
    let server: LocalServer

    init(server: LocalServer) { self.server = server }

    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
      guard let url = request.url, server.allows(url) else {
        fatalError("Local server blocked a redirect outside the selected origin")
      }
      return request
    }
  }

  private final class LocalNetworkGuard: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
      guard let server = LocalServer.current, let url = request.url,
        let scheme = url.scheme, ["http", "https", "ws", "wss"].contains(scheme.lowercased())
      else { return false }
      return !server.allows(url)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      fatalError("Local server blocked a request outside the selected origin")
    }

    override func stopLoading() {}
  }
#endif
