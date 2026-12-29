#if DEBUG
  import Foundation

  final class HarnessLiveNetworkCut: URLProtocol, @unchecked Sendable {
    static let isCut = HarnessLaunch.arguments.contains("--putio-harness-network-cut")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var requests: [String] = []

    static func requestPaths() -> [String] {
      lock.withLock { requests }
    }

    static func session() -> URLSession {
      guard isCut else { return .shared }
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [HarnessLiveNetworkCut.self]
      return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool {
      isCut
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
      request
    }

    override func startLoading() {
      let entry = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
      Self.lock.withLock { Self.requests.append(entry) }
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
  }
#endif
