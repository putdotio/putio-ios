import Foundation

enum PlaybackFailureContract {
  private static let none = "none"
  private static let unknown = "unknown"
  private static let httpStatuses = 100...599
  private static let noneOnARescue = [
    "engine_error_category", "engine_error_code", "source_request_status",
  ]

  private static func oneOf(_ values: String...) -> @Sendable (String) -> Bool {
    Set(values).contains
  }

  private static func matches(_ pattern: String) -> @Sendable (String) -> Bool {
    { $0.range(of: "^\(pattern)$", options: .regularExpression) != nil }
  }

  private static func mediaFact(_ pattern: String) -> @Sendable (String) -> Bool {
    let shape = matches(pattern)
    return { $0 == none || $0 == unknown || shape($0) }
  }

  private static let rules: [String: @Sendable (String) -> Bool] = [
    "telemetry_event": oneOf("playback_failure"),
    "schema_version": oneOf("2"),
    "platform": oneOf("ios", "tvos"),
    "player": oneOf("avplayer", "aether"),
    "playback_outcome": oneOf("failed", "rescued"),
    "playback_terminal": oneOf("true", "false"),
    "playback_started": oneOf("true", "false"),
    "failure_mode": oneOf(
      "source_gone", "entitlement", "throttled", "server_transient", "network", "load", "decode",
      "unsupported_source", "drm", "aborted", unknown),
    "streaming_method": oneOf("hls", "file", unknown),
    "source_kind": oneOf("hls", "converted", "original", "local_file", unknown),
    "device_check": oneOf("pass", "fail", "skipped", unknown),
    "rescue_reason": oneOf(
      "audio_unsupported", "container_unsupported", "conversion_failed", "decoder_error",
      "not_ready", "playback_issue", "video_unsupported", none),
    "rescue_to": oneOf("converted", "hls", none),
    "engine_error_domain": { !$0.isEmpty },
    "engine_error_category": { !$0.isEmpty },
    "engine_error_code": { $0 == none || Int($0) != nil },
    "source_request_status": {
      $0 == none || $0 == unknown || Int($0).map(httpStatuses.contains) == true
    },
    "file_id": { $0 == unknown || matches("[0-9]+")($0) },
    "container_family": oneOf(
      "matroska", "mp4", "avi", "mpeg-ts", "webm", "ogg", "other", unknown),
    "video_codec": mediaFact("[a-z0-9_]+([ -][a-z0-9_]+)*"),
    "video_profile": mediaFact("[a-z0-9_]+([ -][a-z0-9_]+)*"),
    "video_level": mediaFact("[0-9]+"),
    "video_bit_depth": mediaFact("[0-9]+"),
    "video_resolution": mediaFact("[0-9]+x[0-9]+"),
    "video_hdr": oneOf("true", "false", unknown, none),
    "audio_codec": mediaFact("[A-Za-z0-9_]+([ -][A-Za-z0-9_]+)*"),
    "audio_channels": mediaFact("[0-9]+"),
    "error_reference": matches("[0-9A-F]{8}"),
  ]

  static let tagKeys = Set(rules.keys)

  static func violations(_ tags: [String: String]) -> Set<String> {
    let missing = tagKeys.subtracting(tags.keys).map { "\($0) is missing" }
    let outside = tags.filter { tag, value in rules[tag]?(value) != true }
      .map { "\($0.key)=\($0.value)" }
    return Set(missing + outside + outcomeViolations(tags))
  }

  private static func outcomeViolations(_ tags: [String: String]) -> [String] {
    let outcome = tags["playback_outcome"] ?? unknown
    let rescued = outcome == "rescued"
    var misplaced: [String] = ["rescue_reason", "rescue_to"].filter { tag in
      (tags[tag] == none) == rescued
    }
    if tags["playback_terminal"] == String(rescued) { misplaced.append("playback_terminal") }
    if rescued { misplaced += noneOnARescue.filter { tags[$0] != none } }
    return misplaced.map { "\($0)=\(tags[$0] ?? unknown) on \(outcome)" }
  }
}
