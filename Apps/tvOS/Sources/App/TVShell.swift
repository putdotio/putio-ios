import PutioCore
import SwiftUI

enum TVTab: Hashable, CaseIterable {
  case home
  case files
  case search
  case history
  case account

  func isAvailable(for account: PutioAccountSnapshot, showsHome: Bool = true) -> Bool {
    switch self {
    case .home: showsHome
    case .history: account.historyEnabled
    case .files, .search, .account: true
    }
  }

  static func tabs(for account: PutioAccountSnapshot, showsHome: Bool = true) -> [TVTab] {
    allCases.filter { $0.isAvailable(for: account, showsHome: showsHome) }
  }

  var title: String {
    switch self {
    case .home: String(localized: "Home", bundle: .putioCore)
    case .files: String(localized: "Files", bundle: .putioCore)
    case .search: String(localized: "Search", bundle: .putioCore)
    case .history: String(localized: "History", bundle: .putioCore)
    case .account: String(localized: "Account", bundle: .putioCore)
    }
  }

  var icon: Image {
    switch self {
    case .home: Image(systemName: "house")
    case .files: Image(systemName: "folder")
    case .search: Image(systemName: "magnifyingglass")
    case .history: Image(systemName: "clock.arrow.circlepath")
    case .account: Image(systemName: "person.crop.circle")
    }
  }

  var identifier: String {
    switch self {
    case .home: "tab.home"
    case .files: "tab.files"
    case .search: "tab.search"
    case .history: "tab.history"
    case .account: "tab.account"
    }
  }
}

enum TVRoute: Hashable {
  case trash
  case privacy
  case licenses
  case licenseText(PutioLicenseNotice)
  case folder(PutioFolderRoute)
  case file(PutioFileItem)
  case video(PutioFileItem, PutioVideoResumePrompt.Choice)
  case continueWatching(PutioContinueWatchingEntry)

  func isAvailable(for account: PutioAccountSnapshot) -> Bool {
    switch self {
    case .trash: account.trashEnabled
    case .privacy, .licenses, .licenseText, .folder, .file, .video, .continueWatching: true
    }
  }

  static func reconcile(_ path: [TVRoute], account: PutioAccountSnapshot) -> [TVRoute] {
    guard let index = path.firstIndex(where: { !$0.isAvailable(for: account) }) else {
      return path
    }
    return Array(path[..<index])
  }
}

struct TVShellNavigation: Equatable {
  var selection: TVTab = .home
  var paths: [TVTab: [TVRoute]] = [:]

  func path(for tab: TVTab) -> [TVRoute] {
    paths[tab] ?? []
  }

  var showsFullScreen: Bool {
    path(for: selection).last?.isFullScreen ?? false
  }

  mutating func setPath(_ path: [TVRoute], for tab: TVTab, account: PutioAccountSnapshot) {
    let allowed = TVRoute.reconcile(path, account: account)
    paths[tab] = allowed.isEmpty ? nil : allowed
  }

  mutating func reconcile(account: PutioAccountSnapshot, showsHome: Bool = true) {
    let tabs = TVTab.tabs(for: account, showsHome: showsHome)
    for tab in TVTab.allCases {
      guard tabs.contains(tab) else {
        paths[tab] = nil
        continue
      }
      if let path = paths[tab] { setPath(path, for: tab, account: account) }
    }
    if !tabs.contains(selection), let first = tabs.first { selection = first }
  }
}

struct TVSignedInShell: View {
  let runtime: PutioRuntime
  let account: PutioAccountSnapshot

  @Environment(\.scenePhase) private var scenePhase
  @State private var navigation: TVShellNavigation
  @State private var showHome: PutioShowHomePreference
  @State private var trashReconciliation = PutioTrashReconciliation()
  @State private var folderRefreshRequests = PutioFolderRefreshRequests()
  @State private var playbackPositionPipeline = PutioPlaybackPositionPipeline()
  @State private var historyActivations = 0
  @State private var audioPlayback = PutioAudioPlaybackSession(
    sleepTimer: PutioAudioSleepTimer(clock: PutioSystemSleepTimerClock()))
  @State private var continueWatching: PutioContinueWatchingModel

  init(runtime: PutioRuntime, account: PutioAccountSnapshot) {
    self.runtime = runtime
    self.account = account
    #if DEBUG
      HarnessContinueWatching.seed(scenario: HarnessLaunch.scenario, accountID: account.id)
    #endif
    _continueWatching = State(
      initialValue: PutioContinueWatchingModel(
        store: PutioContinueWatchingStore(accountID: account.id),
        rule: PutioPlayedRule(thresholdPercent: account.playedThresholdPercent)))
    let showHome = PutioShowHomePreference(accountID: account.id)
    _showHome = State(initialValue: showHome)
    _navigation = State(
      initialValue: TVShellNavigation(selection: showHome.isShown ? .home : .files))
  }

  var body: some View {
    TabView(selection: $navigation.selection) {
      ForEach(TVTab.tabs(for: account, showsHome: showHome.isShown), id: \.self) { tab in
        Tab(value: tab, role: tab == .search ? .search : nil) {
          stack(for: tab)
        } label: {
          if tab == .search {
            tab.icon
              .accessibilityLabel(Text(tab.title))
              .accessibilityIdentifier(tab.identifier)
          } else {
            Label {
              Text(tab.title)
            } icon: {
              tab.icon
            }
            .accessibilityIdentifier(tab.identifier)
          }
        }
      }
    }
    .coordinateSpace(.putioTVScreen)
    .overlay(alignment: .topLeading) {
      if !navigation.showsFullScreen { TVWordmark() }
    }
    .overlay(alignment: .topTrailing) {
      if !navigation.showsFullScreen, let model = audioPlayback.model {
        TVAudioMiniPlayer(
          model: model, onOpen: { audioPlayback.isPresented = true },
          onStop: { audioPlayback.stop() }
        )
        .focusSection()
        .padding(.trailing, TVShellLayout.miniPlayerTrailing)
        .padding(.top, TVShellLayout.miniPlayerTop)
        .ignoresSafeArea()
      }
    }
    .fullScreenCover(isPresented: $audioPlayback.isPresented) {
      if let model = audioPlayback.model {
        TVNowPlayingView(
          playback: audioPlayback, model: model, onClose: { audioPlayback.isPresented = false })
      }
    }
    .onChange(of: account) { previous, current in
      PutioAccountPreferencesReconciliation.apply(
        previous: previous, current: current, folders: folderRefreshRequests,
        trash: trashReconciliation)
      navigation.reconcile(account: current, showsHome: showHome.isShown)
      if previous.rememberVideoTime, !current.rememberVideoTime { continueWatching.removeAll() }
    }
    .onChange(of: account.playedThresholdPercent, initial: true) {
      let rule = PutioPlayedRule(thresholdPercent: account.playedThresholdPercent)
      playbackPositionPipeline.playedRule = rule
      continueWatching.setRule(rule)
    }
    .onChange(of: showHome.isShown) { _, shown in
      navigation.reconcile(account: account, showsHome: shown)
    }
    .onChange(of: navigation.selection) { _, tab in
      if tab == .home { Task { await runtime.refreshAccount() } }
      if tab == .history { historyActivations &+= 1 }
    }
    .onChange(of: scenePhase) { _, phase in
      guard phase == .active else { return }
      Task { await runtime.refreshAccount() }
      Task { await reconcileContinueWatching() }
    }
    .task { await continueWatching.follow(runtime.watchedChanges()) }
    .task(id: folderRefreshRequests.allFoldersSequence) {
      guard folderRefreshRequests.allFoldersSequence > 0 else { return }
      await reconcileContinueWatching(now: true)
    }
    .onDisappear { audioPlayback.stop() }
  }

  private func stack(for tab: TVTab) -> some View {
    NavigationStack(
      path: Binding(
        get: { navigation.path(for: tab) },
        set: { navigation.setPath($0, for: tab, account: account) })
    ) {
      root(for: tab)
        .navigationDestination(for: TVRoute.self) { route in
          destination(for: route, in: tab)
        }
    }
  }

  @ViewBuilder
  private func root(for tab: TVTab) -> some View {
    switch tab {
    case .home:
      TVHomeScreen(
        runtime: runtime, account: account, continueWatching: continueWatching,
        open: { open($0, in: tab) },
        play: { resume($0, in: tab) },
        reconcile: { await reconcileContinueWatching() }
      )
    case .files:
      TVFolderView(
        route: .root, runtime: runtime, account: account,
        refreshRequests: folderRefreshRequests, open: { open($0, in: tab) },
        play: { play($0, $1, in: tab) })
    case .search:
      TVSearchView(
        runtime: runtime, account: account, refreshRequests: folderRefreshRequests,
        open: { open($0, in: tab) }, play: { play($0, $1, in: tab) })
    case .history:
      TVHistoryView(runtime: runtime, open: { open($0, in: tab) })
        .environment(\.tvHistoryActivations, historyActivations)
    case .account:
      TVAccountView(runtime: runtime, showHome: showHome)
    }
  }

  private func open(_ item: PutioFileItem, in tab: TVTab) {
    switch PutioFileRoute(item: item).openAction {
    case .audio(let route):
      presentAudio(route)
      return
    case .video:
      audioPlayback.stop()
    default:
      break
    }
    navigation.setPath(navigation.path(for: tab) + [.opening(item)], for: tab, account: account)
  }

  private func play(_ item: PutioFileItem, _ choice: PutioVideoResumePrompt.Choice, in tab: TVTab) {
    audioPlayback.stop()
    navigation.setPath(
      navigation.path(for: tab) + [.video(item, choice)], for: tab, account: account)
  }

  private func reconcileContinueWatching(now: Bool = false) async {
    let loadFile: @MainActor (PutioFileID) async throws -> PutioFileItem = {
      try await runtime.getFile(fileID: $0)
    }
    let markPlayed: @MainActor (PutioFileID) async throws -> Void = {
      try await runtime.setFileWatched(fileID: $0, watched: true)
    }
    if now {
      await continueWatching.reconcile(loadFile: loadFile, markPlayed: markPlayed)
    } else {
      await continueWatching.reconcileIfDue(loadFile: loadFile, markPlayed: markPlayed)
    }
  }

  private func resume(_ entry: PutioContinueWatchingEntry, in tab: TVTab) {
    if entry.kind == .audio { return presentAudio(entry.audioRoute) }
    audioPlayback.stop()
    navigation.setPath(
      navigation.path(for: tab) + [.continueWatching(entry)], for: tab, account: account)
  }

  private func presentAudio(_ route: PutioAudioRoute) {
    if audioPlayback.model?.track.id == route.id {
      audioPlayback.isPresented = true
      return
    }
    audioPlayback.retire()
    audioPlayback.present(
      TVAudioPlayback.makeModel(
        route: route, runtime: runtime, pipeline: playbackPositionPipeline,
        continueWatching: continueWatching))
  }

  @ViewBuilder
  private func destination(for route: TVRoute, in tab: TVTab) -> some View {
    switch route {
    case .trash:
      TVTrashView(
        runtime: runtime, reconciliation: trashReconciliation,
        refreshRequests: folderRefreshRequests)
    case .privacy:
      TVPrivacyControlsView(runtime: runtime)
    case .licenses:
      TVLicensesView()
    case .licenseText(let notice):
      TVLicenseTextView(notice: notice)
    case .folder(let folder):
      TVFolderView(
        route: folder, runtime: runtime, account: account,
        refreshRequests: folderRefreshRequests, open: { open($0, in: tab) },
        play: { play($0, $1, in: tab) })
    case .file(let item):
      if case .video(let video) = PutioFileRoute(item: item).openAction {
        TVVideoCover {
          TVVideoSession(
            route: video, runtime: runtime, account: account, pipeline: playbackPositionPipeline,
            continueWatching: continueWatching, refreshRequests: folderRefreshRequests
          )
        }
        .toolbar(.hidden, for: .tabBar)
      } else {
        TVFileScreen(item: item)
      }
    case .video(let item, _):
      if let video = route.videoRoute {
        TVVideoCover {
          TVVideoSession(
            route: video, runtime: runtime, account: account,
            pipeline: playbackPositionPipeline, continueWatching: continueWatching,
            refreshRequests: folderRefreshRequests
          )
        }
        .toolbar(.hidden, for: .tabBar)
      } else {
        TVFileScreen(item: item)
      }
    case .continueWatching(let entry):
      TVVideoCover {
        TVVideoSession(
          route: entry.videoRoute, runtime: runtime, account: account,
          pipeline: playbackPositionPipeline, continueWatching: continueWatching,
          refreshRequests: folderRefreshRequests
        )
      }
      .toolbar(.hidden, for: .tabBar)
    }
  }
}

struct TVWordmark: View {
  var body: some View {
    Image.putioWordmark
      .resizable()
      .scaledToFit()
      .frame(height: TVShellLayout.wordmarkHeight)
      .padding(.leading, TVShellLayout.wordmarkLeading)
      .padding(.top, TVShellLayout.wordmarkTop)
      .ignoresSafeArea()
      .accessibilityLabel(Text(verbatim: "put.io"))
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("shell.wordmark")
      .allowsHitTesting(false)
  }
}

enum TVShellLayout {
  static let wordmarkHeight: CGFloat = 40
  static let wordmarkLeading: CGFloat = 80
  static let wordmarkTop: CGFloat = 64
  static let miniPlayerTrailing: CGFloat = 0
  static let miniPlayerTop: CGFloat = 54
}

extension TVRoute {
  var videoRoute: PutioVideoRoute? {
    guard case .video(let item, let choice) = self,
      case .video(let video) = PutioFileRoute(item: item).openAction
    else { return nil }
    return video.starting(with: choice)
  }

  var isFullScreen: Bool {
    switch self {
    case .video, .continueWatching, .licenseText: return true
    default: break
    }
    guard case .file(let item) = self else { return false }
    if case .video = PutioFileRoute(item: item).openAction { return true }
    return false
  }

  var identifier: String {
    switch self {
    case .trash: "trash"
    case .privacy: "privacy"
    case .licenses: "licenses"
    case .licenseText(let notice): "license-text.\(notice.id)"
    case .folder(let folder): "folder.\(folder.id.rawValue)"
    case .file(let item): "file.\(item.id.rawValue)"
    case .video(let item, _): "video.\(item.id.rawValue)"
    case .continueWatching(let entry): "continue-watching.\(entry.fileID.rawValue)"
    }
  }
}

extension EnvironmentValues {
  @Entry var tvHistoryActivations = 0
}
