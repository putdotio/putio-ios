import os
import QuartzCore

enum PerfSignpost {
    struct Interval {
        #if DEBUG
        fileprivate let name: StaticString
        fileprivate let state: OSSignpostIntervalState
        #endif
        fileprivate var timing: SentryTelemetry.Timing?
    }

    #if DEBUG
    private static let signposter = OSSignposter(subsystem: "io.put.perf", category: .pointsOfInterest)
    private static let launchToFiles = OSAllocatedUnfairLock<OSSignpostIntervalState?>(initialState: nil)
    #endif

    @inline(__always)
    static func begin(_ name: StaticString) -> Interval {
        #if DEBUG
        Interval(name: name, state: signposter.beginInterval(name, id: signposter.makeSignpostID()))
        #else
        Interval()
        #endif
    }

    @inline(__always)
    static func begin(_ name: StaticString, rows: Int) -> Interval {
        #if DEBUG
        Interval(name: name, state: signposter.beginInterval(name, id: signposter.makeSignpostID(), "rows \(rows)"))
        #else
        Interval()
        #endif
    }

    static func begin(_ traced: SentryTelemetry.Interval) -> Interval {
        var interval = begin(traced.signpostName)
        interval.timing = SentryTelemetry.begin(traced)
        return interval
    }

    static func end(_ interval: Interval, outcome: SentryTelemetry.Outcome = .succeeded) {
        #if DEBUG
        signposter.endInterval(interval.name, interval.state)
        #endif
        if let timing = interval.timing {
            SentryTelemetry.end(timing, outcome: outcome)
        }
    }

    static func endAfterCommit(_ interval: Interval, outcome: SentryTelemetry.Outcome = .succeeded) {
        #if DEBUG
        if signposter.isEnabled {
            CATransaction.flush()
        }
        #endif
        end(interval, outcome: outcome)
    }

    static func beginLaunchToFiles() {
        #if DEBUG
        let state = signposter.beginInterval("LaunchToFiles", id: signposter.makeSignpostID())
        launchToFiles.withLock { $0 = state }
        #endif
    }

    static func endLaunchToFilesIfNeeded() {
        #if DEBUG
        guard let state = launchToFiles.withLock({ state in
            defer { state = nil }
            return state
        }) else { return }

        endAfterCommit(Interval(name: "LaunchToFiles", state: state))
        #endif
    }
}

extension SentryTelemetry.Interval {
    var signpostName: StaticString {
        switch self {
        case .fetchUser: return "FetchUser"
        case .filesFetch: return "FilesFetch"
        case .playbackStart: return "PlaybackStart"
        case .downloadStart: return "DownloadStart"
        }
    }
}
