import Foundation
import Observation
import PutioCore

// The main app's navigation uses URL paths, including putio:///files/123. A putio URL
// whose host is not put.io carries its first route segment there instead, so
// putio://files/123 routes as /files/123. The `auth` host is the
// ASWebAuthenticationSession callback and is never a route.
enum PutioDeepLink: Equatable {
  case file(PutioFileID)
  /// The Downloads list, or one downloaded item by its put.io file id.
  case downloads(PutioFileID?)
  case history
  case account
  /// put.io's web `/link?code=` form prefills the activation code; so does this.
  case linkDevice(code: String?)
  case unavailable

  static func parse(_ url: URL) -> Self? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased()
    else { return nil }
    let host = components.host?.lowercased() ?? ""
    let ownedHost = host == "put.io" || host.hasSuffix(".put.io")
    let vlcReturn = scheme == PutioVLCHandoff.returnScheme
    let developmentLink = scheme == "putio-dev" && Bundle.main.bundleIdentifier == "io.put.dev.ios"
    guard scheme == "putio" || developmentLink || (scheme == "https" && ownedHost) || vlcReturn,
      host != "auth"
    else { return nil }
    if vlcReturn && (!host.isEmpty || !components.path.hasPrefix("/files/")) { return nil }
    guard components.user == nil, components.password == nil, components.port == nil,
      components.fragment == nil, components.percentEncodedPath == components.path,
      components.percentEncodedHost == components.host
    else { return .unavailable }
    let path = ownedHost || host.isEmpty ? components.path : "/\(host)\(components.path)"
    if path == "/link" { return linkDevice(query: components.queryItems) }
    guard components.query == nil else { return .unavailable }
    switch path {
    case "/downloads": return .downloads(nil)
    case "/history": return .history
    case "/account", "/settings": return .account
    default:
      let parts = path.split(separator: "/", omittingEmptySubsequences: false)
      guard parts.count == 3, parts[0].isEmpty,
        !parts[2].isEmpty, parts[2].utf8.allSatisfy({ (48...57).contains($0) }),
        let id = Int(parts[2]), id >= 0
      else { return .unavailable }
      switch parts[1] {
      case "files": return .file(PutioFileID(rawValue: id))
      case "downloads": return .downloads(PutioFileID(rawValue: id))
      default: return .unavailable
      }
    }
  }

  /// Only a single `code` item is understood; the code is prefilled, never
  /// submitted, so linking still needs the user's tap.
  private static func linkDevice(query: [URLQueryItem]?) -> Self {
    guard let query else { return .linkDevice(code: nil) }
    guard query.count == 1, let item = query.first, item.name == "code" else {
      return .unavailable
    }
    let code = PutioLinkDeviceModel.normalized(item.value ?? "")
    return .linkDevice(code: code.isEmpty ? nil : code)
  }
}

enum PutioDeepLinkDestination: Equatable {
  case files([PutioFolderRoute], file: PutioFileRoute?)
  case downloads(PutioFileID?)
  case history
  case account
  case linkDevice(code: String?)

  /// A downloads link plays a finished item as its row would. An unfinished
  /// or unknown item leaves the Downloads list showing, as the main app does
  /// for ids outside its queue.
  @MainActor static func playableDownload(
    _ id: PutioFileID?, in item: (PutioFileID) -> PutioOfflineItem?
  ) -> PutioOfflineItem? {
    guard let id, let download = item(id), download.isPlayable else { return nil }
    return download
  }
}

enum PutioDeepLinkFailure: Error, Equatable {
  case unavailable
  case historyDisabled
  case missingFile
  case connection
  case invalidResponse

  var message: String {
    switch self {
    case .unavailable: String(localized: "This link can’t be opened in this app yet.")
    case .historyDisabled: String(localized: "History is turned off in your account settings.")
    case .missingFile: String(localized: "This item couldn’t be found.")
    case .connection: String(localized: "Check your connection and try again.", bundle: .putioCore)
    case .invalidResponse:
      String(localized: "put.io returned an invalid response. Try again.", bundle: .putioCore)
    }
  }

  var canRetry: Bool {
    switch self {
    case .missingFile, .connection, .invalidResponse: true
    default: false
    }
  }
}

@MainActor
@Observable
final class PutioDeepLinkModel {
  private(set) var revision: UInt64 = 0
  private(set) var accountID: Int?
  private(set) var pending: PutioDeepLink?
  private(set) var destination: PutioDeepLinkDestination?
  private(set) var failure: PutioDeepLinkFailure?
  private(set) var isLoading = false
  /// Whether this launch received a link at all, resolved or not.
  private(set) var hasReceivedLink = false
  private var boundAccountID: Int?
  private var isSigningOut = false
  /// Resolution runs in a task the model owns. SwiftUI recreates the view's
  /// `.task` on identity churn during a cold launch, which would cancel a
  /// structured child mid-request; an owned task only stops on `cancel()`.
  private var resolution: Task<Void, Never>?

  struct Request: Equatable {
    let revision: UInt64
    let accountID: Int?
  }

  var request: Request { Request(revision: revision, accountID: accountID) }
  var presentsStatus: Bool { isLoading || failure != nil }

  func receive(_ url: URL) {
    guard !isSigningOut, let link = PutioDeepLink.parse(url) else { return }
    hasReceivedLink = true
    cancel()
    pending = link
    boundAccountID = accountID
    if link == .unavailable { failure = .unavailable }
  }

  func updateSession(_ state: PutioSessionState) {
    isSigningOut = false
    switch state {
    case .signedIn(let account), .signedInUnconfirmed(let account):
      if let boundAccountID, boundAccountID != account.id { cancel() }
      accountID = account.id
    case .signingOut:
      cancel()
      accountID = nil
      isSigningOut = true
    case .unknown, .authenticating, .signedOut:
      if boundAccountID != nil { cancel() }
      accountID = nil
    }
  }

  func resolve(
    historyEnabled: Bool,
    file: @MainActor @Sendable (PutioFileID) async throws -> PutioFileItem
  ) async {
    guard let pending, pending != .unavailable, let accountID, !isLoading, failure == nil else {
      return
    }
    boundAccountID = accountID
    let request = self.request
    isLoading = true
    defer { if request == self.request { isLoading = false } }
    do {
      let resolved: PutioDeepLinkDestination
      switch pending {
      case .downloads(let id): resolved = .downloads(id)
      case .account: resolved = .account
      case .linkDevice(let code): resolved = .linkDevice(code: code)
      case .history:
        guard historyEnabled else { throw PutioDeepLinkFailure.historyDisabled }
        resolved = .history
      case .file(let id): resolved = try await Self.resolveFile(id, file: file)
      case .unavailable: throw PutioDeepLinkFailure.unavailable
      }
      try Task.checkCancellation()
      guard request == self.request else { return }
      destination = resolved
      self.pending = nil
    } catch {
      if Task.isCancelled || error is CancellationError { return }
      guard request == self.request else { return }
      if let failure = error as? PutioDeepLinkFailure {
        self.failure = failure
      } else {
        switch error as? PutioRuntimeError {
        case .authenticationRequired, .sessionExpired: cancel()
        case .notFound: failure = .missingFile
        case .invalidResponse: failure = .invalidResponse
        default: failure = .connection
        }
      }
    }
  }

  func retry() {
    guard failure?.canRetry == true, pending != nil else { return }
    revision &+= 1
    failure = nil
  }

  func consumeDestination() { destination = nil }

  /// Starts resolution for the current request unless one is already
  /// running for it. Safe to call again from a recreated view task.
  func startResolving(
    historyEnabled: Bool,
    file: @escaping @MainActor @Sendable (PutioFileID) async throws -> PutioFileItem
  ) {
    guard pending != nil, pending != .unavailable, accountID != nil, !isLoading, failure == nil
    else { return }
    resolution?.cancel()
    resolution = Task { @MainActor [weak self] in
      await self?.resolve(historyEnabled: historyEnabled, file: file)
    }
  }

  func cancel() {
    resolution?.cancel()
    resolution = nil
    revision &+= 1
    pending = nil
    destination = nil
    failure = nil
    isLoading = false
    boundAccountID = nil
  }

  private static func resolveFile(
    _ id: PutioFileID,
    file: @MainActor @Sendable (PutioFileID) async throws -> PutioFileItem
  ) async throws -> PutioDeepLinkDestination {
    if id == .root { return .files([], file: nil) }
    let item = try await file(id)
    guard item.id == id else { throw PutioDeepLinkFailure.invalidResponse }
    var folders: [PutioFileItem] = []
    var current = item
    var seen: Set<PutioFileID> = []
    while true {
      try Task.checkCancellation()
      guard seen.insert(current.id).inserted, current.parentID.rawValue >= 0
      else {
        throw PutioDeepLinkFailure.invalidResponse
      }
      if current.kind == .folder {
        folders.insert(current, at: 0)
      } else if current.id != item.id {
        throw PutioDeepLinkFailure.invalidResponse
      }
      if current.parentID == .root { break }
      let parent = try await file(current.parentID)
      guard parent.id == current.parentID, parent.kind == .folder else {
        throw PutioDeepLinkFailure.invalidResponse
      }
      current = parent
    }
    var path: [PutioFolderRoute] = []
    for (index, folder) in folders.enumerated() {
      let parent = index > 0 ? folders[index - 1] : nil
      path.append((path.last ?? .root).child(folder, in: parent))
    }
    return .files(path, file: item.kind == .folder ? nil : PutioFileRoute(item: item))
  }
}
