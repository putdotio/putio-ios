import Foundation
import Synchronization

/// The account as this device last saw it, kept so a launch that cannot reach
/// put.io still opens the signed-in shell. It holds no credential.
public protocol PutioAccountSnapshotStore: Sendable {
  func read() -> PutioAccountSnapshot?
  func write(_ account: PutioAccountSnapshot)
  func clear()
}

public final class PutioUserDefaultsAccountSnapshotStore: PutioAccountSnapshotStore,
  @unchecked Sendable
{
  public static let defaultKey = "putio.session.account-snapshot"

  private let defaults: UserDefaults
  private let key: String

  public init(
    defaults: UserDefaults = .standard,
    key: String = PutioUserDefaultsAccountSnapshotStore.defaultKey
  ) {
    self.defaults = defaults
    self.key = key
  }

  public func read() -> PutioAccountSnapshot? {
    guard let data = defaults.data(forKey: key) else { return nil }
    return try? JSONDecoder().decode(PutioAccountSnapshot.self, from: data)
  }

  public func write(_ account: PutioAccountSnapshot) {
    guard let data = try? JSONEncoder().encode(account) else { return }
    defaults.set(data, forKey: key)
  }

  public func clear() {
    defaults.removeObject(forKey: key)
  }
}

public final class PutioInMemoryAccountSnapshotStore: PutioAccountSnapshotStore {
  private let account: Mutex<PutioAccountSnapshot?>

  public init(account: PutioAccountSnapshot? = nil) {
    self.account = Mutex(account)
  }

  public func read() -> PutioAccountSnapshot? { account.withLock { $0 } }

  public func write(_ account: PutioAccountSnapshot) {
    self.account.withLock { $0 = account }
  }

  public func clear() {
    account.withLock { $0 = nil }
  }
}
