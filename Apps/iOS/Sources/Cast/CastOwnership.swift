import Foundation

struct PutioCastOwnership {
  enum Arrival: Hashable {
    case existing
    case started(String)
    case resumed
  }

  enum Action: Equatable {
    case wait
    case attach
    case end
  }

  private enum State {
    case restoring
    case blocked
    case starting(String)
    case owned
  }

  private static let ownerKey = "cast.sessionOwner"
  private static let cleanupKey = "cast.cleanupReceiver"
  private let defaults: UserDefaults
  private var state = State.restoring
  private(set) var accountID: Int?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  static func takeCleanupReceiver(in defaults: UserDefaults = .standard) -> String? {
    let receiver = defaults.string(forKey: cleanupKey)
    defaults.removeObject(forKey: cleanupKey)
    return receiver
  }

  var canControl: Bool {
    if case .owned = state { return true }
    return false
  }

  mutating func restored(_ id: Int) {
    accountID = id
    let owner = defaults.string(forKey: Self.ownerKey)
    state = owner == nil || owner == String(id) ? .owned : .blocked
  }

  mutating func leave() {
    accountID = nil
    state = .blocked
    defaults.set("signedOut", forKey: Self.ownerKey)
  }

  mutating func connecting(to device: String) {
    guard accountID != nil, !canControl else { return }
    state = .starting(device)
  }

  mutating func startFailed() {
    if case .starting = state { state = .blocked }
  }

  mutating func arrival(_ event: Arrival) -> Action {
    switch state {
    case .restoring: return .wait
    case .blocked: return .end
    case .starting(let device):
      guard event == .started(device) else { return .end }
      state = .owned
    case .owned: break
    }
    guard let accountID else { return .end }
    defaults.set(String(accountID), forKey: Self.ownerKey)
    return .attach
  }

  func needsEndRetry(receiver: String?, end: () -> Bool) -> Bool {
    if !canControl, let receiver { defaults.set(receiver, forKey: Self.cleanupKey) }
    return !end() && !canControl
  }

  func clearCleanupReceiver() {
    defaults.removeObject(forKey: Self.cleanupKey)
  }
}
