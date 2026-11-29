import Foundation
import PutioSDK

public struct PutioDiagnosticReport: Equatable, Sendable {
  public enum Event: String, CaseIterable, Sendable {
    case sessionFailure = "session_failure"
    case offlineDownloadFailure = "offline_download_failure"
    case audioPlaybackFailure = "audio_playback_failure"
    case supportLogin = "support_login"
  }

  public enum SessionPhase: String, Sendable {
    case restore
    case signIn = "sign_in"
    case signOut = "sign_out"
    case expiry
  }

  public enum AudioStage: String, Sendable {
    case session
    case resolve
    case engine
  }

  public static let eventKey = "telemetry_event"
  public static let tagKeys: Set<String> = [
    eventKey, "phase", "cause", "http_status", "keychain_status", "error_domain", "error_code",
  ]

  public let tags: [String: String]

  private init(_ event: Event, _ tags: [String: String]) {
    self.tags = tags.merging([Self.eventKey: event.rawValue]) { _, new in new }
  }

  public static func session(_ phase: SessionPhase, _ error: (any Error)?) -> Self {
    var tags = ["phase": phase.rawValue, "cause": cause(of: error)]
    if let sdkError = error as? PutioSDKError, let status = sdkError.statusCode {
      tags["http_status"] = String(status)
    }
    if case .keychainFailure(let status) = error as? PutioTokenStoreError {
      tags["keychain_status"] = String(status)
    }
    return Self(.sessionFailure, tags.merging(errorTags(error)) { kept, _ in kept })
  }

  public static func offlineDownload(_ cause: String, _ error: (any Error)?) -> Self {
    Self(.offlineDownloadFailure, errorTags(error).merging(["cause": cause]) { $1 })
  }

  public static func audioPlayback(_ stage: AudioStage, _ error: (any Error)?) -> Self {
    Self(.audioPlaybackFailure, errorTags(error).merging(["phase": stage.rawValue]) { $1 })
  }

  public static func supportLogin(_ error: (any Error)?) -> Self {
    Self(.supportLogin, errorTags(error))
  }

  public static func event(tags: [String: String]?) -> Event? {
    tags?[eventKey].flatMap(Event.init(rawValue:))
  }

  public static func message(tags: [String: String]) -> String {
    let event = tags[eventKey] ?? ""
    let detail = [tags["phase"], tags["cause"]].compactMap(\.self).joined(separator: " ")
    return detail.isEmpty ? event : "\(event): \(detail)"
  }

  public static func fingerprint(tags: [String: String]) -> [String] {
    [eventKey, "phase", "cause", "error_domain", "error_code"].map { tags[$0] ?? "" }
  }

  private static func cause(of error: (any Error)?) -> String {
    switch error {
    case nil: return "rejected"
    case is PutioTokenStoreError: return "secure_storage"
    case let sdkError as PutioSDKError:
      switch sdkError.type {
      case .networkError: return "network"
      case .httpError: return sdkError.rejectsToken ? "rejected" : "http"
      case .decodingError: return "decoding"
      case .unknownError: return "unknown"
      }
    default: return "other"
    }
  }

  private static func errorTags(_ error: (any Error)?) -> [String: String] {
    guard let error else { return [:] }
    let underlying = (error as? PutioSDKError)?.underlyingError ?? error
    let nsError = underlying as NSError
    return ["error_domain": domain(nsError.domain), "error_code": String(nsError.code)]
  }

  private static func domain(_ raw: String) -> String {
    let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    return String(raw.filter(allowed.contains).prefix(80))
  }
}
