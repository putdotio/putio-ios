import PutioCore
import SwiftUI
import UIKit

/// What the code screen shows, derived from the session store so the view
/// owns no flow state of its own.
enum TVSignInPhase: Equatable {
  case fetchingCode
  case awaitingApproval(PutioDeviceCode)
  case expired(PutioDeviceCode)
  case signingIn(PutioDeviceCode)
  case rateLimited(until: Date)
  case failed(PutioSignedOutNotice)

  init(state: PutioSessionState, deviceCodeSignIn: PutioDeviceCodeSignInState?) {
    switch state {
    case .signedOut(let reason):
      if let notice = PutioSignedOutNotice(reason: reason, device: .appleTV),
        notice.kind != .sessionExpired
      {
        self = .failed(notice)
      } else {
        self = .fetchingCode
      }
    case .authenticating:
      switch deviceCodeSignIn {
      case .awaitingApproval(let code): self = .awaitingApproval(code)
      case .expired(let code): self = .expired(code)
      case .signingIn(let code): self = .signingIn(code)
      case .rateLimited(let until): self = .rateLimited(until: until)
      case .fetchingCode, nil: self = .fetchingCode
      }
    default:
      self = .fetchingCode
    }
  }
}

struct TVSignInView: View {
  let session: PutioSessionStore
  var restoreRetryInterval: Duration = .seconds(15)
  @State private var sessionExpired = false

  var body: some View {
    TVSignInScreen(
      phase: TVSignInPhase(state: session.state, deviceCodeSignIn: session.deviceCodeSignIn),
      sessionExpired: PutioSignedOutNotice(
        reason: sessionExpired ? .sessionExpired : nil, device: .appleTV),
      requestCode: { Task { await session.signInWithDeviceCode() } },
      retryRestore: { Task { await session.restore() } },
      discardCredential: { session.discardUnrestoredCredential() }
    )
    // A fresh signed-out screen asks for a code on its own; failures wait for
    // an explicit retry so an unreachable API cannot loop.
    .onChange(of: session.state, initial: true) { _, state in
      if state == .signedOut(.sessionExpired) { sessionExpired = true }
    }
    .onChange(of: startsAutomatically, initial: true) { _, starts in
      if starts { Task { await session.signInWithDeviceCode() } }
    }
    .task(id: retriesRestore) {
      guard retriesRestore else { return }
      while !Task.isCancelled {
        try? await Task.sleep(for: restoreRetryInterval)
        guard !Task.isCancelled else { return }
        await session.restore()
      }
    }
  }

  private var retriesRestore: Bool {
    if case .signedOut(.restoreFailed(.sessionCheck, _)) = session.state { return true }
    return false
  }

  private var startsAutomatically: Bool {
    switch session.state {
    case .signedOut(nil), .signedOut(.userSignedOut), .signedOut(.sessionExpired): true
    default: false
    }
  }
}

struct TVSignInScreen: View {
  let phase: TVSignInPhase
  var sessionExpired: PutioSignedOutNotice?
  let requestCode: () -> Void
  let retryRestore: () -> Void
  var discardCredential: () -> Void = {}

  var body: some View {
    GeometryReader { proxy in
      screen.environment(\.putioTVScreenSpaceTop, proxy.safeAreaInsets.top)
    }
  }

  private var screen: some View {
    Group {
      switch phase {
      case .failed(let notice):
        TVSignInFailure(title: notice.title, message: notice.message) {
          failureActions(notice)
        }
      case .rateLimited(let until):
        TimelineView(.periodic(from: .now, by: 1)) { context in
          TVSignInFailure(
            title: String(localized: "Too many requests", bundle: .putioCore),
            message: TVSignInPhase.rateLimitMessage(until: until, now: context.date),
            messageIdentifier: "auth.rate-limited"
          ) {}
        }
      case .fetchingCode, .awaitingApproval, .expired, .signingIn:
        linkScreen
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .tvOverscanPadding()
    .background(PutioTheme.Colors.background.ignoresSafeArea())
    .coordinateSpace(.putioTVScreen)
  }

  @ViewBuilder
  private func failureActions(_ notice: PutioSignedOutNotice) -> some View {
    if let actions = notice.restoreActions {
      PutioButton(
        actions.retryTitle, icon: .arrowCounterClockwise, tier: .primary, action: retryRestore
      )
      .accessibilityIdentifier("auth.retry")
      PutioButton(actions.discardTitle, tier: .secondary, action: discardCredential)
        .accessibilityIdentifier("auth.discard-credential")
    } else {
      PutioButton(
        String(localized: "Try again", bundle: .putioCore), icon: .arrowCounterClockwise,
        tier: .primary, action: requestCode
      )
      .accessibilityIdentifier("auth.retry")
    }
  }

  private var linkScreen: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        TVSignInGreeting()
        Text(sessionExpired?.title ?? String(localized: "Sign in to put.io", bundle: .putioCore))
          .putioFont(PutioTVTypeScale.title)
          .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
          .padding(.top, TVSignInLayout.titleGap)
          .accessibilityIdentifier("auth.title")
        if let sessionExpired {
          Text(sessionExpired.message)
            .putioFont(PutioTheme.TV.Typography.caption)
            .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
            .padding(.top, TVSignInLayout.messageGap)
            .accessibilityIdentifier("auth.session-expired")
        }
      }
      .padding(.top, TVSignInLayout.greetingTop)
      .frame(height: TVSignInLayout.columnsTop, alignment: .top)
      HStack(alignment: .top, spacing: 0) {
        phoneColumn
          .frame(maxWidth: .infinity)
        TVSignInDivider()
        browserColumn
          .frame(maxWidth: .infinity)
      }
      .frame(maxHeight: .infinity, alignment: .top)
    }
  }

  private var phoneColumn: some View {
    VStack(spacing: TVSignInLayout.columnGap) {
      TVSignInColumnTitle(String(localized: "With your phone", bundle: .putioCore))
      Group {
        if let deviceCode = phase.deviceCode {
          TVSignInQRCode(link: deviceCode.link, isDimmed: phase.isExpired)
        } else {
          RoundedRectangle(cornerRadius: TVSignInLayout.qrCornerRadius, style: .continuous)
            .fill(PutioTheme.Colors.surface)
            .frame(width: TVSignInLayout.qrSize, height: TVSignInLayout.qrSize)
        }
      }
      Text("Scan with your camera and approve.", bundle: .putioCore)
        .putioFont(PutioTheme.TV.Typography.caption)
        .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
        .multilineTextAlignment(.center)
    }
  }

  private var browserColumn: some View {
    VStack(spacing: TVSignInLayout.columnGap) {
      TVSignInColumnTitle(String(localized: "In a browser", bundle: .putioCore))
      Text(Self.linkInstruction)
        .putioFont(PutioTheme.TV.Typography.caption)
        .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
        .multilineTextAlignment(.center)
      status
      TVSignInCodeTiles(code: phase.deviceCode?.code, isDimmed: phase.isExpired)
      PutioButton(
        String(localized: "Get a new code", bundle: .putioCore), icon: .arrowsClockwise,
        tier: .primary, action: requestCode
      )
      .disabled(phase.deviceCode == nil || phase.isSigningIn)
      .accessibilityIdentifier("auth.new-code")
    }
  }

  static var linkInstruction: AttributedString {
    let link = String(localized: "put.io/link", bundle: .putioCore)
    var text = AttributedString(
      String(localized: "Go to \(link) and enter", bundle: .putioCore))
    if let range = text.range(of: link) {
      text[range].foregroundColor = PutioTheme.Colors.accent
      text[range].font = PutioTheme.TV.Typography.caption.font.weight(.medium)
    }
    return text
  }

  @ViewBuilder
  private var status: some View {
    switch phase {
    case .fetchingCode:
      TVSignInStatus(
        String(localized: "Getting a code", bundle: .putioCore), identifier: "auth.fetching-code")
    case .awaitingApproval(let code) where code.isOffline:
      TVSignInStatus(
        String(localized: "No connection. Still trying.", bundle: .putioCore),
        identifier: "auth.offline", icon: .wifiSlash)
    case .awaitingApproval:
      TVSignInStatus(
        String(localized: "Waiting for authentication…", bundle: .putioCore),
        identifier: "auth.awaiting-approval")
    case .signingIn:
      TVSignInStatus(
        String(localized: "Signing you in", bundle: .putioCore), identifier: "auth.signing-in")
    case .expired:
      Text("This code expired.", bundle: .putioCore)
        .putioFont(PutioTheme.TV.Typography.caption)
        .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
        .accessibilityIdentifier("auth.code-expired")
    case .rateLimited, .failed:
      EmptyView()
    }
  }
}

extension TVSignInPhase {
  var deviceCode: PutioDeviceCode? {
    switch self {
    case .awaitingApproval(let code), .expired(let code), .signingIn(let code): code
    case .fetchingCode, .rateLimited, .failed: nil
    }
  }

  static func rateLimitMessage(until: Date, now: Date) -> String {
    let minutes = Int(max(1, (until.timeIntervalSince(now) / 60).rounded(.up)))
    return String(localized: "Try again in \(minutes) minutes.", bundle: .putioCore)
  }

  var isSigningIn: Bool {
    if case .signingIn = self { return true }
    return false
  }

  var isExpired: Bool {
    if case .expired = self { return true }
    return false
  }
}

/// The launch check of a saved sign-in, before the shell or sign-in shows.
struct TVSessionCheckingView: View {
  var body: some View {
    VStack(spacing: PutioTheme.TV.Spacing.medium) {
      TVSignInWordmark()
      Spacer()
      PutioLoadingStateView(title: String(localized: "Checking your session", bundle: .putioCore))
        .fixedSize()
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .tvOverscanPadding()
    .background(PutioTheme.Colors.background.ignoresSafeArea())
  }
}

private struct TVSignInFailure<Actions: View>: View {
  let title: String
  let message: String
  var messageIdentifier = "auth.failure"
  @ViewBuilder let actions: () -> Actions

  var body: some View {
    VStack(spacing: PutioTheme.TV.Spacing.medium) {
      TVSignInWordmark()
      PutioTVErrorLayout(
        kaomoji: .knockedOut, title: title, message: message,
        messageIdentifier: messageIdentifier, actions: actions)
    }
  }
}

private struct TVSignInGreeting: View {
  var body: some View {
    Text(verbatim: TVSignInLayout.greetingKaomoji)
      .putioFont(PutioTVTypeScale.stateKaomoji)
      .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
      .frame(
        height: PutioTVTypeScale.stateKaomoji.size * PutioTVTypeScale.stateKaomoji.lineHeight
      )
      .accessibilityHidden(true)
  }
}

private struct TVSignInWordmark: View {
  var body: some View {
    Image.putioWordmark
      .resizable()
      .scaledToFit()
      .frame(height: TVSignInLayout.wordmarkHeight)
      .accessibilityLabel(Text(verbatim: "put.io"))
  }
}

private struct TVSignInColumnTitle: View {
  let title: String

  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title)
      .putioFont(PutioTVTypeScale.columnTitle)
      .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
  }
}

private struct TVSignInDivider: View {
  var body: some View {
    VStack(spacing: PutioTheme.TV.Spacing.small) {
      line
      Text("or", bundle: .putioCore)
        .putioFont(PutioTheme.TV.Typography.small)
        .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
      line
    }
    .accessibilityHidden(true)
  }

  private var line: some View {
    Rectangle()
      .fill(PutioTheme.Colors.separator)
      .frame(width: 2)
      .frame(maxHeight: .infinity)
  }
}

/// The activation code as one tile per letter, dimmed once it expires.
private struct TVSignInCodeTiles: View {
  let code: String?
  let isDimmed: Bool

  var body: some View {
    HStack(spacing: PutioTheme.TV.Spacing.xs) {
      ForEach(Array(letters.enumerated()), id: \.offset) { _, letter in
        Text(verbatim: letter)
          .putioFont(PutioTabularFontRole(base: PutioTheme.TV.Typography.heading))
          .foregroundStyle(
            isDimmed || code == nil
              ? PutioTheme.TV.Colors.textTertiary.opacity(TVSignInLayout.dimmedOpacity)
              : PutioTheme.TV.Colors.textPrimary
          )
          .frame(width: TVSignInLayout.tileWidth, height: TVSignInLayout.tileHeight)
          .background(
            PutioTheme.Colors.surface.opacity(isDimmed ? TVSignInLayout.dimmedOpacity * 2 : 1),
            in: RoundedRectangle(cornerRadius: PutioTheme.TV.radius, style: .continuous))
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: code ?? ""))
    .accessibilityIdentifier("auth.device-code")
    .accessibilityValue(code ?? "")
  }

  private var letters: [String] {
    guard let code else {
      return Array(repeating: " ", count: TVSignInLayout.placeholderLength)
    }
    return code.map(String.init)
  }
}

struct TVSignInQRCode: View {
  let link: URL
  var isDimmed = false

  var body: some View {
    PutioQRCodeView(link.absoluteString, size: TVSignInLayout.qrSize)
      .opacity(isDimmed ? TVSignInLayout.dimmedOpacity : 1)
      .accessibilityElement()
      .accessibilityLabel(Text("QR code to sign in on your phone", bundle: .putioCore))
      .accessibilityIdentifier("auth.qr-code")
  }
}

enum TVSignInLayout {
  static let qrSize: CGFloat = 300
  static let qrCornerRadius: CGFloat = 36
  static let dimmedOpacity = 0.3
  static let tileWidth: CGFloat = 92
  static let tileHeight: CGFloat = 116
  static let placeholderLength = 6
  static let statusIconSize: CGFloat = 32
  static let wordmarkHeight: CGFloat = 48
  static let greetingKaomoji = "┌( ಠ‿ಠ)┘"
  static let greetingTop: CGFloat = 50
  static let titleGap: CGFloat = 36
  static let messageGap: CGFloat = 14
  static let columnsTop: CGFloat = 390
  static let columnGap: CGFloat = 26
}

private struct TVSignInStatus: View {
  let text: String
  let identifier: String
  var icon: PutioIcon?

  init(_ text: String, identifier: String, icon: PutioIcon? = nil) {
    self.text = text
    self.identifier = identifier
    self.icon = icon
  }

  var body: some View {
    HStack(spacing: PutioTheme.TV.Spacing.small) {
      if let icon {
        Image(putioIcon: icon)
          .resizable()
          .scaledToFit()
          .frame(width: TVSignInLayout.statusIconSize, height: TVSignInLayout.statusIconSize)
          .foregroundStyle(PutioTheme.Colors.accent)
          .accessibilityHidden(true)
      } else {
        ProgressView()
      }
      Text(text)
        .putioFont(PutioTheme.TV.Typography.caption)
        .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
        .accessibilityIdentifier(identifier)
    }
  }
}
