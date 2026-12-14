import AVFoundation
import Foundation
import Observation
import PutioCore

typealias PutioOfflineResolve =
  @MainActor @Sendable (PutioFileID, PutioOfflineItem.Kind) async throws -> PutioPlaybackResolution
typealias PutioOfflineConversionStart = @MainActor @Sendable (PutioFileID) async throws -> Void
typealias PutioOfflineConversionStatus =
  @MainActor @Sendable (PutioFileID) async throws -> PutioVideoConversionStatus
typealias PutioOfflinePositionReport = @MainActor @Sendable (PutioFileID, Int) async throws -> Void
typealias PutioOfflinePackageDeletion = @Sendable ([URL]) async -> Void
typealias PutioOfflinePackageMeasure = @Sendable (URL) async -> Int64
typealias PutioOfflineWatchedStatus = @MainActor @Sendable (PutioFileID) async throws -> Bool

@MainActor
@Observable
final class PutioOfflineQueue {
  nonisolated static let defaultConcurrencyLimit = 3
  nonisolated static let concurrencyLimits = [1, 2, 3, 4]
  nonisolated static let watchedRefreshBatch = 20
  nonisolated static let watchedRefreshInterval: Duration = .seconds(300)

  private(set) var items: [PutioOfflineItem] = []
  private struct Removal {
    let id = UUID()
    let item: PutioOfflineItem
  }

  private var removals: [Removal] = []
  var removing: [PutioOfflineItem] { removals.map(\.item) }
  private(set) var concurrencyLimit: Int
  private(set) var storedBytes: Int64 = 0
  private(set) var availableBytes: Int64 = 0
  /// The first queue write that failed since the last retry or dismissal.
  private(set) var persistenceFailure: PutioOfflinePersistenceFailure?
  /// Advanced by every report, including one equal to a failure a retry
  /// just cleared, so the screen can present it again.
  private(set) var persistenceFailureReports: UInt64 = 0

  @ObservationIgnored private let store: PutioOfflineStore
  @ObservationIgnored private let engine: any PutioOfflineDownloadEngine
  @ObservationIgnored private let resolve: PutioOfflineResolve
  @ObservationIgnored private let resolveOriginal: PutioOfflineOriginalResolve
  @ObservationIgnored private let fetchSubtitle: PutioOfflineSubtitleFetch
  @ObservationIgnored private let readOriginalTracks: PutioOfflineOriginalTrackReader
  @ObservationIgnored private let startConversion: PutioOfflineConversionStart
  @ObservationIgnored private let conversionStatus: PutioOfflineConversionStatus
  @ObservationIgnored private let reportPosition: PutioOfflinePositionReport
  @ObservationIgnored private let reportQueuedPosition: PutioOfflinePositionReport
  @ObservationIgnored private let playedRule: @MainActor () -> PutioPlayedRule
  @ObservationIgnored private let conversionPollInterval: Duration
  @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
  @ObservationIgnored private let availableStorage: @MainActor () -> Int64
  @ObservationIgnored private let fileManager: FileManager
  @ObservationIgnored private let readTracks: PutioOfflineTrackReader
  @ObservationIgnored private let isPlayable: PutioOfflinePlayabilityCheck
  @ObservationIgnored private let packageExists: @MainActor (String) -> Bool
  @ObservationIgnored private let notifyCompletion: @MainActor (PutioOfflineItem) -> Void
  @ObservationIgnored private let reportFailure: @MainActor (PutioDiagnosticReport) -> Void
  @ObservationIgnored private let notifyFailure:
    @MainActor (PutioOfflineItem, PutioOfflineFailure) -> Void
  @ObservationIgnored private let isLive: @MainActor () -> Bool
  @ObservationIgnored private let isSessionConfirmed: @MainActor () -> Bool
  @ObservationIgnored private let playbackURL: @MainActor (String) -> URL
  @ObservationIgnored private let deletePackages: PutioOfflinePackageDeletion?
  @ObservationIgnored private let measurePackage: PutioOfflinePackageMeasure?
  @ObservationIgnored private let watchedStatus: PutioOfflineWatchedStatus?
  @ObservationIgnored private var watchedEpochs: [PutioFileID: Int] = [:]
  @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
  @ObservationIgnored private var watchedRefreshStarted: ContinuousClock.Instant?
  @ObservationIgnored private var watchedChecks: [PutioFileID: UInt64] = [:]
  @ObservationIgnored private var watchedCheckSequence: UInt64 = 0
  @ObservationIgnored private var removalGeneration = 0
  private(set) var isOnline = true
  @ObservationIgnored private var networkMonitor: PutioOfflineNetworkMonitor?
  /// A worker is identified by its token so a cancelled worker's cleanup
  /// never clears a successor that pause-then-resume already started.
  private struct Worker {
    let token: UUID
    let task: Task<Void, Never>
  }

  @ObservationIgnored private var workers: [PutioFileID: Worker] = [:]
  /// File ids whose engine task is suspended and can be resumed in place.
  @ObservationIgnored private var suspended: Set<PutioFileID> = []
  @ObservationIgnored private var streamEstimated: Set<PutioFileID> = []
  @ObservationIgnored private var lostToNetwork: Set<PutioFileID> = []
  /// Suspended tasks the user asked to resume while every slot was busy.
  private var resumeWhenFree: [PutioFileID] = []
  /// Items whose package is being read for completion; a second completion
  /// signal for the same item (replay plus restore) is ignored.
  @ObservationIgnored private var completing: Set<PutioFileID> = []
  /// Bumped by resume, retry, and remove so a completion read that started
  /// before the user acted cannot commit a stale package.
  @ObservationIgnored private var completionEpoch: [PutioFileID: UInt64] = [:]

  func isWaitingForSlot(_ fileID: PutioFileID) -> Bool {
    resumeWhenFree.contains(fileID)
  }

  var slotWaiters: Set<PutioFileID> { Set(resumeWhenFree) }
  @ObservationIgnored private var restored = false
  @ObservationIgnored private var awaitsRestore = false
  @ObservationIgnored private var syncTask: Task<Void, Never>?
  @ObservationIgnored private var syncGeneration: UInt64 = 0
  @ObservationIgnored private var watchedTask: Task<Void, Never>?

  init(
    store: PutioOfflineStore,
    engine: any PutioOfflineDownloadEngine,
    conversionPollInterval: Duration = .seconds(3),
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    availableStorage: @escaping @MainActor () -> Int64 = PutioOfflineQueue.deviceAvailableBytes,
    fileManager: FileManager = .default,
    readTracks: @escaping PutioOfflineTrackReader = {
      await PutioOfflineQueue.storedTracks(at: $0)
    },
    notifyCompletion: @escaping @MainActor (PutioOfflineItem) -> Void = { _ in },
    notifyFailure: @escaping @MainActor (PutioOfflineItem, PutioOfflineFailure) -> Void = {
      _, _ in
    },
    reportFailure: @escaping @MainActor (PutioDiagnosticReport) -> Void = { _ in },
    isPlayable: @escaping PutioOfflinePlayabilityCheck = {
      await PutioOfflineQueue.assetIsPlayable(at: $0)
    },
    packageExists: (@MainActor (String) -> Bool)? = nil,
    resolve: @escaping PutioOfflineResolve,
    resolveOriginal: @escaping PutioOfflineOriginalResolve = { _ in
      throw PutioRuntimeError.invalidResponse
    },
    fetchSubtitle: @escaping PutioOfflineSubtitleFetch = {
      try await PutioOfflineOriginalPackage.fetchSubtitle($0)
    },
    readOriginalTracks: @escaping PutioOfflineOriginalTrackReader = {
      await PutioOfflineOriginalPackage.storedTracks(in: $0, name: $1)
    },
    startConversion: @escaping PutioOfflineConversionStart,
    conversionStatus: @escaping PutioOfflineConversionStatus,
    reportPosition: @escaping PutioOfflinePositionReport,
    reportQueuedPosition: PutioOfflinePositionReport? = nil,
    playedRule: @escaping @MainActor () -> PutioPlayedRule = { .default },
    isLive: @escaping @MainActor () -> Bool = { true },
    isSessionConfirmed: @escaping @MainActor () -> Bool = { true },
    playbackURL: @escaping @MainActor (String) -> URL = PutioOfflineQueue.localURL(for:),
    deletePackages: PutioOfflinePackageDeletion? = nil,
    measurePackage: PutioOfflinePackageMeasure? = nil,
    watchedChanges: AsyncStream<PutioWatchedChange>? = nil,
    watchedStatus: PutioOfflineWatchedStatus? = nil,
    now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
  ) {
    self.store = store
    self.engine = engine
    self.conversionPollInterval = conversionPollInterval
    self.sleep = sleep
    self.availableStorage = availableStorage
    self.fileManager = fileManager
    self.readTracks = readTracks
    self.notifyCompletion = notifyCompletion
    self.notifyFailure = notifyFailure
    self.reportFailure = reportFailure
    self.isPlayable = isPlayable
    self.packageExists =
      packageExists ?? { [fileManager] in
        fileManager.fileExists(atPath: PutioOfflineQueue.localURL(for: $0).path)
      }
    self.resolve = resolve
    self.resolveOriginal = resolveOriginal
    self.fetchSubtitle = fetchSubtitle
    self.readOriginalTracks = readOriginalTracks
    self.startConversion = startConversion
    self.conversionStatus = conversionStatus
    self.reportPosition = reportPosition
    self.reportQueuedPosition = reportQueuedPosition ?? reportPosition
    self.playedRule = playedRule
    self.isLive = isLive
    self.isSessionConfirmed = isSessionConfirmed
    self.playbackURL = playbackURL
    self.deletePackages = deletePackages
    self.measurePackage = measurePackage
    self.watchedStatus = watchedStatus
    self.now = now
    try? store.excludeFromBackup(fileManager: fileManager)
    let loaded = store.load()
    items = loaded.items
    concurrencyLimit = loaded.concurrencyLimit
    resumeWhenFree = loaded.waitingForSlot
    awaitsRestore = !resumeWhenFree.isEmpty
    // Queues written before the sidecar existed are its only record.
    recordPackages(at: items.compactMap(\.localPath))
    engine.onProgress = { [weak self] id, progress in self?.engineProgressed(id, progress) }
    engine.onLocation = { [weak self] id, url in self?.engineLocated(id, url) }
    engine.onFinished = { [weak self] id, error in self?.engineFinished(id, error) }
    engine.onCancelled = { [weak self] id in self?.engineCancelled(id) }
    engine.onPersistenceFailure = { [weak self] error in self?.writeFailed(error) }
    recomputeStorage()
    if let watchedChanges {
      watchedTask = Task { @MainActor [weak self] in
        for await change in watchedChanges {
          if change.isMark {
            self?.markWatched(fileID: change.fileID, isWatched: change.isWatched)
          } else {
            self?.setWatched(fileID: change.fileID, isWatched: change.isWatched)
          }
        }
      }
    }
  }

  /// Important-usage capacity first; the simulator reports it as zero, so
  /// fall back to the plain volume capacity before treating the disk as full.
  static func deviceAvailableBytes() -> Int64 {
    let home = URL(fileURLWithPath: NSHomeDirectory())
    let values = try? home.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
      return important
    }
    return Int64(values?.volumeAvailableCapacity ?? 0)
  }

  // MARK: Lifecycle

  func stopForRemoval() {
    for worker in workers.values { worker.task.cancel() }
    workers.removeAll()
    syncTask?.cancel()
    for item in items { engine.cancel(fileID: item.id) }
    stop()
    for path in unrecordedPackages { removePackage(at: path) }
  }

  /// Called when the shell leaves the account, on sign-out or account switch.
  /// The system keeps the transfers, so the next shell for this account
  /// reclaims them through `restore()`.
  func stop() {
    watchedTask?.cancel()
    watchedTask = nil
    networkMonitor?.cancel()
    networkMonitor = nil
    engine.stop()
  }

  func observeNetwork() {
    guard networkMonitor == nil else { return }
    networkMonitor = PutioOfflineNetworkMonitor { [weak self] online in
      self?.setOnline(online)
    }
  }

  func setOnline(_ online: Bool) {
    guard online != isOnline else { return }
    isOnline = online
    var changed = false
    for index in items.indices {
      switch items[index].stage {
      case .downloading(let progress) where !online:
        items[index].stage = .waitingForNetwork(progress: progress)
        changed = true
      case .waitingForNetwork(let progress) where online:
        items[index].stage =
          lostToNetwork.remove(items[index].id) == nil ? .downloading(progress: progress) : .queued
        changed = true
      default:
        break
      }
    }
    if changed { persist() }
    schedule()
    if online { Task { await syncPendingPositions() } }
  }

  /// Starts the downloads that waited for put.io to confirm the session.
  func sessionConfirmed() {
    guard restored else { return }
    schedule()
  }

  /// Reconnects tasks the system kept alive and re-queues everything else
  /// that was mid-flight when the app died.
  func restore() async {
    guard isLive(), !restored else { return }
    restored = true
    awaitsRestore = true
    let alive = Set(await engine.restoreTasks())
    guard isLive() else { return }
    var lostWaiters: [(PutioFileID, String)] = []
    for index in items.indices {
      if downloadsAudioAsAnAsset(items[index], alive: alive) {
        let fileID = items[index].id
        let held = !isWaitingForSlot(fileID) && isPaused(items[index].stage)
        resumeWhenFree.removeAll { $0 == fileID }
        items[index].stage = held ? .paused(progress: 0) : .queued
        engine.cancel(fileID: fileID)
        deleteLocalAsset(for: fileID)
        continue
      }
      switch items[index].stage {
      case .downloading(let progress) where !alive.contains(items[index].id),
        .waitingForNetwork(let progress) where !alive.contains(items[index].id):
        // Progress persists in 5% steps, so a whole package can read 0.95
        // while a 40% crash also left bytes on disk. The row pauses first;
        // only a package the player can open then counts as finished.
        items[index].stage = .paused(progress: progress)
        if let localPath = items[index].localPath {
          finishRestoredIfPlayable(fileID: items[index].id, localPath: localPath)
        }
      case .paused where !alive.contains(items[index].id) && isWaitingForSlot(items[index].id):
        if let localPath = items[index].localPath {
          lostWaiters.append((items[index].id, localPath))
        } else {
          resumeWhenFree.removeAll { $0 == items[index].id }
          items[index].stage = .queued
        }
      case .paused where !alive.contains(items[index].id):
        // A previous launch may have died between pausing and the probe;
        // a playable package still on disk finishes now.
        if let localPath = items[index].localPath {
          finishRestoredIfPlayable(fileID: items[index].id, localPath: localPath)
        }
      case .paused where alive.contains(items[index].id):
        // The system kept the task; it resumes in place instead of restarting.
        // A pause recorded before the task was attached never reached it.
        engine.pause(fileID: items[index].id)
        suspended.insert(items[index].id)
      case .waitingToConvert, .converting:
        items[index].stage = .queued
      case .completed where !(items[index].localPath.map { packageExists($0) } ?? false):
        deleteLocalAsset(for: items[index].id)
        items[index].stage = .missing
      case .completed
      where items[index].kind == .audio
        && items[index].localPath.map { $0.hasSuffix(".movpkg") } == true:
        deleteLocalAsset(for: items[index].id)
        items[index].stage = .missing
      default:
        break
      }
    }
    for (fileID, localPath) in lostWaiters {
      let playable = await packageIsFinished(fileID: fileID, localPath: localPath)
      guard isLive() else { return }
      guard isWaitingForSlot(fileID), case .paused = item(for: fileID)?.stage else { continue }
      resumeWhenFree.removeAll { $0 == fileID }
      if playable {
        complete(fileID: fileID, localPath: localPath)
      } else {
        update(fileID, persisting: false) { $0.stage = .queued }
      }
    }
    for item in inFlightItems.dropFirst(concurrencyLimit) { yieldSlot(item.id) }
    awaitsRestore = false
    persist()
    recomputeStorage()
    schedule()
  }

  private func downloadsAudioAsAnAsset(_ item: PutioOfflineItem, alive: Set<PutioFileID>) -> Bool {
    guard item.kind == .audio else { return false }
    switch item.stage {
    case .downloading:
      guard let localPath = item.localPath else { return true }
      return localPath != Self.relativePath(for: engine.originalDirectory(for: item.id))
    case .waitingForNetwork, .paused:
      guard let localPath = item.localPath else { return alive.contains(item.id) }
      return localPath != Self.relativePath(for: engine.originalDirectory(for: item.id))
    default:
      return false
    }
  }

  private func packageIsFinished(fileID: PutioFileID, localPath: String) async -> Bool {
    let url = Self.localURL(for: localPath)
    guard let item = item(for: fileID), item.storesPlainFile else { return await isPlayable(url) }
    return PutioOfflineOriginalPackage.finish(
      directory: url, name: item.name, fileManager: fileManager)
  }

  private func finishRestoredIfPlayable(fileID: PutioFileID, localPath: String) {
    Task { @MainActor [weak self] in
      guard let self, await packageIsFinished(fileID: fileID, localPath: localPath),
        self.isLive(),
        case .paused = self.item(for: fileID)?.stage
      else { return }
      complete(fileID: fileID, localPath: localPath)
    }
  }

  /// One completion per item: engine success and restore both land here.
  private func complete(fileID: PutioFileID, localPath: String) {
    guard isLive(), !completing.contains(fileID) else { return }
    completing.insert(fileID)
    let epoch = completionEpoch[fileID, default: 0]
    let url = Self.localURL(for: localPath)
    let readTracks = readTracks
    let readOriginalTracks = readOriginalTracks
    let stored = item(for: fileID)
    let original = stored.flatMap { $0.isOriginal ? $0.name : nil }
    let plainAudio = stored?.kind == .audio
    let fileManager = fileManager
    let measure = measurePackage
    Task { @MainActor [weak self] in
      let tracks: (audio: [PutioOfflineTrack], subtitles: [PutioOfflineTrack])
      if let original {
        tracks = await readOriginalTracks(url, original)
      } else if plainAudio {
        tracks = ([], [])
      } else {
        tracks = await readTracks(url)
      }
      let storedBytes =
        if let measure {
          await measure(url)
        } else {
          await Self.measuredSize(url, fileManager: fileManager)
        }
      guard let self else { return }
      completing.remove(fileID)
      // Resume, retry, or remove may have run during the read; only a row
      // that is still finishing this package commits.
      guard isLive(), completionEpoch[fileID, default: 0] == epoch,
        let index = items.firstIndex(where: { $0.id == fileID }),
        items[index].localPath == localPath, workers[fileID] == nil
      else { return }
      switch items[index].stage {
      case .downloading, .waitingForNetwork, .paused: break
      default: return
      }
      update(fileID) {
        $0.stage = .completed
        $0.completedAt = .now
        $0.storedBytes = storedBytes
        $0.storedAudioTracks = tracks.audio
        $0.storedSubtitleTracks = tracks.subtitles
      }
      recomputeStorage()
      if let completed = self.item(for: fileID) { notifyCompletion(completed) }
      schedule()
    }
  }

  func item(for fileID: PutioFileID) -> PutioOfflineItem? {
    items.first { $0.id == fileID }
  }

  func downloadState(for fileID: PutioFileID, on device: PutioDownloadDevice)
    -> PutioDownloadState
  {
    guard let item = item(for: fileID) else {
      return removals.contains { $0.item.id == fileID } ? .removing(on: device) : .idle
    }
    let positions = PutioOfflineSections(items, waitingForSlot: slotWaiters).queuePositions
    return item.downloadState(queuePosition: positions[fileID])
  }

  func perform(_ action: PutioDownloadAction, fileID: PutioFileID) {
    switch action {
    case .pause: pause(fileID: fileID)
    case .resume: resume(fileID: fileID)
    case .cancel: remove(fileIDs: [fileID])
    case .retry, .downloadAgain: retry(fileID: fileID)
    }
  }

  // MARK: Enqueue

  @discardableResult
  func enqueue(
    fileID: PutioFileID, parentID: PutioFileID, name: String, kind: PutioOfflineItem.Kind,
    estimatedBytes: Int64 = 0, playbackMethod: PutioPlaybackMethod? = nil,
    isWatched: Bool = false
  ) -> PutioOfflineItem {
    if let existing = item(for: fileID) { return existing }
    var item = PutioOfflineItem(
      id: fileID, parentID: parentID, name: name, kind: kind, createdAt: .now, stage: .queued,
      localPath: nil, storedBytes: 0, storedAudioTracks: [], storedSubtitleTracks: [],
      resumePositionSeconds: 0, pendingPositionSeconds: nil, estimatedBytes: estimatedBytes,
      playbackMethod: kind == .video ? playbackMethod ?? .standard : nil)
    item.isWatched = isWatched
    items.append(item)
    persist()
    schedule()
    return item
  }

  /// Mark as played or unplayed also resets the stored position, so the
  /// download starts over and saves nothing over the mark.
  func markWatched(fileID: PutioFileID, isWatched: Bool) {
    watchedEpochs[fileID, default: 0] += 1
    guard isLive(), let index = items.firstIndex(where: { $0.id == fileID }) else { return }
    items[index].isWatched = isWatched
    items[index].resumePositionSeconds = isWatched ? PutioPlayedRule.playedMarker : 0
    items[index].pendingPositionSeconds = nil
    persist()
  }

  var currentPlayedRule: PutioPlayedRule { playedRule() }

  func setWatched(fileID: PutioFileID, isWatched: Bool) {
    watchedEpochs[fileID, default: 0] += 1
    guard isLive(), let index = items.firstIndex(where: { $0.id == fileID }),
      items[index].pendingPositionSeconds == nil
    else { return }
    let position = items[index].resumePositionSeconds
    let resume =
      isWatched && !playedRule().isPlayed(startFrom: position)
      ? PutioPlayedRule.playedMarker : position
    guard items[index].isWatched != isWatched || resume != position else { return }
    items[index].isWatched = isWatched
    items[index].resumePositionSeconds = resume
    persist()
  }

  /// Reads put.io's played state for stored files, so changes made on
  /// another client or while the app was closed reach the stored flag. A
  /// position still waiting to sync, or a change seen meanwhile, wins. One
  /// pass reads at most `watchedRefreshBatch` videos, least recently read
  /// first, at most once per `watchedRefreshInterval`, and stops when put.io
  /// throttles or rejects the session.
  func refreshWatched() async {
    guard isLive(), isOnline, let watchedStatus else { return }
    let started = now()
    if let previous = watchedRefreshStarted, started - previous < Self.watchedRefreshInterval {
      return
    }
    watchedRefreshStarted = started
    let videos = items.filter { $0.pendingPositionSeconds == nil }.map(\.id)
    let batch = videos.enumerated()
      .sorted {
        (watchedChecks[$0.element] ?? 0, $0.offset) < (watchedChecks[$1.element] ?? 0, $1.offset)
      }
      .prefix(Self.watchedRefreshBatch)
      .map(\.element)
    for fileID in batch {
      let previousCheck = watchedChecks[fileID]
      watchedCheckSequence += 1
      watchedChecks[fileID] = watchedCheckSequence
      let epoch = watchedEpochs[fileID, default: 0]
      let isWatched: Bool
      do {
        isWatched = try await watchedStatus(fileID)
      } catch is CancellationError, PutioRuntimeError.rateLimited,
        PutioRuntimeError.authenticationRequired, PutioRuntimeError.sessionExpired
      {
        watchedChecks[fileID] = previousCheck
        return
      } catch {
        continue
      }
      guard isLive(), watchedEpochs[fileID, default: 0] == epoch,
        item(for: fileID)?.pendingPositionSeconds == nil
      else { continue }
      setWatched(fileID: fileID, isWatched: isWatched)
    }
  }

  // MARK: Controls

  func pause(fileID: PutioFileID) {
    guard hold(fileID) else { return }
    persist()
    schedule()
  }

  /// A suspended engine task resumes in place; anything else re-queues and
  /// goes through resolution again.
  func resume(fileID: PutioFileID) {
    guard release(fileID) else { return }
    persist()
    schedule()
  }

  var bulkAction: PutioOfflineBulkAction? {
    var held = false
    for item in items {
      switch item.stage {
      case .paused where !isWaitingForSlot(item.id): held = true
      case .queued, .waitingToConvert, .converting, .downloading, .waitingForNetwork,
        .waitingForStorage, .paused:
        return .pauseAll
      case .completed, .failed, .missing: continue
      }
    }
    return held ? .resumeAll : nil
  }

  func pauseAll() {
    let held = items.map(\.id).filter { hold($0) }
    guard !held.isEmpty else { return }
    persist()
    schedule()
  }

  func resumeAll() {
    let released = items.map(\.id).filter { fileID in
      guard !isWaitingForSlot(fileID) else { return false }
      return release(fileID)
    }
    guard !released.isEmpty else { return }
    persist()
    schedule()
  }

  private func hold(_ fileID: PutioFileID) -> Bool {
    guard let index = items.firstIndex(where: { $0.id == fileID }) else { return false }
    switch items[index].stage {
    case .downloading(let progress), .waitingForNetwork(let progress):
      if lostToNetwork.remove(fileID) == nil {
        engine.pause(fileID: fileID)
        suspended.insert(fileID)
      }
      items[index].stage = .paused(progress: progress)
    case .queued, .waitingToConvert, .converting, .waitingForStorage:
      workers[fileID]?.task.cancel()
      workers[fileID] = nil
      items[index].stage = .paused(progress: 0)
    case .paused where isWaitingForSlot(fileID):
      resumeWhenFree.removeAll { $0 == fileID }
    default:
      return false
    }
    return true
  }

  private func release(_ fileID: PutioFileID) -> Bool {
    guard let index = items.firstIndex(where: { $0.id == fileID }),
      case .paused(let progress) = items[index].stage
    else { return false }
    completionEpoch[fileID, default: 0] &+= 1
    if suspended.contains(fileID) {
      guard inFlightCount < concurrencyLimit else {
        // Every slot is busy; the item keeps its progress and resumes in
        // place as soon as one frees.
        if !resumeWhenFree.contains(fileID) { resumeWhenFree.append(fileID) }
        return true
      }
      suspended.remove(fileID)
      items[index].stage = transferStage(progress: progress)
      engine.resume(fileID: fileID)
    } else {
      items[index].stage = .queued
    }
    return true
  }

  func retry(fileID: PutioFileID) {
    guard isLive(), let index = items.firstIndex(where: { $0.id == fileID }) else { return }
    switch items[index].stage {
    case .failed(let failure) where failure.canRetry: break
    case .missing: break
    default: return
    }
    guard isOnline else {
      let connectionLost = PutioOfflineFailure.resolving(PutioRuntimeError.transient) ?? .download
      update(fileID) { $0.stage = .failed(connectionLost) }
      return
    }
    completionEpoch[fileID, default: 0] &+= 1
    items[index].stage = .queued
    persist()
    schedule()
  }

  func removeSaved(fileIDs: [PutioFileID]) -> Task<Void, Never>? {
    if isLive() {
      do {
        try store.save(
          items: items.filter { !fileIDs.contains($0.id) }, concurrencyLimit: concurrencyLimit,
          waitingForSlot: resumeWhenFree.filter { !fileIDs.contains($0) })
      } catch {
        return nil
      }
    }
    return remove(fileIDs: fileIDs)
  }

  @discardableResult
  func remove(fileIDs: [PutioFileID]) -> Task<Void, Never> {
    var leaving: [PutioOfflineItem] = []
    for fileID in fileIDs {
      completionEpoch[fileID, default: 0] &+= 1
      workers[fileID]?.task.cancel()
      workers[fileID] = nil
      suspended.remove(fileID)
      streamEstimated.remove(fileID)
      lostToNetwork.remove(fileID)
      resumeWhenFree.removeAll { $0 == fileID }
      engine.cancel(fileID: fileID)
      if let item = item(for: fileID) { leaving.append(item) }
    }
    items.removeAll { fileIDs.contains($0.id) }
    let entries = leaving.map { Removal(item: $0) }
    removals.append(contentsOf: entries)
    persist()
    recomputeStorage()
    schedule()
    let paths = leaving.compactMap(\.localPath)
    let generation = removalGeneration
    let deletion = deletePackages
    let fileManager = fileManager
    return Task { @MainActor [weak self] in
      let urls = paths.map(Self.localURL(for:))
      if let deletion {
        await deletion(urls)
      } else {
        await Self.deletePackages(urls, fileManager: fileManager)
      }
      guard let self else { return }
      let finished = Set(entries.map(\.id))
      removals.removeAll { finished.contains($0.id) }
      guard generation == removalGeneration, isLive() else { return }
      for path in paths where !fileManager.fileExists(atPath: Self.localURL(for: path).path) {
        forgetPackage(at: path)
      }
      recomputeStorage()
      schedule()
    }
  }

  @concurrent
  nonisolated static func deletePackages(_ urls: [URL], fileManager: FileManager) async {
    for url in urls { try? fileManager.removeItem(at: url) }
  }

  /// Ends every download and deletes the account's whole offline directory
  /// plus every tracked package, including media a quarantined queue file no
  /// longer references.
  func purgeAccountStorage() {
    for fileID in items.map(\.id) {
      completionEpoch[fileID, default: 0] &+= 1
      workers[fileID]?.task.cancel()
      workers[fileID] = nil
      engine.cancel(fileID: fileID)
      deleteLocalAsset(for: fileID)
    }
    suspended.removeAll()
    lostToNetwork.removeAll()
    resumeWhenFree.removeAll()
    items.removeAll()
    removalGeneration &+= 1
    removals.removeAll()
    let tracked = store.loadPackages().union(unrecordedPackages)
    let survivors = tracked.filter { relativePath in
      let url = Self.localURL(for: relativePath)
      try? fileManager.removeItem(at: url)
      return fileManager.fileExists(atPath: url.path)
    }
    // No queue file is written first: the directory goes as a whole. Only a
    // package that would not delete brings the sidecar back, for a retry.
    // Earlier failures are cleared only once the directory is gone; otherwise
    // the queue and record stay on disk and a retry rewrites them.
    persistenceFailure = nil
    if writing({
      do { try fileManager.removeItem(at: store.directory) } catch CocoaError.fileNoSuchFile {}
    }) {
      unrecordedPackages.removeAll()
      unforgottenPackages.removeAll()
    } else {
      let gone = tracked.subtracting(survivors)
      unforgottenPackages.formUnion(gone)
      unrecordedPackages.subtract(gone)
    }
    recordPackages(at: survivors)
    recomputeStorage()
  }

  func setConcurrencyLimit(_ limit: Int) {
    guard Self.concurrencyLimits.contains(limit) else { return }
    concurrencyLimit = limit
    if !awaitsRestore {
      for item in inFlightItems.dropFirst(limit) { yieldSlot(item.id) }
    }
    persist()
    schedule()
  }

  private func yieldSlot(_ fileID: PutioFileID) {
    guard let index = items.firstIndex(where: { $0.id == fileID }), !isPaused(items[index].stage)
    else { return }
    if lostToNetwork.remove(fileID) != nil {
      items[index].stage = .queued
      return
    }
    switch items[index].stage {
    case .downloading(let progress), .waitingForNetwork(let progress):
      engine.pause(fileID: fileID)
      suspended.insert(fileID)
      items[index].stage = .paused(progress: progress)
      if !resumeWhenFree.contains(fileID) { resumeWhenFree.append(fileID) }
    default:
      workers[fileID]?.task.cancel()
      workers[fileID] = nil
      items[index].stage = .queued
    }
  }

  // MARK: Playback

  /// The next downloaded video in the finished item's folder, in the name
  /// order the server also uses for successors. Only the queue is consulted,
  /// so the answer stands without network.
  func nextVideo(after fileID: PutioFileID) -> PutioNextVideo? {
    guard let completed = item(for: fileID) else { return nil }
    return
      items
      .filter {
        $0.kind == .video && $0.parentID == completed.parentID && $0.id != completed.id
          && $0.isPlayable && $0.name.localizedStandardCompare(completed.name) == .orderedDescending
      }
      .min { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      .map { PutioNextVideo(id: $0.id, parentID: $0.parentID, name: $0.name) }
  }

  func localSource(for fileID: PutioFileID) -> PutioPlaybackSource? {
    guard let item = item(for: fileID), item.isPlayable, let localPath = item.localPath else {
      return nil
    }
    let resume = item.pendingPositionSeconds ?? item.resumePositionSeconds
    let url = playbackURL(localPath)
    if item.kind == .audio {
      let isPackage = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
      return PutioPlaybackSource(
        url: isPackage ? PutioOfflineOriginalPackage.mediaURL(in: url, name: item.name) : url,
        startFromSeconds: resume, facts: .download(method: nil))
    }
    guard item.isOriginal else {
      return PutioPlaybackSource(
        url: url, startFromSeconds: resume, facts: .download(method: item.playbackMethod))
    }
    let fileURL = PutioOfflineOriginalPackage.mediaURL(in: url, name: item.name)
    if item.playsOriginalInAVPlayer {
      return PutioPlaybackSource(
        url: fileURL, startFromSeconds: resume, facts: .download(method: item.playbackMethod))
    }
    let stored = PutioOfflineOriginalPackage.playbackSubtitles(in: url)
    return PutioPlaybackSource.stored(
      fileURL: fileURL, startFromSeconds: resume, subtitles: stored.subtitles,
      defaultSubtitleKey: stored.defaultKey)
  }

  /// Records a position locally first, then forwards it. A failed forward
  /// stays pending until `syncPendingPositions` succeeds, which never
  /// replaces a played mark the server holds.
  func recordPosition(fileID: PutioFileID, seconds: Int) async {
    guard isLive(), let index = items.firstIndex(where: { $0.id == fileID }) else { return }
    items[index].resumePositionSeconds = seconds
    items[index].pendingPositionSeconds = seconds
    items[index].isWatched = playedRule().isPlayed(startFrom: seconds)
    watchedEpochs[fileID, default: 0] += 1
    persist()
    do {
      try await reportPosition(fileID, seconds)
      guard isLive(), let index = items.firstIndex(where: { $0.id == fileID }),
        items[index].pendingPositionSeconds == seconds
      else { return }
      items[index].pendingPositionSeconds = nil
      persist()
    } catch {}
  }

  var pendingPositionCount: Int { items.filter { $0.pendingPositionSeconds != nil }.count }

  /// A sync requested while one is running waits for it and then runs
  /// another pass, so a position recorded mid-sync is never skipped.
  func syncPendingPositions() async {
    guard isLive() else { return }
    // Waiters on one pass wake together; the first starts the follow-up and
    // the rest join it.
    if let running = syncTask {
      let generation = syncGeneration
      await running.value
      // Another waiter started our shared follow-up, which may already have
      // finished and cleared its task by the time this caller resumes.
      if syncGeneration != generation {
        if let followUp = syncTask { await followUp.value }
        return
      }
      if syncTask == running { syncTask = nil }
      guard isLive(), pendingPositionCount > 0 else { return }
    }
    let task = Task { @MainActor [weak self] in
      guard let self, isLive() else { return }
      for item in items where item.pendingPositionSeconds != nil {
        guard isLive() else { return }
        guard let seconds = item.pendingPositionSeconds else { continue }
        do {
          try await reportQueuedPosition(item.id, seconds)
          guard isLive() else { return }
          guard let index = items.firstIndex(where: { $0.id == item.id }),
            items[index].pendingPositionSeconds == seconds
          else { continue }
          items[index].pendingPositionSeconds = nil
        } catch {
          continue
        }
      }
      persist()
    }
    syncGeneration &+= 1
    syncTask = task
    await task.value
    // A waiter may already have replaced the pointer with its follow-up pass.
    if syncTask == task { syncTask = nil }
  }

  // MARK: Scheduling

  /// A worker resolving or converting occupies a slot before its item is
  /// marked downloading, so in-flight is workers plus engine-owned downloads.
  private var inFlightItems: [PutioOfflineItem] {
    items.filter { $0.isActive || workers[$0.id] != nil }
  }

  private var inFlightCount: Int { inFlightItems.count }

  private func schedule() {
    guard isLive(), !awaitsRestore else { return }
    var slots = max(0, concurrencyLimit - inFlightCount)
    var requeued = false
    resumeWhenFree.removeAll { fileID in
      guard let index = items.firstIndex(where: { $0.id == fileID }), isPaused(items[index].stage)
      else { return true }
      guard !suspended.contains(fileID), workers[fileID] == nil, !completing.contains(fileID)
      else { return false }
      items[index].stage = .queued
      requeued = true
      return true
    }
    if requeued { persist() }
    admitStorageWaiters()
    for item in items where slots > 0 {
      if resumeWhenFree.contains(item.id), case .paused(let progress) = item.stage {
        resumeWhenFree.removeAll { $0 == item.id }
        suspended.remove(item.id)
        update(item.id) { $0.stage = transferStage(progress: progress) }
        engine.resume(fileID: item.id)
        slots -= 1
        continue
      }
      guard isOnline, isSessionConfirmed(), item.stage == .queued, workers[item.id] == nil,
        !removals.contains(where: { $0.item.id == item.id })
      else { continue }
      slots -= 1
      let token = UUID()
      let task = Task { @MainActor [weak self] in
        await self?.process(fileID: item.id)
        guard let self, workers[item.id]?.token == token else { return }
        workers[item.id] = nil
        schedule()
      }
      workers[item.id] = Worker(token: token, task: task)
    }
  }

  private func process(fileID: PutioFileID) async {
    guard let index = items.firstIndex(where: { $0.id == fileID }) else { return }
    let item = items[index]
    streamEstimated.remove(fileID)
    do {
      try checkActiveWork()
      if item.storesPlainFile {
        try await downloadOriginal(item)
        return
      }
      var resolution = try await resolve(fileID, item.kind)
      try checkActiveWork()
      if case .conversionRequired = resolution {
        resolution = try await convert(fileID: fileID)
      }
      if item.kind == .video, case .ready(let source) = resolution {
        try checkActiveWork()
        guard let current = self.item(for: fileID), !isPaused(current.stage) else { return }
        let estimate = try await engine.estimatedBytes(url: source.url)
        try checkActiveWork()
        update(fileID) { $0.estimatedBytes = estimate }
        streamEstimated.insert(fileID)
      }
      // Every await above may have let pause or remove run; nothing below
      // touches the engine unless this worker still owns a live item.
      try checkActiveWork()
      guard let current = self.item(for: fileID), !isPaused(current.stage) else { return }
      guard case .ready(let source) = resolution else {
        fail(fileID, .conversion)
        return
      }
      let free = availableStorage()
      availableBytes = free
      // Other active downloads have not written their bytes yet; their
      // estimates come off the free space before this one is admitted.
      let reserved = reservedBytes(excluding: fileID)
      guard Self.fits(estimatedBytes: current.estimatedBytes, freeBytes: free - reserved) else {
        update(fileID) { $0.stage = .waitingForStorage }
        return
      }
      // A restart never reuses a package from an earlier attempt; the new
      // task writes to a fresh destination and the old bytes would leak.
      deleteLocalAsset(for: fileID)
      lostToNetwork.remove(fileID)
      update(fileID) {
        $0.stage = .downloading(progress: 0)
        $0.resumePositionSeconds = source.startFromSeconds
      }
      try await engine.start(fileID: fileID, url: source.url, title: item.name)
      guard isLive() else { return }
      // The engine's own awaits may have let pause or remove run; the queue
      // is the owner, so a task it no longer wants is cancelled here.
      if Task.isCancelled || self.item(for: fileID).map({ isPaused($0.stage) }) != false {
        // The pause raced the engine: nothing was suspended, so a later
        // Resume must re-queue rather than resume a task that is gone.
        engine.cancel(fileID: fileID)
        suspended.remove(fileID)
        return
      }
    } catch is CancellationError {
      // Cancellation before the engine started leaves nothing to cancel; a
      // successor worker may already own a task for this id.
      return
    } catch let error as PutioOfflineConversionError {
      guard isLive(), !Task.isCancelled else { return }
      fail(fileID, .conversion, after: error)
    } catch PutioRuntimeError.transient where !isOnline {
      guard isLive(), !Task.isCancelled else { return }
      update(fileID) {
        if case .paused = $0.stage { return }
        $0.stage = .queued
      }
    } catch {
      guard isLive(), !Task.isCancelled else { return }
      fail(
        fileID,
        PutioOfflineFailure.resolving(error)
          ?? PutioOfflineFailure(
            kind: .unexpected,
            message: String(localized: "put.io couldn’t prepare this file. Try again.")),
        after: error)
    }
  }

  private func downloadOriginal(_ item: PutioOfflineItem) async throws {
    let fileID = item.id
    let original: PutioOfflineOriginal
    if item.isOriginal {
      original = try await resolveOriginal(fileID)
    } else {
      guard case .ready(let source) = try await resolve(fileID, item.kind) else {
        try checkActiveWork()
        fail(fileID, .conversion)
        return
      }
      original = PutioOfflineOriginal(
        file: PutioFileDownloadSource(id: fileID, kind: .audio, name: item.name, url: source.url),
        subtitles: [], startFromSeconds: source.startFromSeconds)
    }
    try checkActiveWork()
    var subtitles: [(subtitle: PutioCastSubtitle, data: Data)] = []
    for subtitle in original.subtitles {
      let data = try await fetchSubtitle(subtitle.url)
      try checkActiveWork()
      subtitles.append((subtitle, data))
    }
    guard let current = self.item(for: fileID), !isPaused(current.stage) else { return }
    streamEstimated.insert(fileID)
    let free = availableStorage()
    availableBytes = free
    guard
      Self.fits(
        estimatedBytes: current.estimatedBytes, freeBytes: free - reservedBytes(excluding: fileID))
    else {
      update(fileID) { $0.stage = .waitingForStorage }
      return
    }
    deleteLocalAsset(for: fileID)
    let directory = engine.originalDirectory(for: fileID)
    try? fileManager.removeItem(at: directory)
    do {
      try PutioOfflineOriginalPackage.store(
        subtitles, defaultKey: original.defaultSubtitleKey, in: directory,
        fileManager: fileManager)
    } catch {
      try? fileManager.removeItem(at: directory)
      fail(
        fileID, PutioOfflinePersistenceFailure.isOutOfSpace(error) ? .storage : .download,
        after: error)
      return
    }
    let relativePath = Self.relativePath(for: directory)
    recordPackages(at: [relativePath])
    update(fileID) {
      $0.localPath = relativePath
      $0.stage = .downloading(progress: 0)
      $0.resumePositionSeconds = original.startFromSeconds
      if item.isOriginal {
        $0.enginePlaysOriginal = original.enginePlays
        $0.durationSeconds = original.durationSeconds
      }
    }
    try await engine.startOriginal(fileID: fileID, url: original.file.url)
    guard isLive() else { return }
    if Task.isCancelled || self.item(for: fileID).map({ isPaused($0.stage) }) != false {
      engine.cancel(fileID: fileID)
      suspended.remove(fileID)
    }
  }

  private func checkActiveWork() throws {
    try Task.checkCancellation()
    guard isLive() else { throw CancellationError() }
  }

  private func transferStage(progress: Double) -> PutioOfflineItem.Stage {
    isOnline ? .downloading(progress: progress) : .waitingForNetwork(progress: progress)
  }

  private func isPaused(_ stage: PutioOfflineItem.Stage) -> Bool {
    if case .paused = stage { return true }
    return false
  }

  static let minimumFreeBytes: Int64 = 200 * 1024 * 1024

  static func fits(estimatedBytes: Int64, freeBytes: Int64) -> Bool {
    estimatedBytes + minimumFreeBytes <= freeBytes
  }

  private func convert(fileID: PutioFileID) async throws -> PutioPlaybackResolution {
    try checkActiveWork()
    update(fileID) { $0.stage = .waitingToConvert }
    try await startConversion(fileID)
    while true {
      try checkActiveWork()
      let status = try await conversionStatus(fileID)
      // The await may have let pause run; a paused row is never overwritten.
      try checkActiveWork()
      switch status {
      case .queued:
        update(fileID) { $0.stage = .waitingToConvert }
      case .converting(let progress):
        update(fileID) { $0.stage = .converting(progress: progress) }
      case .completed:
        return try await resolve(fileID, .video)
      case .failed, .unavailable:
        throw PutioOfflineConversionError()
      }
      try await sleep(conversionPollInterval)
    }
  }

  /// Progress persists at 5% steps so a kill mid-download restores close to
  /// where it was without rewriting the document on every callback.
  private func engineProgressed(_ fileID: PutioFileID, _ progress: Double) {
    guard let index = items.firstIndex(where: { $0.id == fileID }) else { return }
    let previous: Double
    switch items[index].stage {
    case .downloading(let value):
      previous = value
    case .waitingForNetwork:
      update(fileID) { $0.stage = .downloading(progress: progress) }
      return
    default:
      return
    }
    let persisting = Int(progress * 20) != Int(previous * 20) || progress >= 1
    update(fileID, persisting: persisting) { $0.stage = .downloading(progress: progress) }
  }

  /// A cancellation the queue did not ask for (system, replaced task) must
  /// not leave a downloading row with no task behind it.
  private func engineCancelled(_ fileID: PutioFileID) {
    suspended.remove(fileID)
    lostToNetwork.remove(fileID)
    // A waiter whose task is gone can no longer resume in place; it goes
    // back through the queue like any other paused item.
    if resumeWhenFree.contains(fileID) {
      resumeWhenFree.removeAll { $0 == fileID }
      update(fileID) { $0.stage = .queued }
      schedule()
      return
    }
    guard let index = items.firstIndex(where: { $0.id == fileID }), workers[fileID] == nil
    else { return }
    switch items[index].stage {
    case .downloading(let progress), .waitingForNetwork(let progress):
      items[index].stage = .paused(progress: progress)
    default:
      return
    }
    persist()
    schedule()
  }

  /// The package is tracked before the item is. A location for an item the
  /// queue no longer lists (removed, purged, or lost to a quarantined queue)
  /// can never be played, so its task ends and the package goes now; only a
  /// failed delete is tracked, for the next purge, so a purged account
  /// directory is not recreated.
  private func engineLocated(_ fileID: PutioFileID, _ url: URL) {
    let relativePath = Self.relativePath(for: url)
    guard items.contains(where: { $0.id == fileID }) else {
      engine.cancel(fileID: fileID)
      try? fileManager.removeItem(at: url)
      if fileManager.fileExists(atPath: url.path) { recordPackages(at: [relativePath]) }
      return
    }
    recordPackages(at: [relativePath])
    update(fileID) { $0.localPath = relativePath }
  }

  /// `suspend()` on an AVAssetDownloadTask does not stop a transfer that is
  /// already finishing. A success that lands on a paused row is real: the
  /// package exists, so it completes rather than being thrown away.
  private func engineFinished(_ fileID: PutioFileID, _ error: Error?) {
    guard let index = items.firstIndex(where: { $0.id == fileID }) else {
      try? fileManager.removeItem(at: engine.originalDirectory(for: fileID))
      return
    }
    suspended.remove(fileID)
    if error != nil, isWaitingForSlot(fileID) {
      resumeWhenFree.removeAll { $0 == fileID }
      deleteLocalAsset(for: fileID)
      update(fileID) { $0.stage = .queued }
      schedule()
      return
    }
    if let error {
      if case .paused = items[index].stage { return }
      if (error as? URLError)?.code == .cancelled { return }
      let outOfSpace = (error as NSError).code == NSFileWriteOutOfSpaceError
      if !isOnline, !outOfSpace {
        deleteLocalAsset(for: fileID)
        lostToNetwork.insert(fileID)
        update(fileID) { $0.stage = .waitingForNetwork(progress: $0.progress) }
        return
      }
      let failure: PutioOfflineFailure = outOfSpace ? .storage : .download
      deleteLocalAsset(for: fileID)
      fail(fileID, failure, after: error)
      schedule()
      return
    }
    guard let localPath = items[index].localPath else {
      fail(fileID, .download)
      schedule()
      return
    }
    switch items[index].stage {
    case .downloading, .waitingForNetwork, .paused: break
    default: return
    }
    if items[index].storesPlainFile,
      !PutioOfflineOriginalPackage.finish(
        directory: Self.localURL(for: localPath), name: items[index].name,
        fileManager: fileManager)
    {
      deleteLocalAsset(for: fileID)
      fail(fileID, .download)
      schedule()
      return
    }
    complete(fileID: fileID, localPath: localPath)
  }

  /// Partial packages from failed or abandoned downloads are removed so they
  /// neither leak nor count toward the accounting.
  private func deleteLocalAsset(for fileID: PutioFileID) {
    guard let index = items.firstIndex(where: { $0.id == fileID }),
      let localPath = items[index].localPath
    else { return }
    removePackage(at: localPath)
    items[index].localPath = nil
    items[index].storedBytes = 0
  }

  /// The sidecar forgets a package only once it is gone, so a delete that
  /// fails while a task still holds the directory is retried by a purge.
  private func removePackage(at relativePath: String) {
    let url = Self.localURL(for: relativePath)
    try? fileManager.removeItem(at: url)
    if !fileManager.fileExists(atPath: url.path) { forgetPackage(at: relativePath) }
  }

  /// Package record changes a failed write left undone, for the retry.
  @ObservationIgnored private var unrecordedPackages: Set<String> = []
  @ObservationIgnored private var unforgottenPackages: Set<String> = []

  private func recordPackages(at relativePaths: some Collection<String>) {
    unforgottenPackages.subtract(relativePaths)
    if writing({ try store.recordPackages(at: relativePaths) }) {
      unrecordedPackages.subtract(relativePaths)
    } else {
      unrecordedPackages.formUnion(relativePaths)
    }
  }

  private func forgetPackage(at relativePath: String) {
    unrecordedPackages.remove(relativePath)
    if writing({ try store.forgetPackage(at: relativePath) }) {
      unforgottenPackages.remove(relativePath)
    } else {
      unforgottenPackages.insert(relativePath)
    }
  }

  func refreshStorage() {
    recomputeStorage()
    schedule()
  }

  private func admitStorageWaiters() {
    guard items.contains(where: { $0.stage == .waitingForStorage }) else { return }
    let free = availableStorage()
    availableBytes = free
    var room = free - reservedBytes(excluding: nil)
    var admitted = false
    for index in items.indices where items[index].stage == .waitingForStorage {
      let estimate = items[index].estimatedBytes
      guard Self.fits(estimatedBytes: estimate, freeBytes: room) else { continue }
      items[index].stage = .queued
      room -= estimate
      admitted = true
    }
    if admitted { persist() }
  }

  private func reservedBytes(excluding fileID: PutioFileID?) -> Int64 {
    inFlightItems
      .filter { $0.id != fileID && reservesEstimate($0) }
      .map { max(0, $0.estimatedBytes - $0.storedBytes) }
      .reduce(0, +)
  }

  private func reservesEstimate(_ item: PutioOfflineItem) -> Bool {
    if item.kind == .audio { return true }
    if case .downloading = item.stage { return true }
    return streamEstimated.contains(item.id)
  }

  /// A failure that lands after the user paused keeps the pause; the retry
  /// path re-queues from there.
  private func fail(
    _ fileID: PutioFileID, _ failure: PutioOfflineFailure, after error: (any Error)? = nil
  ) {
    var newlyFailed = false
    update(fileID) {
      if case .paused = $0.stage { return }
      if case .failed = $0.stage {} else { newlyFailed = true }
      if case .downloading(let progress) = $0.stage {
        $0.failedProgress = progress
      } else {
        $0.failedProgress = nil
      }
      $0.stage = .failed(failure)
    }
    guard newlyFailed, isLive(), let failed = item(for: fileID) else { return }
    reportFailure(.offlineDownload(failure.kind.rawValue, error))
    notifyFailure(failed, failure)
  }

  private func update(
    _ fileID: PutioFileID, persisting: Bool = true, _ change: (inout PutioOfflineItem) -> Void
  ) {
    guard let index = items.firstIndex(where: { $0.id == fileID }) else { return }
    change(&items[index])
    if persisting { persist() }
  }

  /// Returns whether the document reached disk.
  @discardableResult
  private func persist() -> Bool {
    // A queue outlived by its session never writes; the next shell owns the document.
    guard isLive() else { return false }
    return writing {
      try store.save(
        items: items, concurrencyLimit: concurrencyLimit, waitingForSlot: resumeWhenFree)
    }
  }

  /// Store writes never throw at their call sites; a failure is kept for the
  /// Downloads screen, which offers the retry.
  @discardableResult
  private func writing(_ write: () throws -> Void) -> Bool {
    do {
      try write()
      return true
    } catch {
      writeFailed(error)
      return false
    }
  }

  private func report(_ failure: PutioOfflinePersistenceFailure) {
    persistenceFailure = failure
    persistenceFailureReports &+= 1
  }

  private func writeFailed(_ error: Error) {
    if persistenceFailure == nil {
      report(.unsaved(outOfSpace: PutioOfflinePersistenceFailure.isOutOfSpace(error)))
    }
  }

  /// Writes the package record, the queue, and the engine's journal again
  /// after a failed write.
  func retryPersisting() {
    persistenceFailure = nil
    guard isLive() else { return }
    let recording = unrecordedPackages.union(items.compactMap(\.localPath))
    let forgetting = unforgottenPackages.subtracting(recording)
    guard
      writing({ try store.updatePackages(recording: recording, forgetting: forgetting) })
    else { return }
    unrecordedPackages.removeAll()
    unforgottenPackages.removeAll()
    guard persist() else { return }
    writing { try engine.retryPersisting() }
  }

  func dismissPersistenceFailure() {
    persistenceFailure = nil
  }

  private func recomputeStorage() {
    storedBytes = items.map(\.storedBytes).reduce(0, +)
    availableBytes = availableStorage()
  }

  // MARK: Paths

  /// Stored relative to the app container so a reinstall or the
  /// `/.nofollow/` prefix AVFoundation reports does not orphan items.
  static func relativePath(for url: URL) -> String {
    let components = url.standardizedFileURL.pathComponents
    guard
      let application = components.indices.first(where: { index in
        index >= 2 && components[index] == "Application" && components[index - 1] == "Data"
          && components[index - 2] == "Containers"
      }), components.count > application + 2
    else { return url.standardizedFileURL.path }
    return components[(application + 2)...].joined(separator: "/")
  }

  static func localURL(for relativePath: String) -> URL {
    relativePath.hasPrefix("/")
      ? URL(fileURLWithPath: relativePath)
      : URL(fileURLWithPath: NSHomeDirectory()).appending(path: relativePath)
  }

  /// An HLS package holds thousands of segments; walking it stays off the main actor.
  @concurrent
  nonisolated static func measuredSize(_ url: URL, fileManager: FileManager) async -> Int64 {
    directorySize(url, fileManager: fileManager)
  }

  nonisolated static func directorySize(_ url: URL, fileManager: FileManager) -> Int64 {
    let values = try? url.resourceValues(
      forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey])
    // A plain file gets an empty enumerator, not nil, so it is measured directly.
    guard values?.isDirectory == true,
      let enumerator = fileManager.enumerator(
        at: url, includingPropertiesForKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
    else {
      return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
    }
    var total: Int64 = 0
    for case let file as URL in enumerator {
      let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
      total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
    }
    return total
  }

  /// A package is finished when AVFoundation can play it with a finite
  /// duration and, for an HLS package, every segment its playlists name is
  /// on disk. `isPlayable` alone turns true once the playlists exist, long
  /// before the media does.
  nonisolated static func assetIsPlayable(at url: URL) async -> Bool {
    let asset = AVURLAsset(url: url)
    guard let (playable, duration) = try? await asset.load(.isPlayable, .duration),
      playable, duration.isNumeric, duration.seconds > 0
    else { return false }
    return packageIsComplete(at: url)
  }

  /// Walks every `.m3u8` in a `.movpkg` and checks each referenced segment
  /// resolves to a non-empty file. Non-HLS packages pass trivially.
  nonisolated static func packageIsComplete(at url: URL, fileManager: FileManager = .default)
    -> Bool
  {
    guard fileManager.fileExists(atPath: url.path),
      let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: nil)
    else { return false }
    var playlists: [URL] = []
    for case let file as URL in enumerator where file.pathExtension == "m3u8" {
      playlists.append(file)
    }
    for playlist in playlists {
      guard let text = try? String(contentsOf: playlist, encoding: .utf8) else { return false }
      for line in text.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { continue }
        for reference in Self.playlistReferences(in: trimmed) where !reference.contains("://") {
          let target = playlist.deletingLastPathComponent().appending(path: reference)
          let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
          guard size > 0 else { return false }
        }
      }
    }
    return true
  }

  /// A plain line is a segment or variant URI; a tag line may carry one in
  /// `URI="…"` (media renditions, maps, keys). Both must exist on disk.
  nonisolated static func playlistReferences(in line: String) -> [String] {
    guard line.hasPrefix("#") else { return [line] }
    var references: [String] = []
    var remainder = Substring(line)
    while let range = remainder.range(of: "URI=\"") {
      let start = range.upperBound
      guard let end = remainder[start...].firstIndex(of: "\"") else { break }
      references.append(String(remainder[start..<end]))
      remainder = remainder[end...]
    }
    return references
  }

  nonisolated static func storedTracks(at url: URL) async
    -> (audio: [PutioOfflineTrack], subtitles: [PutioOfflineTrack])
  {
    let asset = AVURLAsset(url: url)
    let cache = asset.assetCache
    var audio: [PutioOfflineTrack] = []
    var subtitles: [PutioOfflineTrack] = []
    if let group = try? await asset.loadMediaSelectionGroup(for: .audible) {
      audio = (cache?.mediaSelectionOptions(in: group) ?? group.options).map(Self.track)
    }
    if let group = try? await asset.loadMediaSelectionGroup(for: .legible) {
      subtitles = (cache?.mediaSelectionOptions(in: group) ?? group.options).map(Self.track)
    }
    return (audio, subtitles)
  }

  nonisolated static func track(_ option: AVMediaSelectionOption) -> PutioOfflineTrack {
    PutioOfflineTrack(
      languageCode: PutioMediaSelection.languageCode(of: option), displayName: option.displayName)
  }
}

typealias PutioOfflinePlayabilityCheck = @Sendable (URL) async -> Bool
typealias PutioOfflineTrackReader =
  @Sendable (URL) async -> (audio: [PutioOfflineTrack], subtitles: [PutioOfflineTrack])
