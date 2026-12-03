import Foundation
import PutioSDK

/// put.io's played state, shared by every app. `start_from` 1 marks a video
/// or audio file played; 0 and 2 to 4 read as not started; 5 or more is a
/// resume position. A session that ends at or past the account's
/// `played_threshold_percent` writes 1.
public struct PutioPlayedRule: Equatable, Hashable, Sendable {
  public static let playedMarker = 1
  public static let minimumPositionSeconds = 5
  public static let rewatchSeconds = 60
  public static let defaultThresholdPercent = 90
  public static let thresholdChoices = [0, 80, 90, 95]
  public static let `default` = PutioPlayedRule(thresholdPercent: defaultThresholdPercent)

  public let thresholdPercent: Int
  public let accountThresholdPercent: Int

  public init(thresholdPercent: Int) {
    self.thresholdPercent = min(max(thresholdPercent, 0), 100)
    self.accountThresholdPercent = thresholdPercent
  }

  /// Threshold 0, "Any progress", also shows the eye on any resume position.
  public func isPlayed(startFrom: Int) -> Bool {
    startFrom == Self.playedMarker
      || (thresholdPercent == 0 && startFrom >= Self.minimumPositionSeconds)
  }

  /// Whether a session ending at `positionSeconds` writes 1. Threshold 0 and
  /// 100, and an unknown duration, leave that to the ended event.
  public func isPastThreshold(positionSeconds: Int, durationSeconds: Double?) -> Bool {
    guard (1...99).contains(thresholdPercent), let durationSeconds, durationSeconds.isFinite,
      durationSeconds > 0
    else { return false }
    return Double(positionSeconds) >= durationSeconds * Double(thresholdPercent) / 100
  }

  /// The second a player starts at: played files, positions under 5 seconds
  /// and positions past the threshold start over.
  public func startSeconds(savedSeconds: Int, durationSeconds: Double?) -> Int {
    let resume = Self.resumeSeconds(startFrom: savedSeconds)
    return isPastThreshold(positionSeconds: resume, durationSeconds: durationSeconds) ? 0 : resume
  }

  /// A position Continue playing keeps: saved, short of the threshold and
  /// short of the end.
  public func isInProgress(positionSeconds: Int, durationSeconds: Double) -> Bool {
    guard durationSeconds.isFinite, durationSeconds > 0,
      positionSeconds >= Self.minimumPositionSeconds
    else { return false }
    return Double(positionSeconds) < durationSeconds
      && !isPastThreshold(positionSeconds: positionSeconds, durationSeconds: durationSeconds)
  }

  public func playbackState(startFrom: Int) -> PutioPlaybackState {
    PutioPlaybackState.from(startFrom: startFrom, playedThresholdPercent: accountThresholdPercent)
  }

  public static func resumeSeconds(startFrom: Int) -> Int {
    startFrom >= minimumPositionSeconds ? startFrom : 0
  }
}
