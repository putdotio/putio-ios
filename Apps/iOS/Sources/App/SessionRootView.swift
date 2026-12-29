import Network
import PutioCore
import SwiftUI

struct SessionRootView: View {
  private let scenario: HarnessScenario
  @State private var runtime: PutioRuntime
  @State private var cast: PutioCastModel
  @State private var deepLinks = PutioDeepLinkModel()
  @Environment(\.scenePhase) private var scenePhase

  init(scenario: HarnessScenario) {
    self.scenario = scenario
    let runtime = PutioRuntimeFactory.make(scenario: scenario)
    runtime.session.reportFailure = { SentryTelemetry.report($0) }
    _runtime = State(initialValue: runtime)
    _cast = State(
      initialValue: PutioCastControllerFactory.makeModel(runtime: runtime, scenario: scenario))
  }

  var body: some View {
    ZStack {
      switch runtime.session.state {
      case .unknown:
        if runtime.session.isSignOutCleanupPending {
          SessionProgressScreen(title: String(localized: "Signing out…"))
        } else {
          Color("MoonriseBackground").ignoresSafeArea()
        }
      case .signingOut:
        SessionProgressScreen(title: String(localized: "Signing out…"))
      case .signedOut, .authenticating:
        // One branch keeps the welcome screen mounted under the browser
        // sheet instead of swapping in a loading screen.
        SignInView(session: runtime.session, scenario: scenario)
      case .signedIn(let account), .signedInUnconfirmed(let account):
        MainTabView(
          runtime: runtime,
          cast: cast,
          account: account,
          deepLinks: deepLinks,
          scenario: scenario,
          autoSignOutAfterSeconds: scenario == .signedIn ? 5 : nil
        )
        .id(account.id)
      }
    }
    .background(PutioTheme.Colors.background)
    .modifier(
      MoonriseLaunch(
        title: String(localized: "Restoring your session…"), session: runtime.session.state,
        interrupted: runtime.session.isSignOutCleanupPending,
        navigating: deepLinks.hasReceivedLink)
    )
    .onOpenURL { deepLinks.receive($0) }
    .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
      if let url = activity.webpageURL { deepLinks.receive(url) }
    }
    .onChange(of: runtime.session.state, initial: true) { previous, state in
      PutioDiagnostics.sessionDidChange(state)
      PutioSupportMessenger.shared.sessionDidChange(
        state, identity: runtime.session.supportIdentity)
      deepLinks.updateSession(state)
      PutioOfflineNotifications.shared.updateSession(deepLinks: deepLinks) {
        [session = runtime.session] in
        PutioOfflineNotifications.Session(
          session.state, generation: session.authenticationGeneration,
          cleanupPending: session.isSignOutCleanupPending)
      }
      if case .signingOut = state, let previousAccount = previous.account {
        PutioContinueWatchingStore.clear(accountID: previousAccount.id)
        PutioConvertedFallbacks.clear(accountID: previousAccount.id)
        PutioAutoRotateMemory.clear(accountID: previousAccount.id)
      }
    }
    .onChange(
      of: PutioCastAccount(
        runtime.session.state, cleanupPending: runtime.session.isSignOutCleanupPending),
      initial: true
    ) { previous, account in
      switch account {
      case .restoring: break
      case .inactive: cast.leaveAccount()
      case .active(let id):
        if case .active(let old) = previous, old != id { cast.leaveAccount() }
        cast = PutioCastControllerFactory.makeModel(
          runtime: runtime, scenario: scenario, reusing: cast.googleController)
        cast.googleController?.restoreAccount(id)
      }
    }
    #if DEBUG
      .modifier(
        HarnessLiveSessionProbe(
          session: runtime.session,
          tokenStore: scenario == .live ? PutioRuntimeFactory.liveTokenStore : nil))
    #endif
    .overlay(alignment: .topLeading) {
      #if DEBUG
        if scenario == .filesBrowser || scenario == .live {
          Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityValue(HarnessSessionCheck.value(for: runtime.session.state))
            .accessibilityIdentifier("session.check")
            .allowsHitTesting(false)
        }
        if scenario == .filesBrowser, let controller = cast.harnessController {
          Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel("Cast receiver")
            .accessibilityValue(
              "connected=\(controller.connection.isConnected);loaded=\(controller.loaded != nil)"
            )
            .accessibilityIdentifier("cast.receiver-state")
            .allowsHitTesting(false)
        }
      #endif
    }
    .task(id: deepLinks.request) {
      guard let account = runtime.session.state.account else { return }
      deepLinks.startResolving(historyEnabled: account.historyEnabled) {
        try await runtime.getFile(fileID: $0)
      }
    }
    .sheet(
      isPresented: Binding(
        get: { deepLinks.presentsStatus },
        set: { if !$0 { deepLinks.cancel() } }
      )
    ) {
      NavigationStack {
        Group {
          if let failure = deepLinks.failure {
            PutioErrorStateView(
              title: String(localized: "Can’t open link"), message: failure.message,
              retryTitle: failure.canRetry
                ? String(localized: "Try again", bundle: .putioCore) : nil,
              retryIdentifier: "link.retry",
              retry: failure.canRetry ? { deepLinks.retry() } : nil
            )
          } else {
            PutioLoadingStateView(title: String(localized: "Opening link…"))
              .accessibilityIdentifier("link.loading")
          }
        }
        .putioContentBackground()
        .navigationTitle("Open link")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Close", bundle: .putioCore)) { deepLinks.cancel() }
              .accessibilityIdentifier("link.close")
          }
        }
      }
      .preferredColorScheme(.dark)
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { Task { await runtime.session.retryUnreadableRestore() } }
    }
    .task {
      let available = NotificationCenter.default.notifications(
        named: UIApplication.protectedDataDidBecomeAvailableNotification)
      for await _ in available {
        await runtime.session.retryUnreadableRestore()
      }
    }
    .task {
      await runtime.session.restore()
      for await path in NWPathMonitor() where path.status == .satisfied {
        await runtime.session.revalidate()
      }
    }
  }
}

#if DEBUG
  private enum HarnessSessionCheck {
    static func value(for state: PutioSessionState) -> String {
      switch state {
      case .signedIn: "confirmed"
      case .signedInUnconfirmed: "unconfirmed"
      case .unknown, .signedOut, .authenticating, .signingOut: "none"
      }
    }
  }
#endif
