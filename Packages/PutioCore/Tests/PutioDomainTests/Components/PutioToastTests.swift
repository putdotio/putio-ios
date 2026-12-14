import XCTest

@testable import PutioDomain

final class PutioToastTests: XCTestCase {
  func testUndoIsAnnouncedAndSurvivesBeforeFocusAndAfterFocusLeaves() {
    let toast = PutioToast("3 öğe taşındı", action: .init("Geri al") {})
    XCTAssertEqual(toast.announcement, "3 öğe taşındı. Geri al")
    XCTAssertTrue(toast.holdsForAccessibility(voiceOverEnabled: true, focused: false))
    XCTAssertTrue(toast.holdsForAccessibility(voiceOverEnabled: true, focused: true))
    XCTAssertFalse(toast.holdsForAccessibility(voiceOverEnabled: false, focused: false))
  }

  func testMessageWithoutActionOnlyWaitsForFocusToLeave() {
    let toast = PutioToast("Saved.")
    XCTAssertEqual(toast.announcement, "Saved.")
    XCTAssertTrue(toast.holdsForAccessibility(voiceOverEnabled: true, focused: true))
    XCTAssertFalse(toast.holdsForAccessibility(voiceOverEnabled: true, focused: false))
  }
}
