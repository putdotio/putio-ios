import Foundation

struct PlayedRule: Equatable {
    static let playedMarker = 1
    static let minimumPositionSeconds = 5
    static let rewatchSeconds = 60
    static let defaultThresholdPercent = 90
    static let `default` = PlayedRule(thresholdPercent: defaultThresholdPercent)

    let thresholdPercent: Int

    init(thresholdPercent: Int) {
        self.thresholdPercent = min(max(thresholdPercent, 0), 100)
    }

    init(settings: UserSettings?) {
        self.init(thresholdPercent: settings?.playedThresholdPercent ?? Self.defaultThresholdPercent)
    }

    static func resumeSeconds(startFrom: Int) -> Int {
        startFrom >= minimumPositionSeconds ? startFrom : 0
    }

    func isPlayed(startFrom: Int) -> Bool {
        startFrom == Self.playedMarker
            || (thresholdPercent == 0 && startFrom >= Self.minimumPositionSeconds)
    }

    func isPastThreshold(positionSeconds: Int, durationSeconds: Double?) -> Bool {
        guard (1...99).contains(thresholdPercent), let durationSeconds, durationSeconds.isFinite,
            durationSeconds > 0 else { return false }
        return Double(positionSeconds) >= durationSeconds * Double(thresholdPercent) / 100
    }
}

struct PlayedSession {
    enum Event {
        case progress, sessionEnd, ended
    }

    let rule: PlayedRule
    private var isRewatching: Bool
    private var endedAt: Int?

    init(rule: PlayedRule, savedStartFrom: Int) {
        self.rule = rule
        isRewatching = savedStartFrom == PlayedRule.playedMarker
    }

    mutating func position(atSeconds seconds: Int, durationSeconds: Double?, event: Event) -> Int? {
        if event == .ended {
            endedAt = seconds
            return PlayedRule.playedMarker
        }
        if let endedAt {
            guard seconds < endedAt - 1 else { return nil }
            self.endedAt = nil
        }
        if event == .sessionEnd,
            rule.isPastThreshold(positionSeconds: seconds, durationSeconds: durationSeconds) {
            return PlayedRule.playedMarker
        }
        if isRewatching {
            guard seconds > PlayedRule.rewatchSeconds else { return nil }
            isRewatching = false
        }
        return seconds >= PlayedRule.minimumPositionSeconds ? seconds : nil
    }
}
