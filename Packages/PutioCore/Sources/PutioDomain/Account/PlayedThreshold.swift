import Foundation

/// The "Mark as played after" setting: Any progress, 80%, 90% and 95%, plus
/// any other value the account already holds.
public enum PutioPlayedThresholdChoices {
  public static let title = String(localized: "Mark as played after", bundle: .module)
  public static let summary = String(
    localized: "Videos and audio count as played once you pass this point.", bundle: .module)
  public static let defaultLabel = String(localized: "Default", bundle: .module)

  public static func options(including percent: Int) -> [Int] {
    Set(PutioPlayedRule.thresholdChoices + [percent]).sorted()
  }

  public static func title(for percent: Int) -> String {
    guard percent > 0 else { return String(localized: "Any progress", bundle: .module) }
    return percent.formatted(.percent)
  }

  public static func isDefault(_ percent: Int) -> Bool {
    percent == PutioPlayedRule.defaultThresholdPercent
  }
}
