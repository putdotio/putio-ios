import PutioCore
import SwiftUI

struct TVSessionRootView: View {
  private let scenario: HarnessScenario
  @State private var runtime: PutioRuntime
  @Environment(\.scenePhase) private var scenePhase

  init(scenario: HarnessScenario) {
    self.scenario = scenario
    let runtime = PutioRuntimeFactory.make(scenario: scenario)
    runtime.session.reportFailure = { SentryTelemetry.report($0) }
    _runtime = State(initialValue: runtime)
  }

  var body: some View {
    ZStack {
      switch runtime.session.state {
      case .unknown:
        if runtime.session.isSignOutCleanupPending {
          PutioLoadingStateView(title: String(localized: "Signing out", bundle: .putioCore))
        } else {
          Color("MoonriseBackground").ignoresSafeArea()
        }
      case .signedOut, .authenticating:
        TVSignInView(session: runtime.session)
      case .signingOut:
        PutioLoadingStateView(title: String(localized: "Signing out", bundle: .putioCore))
      case .signedIn(let account), .signedInUnconfirmed(let account):
        TVSignedInShell(runtime: runtime, account: account)
          .id(account.id)
      }
    }
    .background(PutioTheme.Colors.background.ignoresSafeArea())
    .modifier(
      MoonriseLaunch(
        title: String(localized: "Checking your session", bundle: .putioCore),
        session: runtime.session.state, interrupted: runtime.session.isSignOutCleanupPending)
    )
    #if DEBUG
      .modifier(
        HarnessLiveSessionProbe(
          session: runtime.session,
          tokenStore: scenario == .live ? PutioRuntimeFactory.liveTokenStore : nil))
    #endif
    .onChange(of: runtime.session.state, initial: true) { previous, state in
      PutioDiagnostics.sessionDidChange(state)
      if let account = previous.account, case .signingOut = state {
        PutioContinueWatchingStore.clear(accountID: account.id)
      }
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
    }
  }
}
