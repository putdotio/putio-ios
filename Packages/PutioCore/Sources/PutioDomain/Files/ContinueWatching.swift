import Foundation
import Observation

public struct PutioContinueWatchingEntry: Identifiable, Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Hashable, Sendable {
    case video
    case audio
  }

  public let fileID: PutioFileID
  public let kind: Kind
  public var parentID: PutioFileID
  public var name: String
  public var positionSeconds: Int
  public var durationSeconds: Double
  public var watchedAt: Date

  public var id: PutioFileID { fileID }

  private enum CodingKeys: String, CodingKey {
    case fileID, kind, parentID, name, positionSeconds, durationSeconds, watchedAt
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    fileID = try container.decode(PutioFileID.self, forKey: .fileID)
    kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .video
    parentID = try container.decode(PutioFileID.self, forKey: .parentID)
    name = try container.decode(String.self, forKey: .name)
    positionSeconds = try container.decode(Int.self, forKey: .positionSeconds)
    durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
    watchedAt = try container.decode(Date.self, forKey: .watchedAt)
  }

  public init(
    fileID: PutioFileID, kind: Kind = .video, parentID: PutioFileID, name: String,
    positionSeconds: Int, durationSeconds: Double, watchedAt: Date
  ) {
    self.fileID = fileID
    self.kind = kind
    self.parentID = parentID
    self.name = name
    self.positionSeconds = positionSeconds
    self.durationSeconds = durationSeconds
    self.watchedAt = watchedAt
  }

  public var fraction: Double {
    min(max(Double(positionSeconds) / durationSeconds, 0), 1)
  }

  public var remainingSeconds: Int {
    max(Int((durationSeconds - Double(positionSeconds)).rounded(.down)), 0)
  }

  public var remainingClock: String {
    let left = Duration.seconds(remainingSeconds)
    return remainingSeconds < 3600
      ? left.formatted(.time(pattern: .minuteSecond))
      : left.formatted(.time(pattern: .hourMinuteSecond))
  }

  public var remainingSpoken: String {
    Duration.seconds(remainingSeconds).formatted(
      .units(allowed: [.hours, .minutes, .seconds], width: .wide))
  }

  public var videoRoute: PutioVideoRoute {
    PutioVideoRoute(id: fileID, parentID: parentID, title: name)
  }

  public var audioRoute: PutioAudioRoute {
    PutioAudioRoute(id: fileID, parentID: parentID, title: name)
  }
}
@MainActor
public final class PutioContinueWatchingStore {
  private let defaults: UserDefaults
  private let key: String

  public init(defaults: UserDefaults = .standard, accountID: Int) {
    self.defaults = defaults
    key = Self.key(accountID: accountID)
  }

  public func read() -> [PutioContinueWatchingEntry] {
    guard let data = defaults.data(forKey: key),
      let entries = try? JSONDecoder().decode([PutioContinueWatchingEntry].self, from: data)
    else { return [] }
    return entries.filter { $0.fileID.rawValue > 0 && !$0.name.isEmpty }
  }

  public func write(_ entries: [PutioContinueWatchingEntry]) {
    guard let data = try? JSONEncoder().encode(entries) else { return }
    defaults.set(data, forKey: key)
  }

  public static func clear(defaults: UserDefaults = .standard, accountID: Int) {
    defaults.removeObject(forKey: key(accountID: accountID))
  }

  private static func key(accountID: Int) -> String {
    "putio.files.continue-watching.\(accountID)"
  }
}
/// Continue playing: at most 10 videos and audio files this device left in
/// progress, newest first. The server's `start_from` wins on reconcile, which
/// runs at most every 15 minutes.
@MainActor
@Observable
public final class PutioContinueWatchingModel {
  public static let limit = 10
  public static let reconcileInterval: TimeInterval = 15 * 60

  public private(set) var entries: [PutioContinueWatchingEntry]

  private struct Media {
    let kind: PutioContinueWatchingEntry.Kind
    let parentID: PutioFileID
    let name: String
    let durationSeconds: Double
  }

  @ObservationIgnored private var media: [PutioFileID: Media] = [:]
  @ObservationIgnored private let store: PutioContinueWatchingStore
  @ObservationIgnored private let clock: @MainActor () -> Date
  @ObservationIgnored private var reconciledAt: Date?
  @ObservationIgnored public private(set) var rule: PutioPlayedRule

  public init(
    store: PutioContinueWatchingStore, rule: PutioPlayedRule = .default,
    clock: @escaping @MainActor () -> Date = { .now }
  ) {
    self.store = store
    self.rule = rule
    self.clock = clock
    entries = Self.ordered(store.read().filter { Self.isInProgress($0, under: rule) })
  }

  /// Applies the account's threshold; entries now played leave.
  public func setRule(_ rule: PutioPlayedRule) {
    guard rule != self.rule else { return }
    self.rule = rule
    update(entries.filter { Self.isInProgress($0, under: rule) })
  }

  public func audioOpened(_ track: PutioAudioTrack, durationSeconds: Int) {
    opened(
      fileID: track.id, kind: .audio, parentID: track.parentID, name: track.title,
      durationSeconds: Double(durationSeconds))
  }

  public func opened(
    fileID: PutioFileID, kind: PutioContinueWatchingEntry.Kind = .video, parentID: PutioFileID,
    name: String, durationSeconds: Double
  ) {
    guard durationSeconds.isFinite, durationSeconds > 0 else { return }
    media[fileID] = Media(
      kind: kind, parentID: parentID, name: name, durationSeconds: durationSeconds)
    update(
      entries.map {
        guard $0.fileID == fileID else { return $0 }
        var entry = $0
        entry.durationSeconds = durationSeconds
        return entry
      })
  }

  public func positionSaved(fileID: PutioFileID, seconds: Int) {
    let existing = entries.first { $0.fileID == fileID }
    guard
      let known = media[fileID]
        ?? existing.map({
          Media(
            kind: $0.kind, parentID: $0.parentID, name: $0.name,
            durationSeconds: $0.durationSeconds)
        })
    else { return }
    let others = entries.filter { $0.fileID != fileID }
    if rule.isInProgress(positionSeconds: seconds, durationSeconds: known.durationSeconds) {
      let entry = PutioContinueWatchingEntry(
        fileID: fileID, kind: known.kind, parentID: known.parentID, name: known.name,
        positionSeconds: seconds, durationSeconds: known.durationSeconds, watchedAt: clock())
      update([entry] + others)
    } else if existing != nil {
      update(others)
    }
  }

  public func removeAll() {
    media = [:]
    update([])
  }

  public func remove(_ fileID: PutioFileID) {
    media[fileID] = nil
    update(entries.filter { $0.fileID != fileID })
  }

  /// A file marked played or unplayed leaves at once.
  public func follow(_ changes: AsyncStream<PutioWatchedChange>) async {
    for await change in changes where change.isMark {
      update(entries.filter { $0.fileID != change.fileID })
    }
  }

  /// Reconciles unless the last pass started under 15 minutes ago.
  public func reconcileIfDue(
    loadFile: @MainActor (PutioFileID) async throws -> PutioFileItem,
    markPlayed: @MainActor (PutioFileID) async throws -> Void,
    keepsLocalPosition: @MainActor (PutioFileID) -> Bool = { _ in false }
  ) async {
    let now = clock()
    if let reconciledAt, now.timeIntervalSince(reconciledAt) < Self.reconcileInterval { return }
    reconciledAt = now
    await reconcile(
      loadFile: loadFile, markPlayed: markPlayed, keepsLocalPosition: keepsLocalPosition)
  }

  /// One `files.get` per entry. A played, missing or deleted file leaves; a
  /// server position past the threshold writes 1 and leaves.
  public func reconcile(
    loadFile: @MainActor (PutioFileID) async throws -> PutioFileItem,
    markPlayed: @MainActor (PutioFileID) async throws -> Void,
    keepsLocalPosition: @MainActor (PutioFileID) -> Bool = { _ in false }
  ) async {
    for read in entries {
      guard !Task.isCancelled else { return }
      do {
        let item = try await loadFile(read.fileID)
        guard entries.contains(read) else { continue }
        let keepsPosition = keepsLocalPosition(read.fileID)
        if !keepsPosition,
          rule.isPastThreshold(
            positionSeconds: item.resumePositionSeconds, durationSeconds: read.durationSeconds)
        {
          try await markPlayed(read.fileID)
          guard entries.contains(read) else { continue }
        }
        refresh(read, from: item, keepsPosition: keepsPosition)
      } catch let error as PutioRuntimeError where error == .notFound {
        guard entries.contains(where: { $0.fileID == read.fileID }) else { continue }
        media[read.fileID] = nil
        update(entries.filter { $0.fileID != read.fileID })
      } catch {
        continue
      }
    }
  }

  private func refresh(
    _ entry: PutioContinueWatchingEntry, from item: PutioFileItem, keepsPosition: Bool
  ) {
    let position = keepsPosition ? entry.positionSeconds : item.resumePositionSeconds
    guard
      item.tracksPlayed,
      rule.isInProgress(positionSeconds: position, durationSeconds: entry.durationSeconds)
    else {
      media[entry.fileID] = nil
      update(entries.filter { $0.fileID != entry.fileID })
      return
    }
    update(
      entries.map {
        guard $0.fileID == entry.fileID else { return $0 }
        var refreshed = $0
        refreshed.name = item.name
        refreshed.parentID = item.parentID
        refreshed.positionSeconds = position
        return refreshed
      })
  }

  private static func isInProgress(
    _ entry: PutioContinueWatchingEntry, under rule: PutioPlayedRule
  ) -> Bool {
    rule.isInProgress(
      positionSeconds: entry.positionSeconds, durationSeconds: entry.durationSeconds)
  }

  private func update(_ next: [PutioContinueWatchingEntry]) {
    let kept = Self.ordered(next)
    guard kept != entries else { return }
    entries = kept
    store.write(kept)
  }

  private static func ordered(_ entries: [PutioContinueWatchingEntry])
    -> [PutioContinueWatchingEntry]
  {
    Array(entries.sorted { $0.watchedAt > $1.watchedAt }.prefix(limit))
  }
}
