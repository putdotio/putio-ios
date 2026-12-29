import AVFoundation
import PutioCore
import SwiftUI

// The iOS 26 shell: a stock TabView whose floating glass
// capsule, shrink-on-scroll, and separate Search capsule are all owned by the
// OS. put.io supplies the tint on the selected tab and the Phosphor glyphs.
struct MainTabView: View {
  let runtime: PutioRuntime
  let cast: PutioCastModel
  let account: PutioAccountSnapshot
  let deepLinks: PutioDeepLinkModel
  let scenario: HarnessScenario
  let autoSignOutAfterSeconds: TimeInterval?

  init(
    runtime: PutioRuntime,
    cast: PutioCastModel,
    account: PutioAccountSnapshot,
    deepLinks: PutioDeepLinkModel,
    scenario: HarnessScenario,
    autoSignOutAfterSeconds: TimeInterval?
  ) {
    self.runtime = runtime
    self.cast = cast
    self.account = account
    self.deepLinks = deepLinks
    self.scenario = scenario
    self.autoSignOutAfterSeconds = autoSignOutAfterSeconds
    _externalPlayback = State(
      initialValue: PutioExternalPlaybackModel(
        opener: PutioExternalPlaybackOpener.make(scenario: scenario),
        resolve: { fileID in try await runtime.resolveFileDownloadSource(fileID: fileID) }
      ))
    let folderRefreshRequests = PutioFolderRefreshRequests()
    _folderRefreshRequests = State(initialValue: folderRefreshRequests)
    _offlineQueueHolder = State(
      initialValue: PutioOfflineQueueHolder {
        PutioOfflineQueueFactory.make(runtime: runtime, accountID: account.id, scenario: scenario)
      })
    _appConfig = State(
      initialValue: PutioAppConfigModel(
        actions: .init(runtime: runtime),
        autoRotateMemory: PutioAutoRotateMemory(accountID: account.id)))
    _pins = State(
      initialValue: PutioPinnedFilesModel(
        actions: PutioPinnedFilesActions(runtime: runtime), rootName: PutioFolderRoute.root.title))
    #if DEBUG
      HarnessContinueWatching.seed(scenario: scenario, accountID: account.id)
      let sleepClock: any PutioSleepTimerClock =
        scenario == .filesBrowser
          && ProcessInfo.processInfo.arguments.contains("--putio-harness-sleep-clock")
        ? PutioManualSleepTimerClock() : PutioSystemSleepTimerClock()
    #else
      let sleepClock: any PutioSleepTimerClock = PutioSystemSleepTimerClock()
    #endif
    _audioPlayback = State(
      initialValue: PutioAudioPlaybackSession(sleepTimer: PutioAudioSleepTimer(clock: sleepClock)))
    #if DEBUG
      _subtitleMemory = State(initialValue: HarnessSubtitleMemory.make())
    #else
      _subtitleMemory = State(initialValue: PutioSubtitleMemory())
    #endif
    _continueWatching = State(
      initialValue: PutioContinueWatchingModel(
        store: PutioContinueWatchingStore(accountID: account.id),
        rule: PutioPlayedRule(thresholdPercent: account.playedThresholdPercent)))
    #if DEBUG
      HarnessDirectPlay.forgetFallbacks(scenario: scenario, accountID: account.id)
    #endif
    _convertedFallbacks = State(
      initialValue: PutioConvertedFallbacks(accountID: account.id))
  }

  private enum SelectedTab: Hashable {
    case files, downloads, history, account, search
    case pin(PutioFileID)
  }
  @State private var selectedTab: SelectedTab = .files
  // periphery:ignore
  @State private var tabCustomization = TabViewCustomization()
  @State private var offersSidebar = false
  @State private var filesNavigation: PutioFilesNavigationRequest?
  @State private var accountNavigationRevision: UInt64 = 0
  @State private var showsLinkDevice = false
  @State private var linkDeviceCode: String?
  @State private var selectedFileRoute: PutioFileRoute?
  @State private var selectedVideoRoute: PutioVideoRoute?
  @State private var presentsCasting = false
  @State private var harnessPlaybackAttempt = 0
  @State private var harnessReportedPosition: (fileID: PutioFileID, seconds: Int)?
  @State private var harnessAudioSaves: [(fileID: PutioFileID, seconds: Int)] = []
  @State private var playbackPositionPipeline = PutioPlaybackPositionPipeline()
  @State private var subtitleMemory: PutioSubtitleMemory
  @State private var folderRefreshRequests: PutioFolderRefreshRequests
  @State private var trashReconciliation = PutioTrashReconciliation()
  @State private var historyRevision: UInt64 = 0
  @State private var presentedVideoRoute: PutioVideoRoute?
  @State private var resumePrompter = PutioVideoResumePrompter()
  @State private var videoStartTask: Task<Void, Never>?
  @State private var audioPlayback: PutioAudioPlaybackSession
  @State private var miniPlayerPlacement = PutioAudioMiniPlayerPlacement()
  @State private var presentedPreview: PutioPreviewPresentation?
  // periphery:ignore
  @State private var previewToast: PutioToast?
  #if DEBUG
    @State private var harnessPreviewRequests = HarnessPreviewRequests()
  #endif
  @State private var externalPlayback: PutioExternalPlaybackModel
  @State private var offlineQueueHolder: PutioOfflineQueueHolder
  private var offlineQueue: PutioOfflineQueue { offlineQueueHolder.queue }
  @State private var appConfig: PutioAppConfigModel
  @State private var pins: PutioPinnedFilesModel
  @State private var continueWatching: PutioContinueWatchingModel
  @State private var convertedFallbacks: PutioConvertedFallbacks
  @State private var analyticsPrompt: PutioProductAnalyticsPromptModel?
  @Environment(\.scenePhase) private var scenePhase

  private var miniPlayer: PutioAudioMiniPlayerSlot {
    PutioAudioMiniPlayerSlot(
      playback: audioPlayback, placement: miniPlayerPlacement, onStop: { stopAudio() })
  }

  private var shellToast: Binding<PutioToast?> {
    presentedPreview == nil ? $previewToast : .constant(nil)
  }

  var body: some View {
    TabView(selection: tabSelection) {
      Tab(value: SelectedTab.files) {
        filesBrowser
          .shellTabContent(shellToast, miniPlayer: miniPlayer, offersSidebar: $offersSidebar)
      } label: {
        Label {
          Text("Files", bundle: .putioCore)
        } icon: {
          tabIcon(selectedTab == .files ? .folderFill : .folder, for: .files)
        }
      }
      .customizationID("shell.tab.files")
      .customizationBehavior(.disabled, for: .sidebar, .tabBar)
      Tab(value: SelectedTab.downloads) {
        downloads
          .shellTabContent(shellToast, miniPlayer: miniPlayer, offersSidebar: $offersSidebar)
      } label: {
        Label {
          Text("Downloads")
        } icon: {
          tabIcon(.arrowCircleDown, for: .downloads)
        }
      }
      .customizationID("shell.tab.downloads")
      .customizationBehavior(.disabled, for: .sidebar, .tabBar)
      // Stays while a write is unsaved, in case its alert could not present.
      .badge(offlineQueue.persistenceFailure == nil ? nil : Text("!"))
      if account.historyEnabled {
        Tab(value: SelectedTab.history) {
          folderActionEnvironment(
            HistoryView(
              runtime: runtime,
              trashEnabled: account.trashEnabled,
              playedActions: PutioPlayedActions(account: account),
              refreshRequests: folderRefreshRequests,
              onFileSelected: { route in selectFile(route) },
              onExternalPlayback: vlcAction,
              onDownload: { route in requestDownload(route) },
              onBulkDownload: { routes in requestDownloads(routes) },
              offlineFiles: offlineFolderFiles
            )
          )
          .shellTabContent(shellToast, miniPlayer: miniPlayer, offersSidebar: $offersSidebar)
          .id(historyRevision)
        } label: {
          Label {
            Text("History", bundle: .putioCore)
          } icon: {
            tabIcon(.clockCounterClockwise, for: .history)
          }
        }
        .customizationID("shell.tab.history")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)
      }
      Tab(value: SelectedTab.account) {
        AccountScreen(
          runtime: runtime,
          account: account,
          refreshRequests: folderRefreshRequests,
          trashReconciliation: trashReconciliation,
          appConfig: appConfig,
          showsLinkDevice: $showsLinkDevice,
          linkDeviceCode: linkDeviceCode,
          downloads: offlineQueue,
          onDataCleared: { categories, committed in
            if !categories.isDisjoint(with: [.files, .trash]) {
              folderRefreshRequests.requestAllLoadedFolders()
            }
            if categories.contains(.history) { historyRevision &+= 1 }
            // Downloaded copies of cleared files would only play as orphans.
            if committed, categories.contains(.files) { offlineQueue.purgeAccountStorage() }
          }
        )
        .shellTabContent(shellToast, miniPlayer: miniPlayer, offersSidebar: $offersSidebar)
        .id(accountNavigationRevision)
      } label: {
        Label {
          Text("Account", bundle: .putioCore)
        } icon: {
          tabIcon(.userCircle, for: .account)
        }
      }
      .customizationID("shell.tab.account")
      .customizationBehavior(.disabled, for: .sidebar, .tabBar)
      Tab(value: SelectedTab.search, role: .search) {
        folderActionEnvironment(
          FilesSearchView(
            runtime: runtime,
            trashEnabled: account.trashEnabled,
            playedActions: PutioPlayedActions(account: account),
            refreshRequests: folderRefreshRequests,
            pins: pins,
            onFileSelected: { route in selectFile(route) },
            onExternalPlayback: vlcAction,
            onDownload: { route in requestDownload(route) },
            onBulkDownload: { routes in requestDownloads(routes) },
            offlineFiles: offlineFolderFiles
          )
        )
        .shellTabContent(shellToast, miniPlayer: miniPlayer, offersSidebar: $offersSidebar)
      } label: {
        Label {
          Text("Search", bundle: .putioCore)
        } icon: {
          tabIcon(systemName: "magnifyingglass", for: .search)
        }
      }
      .customizationID("shell.tab.search")
      .customizationBehavior(.disabled, for: .sidebar, .tabBar)
      if offersSidebar, !pins.sectionItems.isEmpty {
        TabSection {
          ForEach(pins.sectionItems) { pin in
            Tab(value: SelectedTab.pin(pin.id)) {
              EmptyView()
            } label: {
              Label {
                Text(pin.item.name)
              } icon: {
                Image(
                  putioIcon: PutioBrowserItemPresentation.rowKind(for: pin.item.kind).icon)
              }
            }
            .customizationID("shell.pinned.item.\(pin.id.rawValue)")
            .defaultVisibility(.hidden, for: .tabBar)
            .customizationBehavior(.disabled, for: .sidebar, .tabBar)
            .accessibilityIdentifier("shell.pinned.item.\(pin.id.rawValue)")
          }
        } header: {
          Text("Pinned", bundle: .putioCore)
        }
        .customizationID("shell.pinned")
        .defaultVisibility(.hidden, for: .tabBar)
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)
      }
    }
    .tabViewCustomization($tabCustomization)
    .tint(PutioTheme.Colors.accent)
    .tabViewStyle(.sidebarAdaptable)
    .defaultAdaptableTabBarPlacement(.tabBar)
    .tabViewSidebarBottomBar {
      PutioStorageMeter(storage: account.storage)
    }
    .environment(\.putioDefaultFolderSort, account.defaultSort)
    // Shrink-on-scroll is opt-in on iOS 26.
    .tabBarMinimizeBehavior(.onScrollDown)
    .tabViewSearchActivation(.searchTabSelection)
    .task(id: runtime.session.state.isConfirmed) {
      externalPlayback.refreshInstallation()
      await appConfig.loadIfNeeded()
      guard !Task.isCancelled else { return }
      askProductAnalyticsIfNeeded()
    }
    .onChange(of: runtime.session.state.isConfirmed) { _, confirmed in
      if confirmed { offlineQueue.sessionConfirmed() }
    }
    .modifier(PutioCastPresentation(model: cast, audio: miniPlayer, onOpen: openCasting))
    .putioVideoResumeAlert(resumePrompter)
    .accessibilityHidden(selectedVideoRoute != nil)
    .fullScreenCover(item: $presentedPreview) { preview in
      PutioPreviewView(
        route: preview.route,
        file: preview.file,
        source: preview.source,
        fileActions: PutioPreviewFileActions(
          runtime: runtime, trashEnabled: account.trashEnabled,
          refreshRequests: folderRefreshRequests),
        download: { preview, extent in try await downloadPreview(preview, extent) },
        toast: $previewToast,
        onDismiss: {
          guard presentedPreview?.id == preview.id else { return }
          presentedPreview = nil
        }
      )
    }
    .overlay {
      PutioSelectedVideoCover(route: $selectedVideoRoute) { route in
        Group {
          if presentsCasting {
            PutioVideoCastingView(model: cast, title: route.title, onClose: closeCasting)
          } else {
            videoPlayer(for: route)
              .putioToast($externalPlayback.toast)
          }
        }
        .putioCastPicker(cast)
      }
    }
    // Keyed on the cover, not the route, so the next video keeps the lock.
    .onChange(of: selectedVideoRoute != nil && appConfig.autoRotateVideo, initial: true) {
      _, locked in PutioVideoOrientationLock.setLocked(locked)
    }
    .onChange(of: appConfig.config?.usesPutioCastReceiver, initial: true) { _, uses in
      if let uses { PutioCastReceiver.remember(usesPutioReceiver: uses) }
    }
    // A link that arrives after the ask still wins; a save in flight finishes
    // on its own, and an unanswered prompt asks again next launch.
    .onChange(of: deepLinks.hasReceivedLink) { _, received in
      if received { analyticsPrompt = nil }
    }
    .onChange(of: account.productAnalyticsEnabled) { _, enabled in
      if enabled, analyticsPrompt?.isSaving == false { analyticsPrompt = nil }
    }
    .sheet(
      isPresented: Binding(
        get: { analyticsPrompt != nil }, set: { if !$0 { analyticsPrompt = nil } })
    ) {
      if let analyticsPrompt {
        ProductAnalyticsPromptView(model: analyticsPrompt)
          .preferredColorScheme(.dark)
      }
    }
    .sheet(isPresented: $audioPlayback.isPresented) {
      if let model = audioPlayback.model {
        PutioAudioPlayerView(
          model: model,
          sleepTimer: audioPlayback.sleepTimer,
          castButton: playerCastButton,
          receiverName: cast.connection.deviceName,
          onStopCasting: { cast.disconnect() },
          castMenuItem: cast.showsCastButton ? AnyView(PutioCastMenuButton(model: cast)) : nil,
          onDismiss: { audioPlayback.isPresented = false },
          showsHarnessReadiness: scenario == .filesBrowser || scenario == .live
        )
        .putioCastLocalNetworkAlert(cast)
        .putioCastPicker(cast)
        .overlay(alignment: .topTrailing) {
          #if DEBUG
            if scenario == .filesBrowser, let loads = cast.harnessController?.loadedURLs,
              !loads.isEmpty
            {
              HarnessCastLoadsProbe(urls: loads, identifier: "audio.cast-loads")
            }
          #endif
        }
      }
    }
    .onDisappear {
      stopAudio()
      offlineQueueHolder.stop()
      PutioVideoOrientationLock.setLocked(false)
    }
    .onChange(of: selectedVideoRoute != nil || audioPlayback.isPresented, initial: true) {
      _, playing in
      if playing { cast.startDiscovery() }
    }
    .putioCastLocalNetworkAlert(cast, isActive: !audioPlayback.isPresented)
    .onChange(of: cast.castingRoute) { previous, route in
      castingRouteChanged(from: previous, to: route)
    }
    .onChange(of: cast.hasSession) { _, hasSession in
      if hasSession { stopAudio() }
    }
    .task(id: ObjectIdentifier(cast)) {
      let cast = cast
      cast.resumesSessions(saving: castSaves)
      while !Task.isCancelled { try? await Task.sleep(for: .seconds(86_400)) }
      cast.stopsResumingSessions()
    }
    .onChange(of: account.rememberVideoTime) { _, remembers in
      cast.resumesSessions(saving: castSaves)
      if !remembers { continueWatching.removeAll() }
    }
    .onChange(of: account.playedThresholdPercent, initial: true) { applyPlayedRule() }
    .onChange(of: cast.isConnected) { _, connected in
      guard let model = audioPlayback.model else { return }
      if connected {
        castAudio(model)
      } else {
        model.returnFromReceiver()
      }
    }
    .modifier(PutioOfflinePersistenceFailureAlert(queue: offlineQueue))
    .onChange(of: scenePhase) { _, phase in
      guard phase == .active else { return }
      Task { await reconcileContinueWatching() }
      externalPlayback.refreshInstallation()
      offlineQueue.refreshStorage()
      Task { await offlineQueue.syncPendingPositions() }
      Task { await runtime.refreshAccount() }
    }
    .task {
      // A cold launch is already active, so the scene-phase change never
      // fires; sync once here as well.
      await offlineQueue.restore()
      await offlineQueue.syncPendingPositions()
    }
    .modifier(PutioExternalPlaybackPresentation(model: externalPlayback))
    .overlay(alignment: .topLeading) {
      #if DEBUG
        if scenario == .filesBrowser, let selectedFileRoute {
          HarnessFileSelectionProbe(route: selectedFileRoute)
        }
      #endif
    }
    .overlay(alignment: .topTrailing) {
      #if DEBUG
        if scenario == .filesBrowser { harnessProbes }
        if scenario == .live { HarnessLiveProbes(account: account) }
      #endif
    }
    .onChange(of: deepLinks.destination, initial: true) { _, destination in
      guard let destination else { return }
      deepLinks.consumeDestination()
      dismissPresentedVideo()
      audioPlayback.isPresented = false
      presentedPreview = nil
      switch destination {
      case .files(let path, let file):
        filesNavigation = PutioFilesNavigationRequest(path: path)
        selectedTab = .files
        if let file { selectFile(file) }
      case .downloads(let id):
        selectedTab = .downloads
        if let item = PutioDeepLinkDestination.playableDownload(id, in: offlineQueue.item(for:)) {
          openOffline(item)
        }
      case .history:
        historyRevision &+= 1
        selectedTab = .history
      case .account:
        accountNavigationRevision &+= 1
        showsLinkDevice = false
        linkDeviceCode = nil
        selectedTab = .account
      case .linkDevice(let code):
        accountNavigationRevision &+= 1
        showsLinkDevice = true
        linkDeviceCode = code
        selectedTab = .account
      }
    }
    .onChange(of: runtime.session.folderSortsRevision) {
      folderRefreshRequests.requestAllLoadedFolders()
    }
    .onChange(of: account) { previous, current in
      PutioAccountPreferencesReconciliation.apply(
        previous: previous, current: current,
        folders: folderRefreshRequests, trash: trashReconciliation)
      if previous.id == current.id, previous.historyEnabled != current.historyEnabled {
        historyRevision &+= 1
        if !current.historyEnabled, selectedTab == .history { selectedTab = .files }
      }
    }
    .task {
      // The harness signed-in scenario records the full loop: restored
      // session, account bootstrap, then sign-out back to the sign-in screen.
      guard let autoSignOutAfterSeconds else { return }
      try? await Task.sleep(for: .seconds(autoSignOutAfterSeconds))
      guard !Task.isCancelled else { return }
      PutioFilesNavigationRestoration().clear(accountID: account.id)
      await runtime.session.signOut()
    }
  }

  /// Once per signed-in shell. A config that failed to load asks nothing;
  /// the next launch reads it again. The account is read from the session,
  /// since a setting changed while the config loaded postdates `account`,
  /// and a preferences write still in flight leaves the answer to it.
  private func askProductAnalyticsIfNeeded() {
    guard HarnessLaunch.allowsProductAnalyticsPrompt, let config = appConfig.config,
      !runtime.session.isUpdatingAccountPreferences,
      let current = runtime.session.state.account, current.id == account.id,
      PutioProductAnalyticsPrompt.shouldAsk(
        productAnalyticsEnabled: current.productAnalyticsEnabled,
        promptAnswered: config.productAnalyticsPromptAnswered,
        opensLaunchLink: deepLinks.hasReceivedLink)
    else { return }
    analyticsPrompt = PutioProductAnalyticsPromptModel(actions: .init(runtime: runtime))
  }

  private func tabIcon(_ icon: PutioIcon, for tab: SelectedTab) -> Image {
    selectedTab == tab
      ? Image(putioIcon: icon) : Image(putioIcon: icon, fixed: PutioTheme.Colors.textPrimary)
  }

  private func tabIcon(systemName: String, for tab: SelectedTab) -> Image {
    selectedTab == tab
      ? Image(systemName: systemName)
      : Image(systemName: systemName, fixed: PutioTheme.Colors.textPrimary)
  }

  private var tabSelection: Binding<SelectedTab> {
    Binding(
      get: { selectedTab },
      set: { tab in
        guard case .pin(let id) = tab else {
          selectedTab = tab
          return
        }
        if let pin = pins.sectionItems.first(where: { $0.id == id }) { openPin(pin) }
      })
  }

  private func openPin(_ pin: PutioPinnedFile) {
    let item = pin.item
    selectedTab = .files
    if item.kind == .folder {
      filesNavigation = PutioFilesNavigationRequest(
        path: [PutioFolderRoute(id: item.id, title: item.name)])
      return
    }
    if item.parentID == .root {
      filesNavigation = PutioFilesNavigationRequest(path: [])
    } else if let location = pin.location {
      filesNavigation = PutioFilesNavigationRequest(
        path: [PutioFolderRoute(id: item.parentID, title: location)])
    }
    selectFile(PutioFileRoute(item: item))
  }

  private func selectFile(_ route: PutioFileRoute, in source: PutioPreviewSource? = nil) {
    cancelVideoStart()
    selectedFileRoute = route
    switch route.openAction {
    case .video(let videoRoute):
      playVideo(videoRoute)
    case .audio(let audioRoute):
      presentAudio(audioRoute)
    case .preview, .unsupported:
      presentedPreview = PutioViewerRoute(opening: route.openAction).map {
        PutioPreviewPresentation(route: $0, file: route, source: source)
      }
    }
  }

  private func reconcileContinueWatching(now: Bool = false) async {
    let loadFile: @MainActor (PutioFileID) async throws -> PutioFileItem = {
      try await runtime.getFile(fileID: $0)
    }
    let markPlayed: @MainActor (PutioFileID) async throws -> Void = {
      try await runtime.setFileWatched(fileID: $0, watched: true)
    }
    let keepsLocalPosition: @MainActor (PutioFileID) -> Bool = {
      offlineQueue.item(for: $0)?.isPlayable == true
    }
    if now {
      await continueWatching.reconcile(
        loadFile: loadFile, markPlayed: markPlayed, keepsLocalPosition: keepsLocalPosition)
    } else {
      await continueWatching.reconcileIfDue(
        loadFile: loadFile, markPlayed: markPlayed, keepsLocalPosition: keepsLocalPosition)
    }
  }

  private func resume(_ entry: PutioContinueWatchingEntry) {
    switch entry.kind {
    case .video: resumeVideo(entry.videoRoute)
    case .audio: presentAudio(entry.audioRoute)
    }
  }

  private func applyPlayedRule() {
    let rule = PutioPlayedRule(thresholdPercent: account.playedThresholdPercent)
    playbackPositionPipeline.playedRule = rule
    continueWatching.setRule(rule)
  }

  private func resumeVideo(_ route: PutioVideoRoute) {
    if let item = offlineQueue.item(for: route.id), item.isPlayable {
      openOffline(item)
    } else {
      playVideo(route)
    }
  }

  private func playVideo(_ route: PutioFileRoute, with method: PutioPlaybackMethod) {
    cancelVideoStart()
    selectedFileRoute = route
    guard case .video(let video) = route.openAction else { return }
    playVideo(
      PutioVideoRoute(id: video.id, parentID: video.parentID, title: video.title, method: method))
  }

  private func playVideo(_ route: PutioVideoRoute) {
    stopAudio()
    if cast.castsVideo, offlineQueue.item(for: route.id)?.isPlayable != true {
      castVideo(route)
    } else {
      presentVideo(route)
    }
  }

  private func requestDownload(_ route: PutioFileRoute, with method: PutioPlaybackMethod? = nil) {
    requestDownloads([route], with: method)
  }

  private func requestDownloads(
    _ routes: [PutioFileRoute], with method: PutioPlaybackMethod? = nil
  ) {
    offlineQueue.refreshStorage()
    selectedTab = .downloads
    Task {
      let playbackMethod: PutioPlaybackMethod
      if let method {
        playbackMethod = method
      } else {
        playbackMethod = await appConfig.resolvePlaybackMethod()
      }
      for route in routes {
        offlineQueue.enqueue(
          fileID: route.id, parentID: route.item.parentID, name: route.item.name,
          kind: route.item.kind == .audio ? .audio : .video, estimatedBytes: route.item.sizeBytes,
          playbackMethod: playbackMethod, isWatched: route.item.isWatched)
      }
      // The seeded journey proves the queue, not the system prompt; the prompt
      // would cover the row in its screenshot.
      guard scenario != .filesBrowser else { return }
      await PutioOfflineNotifications.requestPermissionIfNeeded()
    }
  }

  private func openOffline(_ item: PutioOfflineItem) {
    guard let source = offlineQueue.localSource(for: item.id) else { return }
    switch item.kind {
    case .video:
      presentVideo(
        PutioVideoRoute(
          id: item.id, parentID: item.parentID, title: item.name,
          initialResolution: .ready(source), method: item.playbackMethod ?? .standard))
    case .audio:
      presentAudio(PutioAudioRoute(id: item.id, parentID: item.parentID, title: item.name))
    }
  }

  /// Image and PDF previews download the whole file and text previews only its
  /// start; the tokened URL never leaves this call.
  /// A rejected token on the raw GET is re-checked through the runtime, which
  /// signs the account out when the session really expired.
  private func downloadPreview(_ route: PutioPreviewRoute, _ extent: PutioPreviewExtent)
    async throws -> Data
  {
    #if DEBUG
      guard scenario == .filesBrowser else { return try await fetchPreview(route, extent) }
      do {
        let data = try await fetchPreview(route, extent)
        harnessPreviewRequests.record(route.id, extent == .whole ? .shared : .loaded)
        return data
      } catch {
        harnessPreviewRequests.record(route.id, Task.isCancelled ? .cancelled : .failed)
        throw error
      }
    #else
      return try await fetchPreview(route, extent)
    #endif
  }

  private func fetchPreview(_ route: PutioPreviewRoute, _ extent: PutioPreviewExtent)
    async throws -> Data
  {
    let source = try await runtime.resolveFileDownloadSource(fileID: route.id)
    let url = try harnessPreviewURL(for: source) ?? source.url
    do {
      switch (route.kind, extent) {
      case (.image, _), (.pdf, _), (.text, .whole):
        return try await PutioPreviewDownloader.download(url)
      case (.text, .preview):
        return try await PutioPreviewDownloader.downloadPrefix(
          url, byteCount: PutioPreviewRoute.textLimitBytes + 1)
      }
    } catch PutioRuntimeError.sessionExpired {
      _ = try await runtime.getFile(fileID: route.id)
      throw PutioRuntimeError.transient
    }
  }

  private func downloadPoster(_ url: URL) async throws -> Data {
    #if DEBUG
      if HarnessSeededAPI.isEnabled {
        return try await PutioPreviewDownloader.download(
          harnessMediaBaseURL().appending(path: "runtime-proof-poster.jpg"))
      }
    #endif
    return try await PutioPreviewDownloader.download(url)
  }

  #if DEBUG
    private func harnessMediaBaseURL() throws -> URL {
      guard scenario == .filesBrowser, let baseURL = HarnessMediaServer.baseURL() else {
        throw HarnessPlaybackFixtureError.missingResource
      }
      return baseURL
    }
  #endif

  /// The seeded scenario serves local fixtures instead of api.put.io downloads.
  private func harnessPreviewURL(for source: PutioFileDownloadSource) throws -> URL? {
    #if DEBUG
      guard scenario == .filesBrowser else { return nil }
      let baseURL = try harnessMediaBaseURL()
      switch source.kind {
      case .image: return baseURL.appending(path: "runtime-proof-image.png")
      case .pdf where source.id.rawValue == HarnessSeededAPI.corruptDocumentFileID:
        return baseURL.appending(path: "runtime-proof-image.png")
      case .pdf: return baseURL.appending(path: "runtime-proof-document.pdf")
      case .text where source.id.rawValue == HarnessSeededAPI.longTextFileID:
        return baseURL.appending(path: "runtime-proof-long.srt")
      case .text where source.id.rawValue == HarnessSeededAPI.binaryTextFileID:
        return baseURL.appending(path: "runtime-proof-image.png")
      case .text: return baseURL.appending(path: "runtime-proof-subtitles.srt")
      default: return nil
      }
    #else
      return nil
    #endif
  }

  private func presentAudio(_ route: PutioAudioRoute) {
    cancelVideoStart()
    if cast.hasSession { cast.stopCasting() }
    if audioPlayback.model?.track.id == route.id {
      audioPlayback.isPresented = true
      return
    }
    stopAudio(keepingSleepTimer: true)
    let model = PutioAudioPlayerModel(
      track: PutioAudioTrack(id: route.id, parentID: route.parentID, title: route.title),
      engine: PutioSystemAudioEngine(),
      nowPlaying: PutioSystemNowPlayingSurface(),
      audioSession: PutioSystemAudioSession(),
      sessionEvents: PutioSystemAudioSessionEvents(),
      speedStore: PutioAudioSpeedStore(),
      positionPipeline: playbackPositionPipeline,
      remembersPlaybackPosition: { runtime.remembersPlaybackPosition },
      reportPosition: { fileID, seconds in
        if offlineQueue.item(for: fileID)?.isPlayable == true {
          await offlineQueue.recordPosition(fileID: fileID, seconds: seconds)
        } else {
          try await runtime.reportPlaybackPosition(fileID: fileID, seconds: seconds)
        }
        continueWatching.positionSaved(fileID: fileID, seconds: seconds)
        #if DEBUG
          if scenario == .filesBrowser {
            harnessAudioSaves.append((fileID, seconds))
          }
        #endif
      },
      resolve: { fileID in
        if let local = offlineQueue.localSource(for: fileID) { return local }
        return try await resolveAudioSource(fileID: fileID)
      },
      loadNeighbours: { track in
        do {
          return try await runtime.audioNeighbours(of: track.id, in: track.parentID)
        } catch PutioRuntimeError.transient {
          let files = PutioOfflineFolderFiles(queue: offlineQueue, open: openOffline)
            .items(track.parentID)
          guard let stored = PutioAudioNeighbours.stored(files, around: track) else {
            throw PutioRuntimeError.transient
          }
          return stored
        }
      },
      reportFailure: { SentryTelemetry.report($0) }
    )
    model.onTrackDuration = { continueWatching.audioOpened($0, durationSeconds: $1) }
    castAudio(model)
    audioPlayback.present(model)
  }

  private func castAudio(_ model: PutioAudioPlayerModel) {
    guard cast.isConnected, !cast.hasSession, selectedVideoRoute == nil, !model.isOnReceiver
    else { return }
    let receiver = cast.makeAudioReceiver { try await runtime.resolveCastAudio(fileID: $0) }
    model.moveToReceiver(receiver) { try await receiver.resolve($0) }
  }

  private func stopAudio(keepingSleepTimer: Bool = false) {
    let track = audioPlayback.model?.track
    if keepingSleepTimer { audioPlayback.retire() } else { audioPlayback.stop() }
    guard let track else { return }
    Task { @MainActor in
      await Task.yield()
      await playbackPositionPipeline.waitForPendingReports(fileID: track.id)
      folderRefreshRequests.request(folderID: track.parentID)
    }
  }

  private func presentVideo(_ route: PutioVideoRoute) {
    stopAudio()
    videoStartTask?.cancel()
    videoStartTask = Task { await openVideo(route) }
    // The autoplay decision reads the document at playback end; a load that
    // failed at sign-in gets another chance before this video finishes.
    guard route.initialResolution == nil else { return }
    Task { await appConfig.loadIfNeeded() }
  }

  private func openVideo(_ route: PutioVideoRoute) async {
    guard account.rememberVideoTime else {
      showVideo(route)
      return
    }
    await playbackPositionPipeline.waitForPendingReports(fileID: route.id)
    let start = await videoStartPoint(for: route)
    guard !Task.isCancelled else { return }
    if route.initialResolution == nil, cast.castsVideo {
      castVideo(route)
      return
    }
    let method: PutioPlaybackMethod
    if let routeMethod = route.method {
      method = routeMethod
    } else {
      method = await appConfig.resolvePlaybackMethod()
    }
    guard !Task.isCancelled else { return }
    switch PutioVideoStart.opening(
      route, from: start, method: method, remembersPosition: account.rememberVideoTime,
      rule: playbackPositionPipeline.playedRule)
    {
    case .show(let route):
      showVideo(route)
    case .ask(let positionSeconds):
      guard let choice = await resumePrompter.ask(positionSeconds: positionSeconds),
        !Task.isCancelled
      else { return }
      showVideo(route.starting(with: choice))
    }
  }

  private func videoStartPoint(for route: PutioVideoRoute) async -> PutioVideoStartPoint? {
    if case .ready(let source) = route.initialResolution {
      guard PutioPlayedRule.resumeSeconds(startFrom: source.startFromSeconds) > 0 else {
        return nil
      }
      let localLength = await PutioVideoLength.seconds(of: source.url)
      return PutioVideoStartPoint(
        savedSeconds: source.startFromSeconds,
        durationSeconds: localLength ?? offlineQueue.item(for: route.id)?.durationSeconds,
        needsConversion: false)
    }
    return try? await runtime.videoStartPoint(fileID: route.id)
  }

  private func showVideo(_ route: PutioVideoRoute) {
    selectedVideoRoute = route
    presentedVideoRoute = route
  }

  private var downloads: some View {
    PutioOfflineDownloadsScreen(
      queue: offlineQueue, loadDetails: { [runtime] in try await runtime.videoDetails(fileID: $0) },
      onOpen: { item in openOffline(item) })
  }

  private var filesBrowser: some View {
    folderActionEnvironment(
      FilesBrowserView(
        runtime: runtime,
        trashEnabled: account.trashEnabled,
        accountID: account.id,
        pins: pins,
        playedActions: PutioPlayedActions(account: account),
        onFileSelected: { route in selectFile(route) },
        onExternalPlayback: vlcAction,
        onDownload: { route in requestDownload(route) },
        onBulkDownload: { routes in requestDownloads(routes) },
        refreshRequests: folderRefreshRequests,
        navigationRequest: filesNavigation,
        accountNotice: PutioInactiveAccountNotice(account: account),
        offlineFiles: offlineFolderFiles
      )
    )
    .environment(
      \.putioContinueWatching,
      PutioContinueWatchingContext(
        model: continueWatching, play: { resume($0) },
        reconcile: { await reconcileContinueWatching(now: true) })
    )
    .environment(\.putioAccountStorage, account.storage)
    .task { await continueWatching.follow(runtime.watchedChanges()) }
    .task(id: folderRefreshRequests.revision) { await reconcileContinueWatching() }
    .task(id: folderRefreshRequests.allFoldersSequence) {
      guard folderRefreshRequests.allFoldersSequence > 0 else { return }
      await reconcileContinueWatching(now: true)
    }
  }

  private var offlineFolderFiles: PutioOfflineFolderFiles {
    PutioOfflineFolderFiles(queue: offlineQueue, open: openOffline)
  }

  private func folderActionEnvironment(_ content: some View) -> some View {
    content
      .putioToast($externalPlayback.toast)
      .environment(
        \.putioPreviewOpen,
        PutioPreviewOpenAction { route, source in selectFile(route, in: source) }
      )
      .environment(\.putioFileShare, fileShare)
      .environment(\.putioExclusiveLink, PutioExclusiveLinkActions(runtime: runtime))
      .environment(
        \.putioPinnedFiles,
        PutioPinnedFilesContext(model: pins) {
          selectedTab = .files
          filesNavigation = PutioFilesNavigationRequest(path: [.pinnedList])
        }
      )
      .environment(
        \.putioPlayWithOtherMethod,
        appConfig.config.map { config in
          PutioPlayWithOtherMethod(method: config.playbackMethod.other) { route, method in
            playVideo(route, with: method)
          }
        }
      )
      .environment(
        \.putioDownloadWithOtherMethod,
        appConfig.config.map { config in
          PutioDownloadWithOtherMethod(method: config.playbackMethod.other) { route, method in
            requestDownload(route, with: method)
          }
        })
  }

  private var fileShare: PutioFileShareAction {
    PutioFileShareAction(
      localFile: { offlineQueue.localSource(for: $0)?.url },
      fetch: { route, extent in try await downloadPreview(route, extent) },
      poster: { url in try await downloadPoster(url) })
  }

  private var upNextSleep: PutioNextVideoSleep {
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("--putio-harness-up-next-held") {
        return { _ in try await Task.sleep(for: .seconds(3_600)) }
      }
    #endif
    return { try await Task.sleep(for: $0) }
  }

  private func videoPlayer(for route: PutioVideoRoute) -> some View {
    PutioVideoPlaybackView(
      route: route,
      onDismiss: dismissPresentedVideo,
      onDurationKnown: { duration in
        continueWatching.opened(
          fileID: route.id, parentID: route.parentID, name: route.title,
          durationSeconds: duration)
      },
      preferredAudioLanguages: PutioOfflineQueueFactory.preferredLanguages(scenario: scenario),
      selectsAVPlayerAudio: offlineQueue.item(for: route.id)?.isPlayable == true,
      remembersPlaybackPosition: account.rememberVideoTime,
      suggestsNextVideo: account.suggestNextVideo,
      autoplayNextVideo: { await appConfig.resolveAutoplayNextVideo() },
      reportFailure: { SentryTelemetry.report($0) },
      showsHarnessReadiness: scenario == .filesBrowser || scenario == .live,
      conversionPollInterval: scenario == .filesBrowser
        ? .milliseconds(1_200) : PutioVideoPlaybackModel.conversionPollInterval,
      upNextSleep: upNextSleep,
      positionPipeline: playbackPositionPipeline,
      reportPosition: { try await reportVideoPosition(fileID: $0, seconds: $1) },
      startConversion: { fileID in
        try await runtime.startVideoConversion(fileID: fileID)
      },
      loadConversionStatus: { fileID in
        try await runtime.videoConversionStatus(fileID: fileID)
      },
      findNextVideo: { fileID in
        try await findNextVideo(
          after: fileID,
          findNext: { try await runtime.findNextVideo(after: $0) },
          findOfflineNext: { offlineQueue.nextVideo(after: $0) }
        )
      },
      prepareNextVideo: { video in
        try await preparePlayableVideo(
          video,
          waitForPendingReports: {
            await playbackPositionPipeline.waitForPendingReports(fileID: $0)
          },
          resolve: { fileID in
            try await resolveSuccessorSource(
              fileID: fileID,
              localSource: { offlineQueue.localSource(for: $0) },
              resolve: { try await resolvePlaybackSource(fileID: $0, method: nil) }
            )
          }
        )
      },
      onPlayNext: { nextVideo in
        let completedRoute = selectedVideoRoute
        let nextRoute = PutioVideoRoute(nextVideo: nextVideo)
        selectedVideoRoute = nextRoute
        presentedVideoRoute = nextRoute
        // The completed video's folder shows its watched state; the
        // successor's folder is refreshed when that player is dismissed.
        if let completedRoute, completedRoute.parentID != nextRoute.parentID {
          refreshFolderAfterPlayback(completedRoute)
        }
      },
      castButton: playerCastButton,
      onCast: playerCastAction(for: route),
      castHandOff: PutioVideoConvertedHandOff(
        connection: { cast.connectionID },
        handOff: { startOverride, tracks in
          guard cast.castsVideo else { return false }
          castVideo(route, startingAt: startOverride, tracks: tracks)
          return cast.castingRoute != nil
        }),
      onOpenInVLC: vlcAction.map { open in { open(PutioFileRoute(video: route)) } },
      onFallbackPlays: { convertedFallbacks.remember(route.id) },
      resolveConverted: { fileID in
        try await resolvePlaybackSource(fileID: fileID, method: route.method, playsConverted: true)
      },
      subtitlePolicy: PutioSubtitleStartupPolicy(
        hideSubtitles: account.hideSubtitles,
        dontAutoSelectSubtitles: account.dontAutoSelectSubtitles),
      subtitleMemory: subtitleMemory,
      account: account,
      isOnline: { offlineQueue.isOnline },
      resolve: { fileID in
        try await resolvePlaybackSource(fileID: fileID, method: route.method)
      }
    )
  }

  #if DEBUG
    private var harnessProbes: some View {
      ZStack {
        if let presentedVideoRoute {
          HarnessPresentedVideoProbe(route: presentedVideoRoute)
        }
        if let harnessReportedPosition {
          HarnessPlaybackPositionProbe(
            fileID: harnessReportedPosition.fileID,
            seconds: harnessReportedPosition.seconds
          )
        }
        HarnessAudioSavesProbe(saves: harnessAudioSaves)
        HarnessExternalPlaybackProbe(requestCount: externalPlayback.openedRequestCount)
        HarnessPreviewRequestsProbe(requests: harnessPreviewRequests)
        HarnessPasteboardProbe()
        HarnessSearchRequestsProbe()
        HarnessHistoryRequestsProbe()
        HarnessConversionReadsProbe()
        HarnessDownloadsSyncProbe()
        HarnessStoredPlaybackProbe()
        if let reported = cast.reportedPosition {
          HarnessCastPositionProbe(fileID: reported.fileID, seconds: reported.seconds)
        }
        if let loads = cast.harnessController?.loadedURLs, !loads.isEmpty {
          HarnessCastLoadsProbe(urls: loads)
        }
        if let controller = cast.harnessController, controller.loaded != nil {
          HarnessCastTracksProbe(ids: controller.activeTrackIDs)
        }
      }
    }
  #endif

  private var playerCastButton: AnyView? {
    guard cast.showsCastButton else { return nil }
    return AnyView(PutioCastButton(model: cast))
  }

  private func playerCastAction(for route: PutioVideoRoute) -> (@MainActor @Sendable () -> Void)? {
    guard cast.castsVideo else { return nil }
    return {
      presentsCasting = true
      cast.cast(route, saves: castSaves)
      if cast.castingRoute == nil { presentsCasting = false }
    }
  }

  private func castVideo(
    _ route: PutioVideoRoute, startingAt startSeconds: Int? = nil,
    tracks: PutioVideoTrackChoice? = nil
  ) {
    cast.cast(route, saves: castSaves, startingAt: startSeconds, tracks: tracks)
    openCasting()
  }

  private var castSaves: PutioCastPositionSaves {
    PutioCastPositionSaves(
      remembersPosition: account.rememberVideoTime, pipeline: playbackPositionPipeline,
      report: { try await reportVideoPosition(fileID: $0, seconds: $1) })
  }

  private func reportVideoPosition(fileID: PutioFileID, seconds: Int) async throws {
    if offlineQueue.item(for: fileID)?.isPlayable == true {
      await offlineQueue.recordPosition(fileID: fileID, seconds: seconds)
    } else {
      try await runtime.reportPlaybackPosition(fileID: fileID, seconds: seconds)
    }
    continueWatching.positionSaved(fileID: fileID, seconds: seconds)
    #if DEBUG
      if scenario == .filesBrowser {
        harnessReportedPosition = (fileID, seconds)
      }
    #endif
  }

  private func castingRouteChanged(from previous: PutioVideoRoute?, to route: PutioVideoRoute?) {
    if let route {
      cancelVideoStart()
      presentsCasting = true
      selectedVideoRoute = route
      presentedVideoRoute = route
      return
    }
    let handback = cast.handback
    cast.clearHandback()
    guard presentsCasting, let shown = selectedVideoRoute else {
      presentsCasting = false
      if let previous { refreshFolderAfterPlayback(previous) }
      return
    }
    presentsCasting = false
    guard let handback, handback.route.id == shown.id else {
      dismissPresentedVideo()
      return
    }
    refreshFolderAfterPlayback(shown)
    let local = handback.seconds.map { handback.route.resuming(at: $0) } ?? handback.route
    selectedVideoRoute = local
    presentedVideoRoute = local
  }

  private func closeCasting() {
    presentsCasting = false
    selectedVideoRoute = nil
    presentedVideoRoute = nil
  }

  private func openCasting() {
    guard let route = cast.castingRoute else { return }
    presentsCasting = true
    selectedVideoRoute = route
    presentedVideoRoute = route
  }

  private var vlcAction: PutioFileSelection? {
    guard externalPlayback.isVLCInstalled else { return nil }
    return { route in Task { await externalPlayback.open(route) } }
  }

  private func cancelVideoStart() {
    videoStartTask?.cancel()
    videoStartTask = nil
    resumePrompter.answer(nil)
  }

  private func dismissPresentedVideo() {
    cancelVideoStart()
    presentsCasting = false
    guard let dismissedRoute = selectedVideoRoute else { return }
    selectedVideoRoute = nil
    presentedVideoRoute = nil
    refreshFolderAfterPlayback(dismissedRoute)
  }

  /// The player's final position report is enqueued by its teardown, which
  /// runs in the SwiftUI commit that removes the route. Waiting one main-actor
  /// turn before observing the pipeline makes that ordering explicit instead
  /// of relying on run-loop scheduling.
  private func refreshFolderAfterPlayback(_ route: PutioVideoRoute) {
    Task { @MainActor in
      await Task.yield()
      await playbackPositionPipeline.waitForPendingReports(fileID: route.id)
      folderRefreshRequests.request(folderID: route.parentID)
    }
  }

  private func resolveAudioSource(fileID: PutioFileID) async throws -> PutioPlaybackSource {
    let source = try await runtime.resolveAudioPlaybackSource(fileID: fileID)
    #if DEBUG
      guard scenario == .filesBrowser else { return source }
      guard let baseURL = HarnessMediaServer.baseURL() else {
        throw HarnessPlaybackFixtureError.missingResource
      }
      return PutioPlaybackSource(
        url: baseURL.appending(path: "runtime-proof-audio.m4a"),
        startFromSeconds: source.startFromSeconds
      )
    #else
      return source
    #endif
  }

  private func resolvePlaybackSource(
    fileID: PutioFileID, method: PutioPlaybackMethod?, playsConverted: Bool = false
  ) async throws -> PutioPlaybackResolution {
    let playbackMethod: PutioPlaybackMethod
    if let method {
      playbackMethod = method
    } else {
      playbackMethod = await appConfig.resolvePlaybackMethod()
    }
    let resolution = try await runtime.resolveVideoPlayback(
      fileID: fileID, method: playbackMethod,
      playsConverted: playsConverted || convertedFallbacks.contains(fileID),
      isPlayableInAVPlayer: { PutioDirectPlayback.isPlayableInAVPlayer($0) })
    #if DEBUG
      guard scenario == .filesBrowser, case .ready(let source) = resolution else {
        return resolution
      }
      if HarnessSeededAPI.refusesPlayback {
        guard let baseURL = HarnessMediaServer.baseURL() else {
          throw HarnessPlaybackFixtureError.missingResource
        }
        return .ready(
          PutioPlaybackSource(
            url: HarnessVideoFaults.url(for: .forbidden, mediaBaseURL: baseURL),
            startFromSeconds: source.startFromSeconds))
      }
      if source.original != nil {
        return .ready(try HarnessDirectPlay.source(for: source, fileID: fileID))
      }
      if fileID.rawValue == HarnessSeededAPI.failingOriginalFileID,
        HarnessDirectPlay.isConverted(source)
      {
        return .ready(try HarnessDirectPlay.converted(source))
      }
      if let fault = HarnessVideoFaults.next() {
        guard let baseURL = HarnessMediaServer.baseURL() else {
          throw HarnessPlaybackFixtureError.missingResource
        }
        return .ready(
          PutioPlaybackSource(
            url: HarnessVideoFaults.url(for: fault, mediaBaseURL: baseURL),
            startFromSeconds: source.startFromSeconds))
      }
      harnessPlaybackAttempt += 1
      let heldPath = HarnessHeldStream.path()
      let subtitledPath =
        HarnessAudioStream.path() ?? HarnessSubtitledStream.path(for: account)
      let fixtureURL: URL
      let probesInvalidFixture =
        heldPath == nil && fileID.rawValue != 411 && harnessPlaybackAttempt == 1
        && !HarnessSeededAPI.seedsEpisodeConversion
      if probesInvalidFixture {
        guard
          let invalidFixture = Bundle.main.url(
            forResource: "runtime-proof-invalid",
            withExtension: "m3u8",
            subdirectory: "HarnessMedia"
          )
        else {
          throw HarnessPlaybackFixtureError.missingResource
        }
        fixtureURL = invalidFixture
      } else {
        guard let baseURL = HarnessMediaServer.baseURL() else {
          throw HarnessPlaybackFixtureError.missingResource
        }
        fixtureURL = baseURL.appending(path: heldPath ?? subtitledPath ?? "runtime-proof.m3u8")
      }
      if probesInvalidFixture {
        do {
          let tracks = try await AVURLAsset(url: fixtureURL).loadTracks(
            withMediaType: .video
          )
          guard !tracks.isEmpty else {
            throw HarnessPlaybackFixtureError.invalidResource
          }
        } catch {
          throw HarnessPlaybackFixtureError.invalidResource
        }
      }
      return .ready(
        PutioPlaybackSource(
          url: fixtureURL,
          // Seeded positions exceed the 20-second subtitled fixture.
          startFromSeconds: subtitledPath == nil && heldPath == nil ? source.startFromSeconds : 0
        )
      )
    #else
      return resolution
    #endif
  }
}

private struct PutioSelectedVideoCover<Content: View>: View {
  @Binding var route: PutioVideoRoute?
  private let content: (PutioVideoRoute) -> Content

  init(
    route: Binding<PutioVideoRoute?>,
    @ViewBuilder content: @escaping (PutioVideoRoute) -> Content
  ) {
    _route = route
    self.content = content
  }

  @ViewBuilder
  var body: some View {
    if let route {
      content(route)
        .id(route.id)
    }
  }
}

/// SwiftUI runs `MainTabView.init` on every session update but keeps only the
/// first `State`, so the queue, which reads and writes its documents, is built
/// once on first use instead of on every init.
@MainActor
private final class PutioOfflineQueueHolder {
  private let make: @MainActor () -> PutioOfflineQueue
  private var built: PutioOfflineQueue?

  init(_ make: @escaping @MainActor () -> PutioOfflineQueue) { self.make = make }

  var queue: PutioOfflineQueue {
    if let built { return built }
    let queue = make()
    built = queue
    return queue
  }

  /// Stops only a queue that was built; teardown must not build one.
  func stop() { built?.stop() }
}

extension View {
  fileprivate func shellTabContent(
    _ toast: Binding<PutioToast?>, miniPlayer: PutioAudioMiniPlayerSlot,
    offersSidebar: Binding<Bool>
  ) -> some View {
    putioToast(toast)
      .tint(PutioTheme.Colors.textPrimary)
      .modifier(ShellTabBarVisibility())
      .modifier(PutioAudioMiniPlayerInset(slot: miniPlayer))
      .modifier(ShellSidebarReader(offersSidebar: offersSidebar))
  }
}

private struct ShellSidebarReader: ViewModifier {
  @Binding var offersSidebar: Bool
  @Environment(\.tabBarPlacement) private var tabBarPlacement

  func body(content: Content) -> some View {
    content.onChange(of: tabBarPlacement, initial: true) { _, placement in
      offersSidebar = placement == .topBar || placement == .sidebar
    }
  }
}

private struct ShellTabBarVisibility: ViewModifier {
  @State private var hiding = PutioTabBarHiding()

  func body(content: Content) -> some View {
    content
      .environment(\.putioTabBarHiding, hiding)
      .toolbarVisibility(hiding.hidesTabBar ? .hidden : .automatic, for: .tabBar)
  }
}
