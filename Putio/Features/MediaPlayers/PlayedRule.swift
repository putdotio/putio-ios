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
    private let savedStartFrom: Int
    private var isRewatching: Bool
    private var checksSavedPosition = true
    private var markedAt: Int?

    init(rule: PlayedRule, savedStartFrom: Int) {
        self.rule = rule
        self.savedStartFrom = savedStartFrom
        isRewatching = savedStartFrom == PlayedRule.playedMarker
    }

    mutating func position(atSeconds seconds: Int, durationSeconds: Double?, event: Event) -> Int? {
        if healsSavedPosition(durationSeconds: durationSeconds), event != .ended {
            return PlayedRule.playedMarker
        }
        if event == .ended {
            return mark(atSeconds: seconds)
        }
        if let markedAt {
            guard seconds < markedAt - 1 else { return nil }
            self.markedAt = nil
        }
        if event == .sessionEnd,
            rule.isPastThreshold(positionSeconds: seconds, durationSeconds: durationSeconds) {
            return mark(atSeconds: seconds)
        }
        if isRewatching {
            guard seconds > PlayedRule.rewatchSeconds else { return nil }
            isRewatching = false
        }
        return seconds >= PlayedRule.minimumPositionSeconds ? seconds : nil
    }

    private mutating func mark(atSeconds seconds: Int) -> Int {
        markedAt = seconds
        isRewatching = true
        return PlayedRule.playedMarker
    }

    private mutating func healsSavedPosition(durationSeconds: Double?) -> Bool {
        guard checksSavedPosition, let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 else {
            return false
        }
        checksSavedPosition = false
        guard !isRewatching,
            rule.isPastThreshold(
                positionSeconds: PlayedRule.resumeSeconds(startFrom: savedStartFrom), durationSeconds: durationSeconds)
        else { return false }
        isRewatching = true
        return true
    }
}
