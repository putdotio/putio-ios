import PutioCore
import SwiftUI

/// A focus-scrolled list that settles with a whole header or row at its top
/// edge: focus scrolling stops wherever the focused row fits, so once it
/// settles the list reveals a cut top row after an upward move and skips
/// past it after a downward one.
struct TVRowList<Content: View>: View {
  var spacing = TVRowLayout.rowGap
  @ViewBuilder let content: Content
  @State private var settler = TVRowSettler()

  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: spacing) {
          Group(subviews: content) { subviews in
            ForEach(subviews) { row in
              row
                .id(row.id)
                .onGeometryChange(for: CGRect.self) {
                  $0.frame(in: .named(TVRowSettler.space))
                } action: {
                  settler.rows[AnyHashable(row.id)] = $0
                }
                .onDisappear { settler.rows[AnyHashable(row.id)] = nil }
            }
          }
        }
        .padding(.vertical, PutioTheme.TV.Spacing.small)
        .coordinateSpace(.named(TVRowSettler.space))
      }
      .contentMargins(.bottom, TVRowLayout.settleRoom, for: .scrollContent)
      .scrollPosition(Bindable(settler).position)
      .onScrollGeometryChange(for: TVRowViewport.self) {
        TVRowViewport(
          top: $0.visibleRect.minY + $0.contentInsets.top,
          room: $0.contentSize.height + $0.contentInsets.bottom - $0.visibleRect.maxY)
      } action: {
        settler.viewport = $1
      }
      .task(id: settler.viewport) {
        guard (try? await Task.sleep(for: TVRowLayout.settleDelay)) != nil else { return }
        settler.settle()
      }
      .padding(
        .bottom, max(0, TVRowLayout.bottomClearance - proxy.safeAreaInsets.bottom))
    }
    .buttonStyle(TVRowButtonStyle(leadingOutset: TVRowLayout.leadingOutset))
  }
}

@MainActor
@Observable
final class TVRowSettler {
  static let space = "tv-row-list"

  var position = ScrollPosition()
  var viewport = TVRowViewport()
  @ObservationIgnored var rows: [AnyHashable: CGRect] = [:]
  @ObservationIgnored private var settledTop: CGFloat?

  func settle() {
    let top = viewport.top
    let movedUp = settledTop.map { top < $0 } ?? false
    settledTop = top
    guard
      let target = TVRowViewport.wholeTop(
        rows: rows, top: top, room: viewport.room, movedUp: movedUp)
    else { return }
    withAnimation(.easeOut(duration: TVRowLayout.focusDuration)) {
      position.scrollTo(id: target, anchor: .top)
    }
  }
}

struct TVRowViewport: Equatable {
  private static let tolerance: CGFloat = 1

  var top: CGFloat = 0
  var room: CGFloat = 0

  static func wholeTop<ID: Hashable>(
    rows: [ID: CGRect], top: CGFloat, room: CGFloat, movedUp: Bool
  ) -> ID? {
    guard
      let cut = rows.first(where: {
        $0.value.minY < top - tolerance && $0.value.maxY > top + tolerance
      })
    else { return nil }
    let next = rows.filter { $0.value.minY >= cut.value.maxY }
      .min { $0.value.minY < $1.value.minY }
    if !movedUp, let next, next.value.minY - top <= room + tolerance { return next.key }
    return cut.key
  }
}

struct TVRowButtonStyle: ButtonStyle {
  var leadingOutset: CGFloat = 0

  func makeBody(configuration: Configuration) -> some View {
    TVRowButtonBody(configuration: configuration, leadingOutset: leadingOutset)
  }
}

private struct TVRowButtonBody: View {
  let configuration: ButtonStyleConfiguration
  let leadingOutset: CGFloat
  @Environment(\.isFocused) private var isFocused
  @Environment(\.putioTVRowState) private var inherited

  private var state: PutioTVRowState {
    isFocused ? .focused : inherited
  }

  var body: some View {
    configuration.label
      .environment(\.putioTVRowState, state)
      .background {
        RoundedRectangle(cornerRadius: PutioTVRowFocus.cornerRadius, style: .continuous)
          .fill(fill)
          .shadow(
            color: .black.opacity(state == .focused ? TVRowLayout.shadowOpacity : 0),
            radius: TVRowLayout.shadowRadius, y: TVRowLayout.shadowOffset)
      }
      .padding(.leading, -leadingOutset)
      .opacity(configuration.isPressed ? TVRowLayout.pressedOpacity : 1)
      .animation(.easeOut(duration: TVRowLayout.focusDuration), value: state)
  }

  private var fill: Color {
    switch state {
    case .focused: PutioTVRowFocus.fill
    case .open: PutioTVRowFocus.openFill
    case .resting: .clear
    }
  }
}

extension View {
  func tvRowOpen(_ isOpen: Bool) -> some View {
    environment(\.putioTVRowState, isOpen ? .open : .resting)
  }
}

struct TVSectionHeader: View {
  let title: String

  var body: some View {
    Text(title)
      .putioFont(PutioTVTypeScale.label)
      .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
      .padding(.top, PutioTheme.TV.Spacing.small)
      .accessibilityAddTraits(.isHeader)
  }
}

/// The chevron on a row that opens another screen.
struct TVDisclosure: View {
  var body: some View {
    Image(putioIcon: .caretRight)
      .resizable()
      .scaledToFit()
      .frame(width: TVRowLayout.disclosureSize, height: TVRowLayout.disclosureSize)
      .foregroundStyle(.putioRowSecondary)
      .accessibilityHidden(true)
  }
}

extension View {
  /// The inset a row's content keeps from its card edges.
  func tvRowPadding() -> some View {
    padding(.horizontal, PutioTheme.TV.Spacing.medium)
      .padding(.vertical, PutioTheme.TV.Spacing.small)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A screen's title with its header actions on the trailing edge.
struct TVScreenHeader<Actions: View>: View {
  let title: String
  @ViewBuilder let actions: Actions

  var body: some View {
    HStack(alignment: .center, spacing: PutioTheme.TV.Spacing.small) {
      Text(title)
        .putioFont(PutioTheme.TV.Typography.heading)
        .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: PutioTheme.TV.Spacing.medium)
      actions
    }
    // Header actions sit far from the list's leading edge; the section lets
    // an upward swipe from any row reach them.
    .focusSection()
  }
}

enum TVRowLayout {
  static let iconSize: CGFloat = 40
  static let rowGap = PutioTheme.TV.Spacing.xxs
  static let compactRowGap: CGFloat = 2
  static let minimumContentHeight: CGFloat = 64
  static let leadingOutset = PutioTheme.TV.Spacing.medium - PutioTheme.TV.Spacing.xs
  static let contentInset = PutioTheme.TV.Spacing.medium - leadingOutset
  static let disclosureSize = PutioTheme.TV.Typography.caption.size
  static let bottomClearance: CGFloat = 60
  static let settleRoom: CGFloat = 140
  static let settleDelay = Duration.milliseconds(300)
  static let shadowOpacity = 0.45
  static let shadowRadius: CGFloat = 15
  static let shadowOffset: CGFloat = 12
  static let pressedOpacity = 0.85
  static let focusDuration = 0.15
}

/// A failure message with its retry, and optionally a way to set it aside.
struct TVRetrySection: View {
  let message: String
  let identifier: String
  var retryTitle = String(localized: "Try again", bundle: .putioCore)
  var dismiss: (() -> Void)?
  let retry: @MainActor () async -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: PutioTheme.TV.Spacing.small) {
      Text(message)
        .putioFont(PutioTheme.TV.Typography.body)
        .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
        .accessibilityIdentifier("\(identifier).message")
      HStack(spacing: PutioTheme.TV.Spacing.small) {
        PutioButton(retryTitle, tier: .secondary) { Task { await retry() } }
          .accessibilityIdentifier(identifier)
        if let dismiss {
          PutioButton(
            String(localized: "Dismiss", bundle: .putioCore), tier: .secondary, action: dismiss
          )
          .accessibilityIdentifier("\(identifier).dismiss")
        }
      }
    }
    .padding(.horizontal, PutioTheme.TV.Spacing.medium)
    .focusSection()
  }
}
