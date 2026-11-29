import PutioCore
import XCTest

@testable import Putio

final class HarnessLaunchTests: XCTestCase {
  func testOnlyDebugBuildsHonorHarnessLaunchArguments() {
    XCTAssertTrue(HarnessLaunch.isEnabled, "feature tests run the Debug app")
    for scenario in HarnessScenario.allCases {
      let launch = ["Putio", HarnessScenario.launchArgument, scenario.rawValue]
      XCTAssertEqual(
        HarnessScenario.parse(arguments: HarnessLaunch.honoredArguments(launch, isEnabled: true)),
        scenario)
      XCTAssertEqual(
        HarnessScenario.parse(arguments: HarnessLaunch.honoredArguments(launch, isEnabled: false)),
        .signedOut)
    }
  }

  func testOnlyAHarnessRunThatAsksMeetsTheAnalyticsPrompt() {
    XCTAssertFalse(HarnessLaunch.allowsProductAnalyticsPrompt([]))
    XCTAssertFalse(HarnessLaunch.allowsProductAnalyticsPrompt(["Putio"]))
    XCTAssertFalse(
      HarnessLaunch.allowsProductAnalyticsPrompt(
        ["Putio", HarnessScenario.launchArgument, "files-browser"]))
    XCTAssertTrue(
      HarnessLaunch.allowsProductAnalyticsPrompt(
        [
          "Putio", HarnessScenario.launchArgument, "files-browser",
          HarnessLaunch.analyticsPromptArgument,
        ]))
    let release = HarnessLaunch.honoredArguments(
      ["Putio", HarnessLaunch.analyticsPromptArgument], isEnabled: false)
    XCTAssertFalse(HarnessLaunch.allowsProductAnalyticsPrompt(release))
  }
}
