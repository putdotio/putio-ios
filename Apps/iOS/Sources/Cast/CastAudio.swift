import Foundation
import PutioCore

typealias PutioCastAudioResolve = @MainActor @Sendable (PutioFileID) async throws -> PutioCastMedia

@MainActor
final class PutioCastAudioEngine: PutioAudioEngine {
  var onReady: (@MainActor (_ startSeconds: Int) -> Void)?
  var onEnded: (@MainActor () -> Void)?
  var onFailed: (@MainActor ((any Error)?) -> Void)?
  var onPositionChanged: (@MainActor (Int) -> Void)?
  var onPlayingChanged: (@MainActor (Bool) -> Void)?

  private let controller: PutioCastControlling
  private let resolveMedia: PutioCastAudioResolve
  private let tickInterval: Duration
  private var resolved: PutioCastMedia?
  private var pending: PutioCastMedia?
  private var loaded: PutioCastMedia?
  private var status: PutioCastMediaStatus?
  private var statusReceivedAt: ContinuousClock.Instant?
  private var wantsPlay = false
  private var pendingSeekSeconds: Int?
  private var commandsInFlight = 0
  private var ownsReceiverMedia = false
  private var generation: UInt64 = 0
  private var loadTask: Task<Void, Never>?
  private var ticker: Task<Void, Never>?

  init(
    controller: PutioCastControlling, tickInterval: Duration = .milliseconds(500),
    resolve: @escaping PutioCastAudioResolve
  ) {
    self.controller = controller
    self.tickInterval = tickInterval
    self.resolveMedia = resolve
  }

  isolated deinit {
    loadTask?.cancel()
    ticker?.cancel()
  }

  var playsAtRate: Bool { false }

  var durationSeconds: Int? {
    let reported = status?.durationSeconds ?? 0
    let duration = reported > 0 ? reported : (loaded ?? pending ?? resolved)?.durationSeconds ?? 0
    guard duration.isFinite, duration > 0 else { return nil }
    return Int(duration.rounded(.down))
  }

  func resolve(_ fileID: PutioFileID) async throws -> PutioPlaybackSource {
    let media = try await resolveMedia(fileID)
    resolved = media
    return PutioPlaybackSource(url: media.url, startFromSeconds: media.savedSeconds)
  }

  func load(url: URL, startFromSeconds: Int, rule: PutioPlayedRule) {
    load(url: url) {
      rule.startSeconds(savedSeconds: startFromSeconds, durationSeconds: $0.durationSeconds)
    }
  }

  func load(url: URL, exactlyAt seconds: Int) {
    load(url: url) { _ in seconds }
  }

  private func load(url: URL, startFor: (PutioCastMedia) -> Int) {
    generation &+= 1
    let request = generation
    loadTask?.cancel()
    stopTicker()
    loaded = nil
    status = nil
    wantsPlay = false
    pendingSeekSeconds = nil
    guard let media = resolved, media.url == url else {
      pending = nil
      Task { @MainActor [weak self] in
        guard let self, request == generation else { return }
        onFailed?(nil)
      }
      return
    }
    let start = startFor(media)
    pending = media
    ownsReceiverMedia = true
    loadTask = Task { @MainActor [weak self] in
      await Task.yield()
      guard let self, request == generation else { return }
      let autoplay = wantsPlay
      do {
        try await controller.load(
          media, startSeconds: start, autoplay: autoplay, activeTrackIDs: [])
        guard request == generation else { return }
        pending = nil
        loaded = media
        onReady?(start)
        guard request == generation else { return }
        if let seek = pendingSeekSeconds {
          pendingSeekSeconds = nil
          command { try await $0.seek(toSeconds: Double(seek)) }
        }
        if wantsPlay != autoplay {
          if wantsPlay { command { try await $0.play() } } else { command { try await $0.pause() } }
        }
        if wantsPlay { startTicker() }
      } catch {
        guard request == generation, !(error is CancellationError) else { return }
        pending = nil
        onFailed?(error)
      }
    }
  }

  func play(rate: Float) {
    wantsPlay = true
    guard loaded != nil else { return }
    command { try await $0.play() }
    startTicker()
  }

  func pause() {
    wantsPlay = false
    stopTicker()
    guard loaded != nil else { return }
    command { try await $0.pause() }
  }

  func seek(to seconds: Int) {
    guard loaded != nil else {
      if pending != nil { pendingSeekSeconds = seconds }
      return
    }
    command { try await $0.seek(toSeconds: Double(seconds)) }
  }

  func setRate(_ rate: Float) {}

  func stop() {
    generation &+= 1
    loadTask?.cancel()
    loadTask = nil
    stopTicker()
    let hadMedia = ownsReceiverMedia
    ownsReceiverMedia = false
    loaded = nil
    pending = nil
    resolved = nil
    status = nil
    wantsPlay = false
    guard hadMedia else { return }
    let controller = controller
    Task { @MainActor in try? await controller.stop() }
  }

  func receive(_ next: PutioCastMediaStatus?) {
    guard let loaded else { return }
    guard let next, next.fileID == loaded.id, next.playerState != .idle,
      next.playerState != .failed
    else {
      let terminal = next.flatMap { $0.fileID == loaded.id ? $0.positionSeconds : nil }
      finish(at: terminal)
      return
    }
    status = next
    statusReceivedAt = .now
    switch next.playerState {
    case .playing, .buffering:
      if !wantsPlay, commandsInFlight == 0 {
        wantsPlay = true
        onPlayingChanged?(true)
      }
      if wantsPlay { startTicker() }
    case .paused:
      if wantsPlay, commandsInFlight == 0 {
        wantsPlay = false
        stopTicker()
        onPlayingChanged?(false)
      }
    case .loading, .idle, .failed:
      break
    }
    if let seconds = currentPosition() { onPositionChanged?(seconds) }
  }

  private func finish(at terminal: Double? = nil) {
    let position = max(terminal ?? 0, currentPositionSeconds() ?? 0)
    let duration = Double(durationSeconds ?? 0)
    generation &+= 1
    stopTicker()
    loaded = nil
    status = nil
    ownsReceiverMedia = false
    if PutioVideoPositionReporter.isAtEnd(positionSeconds: position, durationSeconds: duration) {
      onEnded?()
    } else {
      onFailed?(nil)
    }
  }

  private func command(_ send: @escaping @MainActor (PutioCastControlling) async throws -> Void) {
    let request = generation
    let controller = controller
    commandsInFlight += 1
    Task { @MainActor [weak self] in
      defer { self?.commandsInFlight -= 1 }
      do {
        try await send(controller)
      } catch {
        guard let self, request == generation, loaded != nil else { return }
        stopTicker()
        loaded = nil
        onFailed?(error)
      }
    }
  }

  private func startTicker() {
    guard ticker == nil else { return }
    let interval = tickInterval
    ticker = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)
        guard let self, !Task.isCancelled else { return }
        if let seconds = currentPosition() { onPositionChanged?(seconds) }
      }
    }
  }

  private func stopTicker() {
    ticker?.cancel()
    ticker = nil
  }

  private func currentPosition() -> Int? {
    currentPositionSeconds().map { Int($0.rounded(.down)) }
  }

  private func currentPositionSeconds() -> Double? {
    if let approximate = controller.approximatePositionSeconds, loaded != nil {
      return approximate
    }
    guard let status else { return nil }
    guard status.playerState == .playing, let statusReceivedAt else {
      return status.positionSeconds
    }
    let elapsed = statusReceivedAt.duration(to: .now)
    let seconds =
      status.positionSeconds + Double(elapsed.components.seconds)
      + Double(elapsed.components.attoseconds) / 1e18
    return durationSeconds.map { min(seconds, Double($0)) } ?? seconds
  }
}
