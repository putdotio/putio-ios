import XCTest
@testable import Putio

final class PlayedRuleTests: XCTestCase {
    private let rule = PlayedRule.default

    func testOneIsPlayedAndAnyProgressAlsoCountsPositions() {
        XCTAssertEqual([0, 1, 3, 5, 300].map(rule.isPlayed), [false, true, false, false, false])
        let anyProgress = PlayedRule(thresholdPercent: 0)
        XCTAssertEqual([0, 1, 3, 5, 300].map(anyProgress.isPlayed), [false, true, false, true, true])
    }

    func testPlayersReadOneAndUnderFiveSecondsAsTheStart() {
        XCTAssertEqual([0, 1, 2, 4, 5, 300].map(PlayedRule.resumeSeconds), [0, 0, 0, 0, 5, 300])
    }

    func testOnlyAThresholdBetweenOneAndNinetyNineEndsASessionPlayed() {
        XCTAssertFalse(rule.isPastThreshold(positionSeconds: 539, durationSeconds: 600))
        XCTAssertTrue(rule.isPastThreshold(positionSeconds: 540, durationSeconds: 600))
        XCTAssertFalse(rule.isPastThreshold(positionSeconds: 560, durationSeconds: nil))
        XCTAssertFalse(PlayedRule(thresholdPercent: 0).isPastThreshold(positionSeconds: 600, durationSeconds: 600))
        XCTAssertFalse(PlayedRule(thresholdPercent: 100).isPastThreshold(positionSeconds: 600, durationSeconds: 600))
    }

    func testASessionSavesPositionsFromFiveSecondsAndEndsPlayedPastTheThreshold() {
        var session = PlayedSession(rule: rule, savedStartFrom: 0)
        XCTAssertNil(session.position(atSeconds: 3, durationSeconds: 600, event: .sessionEnd))
        XCTAssertEqual(session.position(atSeconds: 300, durationSeconds: 600, event: .sessionEnd), 300)
        XCTAssertEqual(session.position(atSeconds: 560, durationSeconds: 600, event: .progress), 560)
        XCTAssertEqual(session.position(atSeconds: 560, durationSeconds: 600, event: .sessionEnd), 1)

        var unknownLength = PlayedSession(rule: rule, savedStartFrom: 0)
        XCTAssertEqual(unknownLength.position(atSeconds: 560, durationSeconds: nil, event: .sessionEnd), 560)
    }

    func testTheEndedEventWritesPlayedAndTheExitKeepsIt() {
        var session = PlayedSession(rule: PlayedRule(thresholdPercent: 100), savedStartFrom: 0)
        XCTAssertEqual(session.position(atSeconds: 600, durationSeconds: 600, event: .ended), 1)
        XCTAssertNil(session.position(atSeconds: 600, durationSeconds: 600, event: .sessionEnd))
        XCTAssertNil(session.position(atSeconds: 12, durationSeconds: 600, event: .sessionEnd))
        XCTAssertEqual(session.position(atSeconds: 70, durationSeconds: 600, event: .progress), 70)
    }

    func testAPlayedMarkWrittenInTheSessionStartsTheRewatchRule() {
        var replay = PlayedSession(rule: rule, savedStartFrom: 0)
        XCTAssertEqual(replay.position(atSeconds: 600, durationSeconds: 600, event: .ended), 1)
        XCTAssertNil(replay.position(atSeconds: 15, durationSeconds: 600, event: .progress))
        XCTAssertNil(replay.position(atSeconds: 40, durationSeconds: 600, event: .sessionEnd))
        XCTAssertEqual(replay.position(atSeconds: 70, durationSeconds: 600, event: .progress), 70)

        var resumed = PlayedSession(rule: rule, savedStartFrom: 0)
        XCTAssertEqual(resumed.position(atSeconds: 560, durationSeconds: 600, event: .sessionEnd), 1)
        XCTAssertNil(resumed.position(atSeconds: 560, durationSeconds: 600, event: .progress))
        XCTAssertNil(resumed.position(atSeconds: 575, durationSeconds: 600, event: .progress))
        XCTAssertNil(resumed.position(atSeconds: 20, durationSeconds: 600, event: .progress))
        XCTAssertEqual(resumed.position(atSeconds: 70, durationSeconds: 600, event: .progress), 70)
    }

    func testARewatchSavesNothingUntilOneMinute() {
        var session = PlayedSession(rule: rule, savedStartFrom: 1)
        XCTAssertNil(session.position(atSeconds: 40, durationSeconds: 600, event: .progress))
        XCTAssertNil(session.position(atSeconds: 60, durationSeconds: 600, event: .sessionEnd))
        XCTAssertEqual(session.position(atSeconds: 70, durationSeconds: 600, event: .progress), 70)
        XCTAssertEqual(session.position(atSeconds: 40, durationSeconds: 600, event: .progress), 40)
    }

    func testASavedPositionPastTheThresholdWritesPlayedOnceTheLengthIsKnown() {
        var session = PlayedSession(rule: rule, savedStartFrom: 580)
        XCTAssertEqual(session.position(atSeconds: 12, durationSeconds: 600, event: .progress), 1)
        XCTAssertNil(session.position(atSeconds: 40, durationSeconds: 600, event: .progress))
        XCTAssertEqual(session.position(atSeconds: 70, durationSeconds: 600, event: .progress), 70)
    }
}
