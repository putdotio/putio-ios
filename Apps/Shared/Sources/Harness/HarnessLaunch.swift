import Foundation
import PutioCore

// Harness launch arguments seed sessions, sign out automatically, and expose
// proof probes, so only Debug app builds honor them. The gate lives in the app
// target because PutioCore's DEBUG condition need not match the app's.
enum HarnessLaunch {
  #if DEBUG
    static let isEnabled = true
  #else
    static let isEnabled = false
  #endif

  static let arguments = honoredArguments(ProcessInfo.processInfo.arguments, isEnabled: isEnabled)
  static var scenario: HarnessScenario { HarnessScenario.parse(arguments: arguments) }

  /// The apps send no product analytics yet, so only a harness run that asks
  /// for it meets the product analytics prompt.
  static let analyticsPromptArgument = "--putio-harness-analytics-prompt"
  static var allowsProductAnalyticsPrompt: Bool { allowsProductAnalyticsPrompt(arguments) }

  static func allowsProductAnalyticsPrompt(_ honoredArguments: [String]) -> Bool {
    honoredArguments.contains(analyticsPromptArgument)
  }

  static func honoredArguments(_ launchArguments: [String], isEnabled: Bool) -> [String] {
    isEnabled ? launchArguments : []
  }

  /// The seeded fixture account's id.
  static let seededAccountID = 1001

  /// Seeded launches start with Home shown, whatever an earlier run on the
  /// same simulator chose.
  @MainActor static func resetSeededDeviceChoices() {
    guard arguments.contains(HarnessScenario.launchArgument) else { return }
    PutioShowHomePreference.clear(accountID: seededAccountID)
  }
}
