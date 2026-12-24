#if DEBUG
  import Foundation

  /// A put.io server on this machine that a Debug app uses instead of put.io.
  /// `scripts/release-metadata.ts` fails a release that carries it.
  struct LocalServer: Equatable {
    static let addressArgument = "--putio-local-server"
    static let tokenArgument = "--putio-local-server-token"

    let origin: String
    let token: String?

    var apiURL: String { "\(origin)/v2" }

    static let current: LocalServer? = {
      do {
        return try parse(HarnessLaunch.arguments)
      } catch {
        fatalError("\(addressArgument) takes http://127.0.0.1:PORT or http://localhost:PORT")
      }
    }()

    struct InvalidAddress: Error {}

    static func parse(_ arguments: [String]) throws -> LocalServer? {
      guard arguments.contains(addressArgument) else { return nil }
      guard let address = value(of: addressArgument, in: arguments),
        let host = ["127.0.0.1", "localhost"].first(where: { address.hasPrefix("http://\($0):") }),
        let port = UInt16(address.dropFirst("http://\(host):".count)), port > 0
      else { throw InvalidAddress() }
      return LocalServer(
        origin: "http://\(host):\(port)", token: value(of: tokenArgument, in: arguments))
    }

    private static func value(of name: String, in arguments: [String]) -> String? {
      guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1)
      else { return nil }
      return arguments[index + 1]
    }
  }
#endif
