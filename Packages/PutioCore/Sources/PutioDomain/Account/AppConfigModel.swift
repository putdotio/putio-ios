import Foundation
import Observation

public struct PutioAppConfigActions: Sendable {
  let load: @MainActor @Sendable () async throws -> PutioAppConfig
  let save: @MainActor @Sendable (PutioAppConfigWrite) async throws -> Void

  public init(runtime: PutioRuntime) {
    load = { try await runtime.appConfig() }
    save = { write in
      switch write {
      case .autoplayNextVideo(let enabled): try await runtime.setAutoplayNextVideo(enabled)
      case .autoRotateVideo(let enabled): try await runtime.setAutoRotateVideo(enabled)
      case .playbackMethod(let method): try await runtime.setPlaybackMethod(method)
      case .putioCastReceiver(let enabled): try await runtime.setUsesPutioCastReceiver(enabled)
      }
    }
  }

  init(
    load: @escaping @MainActor @Sendable () async throws -> PutioAppConfig,
    save: @escaping @MainActor @Sendable (PutioAppConfigWrite) async throws -> Void
  ) {
    self.load = load
    self.save = save
  }
}

/// One app-owned setting written to the config document.
public enum PutioAppConfigWrite: Equatable, Sendable {
  case autoplayNextVideo(Bool)
  case autoRotateVideo(Bool)
  case playbackMethod(PutioPlaybackMethod)
  case putioCastReceiver(Bool)
}

/// The per-user config document behind app-owned playback settings. The
/// account snapshot owns `next_episode` (the suggestion); this document owns
/// `autoplay_next_video` and `auto_rotate_video`. A value flips locally only after the server
/// acknowledges the write, so a failed save keeps showing the authoritative
/// value with a retry.
@MainActor
@Observable
public final class PutioAppConfigModel {
  public private(set) var config: PutioAppConfig? {
    didSet {
      if let config { autoRotateMemory?.remember(config.autoRotateVideo) }
    }
  }
  public private(set) var isLoading = false
  public private(set) var isSaving = false
  public private(set) var failure: String?
  private(set) var failedWrite: PutioAppConfigWrite?
  @ObservationIgnored private let actions: PutioAppConfigActions
  @ObservationIgnored private let autoRotateMemory: PutioAutoRotateMemory?
  @ObservationIgnored private var loadGeneration: UInt64 = 0
  @ObservationIgnored private var activeLoad: Task<Void, Never>?

  public init(actions: PutioAppConfigActions, autoRotateMemory: PutioAutoRotateMemory? = nil) {
    self.actions = actions
    self.autoRotateMemory = autoRotateMemory
  }

  /// `false` until the document loads, matching the server default.
  public var autoplayNextVideo: Bool { config?.autoplayNextVideo ?? false }
  /// Autoplay is offered once the document loads, and only to accounts
  /// put.io suggests a next video for.
  public func offersAutoplay(suggestsNextVideo: Bool) -> Bool {
    config != nil && suggestsNextVideo
  }

  /// Until the document loads, the value this device last saw applies, so a
  /// launch that cannot reach put.io keeps the setting. Without one it is
  /// `true`, matching the server default.
  public var autoRotateVideo: Bool {
    config?.autoRotateVideo ?? autoRotateMemory?.autoRotateVideo ?? true
  }
  public var playbackMethod: PutioPlaybackMethod { config?.playbackMethod ?? .standard }
  public var usesPutioCastReceiver: Bool { config?.usesPutioCastReceiver ?? false }
  public var isBusy: Bool { isLoading || isSaving }
  public var canSave: Bool { config != nil && !isBusy }

  /// A load already in flight is awaited rather than duplicated, so every
  /// caller observes the same settled document.
  public func loadIfNeeded(force: Bool = false) async {
    if let activeLoad {
      await activeLoad.value
      return
    }
    guard force || config == nil, !isBusy else { return }
    loadGeneration &+= 1
    let generation = loadGeneration
    isLoading = true
    failure = nil
    failedWrite = nil
    let load = Task { @MainActor in
      defer {
        if generation == loadGeneration {
          isLoading = false
          activeLoad = nil
        }
      }
      do {
        let loaded = try await actions.load()
        guard generation == loadGeneration else { return }
        config = loaded
      } catch {
        guard generation == loadGeneration,
          let message = Self.message(
            for: error,
            fallback: String(
              localized: "Could not load playback settings. Try again.", bundle: .module))
        else { return }
        failure = message
      }
    }
    activeLoad = load
    await load.value
  }

  /// The autoplay decision at end of video. A document still loading, or one
  /// whose load failed earlier, is awaited or retried first so a value that
  /// arrives late still counts; only an unreachable document reads as off.
  public func resolveAutoplayNextVideo() async -> Bool {
    if config == nil { await loadIfNeeded() }
    return autoplayNextVideo
  }

  /// The method a video plays with: a document still loading is awaited, so a
  /// Direct play account never starts on Standard while the app launches.
  public func resolvePlaybackMethod() async -> PutioPlaybackMethod {
    if config == nil { await loadIfNeeded() }
    return playbackMethod
  }

  @discardableResult
  public func setAutoplayNextVideo(_ enabled: Bool) async -> PutioSettingSaveOutcome {
    guard enabled != autoplayNextVideo else { return .skipped }
    return await save(.autoplayNextVideo(enabled))
  }

  @discardableResult
  public func setAutoRotateVideo(_ enabled: Bool) async -> PutioSettingSaveOutcome {
    guard enabled != autoRotateVideo else { return .skipped }
    return await save(.autoRotateVideo(enabled))
  }

  @discardableResult
  public func setPlaybackMethod(_ method: PutioPlaybackMethod) async -> PutioSettingSaveOutcome {
    guard method != playbackMethod else { return .skipped }
    return await save(.playbackMethod(method))
  }

  @discardableResult
  public func setUsesPutioCastReceiver(_ enabled: Bool) async -> PutioSettingSaveOutcome {
    guard enabled != usesPutioCastReceiver else { return .skipped }
    return await save(.putioCastReceiver(enabled))
  }

  /// Repeats the failed write when one is pending; otherwise reloads the
  /// document, which is the only recovery after a failed read.
  public func retry() async {
    if let failedWrite {
      await save(failedWrite)
    } else {
      await loadIfNeeded(force: true)
    }
  }

  @discardableResult
  private func save(_ write: PutioAppConfigWrite) async -> PutioSettingSaveOutcome {
    guard canSave else { return .skipped }
    isSaving = true
    failure = nil
    failedWrite = nil
    // A save must settle even when the settings screen disappears mid-flight.
    let task = Task { @MainActor () -> PutioSettingSaveOutcome in
      defer { isSaving = false }
      do {
        try await actions.save(write)
        switch write {
        case .autoplayNextVideo(let enabled): config?.autoplayNextVideo = enabled
        case .autoRotateVideo(let enabled): config?.autoRotateVideo = enabled
        case .playbackMethod(let method): config?.playbackMethod = method
        case .putioCastReceiver(let enabled): config?.usesPutioCastReceiver = enabled
        }
        return .saved
      } catch {
        guard
          let message = Self.message(
            for: error,
            fallback: String(
              localized: "Could not save playback settings. Try again.", bundle: .module))
        else { return .skipped }
        failure = message
        failedWrite = write
        return .failed
      }
    }
    return await task.value
  }

  private static func message(for error: Error, fallback: String) -> String? {
    guard !(error is CancellationError) else { return nil }
    switch error as? PutioRuntimeError {
    case .authenticationRequired, .sessionExpired: return nil
    case .transient:
      return String(localized: "Check your connection and try again.", bundle: .module)
    case .rateLimited:
      return String(
        localized: "put.io is receiving too many requests. Try again shortly.", bundle: .module)
    case .invalidResponse:
      return String(localized: "put.io returned an invalid response. Try again.", bundle: .module)
    case .notFound, .unknown, nil: return fallback
    }
  }
}
