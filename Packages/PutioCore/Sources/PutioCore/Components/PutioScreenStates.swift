import SwiftUI

public struct PutioLoadingStateView: View {
  private let title: String?
  private let titleVisibility: Visibility
  #if os(tvOS)
    private var centersOnScreen = false
    @Environment(\.putioTVScreenSpaceTop) private var screenSpaceTop
  #endif

  public init(title: String? = nil, titleVisibility: Visibility = .visible) {
    self.title = title
    self.titleVisibility = titleVisibility
  }

  public static var files: Self {
    Self(title: String(localized: "Loading files…", bundle: .putioCore), titleVisibility: .hidden)
  }

  #if os(tvOS)
    public func centeredOnScreen() -> Self {
      var view = self
      view.centersOnScreen = true
      return view
    }
  #endif

  public var body: some View {
    #if os(tvOS)
      if centersOnScreen {
        GeometryReader { proxy in
          stack
            .position(
              x: proxy.size.width / 2,
              y: PutioScreenStateLayout.loadingScreenCenter - screenSpaceTop
                - proxy.frame(in: .putioTVScreen).minY)
        }
      } else {
        stack.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    #else
      stack.frame(maxWidth: .infinity, maxHeight: .infinity)
    #endif
  }

  private var stack: some View {
    VStack(spacing: PutioScreenStateLayout.contentGap) {
      PutioScreenStateSpinner(
        accessibilityLabel: titleVisibility == .hidden ? title : nil
      )
      if let title, titleVisibility != .hidden {
        Text(title)
          .putioFont(PutioScreenStateLayout.messageFont)
          .foregroundStyle(PutioTheme.Colors.textSecondary)
      }
    }
  }
}

private struct PutioScreenStateSpinner: View {
  let accessibilityLabel: String?

  var body: some View {
    let spinner = ProgressView()
      .controlSize(.large)
      .tint(PutioScreenStateLayout.spinnerTint)
    if let accessibilityLabel {
      spinner.accessibilityLabel(accessibilityLabel)
    } else {
      spinner
    }
  }
}

public struct PutioEmptyStateView: View {
  private enum Glyph {
    case icon(PutioIcon)
    case kaomoji(PutioKaomoji)
    case hidden
  }

  private let glyph: Glyph
  private let title: String
  private let message: AttributedString?
  private let action: PutioScreenStateAction?
  private var isCompact = false
  #if os(tvOS)
    private var screenTop: CGFloat?
  #endif

  public init(
    icon: PutioIcon = .folderFill,
    title: String,
    message: String? = nil,
    actionTitle: String? = nil,
    action: (() -> Void)? = nil
  ) {
    self.glyph = .icon(icon)
    self.title = title
    self.message = message.map(AttributedString.init)
    self.action = PutioScreenStateAction.optional(title: actionTitle, icon: nil, perform: action)
  }

  public init(
    kaomoji: PutioKaomoji,
    title: String,
    message: String? = nil,
    actionTitle: String? = nil,
    actionIcon: PutioIcon? = nil,
    actionIdentifier: String? = nil,
    action: (() -> Void)? = nil
  ) {
    self.init(
      kaomoji: kaomoji, title: title, attributedMessage: message.map(AttributedString.init),
      actionTitle: actionTitle, actionIcon: actionIcon, actionIdentifier: actionIdentifier,
      action: action)
  }

  public init(
    kaomoji: PutioKaomoji,
    title: String,
    attributedMessage: AttributedString?,
    actionTitle: String? = nil,
    actionIcon: PutioIcon? = nil,
    actionIdentifier: String? = nil,
    action: (() -> Void)? = nil
  ) {
    self.glyph = .kaomoji(kaomoji)
    self.title = title
    self.message = attributedMessage
    self.action = PutioScreenStateAction.optional(
      title: actionTitle, icon: actionIcon, identifier: actionIdentifier, perform: action)
  }

  public static func folder(createFolder: (() -> Void)? = nil) -> Self {
    Self(
      kaomoji: .shrug,
      title: String(localized: "No files whatsoever!", bundle: .putioCore),
      message: String(localized: "Maybe you’d like to create a new folder?", bundle: .putioCore),
      actionTitle: String(localized: "Create folder", bundle: .putioCore),
      actionIcon: .folderSimplePlus,
      action: createFolder
    )
  }

  private init(placeholderTitle title: String, message: String) {
    self.glyph = .hidden
    self.title = title
    self.message = AttributedString(message)
    self.action = nil
  }

  public static func textOnly(title: String, message: String) -> Self {
    Self(placeholderTitle: title, message: message)
  }

  public static var history: Self {
    Self(
      kaomoji: .shrug,
      title: String(localized: "No history yet", bundle: .putioCore),
      message: String(
        localized: "Completed transfers and shared files will appear here.", bundle: .putioCore)
    )
  }

  #if os(tvOS)
    public func compact() -> Self {
      var view = self
      view.isCompact = true
      return view
    }

    public func anchored(screenTop: CGFloat) -> Self {
      var view = self
      view.screenTop = screenTop
      return view
    }
  #endif

  @ViewBuilder
  public var body: some View {
    #if os(tvOS)
      if isCompact {
        PutioCompactScreenStateContent(title: title, message: message, action: action) {
          glyphView
        }
      } else if case .kaomoji(let kaomoji) = glyph {
        PutioTVErrorLayout(
          kaomoji: kaomoji, title: title, attributedMessage: message,
          anchor: screenTop.map { .screenTop($0) } ?? .container
        ) {
          if let action {
            PutioScreenStateButton(action: action, size: PutioScreenStateLayout.actionSize)
          }
        }
      } else {
        content
      }
    #else
      content
    #endif
  }

  private var content: some View {
    PutioScreenStateContent(title: title, message: message, action: action) {
      glyphView
    }
  }

  @ViewBuilder
  private var glyphView: some View {
    switch glyph {
    case .icon(let icon): PutioScreenStateIcon(icon: icon, tint: PutioTheme.Colors.textDisabled)
    case .kaomoji(let kaomoji): PutioScreenStateKaomoji(kaomoji: kaomoji, isCompact: isCompact)
    case .hidden: EmptyView()
    }
  }
}

public struct PutioErrorStateView: View {
  private let icon: PutioIcon?
  private let title: String
  private let message: String?
  private let retry: PutioScreenStateAction?
  private var secondary: PutioScreenStateAction?
  private var showsWarningIcon = false

  public init(
    title: String,
    message: String? = nil,
    retryTitle: String? = nil,
    retryIdentifier: String? = nil,
    retry: (() -> Void)? = nil
  ) {
    self.icon = nil
    self.title = title
    self.message = message
    self.retry = PutioScreenStateAction.optional(
      title: retryTitle,
      icon: .arrowCounterClockwise,
      identifier: retryIdentifier,
      perform: retry
    )
  }

  public init(
    icon: PutioIcon,
    title: String,
    message: String?,
    retryIdentifier: String? = nil,
    retry: @escaping () -> Void
  ) {
    self.icon = icon
    self.title = title
    self.message = message
    self.retry = PutioScreenStateAction(
      title: PutioScreenStateLayout.retryTitle,
      icon: nil,
      identifier: retryIdentifier,
      prominent: true,
      perform: retry
    )
  }

  public init(
    icon: PutioIcon,
    title: String,
    message: String,
    actionTitle: String,
    actionIdentifier: String? = nil,
    prominent: Bool,
    action: (() -> Void)?
  ) {
    self.icon = icon
    self.title = title
    self.message = message
    self.retry = action.map {
      PutioScreenStateAction(
        title: actionTitle, icon: nil, identifier: actionIdentifier, prominent: prominent,
        perform: $0)
    }
  }

  public init(
    kind: PutioScreenErrorKind,
    retryIdentifier: String? = nil,
    retry: @escaping () -> Void
  ) {
    self.init(
      title: kind.title,
      message: kind.message,
      retryTitle: PutioScreenStateLayout.retryTitle,
      retryIdentifier: retryIdentifier,
      retry: retry
    )
  }

  public func secondaryAction(
    _ title: String, identifier: String? = nil, perform: @escaping () -> Void
  ) -> Self {
    var view = self
    view.secondary = PutioScreenStateAction(
      title: title, icon: nil, identifier: identifier, perform: perform)
    return view
  }

  #if os(tvOS)
    public func warningIcon() -> Self {
      var view = self
      view.showsWarningIcon = true
      return view
    }
  #endif

  public var body: some View {
    #if os(tvOS)
      if icon == nil, !showsWarningIcon {
        PutioTVErrorLayout(kaomoji: .uneasy, title: title, message: message) {
          if let retry {
            PutioScreenStateButton(action: retry, size: PutioScreenStateLayout.actionSize)
          }
          if let secondary {
            PutioScreenStateButton(action: secondary, size: PutioScreenStateLayout.actionSize)
          }
        }
      } else {
        content
      }
    #else
      content
    #endif
  }

  private var content: some View {
    PutioScreenStateContent(
      title: title, message: message.map(AttributedString.init), action: retry,
      secondary: secondary,
      titleFont: icon == nil
        ? PutioScreenStateLayout.titleFont : PutioScreenStateLayout.errorTitleFont,
      messageFont: icon == nil
        ? PutioScreenStateLayout.stateMessageFont : PutioScreenStateLayout.errorMessageFont,
      actionSize: icon == nil
        ? PutioScreenStateLayout.actionSize : PutioScreenStateLayout.prominentActionSize,
      messageWidth: icon == nil ? nil : PutioScreenStateLayout.iconedMessageWidth
    ) {
      if let icon {
        PutioScreenStateIcon(
          icon: icon, tint: PutioTheme.Colors.textSecondary,
          size: PutioScreenStateLayout.errorIconSize)
      } else {
        #if os(tvOS)
          PutioScreenStateIcon(icon: .warningCircle, tint: PutioTheme.Colors.destructive)
        #else
          PutioScreenStateKaomoji(kaomoji: .knockedOut)
        #endif
      }
    }
  }
}

#if !os(tvOS)
  public struct PutioOfflineBanner: View {
    @PutioScaledMetric private var iconSize: CGFloat
    @PutioScaledMetric private var contentGap: CGFloat

    public init() {
      _iconSize = PutioScaledMetric(PutioScreenStateLayout.bannerIconSize)
      _contentGap = PutioScaledMetric(PutioTheme.ScaledMetrics.contentGap)
    }

    public var body: some View {
      HStack(spacing: contentGap) {
        Image(putioIcon: .wifiSlash)
          .resizable()
          .scaledToFit()
          .frame(width: iconSize, height: iconSize)
          .foregroundStyle(PutioTheme.Colors.textSecondary)
          .accessibilityHidden(true)
        Text(message)
          .putioFont(PutioScreenStateLayout.messageFont)
          .foregroundStyle(PutioTheme.Colors.textPrimary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, PutioTheme.Spacing.space3)
      .padding(.vertical, PutioScreenStateLayout.bannerVerticalPadding)
      .background(
        PutioTheme.Colors.surface,
        in: RoundedRectangle(
          cornerRadius: PutioScreenStateLayout.bannerCornerRadius, style: .continuous)
      )
      .accessibilityElement(children: .combine)
    }

    private var message: String {
      #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
          return String(localized: "Offline. Showing what’s on this iPad.", bundle: .putioCore)
        }
      #endif
      return String(localized: "Offline. Showing what’s on this iPhone.", bundle: .putioCore)
    }
  }

  public struct PutioNextPageLoadingFooter: View {
    private let accessibilityLabel: String?

    public init(accessibilityLabel: String? = nil) {
      self.accessibilityLabel = accessibilityLabel
    }

    public var body: some View {
      PutioScreenStateSpinner(accessibilityLabel: accessibilityLabel)
        .frame(maxWidth: .infinity)
        .padding(.vertical, PutioTheme.Spacing.space3)
    }
  }

  public struct PutioNextPageFailedFooter: View {
    private let message: String
    private let retryIdentifier: String?
    private let retry: () -> Void

    public init(message: String, retryIdentifier: String? = nil, retry: @escaping () -> Void) {
      self.message = message
      self.retryIdentifier = retryIdentifier
      self.retry = retry
    }

    public static func files(retryIdentifier: String? = nil, retry: @escaping () -> Void) -> Self {
      Self(
        message: String(localized: "Couldn’t load more files.", bundle: .putioCore),
        retryIdentifier: retryIdentifier,
        retry: retry
      )
    }

    public var body: some View {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: PutioTheme.Spacing.space3) {
          messageText
          Spacer(minLength: 0)
          retryButton
        }
        VStack(alignment: .leading, spacing: PutioTheme.Spacing.space2) {
          messageText
          retryButton
        }
      }
      .padding(.horizontal, PutioTheme.Spacing.space3)
      .padding(.vertical, PutioTheme.Spacing.space2)
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var messageText: some View {
      Text(message)
        .putioFont(PutioScreenStateLayout.stateMessageFont)
        .foregroundStyle(PutioTheme.Colors.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var retryButton: some View {
      PutioScreenStateButton(
        action: PutioScreenStateAction(
          title: PutioScreenStateLayout.retryTitle,
          icon: nil,
          identifier: retryIdentifier,
          perform: retry
        ),
        size: .medium
      )
    }
  }
#endif

private struct PutioScreenStateAction {
  let title: String
  let icon: PutioIcon?
  let identifier: String?
  let prominent: Bool
  let perform: () -> Void

  init(
    title: String, icon: PutioIcon?, identifier: String? = nil, prominent: Bool = false,
    perform: @escaping () -> Void
  ) {
    self.title = title
    self.icon = icon
    self.identifier = identifier
    self.prominent = prominent
    self.perform = perform
  }

  static func optional(
    title: String?, icon: PutioIcon?, identifier: String? = nil, perform: (() -> Void)?
  ) -> Self? {
    guard let title, let perform else { return nil }
    return Self(title: title, icon: icon, identifier: identifier, perform: perform)
  }
}

private struct PutioScreenStateContent<Glyph: View>: View {
  let title: String
  let message: AttributedString?
  let action: PutioScreenStateAction?
  var secondary: PutioScreenStateAction?
  var titleFont = PutioScreenStateLayout.titleFont
  var messageFont = PutioScreenStateLayout.stateMessageFont
  var actionSize = PutioScreenStateLayout.actionSize
  var messageWidth: CGFloat? = nil
  @ViewBuilder let glyph: Glyph

  private var secondarySize: PutioButtonSize {
    #if os(tvOS)
      PutioScreenStateLayout.actionSize
    #else
      action?.prominent == true
        ? PutioScreenStateLayout.prominentActionSize : PutioScreenStateLayout.actionSize
    #endif
  }

  private var spacesActionsFromTitle: Bool {
    message == nil && (action != nil || secondary != nil)
  }

  var body: some View {
    ContentUnavailableView {
      VStack(spacing: PutioScreenStateLayout.contentGap) {
        glyph
        Text(title)
          .putioFont(titleFont)
          .putioScreenStateForeground(PutioTheme.Colors.textPrimary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader)
      }
    } description: {
      if let message {
        Text(message)
          .putioFont(messageFont)
          .putioScreenStateForeground(PutioTheme.Colors.textSecondary)
          .frame(maxWidth: messageWidth)
      }
    } actions: {
      HStack(spacing: PutioScreenStateLayout.contentGap) {
        #if os(tvOS)
          if let action {
            PutioScreenStateButton(action: action, size: actionSize)
          }
          if let secondary {
            PutioScreenStateButton(action: secondary, size: secondarySize)
          }
        #else
          if let secondary {
            PutioScreenStateButton(action: secondary, size: secondarySize)
          }
          if let action {
            PutioScreenStateButton(action: action, size: actionSize)
          }
        #endif
      }
      .padding(.top, spacesActionsFromTitle ? PutioScreenStateLayout.contentGap : 0)
    }
  }
}

#if os(tvOS)
  private struct PutioCompactScreenStateContent<Glyph: View>: View {
    let title: String
    let message: AttributedString?
    let action: PutioScreenStateAction?
    @ViewBuilder let glyph: Glyph

    var body: some View {
      VStack(spacing: PutioScreenStateLayout.compactGap) {
        glyph
        Text(title)
          .putioFont(PutioScreenStateLayout.compactTitleFont)
          .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader)
        if let message {
          Text(message)
            .putioFont(PutioScreenStateLayout.compactMessageFont)
            .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let action {
          PutioScreenStateButton(action: action, size: PutioScreenStateLayout.actionSize)
            .padding(.top, PutioScreenStateLayout.compactActionGap)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityElement(children: .contain)
    }
  }
#endif

#if os(tvOS)
  extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    public static var putioTVScreen: Self { .named("putio.tv.screen") }
  }

  extension EnvironmentValues {
    @Entry public var putioTVScreenSpaceTop: CGFloat = 0
  }

  public struct PutioTVErrorLayout<Actions: View>: View {
    public enum Anchor: Sendable {
      case screen
      case screenTop(CGFloat)
      case container
    }

    private let kaomoji: PutioKaomoji
    private let title: String
    private let message: AttributedString?
    private let messageIdentifier: String?
    private let anchor: Anchor
    private let actions: Actions
    @Environment(\.putioTVScreenSpaceTop) private var screenSpaceTop

    public init(
      kaomoji: PutioKaomoji, title: String, message: String?, messageIdentifier: String? = nil,
      anchor: Anchor = .screen, @ViewBuilder actions: () -> Actions
    ) {
      self.kaomoji = kaomoji
      self.anchor = anchor
      self.title = title
      self.message = message.map(AttributedString.init)
      self.messageIdentifier = messageIdentifier
      self.actions = actions()
    }

    init(
      kaomoji: PutioKaomoji, title: String, attributedMessage: AttributedString?,
      anchor: Anchor, @ViewBuilder actions: () -> Actions
    ) {
      self.kaomoji = kaomoji
      self.anchor = anchor
      self.title = title
      self.message = attributedMessage
      self.messageIdentifier = nil
      self.actions = actions()
    }

    public var body: some View {
      GeometryReader { proxy in
        VStack(spacing: PutioScreenStateLayout.errorGap) {
          Text(verbatim: kaomoji.rawValue)
            .putioFont(PutioTVTypeScale.stateKaomoji)
            .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
            .accessibilityHidden(true)
          Text(title)
            .putioFont(PutioTVTypeScale.emptyTitle)
            .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, PutioScreenStateLayout.errorTitleGap)
          if let message {
            Text(message)
              .putioFont(PutioTVTypeScale.body)
              .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
              .multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: PutioScreenStateLayout.errorMessageWidth)
              .putioOptionalAccessibilityIdentifier(messageIdentifier)
          }
          HStack(spacing: PutioScreenStateLayout.contentGap) {
            actions
          }
          .padding(.top, PutioScreenStateLayout.errorActionGap)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, topInset(proxy))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
      .accessibilityElement(children: .contain)
    }

    private func topInset(_ proxy: GeometryProxy) -> CGFloat {
      switch anchor {
      case .screen:
        max(
          0,
          PutioScreenStateLayout.errorScreenTop - screenSpaceTop
            - proxy.frame(in: .putioTVScreen).minY)
      case .screenTop(let top):
        max(0, top - screenSpaceTop - proxy.frame(in: .putioTVScreen).minY)
      case .container:
        proxy.size.height * PutioScreenStateLayout.errorTopFraction
      }
    }
  }
#endif

private struct PutioScreenStateIcon: View {
  let icon: PutioIcon
  let tint: Color

  @PutioScaledMetric private var iconSize: CGFloat

  init(icon: PutioIcon, tint: Color, size: PutioMetricRole = PutioScreenStateLayout.iconSize) {
    self.icon = icon
    self.tint = tint
    _iconSize = PutioScaledMetric(size)
  }

  var body: some View {
    Image(putioIcon: icon)
      .resizable()
      .scaledToFit()
      .frame(width: iconSize, height: iconSize)
      .foregroundStyle(tint)
  }
}

private struct PutioScreenStateKaomoji: View {
  let kaomoji: PutioKaomoji
  var isCompact = false

  var body: some View {
    Text(verbatim: kaomoji.rawValue)
      .putioFont(font)
      .foregroundStyle(color)
      .accessibilityHidden(true)
  }

  private var font: PutioFontRole {
    #if os(tvOS)
      isCompact ? PutioScreenStateLayout.compactKaomojiFont : PutioScreenStateLayout.kaomojiFont
    #else
      PutioScreenStateLayout.kaomojiFont
    #endif
  }

  private var color: Color {
    #if os(tvOS)
      isCompact ? PutioTheme.TV.Colors.textPrimary : PutioTheme.Colors.textSecondary
    #else
      PutioTheme.Colors.textSecondary
    #endif
  }
}

private struct PutioScreenStateButton: View {
  let action: PutioScreenStateAction
  let size: PutioButtonSize

  #if !os(tvOS)
    @PutioScaledMetric private var contentGap: CGFloat
    @PutioScaledMetric private var iconSize: CGFloat
  #endif

  init(action: PutioScreenStateAction, size: PutioButtonSize) {
    self.action = action
    self.size = size
    #if !os(tvOS)
      _contentGap = PutioScaledMetric(PutioTheme.ScaledMetrics.buttonContentGap)
      _iconSize = PutioScaledMetric(PutioTheme.ScaledMetrics.buttonIconSize)
    #endif
  }

  var body: some View {
    #if os(tvOS)
      PutioButton(
        action.title, icon: action.icon, tier: action.prominent ? .primary : .secondary, size: size
      ) {
        action.perform()
      }
      .putioOptionalAccessibilityIdentifier(action.identifier)
    #else
      if action.prominent {
        PutioButton(
          action.title, icon: action.icon, tier: .primary,
          size: PutioScreenStateLayout.prominentActionSize
        ) {
          action.perform()
        }
        .putioOptionalAccessibilityIdentifier(action.identifier)
      } else {
        borderedButton
      }
    #endif
  }

  #if !os(tvOS)
    private var borderedButton: some View {
      Button(action: action.perform) {
        HStack(spacing: contentGap) {
          if let icon = action.icon {
            Image(putioIcon: icon)
              .resizable()
              .scaledToFit()
              .frame(width: iconSize, height: iconSize)
              .accessibilityHidden(true)
          }
          Text(action.title)
        }
        .putioFont(size.brandLabel)
      }
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .controlSize(size.controlSize)
      .tint(PutioTheme.Colors.textPrimary)
      .putioOptionalAccessibilityIdentifier(action.identifier)
    }
  #endif
}

extension View {
  @ViewBuilder
  fileprivate func putioOptionalAccessibilityIdentifier(_ identifier: String?) -> some View {
    if let identifier {
      accessibilityIdentifier(identifier)
    } else {
      self
    }
  }

  @ViewBuilder
  fileprivate func putioScreenStateForeground(_ color: Color) -> some View {
    #if os(tvOS)
      self
    #else
      foregroundStyle(color)
    #endif
  }

  // The content layer is opaque --app-bg, replacing systemBackground
  // (ios-s00): hide any system scroll background and paint the token so
  // hosted containers (TabView, List, Form) cannot bleed system black
  // through.
  @MainActor
  public func putioContentBackground() -> some View {
    #if os(tvOS)
      frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PutioTheme.Colors.background)
    #else
      scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PutioTheme.Colors.background)
    #endif
  }
}

enum PutioScreenStateLayout {
  static var retryTitle: String { String(localized: "Try again", bundle: .putioCore) }

  #if os(tvOS)
    static let titleFont = PutioTheme.TV.Typography.label
    static let messageFont = PutioTheme.TV.Typography.body
    static let stateMessageFont = messageFont
    static let contentGap = PutioTheme.TV.Spacing.medium
    static let spinnerTint = PutioTheme.TV.Colors.textSecondary
    static let actionSize = PutioButtonSize.medium
    static let prominentActionSize = actionSize
    static let kaomojiFont = PutioTheme.TV.Typography.heading
    static let iconSize = PutioMetricRole(
      value: PutioTheme.TV.Typography.heading.size,
      relativeTo: .title
    )
    static let errorIconSize = iconSize
    static let errorTitleFont = titleFont
    static let errorMessageFont = messageFont
    static let compactKaomojiFont = PutioTVTypeScale.compactKaomoji
    static let compactTitleFont = PutioTVTypeScale.columnTitle
    static let compactMessageFont = PutioTVTypeScale.caption
    static let compactGap = PutioTheme.TV.Spacing.xs + PutioTheme.TV.Spacing.xxs
    static let compactActionGap = PutioTheme.TV.Spacing.small
    static let errorTopFraction: CGFloat = 0.155
    static let loadingScreenCenter: CGFloat = 540
    static let errorScreenTop =
      PutioTheme.TV.Spacing.xxl + PutioTheme.TV.Spacing.medium + PutioTheme.TV.Spacing.xs
    static let errorGap = PutioTheme.TV.Spacing.small
    static let errorTitleGap = PutioTheme.TV.Spacing.xs + PutioTheme.TV.Spacing.xxs
    static let errorActionGap = PutioTheme.TV.Spacing.small + PutioTheme.TV.Spacing.xs
    static let errorMessageWidth: CGFloat = 1200
    static let iconedMessageWidth: CGFloat? = nil
  #else
    static let messageFont = PutioTheme.Typography.body
    #if os(iOS)
      static let titleFont = PutioTheme.Typography.stateTitle
      static let stateMessageFont = PutioTheme.Typography.stateMessage
      static let kaomojiFont = PutioTheme.Typography.stateKaomoji
    #elseif os(watchOS)
      static let titleFont = PutioTheme.Typography.heading
      static let stateMessageFont = messageFont
      static let kaomojiFont = PutioFontRole(
        fontName: PutioTheme.Typography.mono.fontName,
        size: PutioTheme.Typography.sizeXl,
        lineHeight: PutioTheme.Typography.mono.lineHeight,
        textStyle: .title
      )
    #else
      static let titleFont = PutioTheme.Typography.heading
      static let stateMessageFont = messageFont
      static let kaomojiFont = PutioTheme.Typography.heading
    #endif
    static let contentGap = PutioTheme.Spacing.space3
    static let spinnerTint = PutioTheme.Colors.textSecondary
    static let actionSize = PutioButtonSize.regular
    static let prominentActionSize = PutioButtonSize.medium
    static let iconSize = PutioMetricRole(value: 52, relativeTo: .title)
    static let errorIconSize = PutioMetricRole(value: 28, relativeTo: .title)
    static let errorTitleFont = PutioTheme.Typography.subheading
    static let errorMessageFont = PutioTheme.Typography.caption
    #if os(iOS)
      static let iconedMessageWidth: CGFloat? =
        PutioTheme.Spacing.space7 - PutioTheme.Spacing.space3
    #else
      static let iconedMessageWidth: CGFloat? = nil
    #endif
    static let bannerIconSize = PutioMetricRole(
      value: PutioTheme.Typography.sizeMd, relativeTo: .body)
    static let bannerVerticalPadding = PutioTheme.Spacing.space2 + PutioTheme.Spacing.space1
    static let bannerCornerRadius = PutioTheme.Spacing.space3
  #endif
}
