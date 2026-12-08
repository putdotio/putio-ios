import UIKit
import AVKit
import AVFoundation
import RealmSwift
import PutioSDK

class VideoPlayerViewController: AVPlayerViewController {
    private lazy var realm: Realm? = PutioRealm.open(context: "VideoPlayerViewController.realm")
    var item: MediaPlayerItem!
    var onLocalFileFailure: (() -> Void)?
    var fetchMediaToken: () async throws -> String = { try await api.fetchMediaToken() }
    var playbackAnalytics: PlaybackAnalytics?
    private lazy var user: User? = realm?.objects(User.self).first

    var isPlayerSetup: Bool = false
    var isPlayingInPictureOnPictureMode: Bool = false

    private let playbackPositionStore = VideoPlaybackPositionStore.shared
    private let offlinePlaybackPositionPersistence = OfflineVideoPlaybackPositionPersistence.shared
    private var playerTimeObserver: Any?
    private var playerStatusObserver: NSKeyValueObservation?
    private var hasStoppedPlayback = false
    private var hasDisposedPlayer = false
    private var hasBeenReadyToPlay = false
    private var playbackStartSignpost: PerfSignpost.Interval?
    private var playedSession: PlayedSession?
    private var tokenRetry = MediaTokenRetry()

    override var player: AVPlayer? {
        didSet {
            guard player != nil, playbackStartSignpost == nil, !hasDisposedPlayer else { return }
            playbackStartSignpost = PerfSignpost.begin(.playbackStart)
        }
    }

    override var prefersStatusBarHidden: Bool {
        return true
    }

    private lazy var holdsLandscape: Bool = UIDevice.current.userInterfaceIdiom == .phone
        && realm?.objects(UserConfig.self).first?.autoRotateVideo ?? true

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        holdsLandscape ? .landscape : super.supportedInterfaceOrientations
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        holdsLandscape ? .landscapeRight : super.preferredInterfaceOrientationForPresentation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "putio-video-player"
        view.accessibilityValue = "loading"
        playbackAnalytics = playbackAnalytics ?? item.map { PlaybackAnalytics($0.analyticsPlayback, fileID: $0.id) }
        registerLifecycleObservers()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setupPlayer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        persistPlaybackPosition(.sessionEnd, shouldSyncRemoteInBackground: true)

        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isPlayingInPictureOnPictureMode else { return }
            self.disposePlayerIfNeeded(shouldPersistPlaybackPosition: false, shouldSyncRemoteInBackground: false)
        }
    }

    deinit {
        disposePlayerIfNeeded(shouldPersistPlaybackPosition: true, shouldSyncRemoteInBackground: false)
        NotificationCenter.default.removeObserver(self)
    }

    func getInitialVideoTime(completion: @escaping (_ time: Int) -> Void) {
        if item.consumptionType == .offline {
            return completeInitialVideoTime(item.startFrom, completion: completion)
        }

        if let localEntry = playbackPositionStore.entry(for: item.id),
            localEntry.hasPendingRemoteConfirmation {
            completeInitialVideoTime(localEntry.position, completion: completion)
            refreshRemotePlaybackPosition(localEntry: localEntry)
            return
        }

        let localEntry = playbackPositionStore.entry(for: item.id)

        api.getStartFrom(fileID: item.id) { [weak self] result in
            guard let self else { return }

            switch result {
            case .success(let startFrom):
                let observedAt = Date()
                let resolvedStartFrom: Int

                if let localEntry, localEntry.hasPendingRemoteConfirmation, localEntry.position != startFrom {
                    resolvedStartFrom = localEntry.position
                } else {
                    resolvedStartFrom = startFrom
                    self.playbackPositionStore.saveRemoteSnapshot(for: self.item.id, position: startFrom, observedAt: observedAt)
                }

                self.completeInitialVideoTime(resolvedStartFrom, completion: completion)

            case .failure:
                let fallbackStartFrom = localEntry?.position ?? self.item.startFrom
                self.completeInitialVideoTime(fallbackStartFrom, completion: completion)
            }
        }
    }

    func showStartFromDialog(_ startFrom: Int, completion: @escaping (_ time: Int) -> Void) {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .positional
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.zeroFormattingBehavior = [.pad]

        guard let timestamp = formatter.string(from: Double(startFrom)) else { return completion(0) }

        let alert = UIAlertController(
            title: NSLocalizedString("Where would you like to start?", comment: ""),
            message: String(
                format: NSLocalizedString("Last saved timestamp for this video is %@", comment: ""),
                timestamp
            ),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("Continue watching", comment: ""), style: .default, handler: { (_) in completion(startFrom) }))
        alert.addAction(UIAlertAction(title: NSLocalizedString("Start from the beginning", comment: ""), style: .default, handler: { (_) in completion(0) }))

        present(alert, animated: true, completion: nil)
    }

    func setupPlayer() {
        if isPlayerSetup { return }

        observePlayerReadiness()

        getInitialVideoTime { (startFrom) in
            self.isPlayerSetup = true
            self.player?.seek(to: CMTimeMakeWithSeconds(Float64(startFrom), preferredTimescale: 600))
            self.registerPlayerTimeObserver()
            self.player?.play()
            self.onPlaybackStarted()
        }
    }

    func getCurrentTimeAndDuration() -> (Int, Int)? {
        guard player?.currentItem?.status == .readyToPlay,
            let currentTime = player?.currentTime().getFiniteSeconds(),
            let duration = player?.currentItem?.duration.getFiniteSeconds() else { return nil }

        return (Int(currentTime), Int(duration))
    }

    func handlePictureInPictureDidStart() {
        isPlayingInPictureOnPictureMode = true
        persistPlaybackPosition(.progress, shouldSyncRemoteInBackground: true)
    }

    func handlePictureInPictureDidStop() {
        isPlayingInPictureOnPictureMode = false
        persistPlaybackPosition(.progress, shouldSyncRemoteInBackground: true)
    }

    private func completeInitialVideoTime(_ savedStartFrom: Int, completion: @escaping (_ time: Int) -> Void) {
        playedSession = PlayedSession(rule: PlayedRule(settings: user?.settings), savedStartFrom: savedStartFrom)
        let startFrom = PlayedRule.resumeSeconds(startFrom: savedStartFrom)
        guard startFrom > 0 else { return completion(0) }
        showStartFromDialog(startFrom) { completion($0) }
    }

    private func refreshRemotePlaybackPosition(localEntry: VideoPlaybackPositionEntry) {
        api.getStartFrom(fileID: item.id) { [weak self] result in
            guard let self else { return }

            guard case .success(let remoteStartFrom) = result else { return }

            if remoteStartFrom == localEntry.position {
                self.playbackPositionStore.saveRemoteSnapshot(for: self.item.id, position: remoteStartFrom)
            }
        }
    }

    private func persistPlaybackPosition(_ event: PlayedSession.Event, shouldSyncRemoteInBackground: Bool) {
        guard user?.settings?.rememberVideoTime == true else { return }
        guard let (currentTime, duration) = getCurrentTimeAndDuration() else { return }
        guard let startFrom = playedSession?.position(
            atSeconds: currentTime, durationSeconds: Double(duration), event: event
        ) else { return }

        if item.consumptionType == .online {
            playbackPositionStore.saveLocalPosition(for: item.id, position: startFrom)
            syncRemotePlaybackPosition(startFrom, shouldSyncRemoteInBackground: shouldSyncRemoteInBackground)
            return
        }

        guard let realm else { return }
        offlinePlaybackPositionPersistence.save(fileID: item.id, position: startFrom, in: realm)
    }

    func onPlaybackStarted() {
        let iftttEvent = PutioIFTTTPlaybackEvent(
            eventType: "playback_started",
            ingredients: PutioIFTTTPlaybackEventIngredients(
                fileId: item.id,
                fileName: item.name,
                fileType: "VIDEO"
            )
        )

        api.sendIFTTTEvent(event: iftttEvent, completion: { _ in })
        playbackAnalytics?.observePlaying(player)
        playbackAnalytics?.start()
    }

    private func onPlaybackStoppedIfNeeded() {
        guard !hasStoppedPlayback else { return }
        hasStoppedPlayback = true

        let iftttEvent = PutioIFTTTPlaybackEvent(
            eventType: "playback_stopped",
            ingredients: PutioIFTTTPlaybackEventIngredients(
                fileId: item.id,
                fileName: item.name,
                fileType: "VIDEO"
            )
        )

        api.sendIFTTTEvent(event: iftttEvent, completion: { _ in })
    }

    private func disposePlayerIfNeeded(shouldPersistPlaybackPosition: Bool, shouldSyncRemoteInBackground: Bool) {
        guard !hasDisposedPlayer else { return }
        hasDisposedPlayer = true
        onLocalFileFailure = nil

        if shouldPersistPlaybackPosition {
            persistPlaybackPosition(.sessionEnd, shouldSyncRemoteInBackground: shouldSyncRemoteInBackground)
        }

        unregisterPlayerTimeObserver()
        endPlaybackStartSignpost(.cancelled)
        player?.pause()
        onPlaybackStoppedIfNeeded()
        playbackAnalytics?.close()
    }

    private func registerPlayerTimeObserver() {
        guard playerTimeObserver == nil else { return }

        playerTimeObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 10.0, preferredTimescale: CMTimeScale(NSEC_PER_SEC)),
            queue: .main,
            using: { [weak self] _ in
                guard let self, (self.player?.rate ?? 0) > 0 else { return }
                self.persistPlaybackPosition(.progress, shouldSyncRemoteInBackground: false)
        })
    }

    private func unregisterPlayerTimeObserver() {
        guard let playerTimeObserver else { return }
        player?.removeTimeObserver(playerTimeObserver)
        self.playerTimeObserver = nil
    }

    private func observePlayerReadiness() {
        guard playerStatusObserver == nil else { return }

        guard let playerItem = player?.currentItem else {
            view.accessibilityValue = "loading"
            return
        }

        playerStatusObserver = playerItem.observe(\.status, options: [.initial, .new]) { [weak self] playerItem, _ in
            let status = playerItem.status
            let error = playerItem.error
            DispatchQueue.main.async {
                let accessibilityValue = status == .readyToPlay
                    ? "ready"
                    : (status == .failed ? "failed" : "loading")
                self?.view.accessibilityValue = accessibilityValue
                switch status {
                case .readyToPlay:
                    self?.hasBeenReadyToPlay = true
                    self?.endPlaybackStartSignpost(.succeeded)
                case .failed:
                    self?.handleFailure(error, of: playerItem)
                default:
                    break
                }
            }
        }
    }

    private func endPlaybackStartSignpost(_ outcome: SentryTelemetry.Outcome) {
        guard let signpost = playbackStartSignpost else { return }
        playbackStartSignpost = nil
        PerfSignpost.end(signpost, outcome: outcome)
    }

    private func registerLifecycleObservers() {
        let notificationCenter = NotificationCenter.default

        notificationCenter.addObserver(self, selector: #selector(handleApplicationDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        notificationCenter.addObserver(self, selector: #selector(handleApplicationWillTerminate), name: UIApplication.willTerminateNotification, object: nil)
        notificationCenter.addObserver(self, selector: #selector(handleAudioSessionInterruption(_:)), name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance())
        notificationCenter.addObserver(self, selector: #selector(handleMemoryWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        notificationCenter.addObserver(self, selector: #selector(handlePlaybackStalled(_:)), name: .AVPlayerItemPlaybackStalled, object: nil)
        notificationCenter.addObserver(self, selector: #selector(handlePlaybackFailed(_:)), name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
        notificationCenter.addObserver(self, selector: #selector(handlePlaybackEnded(_:)), name: .AVPlayerItemDidPlayToEndTime, object: nil)
    }

    @objc private func handleApplicationDidEnterBackground() {
        persistPlaybackPosition(.sessionEnd, shouldSyncRemoteInBackground: true)
    }

    @objc private func handleApplicationWillTerminate() {
        persistPlaybackPosition(.sessionEnd, shouldSyncRemoteInBackground: true)
    }

    @objc private func handleMemoryWarning() {
        persistPlaybackPosition(.progress, shouldSyncRemoteInBackground: true)
    }

    @objc private func handleAudioSessionInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
            let interruptionType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
            interruptionType == AVAudioSession.InterruptionType.began.rawValue else { return }

        persistPlaybackPosition(.progress, shouldSyncRemoteInBackground: true)
    }

    @objc private func handlePlaybackStalled(_ notification: Notification) {
        guard isNotificationForCurrentPlayerItem(notification) else { return }
        persistPlaybackPosition(.progress, shouldSyncRemoteInBackground: true)
    }

    @objc private func handlePlaybackFailed(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isNotificationForCurrentPlayerItem(notification) else { return }
            self.persistPlaybackPosition(.progress, shouldSyncRemoteInBackground: true)
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self.handleFailure(error, of: notification.object as? AVPlayerItem)
        }
    }

    private func handleFailure(_ error: Error?, of playerItem: AVPlayerItem?) {
        let decision: MediaTokenRetry.Decision = hasDisposedPlayer
            ? .fail
            : tokenRetry.decide(for: item, error: error, httpStatusCode: MediaTokenRetry.httpStatusCode(of: playerItem))
        switch decision {
        case .wait:
            return
        case .retry:
            retryWithFreshMediaToken(after: error, failedItem: playerItem)
        case .fail:
            failPlayback(error)
        }
    }

    private func failPlayback(_ error: Error?) {
        endPlaybackStartSignpost(.failed)
        playbackAnalytics?.fail(error)
        leaveForLocalFileRecoveryIfNeeded(after: error)
    }

    private func retryWithFreshMediaToken(after error: Error?, failedItem: AVPlayerItem?) {
        let position = failedItem?.currentTime() ?? player?.currentTime() ?? .invalid
        Task { @MainActor [weak self] in
            guard let self else { return }
            let mediaToken = try? await self.fetchMediaToken()
            self.tokenRetry.finish()
            guard !self.hasDisposedPlayer else { return }
            guard let mediaToken, let freshItem = self.item.withMediaToken(mediaToken) else { return self.failPlayback(error) }

            self.item = freshItem
            let wasObservingReadiness = self.playerStatusObserver != nil
            self.playerStatusObserver?.invalidate()
            self.playerStatusObserver = nil
            self.player?.replaceCurrentItem(with: AVPlayerItem(url: freshItem.url))
            if wasObservingReadiness { self.observePlayerReadiness() }
            guard self.isPlayerSetup else { return }
            if position.isNumeric { self.player?.seek(to: position) { _ in } }
            self.player?.play()
        }
    }

    static func isUnreadableLocalFile(_ error: Error?, wasReadyToPlay: Bool) -> Bool {
        if let urlError = URLError(in: error) {
            return !wasReadyToPlay || SentryTelemetry.PlaybackFailure.Mode(urlError as NSError) != .network
        }
        guard !wasReadyToPlay else { return false }
        let error = error as NSError?
        return !(error?.domain == AVFoundationErrorDomain && error?.code == AVError.Code.mediaServicesWereReset.rawValue)
    }

    private func leaveForLocalFileRecoveryIfNeeded(after error: Error?) {
        guard item.consumptionType == .offline,
            !hasDisposedPlayer,
            !isPlayingInPictureOnPictureMode,
            !isBeingDismissed,
            Self.isUnreadableLocalFile(error, wasReadyToPlay: hasBeenReadyToPlay),
            let recover = onLocalFileFailure else { return }
        onLocalFileFailure = nil
        guard let presentingViewController else { return recover() }
        presentingViewController.dismiss(animated: true, completion: recover)
    }

    @objc private func handlePlaybackEnded(_ notification: Notification) {
        guard isNotificationForCurrentPlayerItem(notification) else { return }
        persistPlaybackPosition(.ended, shouldSyncRemoteInBackground: true)
        playbackAnalytics?.didReachEnd()
    }

    private func isNotificationForCurrentPlayerItem(_ notification: Notification) -> Bool {
        guard let notificationPlayerItem = notification.object as? AVPlayerItem else { return false }
        return notificationPlayerItem == player?.currentItem
    }

    private func syncRemotePlaybackPosition(_ startFrom: Int, shouldSyncRemoteInBackground: Bool) {
        var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

        if shouldSyncRemoteInBackground {
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "SaveVideoPlaybackPosition") {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
                backgroundTaskID = .invalid
            }
        }

        let completion: PutioSDKBoolCompletion = { _ in
            guard backgroundTaskID != .invalid else { return }
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }

        api.setStartFrom(fileID: item.id, time: startFrom, completion: completion)
    }
}
