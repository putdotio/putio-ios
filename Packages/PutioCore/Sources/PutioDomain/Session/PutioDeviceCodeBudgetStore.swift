import Foundation
import Synchronization

public struct PutioDeviceCodeBudget: Codable, Equatable, Sendable {
  public var requests: [Date]
  public var blockedUntil: Date?

  public init(requests: [Date] = [], blockedUntil: Date? = nil) {
    self.requests = requests
    self.blockedUntil = blockedUntil
  }
}

public protocol PutioDeviceCodeBudgetStore: Sendable {
  func read() -> PutioDeviceCodeBudget
  func write(_ budget: PutioDeviceCodeBudget)
}

public final class PutioUserDefaultsDeviceCodeBudgetStore: PutioDeviceCodeBudgetStore,
  @unchecked Sendable
{
  public static let defaultKey = "putio.session.device-code-budget"

  private let defaults: UserDefaults
  private let key: String

  public init(
    defaults: UserDefaults = .standard,
    key: String = PutioUserDefaultsDeviceCodeBudgetStore.defaultKey
  ) {
    self.defaults = defaults
    self.key = key
  }

  public func read() -> PutioDeviceCodeBudget {
    defaults.data(forKey: key)
      .flatMap { try? JSONDecoder().decode(PutioDeviceCodeBudget.self, from: $0) }
      ?? PutioDeviceCodeBudget()
  }

  public func write(_ budget: PutioDeviceCodeBudget) {
    if budget == PutioDeviceCodeBudget() {
      defaults.removeObject(forKey: key)
    } else if let data = try? JSONEncoder().encode(budget) {
      defaults.set(data, forKey: key)
    }
  }
}

public final class PutioInMemoryDeviceCodeBudgetStore: PutioDeviceCodeBudgetStore {
  private let budget: Mutex<PutioDeviceCodeBudget>

  public init(_ budget: PutioDeviceCodeBudget = PutioDeviceCodeBudget()) {
    self.budget = Mutex(budget)
  }

  public func read() -> PutioDeviceCodeBudget { budget.withLock { $0 } }

  public func write(_ budget: PutioDeviceCodeBudget) {
    self.budget.withLock { $0 = budget }
  }
}
