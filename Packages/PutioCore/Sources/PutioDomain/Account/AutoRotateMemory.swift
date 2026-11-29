import Foundation

@MainActor
public final class PutioAutoRotateMemory {
  private let defaults: UserDefaults
  private let key: String

  public init(defaults: UserDefaults = .standard, accountID: Int) {
    self.defaults = defaults
    key = Self.key(accountID: accountID)
  }

  public var autoRotateVideo: Bool? {
    defaults.object(forKey: key) == nil ? nil : defaults.bool(forKey: key)
  }

  public func remember(_ enabled: Bool) {
    defaults.set(enabled, forKey: key)
  }

  public static func clear(defaults: UserDefaults = .standard, accountID: Int) {
    defaults.removeObject(forKey: key(accountID: accountID))
  }

  private static func key(accountID: Int) -> String {
    "putio.playback.auto-rotate-video.\(accountID)"
  }
}
