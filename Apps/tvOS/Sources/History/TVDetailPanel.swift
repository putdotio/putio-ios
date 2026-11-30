import PutioCore
import SwiftUI

struct TVDetailPanel<Subtitle: View, Facts: View, Actions: View>: View {
  let icon: PutioIcon
  let title: String
  let identifier: String
  @ViewBuilder let subtitle: Subtitle
  @ViewBuilder let facts: Facts
  @ViewBuilder let actions: Actions

  var body: some View {
    GeometryReader { proxy in
      card
        .padding(
          .bottom, max(0, TVRowLayout.bottomClearance - proxy.safeAreaInsets.bottom))
    }
    .frame(width: TVDetailPanelLayout.width)
    .frame(maxHeight: .infinity, alignment: .top)
    .focusSection()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(identifier)
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: PutioTheme.TV.Spacing.medium) {
      HStack(spacing: PutioTheme.TV.Spacing.medium) {
        Image(putioIcon: icon)
          .resizable()
          .scaledToFit()
          .frame(width: TVDetailPanelLayout.tileIconSize, height: TVDetailPanelLayout.tileIconSize)
          .foregroundStyle(PutioTheme.Colors.accent)
          .frame(width: TVDetailPanelLayout.tileWidth, height: TVDetailPanelLayout.tileHeight)
          .background(
            PutioTheme.Colors.surfaceActive,
            in: RoundedRectangle(cornerRadius: PutioTheme.TV.radius, style: .continuous)
          )
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: PutioTheme.TV.Spacing.xs) {
          Text(title)
            .putioFont(PutioTVTypeScale.panelTitle)
            .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
            .lineLimit(1)
          subtitle
            .putioFont(PutioTVTypeScale.caption)
            .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
            .lineLimit(1)
        }
      }
      Group(subviews: facts) { subviews in
        if !subviews.isEmpty {
          Grid(
            alignment: .leading, horizontalSpacing: PutioTheme.TV.Spacing.medium,
            verticalSpacing: PutioTheme.TV.Spacing.xs
          ) {
            facts
          }
          .putioFont(PutioTVTypeScale.caption)
        }
      }
      VStack(alignment: .leading, spacing: PutioTheme.TV.Spacing.xs) {
        actions
      }
      .padding(.horizontal, -PutioTheme.TV.Spacing.small)
      .buttonStyle(TVRowButtonStyle())
    }
    .padding(PutioTheme.TV.Spacing.medium)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(
      PutioTheme.Colors.surface,
      in: RoundedRectangle(cornerRadius: TVDetailPanelLayout.radius, style: .continuous)
    )
  }
}

struct TVDetailFact: View {
  let label: String
  let value: String
  var identifier: String?
  var isNumeric = false

  var body: some View {
    GridRow {
      Text(label)
        .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
      if let identifier {
        valueText.accessibilityIdentifier(identifier)
      } else {
        valueText
      }
    }
  }

  @ViewBuilder private var valueText: some View {
    if isNumeric {
      Text(value)
        .putioFont(PutioTVTypeScale.numeric)
        .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
    } else {
      Text(value)
        .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
    }
  }
}

struct TVDetailAction: View {
  let title: String
  let icon: PutioIcon
  var isDestructive = false
  let perform: () -> Void

  var body: some View {
    Button(action: perform) {
      HStack(spacing: PutioTheme.TV.Spacing.small) {
        Image(putioIcon: icon)
          .resizable()
          .scaledToFit()
          .frame(
            width: TVDetailPanelLayout.actionIconSize, height: TVDetailPanelLayout.actionIconSize
          )
          .foregroundStyle(
            isDestructive
              ? AnyShapeStyle(.putioRowDestructive) : AnyShapeStyle(.putioRowPrimary)
          )
          .accessibilityHidden(true)
        Text(Self.styledTitle(title))
          .putioFont(PutioTVTypeScale.action)
          .foregroundStyle(
            isDestructive
              ? AnyShapeStyle(.putioRowDestructive) : AnyShapeStyle(.putioRowPrimary)
          )
      }
      .padding(.horizontal, PutioTheme.TV.Spacing.small)
      .padding(.vertical, PutioTheme.TV.Spacing.xs)
      .frame(maxWidth: .infinity, minHeight: TVDetailPanelLayout.actionHeight, alignment: .leading)
    }
  }

  static func styledTitle(_ title: String) -> AttributedString {
    var text = AttributedString(title)
    for match in title.matches(of: /\d+(?::\d{2})+/) {
      guard let range = Range(match.range, in: text) else { continue }
      text[range].font = Font.custom(
        PutioTVTypeScale.numeric.fontName, size: PutioTVTypeScale.action.size,
        relativeTo: PutioTVTypeScale.action.textStyle)
    }
    return text
  }
}

struct TVDetailDivider: View {
  var body: some View {
    Rectangle()
      .fill(PutioTheme.Colors.separator)
      .frame(height: 1)
      .padding(.horizontal, PutioTheme.TV.Spacing.small)
      .accessibilityHidden(true)
  }
}

struct TVLoadMoreFailedRow<FocusValue: Hashable>: View {
  let message: String
  let identifier: String
  let focus: FocusState<FocusValue?>.Binding
  let focusValue: FocusValue
  let retry: @MainActor () async -> Void

  var body: some View {
    HStack(spacing: PutioTheme.TV.Spacing.small) {
      Image(putioIcon: .warningCircle)
        .resizable()
        .scaledToFit()
        .frame(width: TVRowLayout.iconSize, height: TVRowLayout.iconSize)
        .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
        .accessibilityHidden(true)
      Text(message)
        .putioFont(PutioTVTypeScale.rowTitle)
        .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
      Spacer(minLength: PutioTheme.TV.Spacing.medium)
      PutioButton(String(localized: "Try again", bundle: .putioCore), tier: .secondary) {
        Task { await retry() }
      }
      .focused(focus, equals: focusValue)
      .accessibilityIdentifier(identifier)
    }
    .padding(.horizontal, PutioTheme.TV.Spacing.medium)
    .focusSection()
  }
}

enum TVDetailPanelLayout {
  static let width: CGFloat = 640
  static let radius: CGFloat = 40
  static let tileWidth: CGFloat = 160
  static let tileHeight: CGFloat = 90
  static let tileIconSize: CGFloat = 40
  static let actionIconSize: CGFloat = 34
  static let actionHeight: CGFloat = 64
}
