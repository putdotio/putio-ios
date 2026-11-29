import PutioCore
import SwiftUI

struct TVLicenseTextView: View {
  let notice: PutioLicenseNotice
  private let paragraphs: [PutioLicenseParagraph]

  @State private var scroll = TVLicenseScroll()
  @FocusState private var focused: PutioLicenseParagraph.ID?

  init(notice: PutioLicenseNotice, bundle: Bundle = .main) {
    self.notice = notice
    paragraphs = PutioLicenseText.load(notice, bundle: bundle) ?? []
  }

  var body: some View {
    VStack(alignment: .leading, spacing: TVLicenseTextLayout.headerGap) {
      header
        .padding(.top, TVLicenseTextLayout.headerTop)
      if paragraphs.isEmpty {
        PutioErrorStateView(title: PutioScreenErrorKind.failed.title)
          .accessibilityIdentifier("licenses.text-unavailable")
      } else {
        HStack(alignment: .top, spacing: TVLicenseTextLayout.barGap) {
          text
            .frame(width: TVLicenseTextLayout.textWidth)
          TVLicenseScrollBar(scroll: scroll)
            .padding(.top, TVLicenseTextLayout.barTop)
            .padding(.bottom, TVLicenseTextLayout.barBottom)
        }
        .frame(maxHeight: .infinity, alignment: .top)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .overlay(alignment: .bottomTrailing) {
      if !paragraphs.isEmpty { hints }
    }
    .tvOverscanPadding()
    .ignoresSafeArea(.container, edges: .top)
    .background(PutioTheme.Colors.background.ignoresSafeArea())
    .toolbar(.hidden, for: .tabBar)
    .defaultFocus($focused, paragraphs.first?.id)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: PutioTheme.TV.Spacing.xs) {
      HStack(spacing: PutioTheme.TV.Spacing.xs) {
        Text(TVTab.account.title)
        Image(putioIcon: .caretRight)
          .resizable()
          .scaledToFit()
          .frame(width: TVRowLayout.disclosureSize, height: TVRowLayout.disclosureSize)
          .accessibilityHidden(true)
        Text(TVAccountRow.licenses.title)
      }
      .putioFont(PutioTVTypeScale.caption)
      .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
      Text(notice.name)
        .putioFont(PutioTVTypeScale.title)
        .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
        .lineLimit(1)
        .accessibilityAddTraits(.isHeader)
      Text([notice.license, notice.copyright].joined(separator: " · "))
        .putioFont(PutioTVTypeScale.caption)
        .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var text: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: TVLicenseTextLayout.paragraphGap) {
        ForEach(paragraphs) { paragraph in
          Text(paragraph.text)
            .putioFont(paragraph.isHeading ? TVLicenseTextLayout.heading : TVLicenseTextLayout.body)
            .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(paragraph.isHeading ? .isHeader : [])
            .tvFocusAnchor()
            .focused($focused, equals: paragraph.id)
        }
      }
    }
    .contentMargins(.bottom, TVLicenseTextLayout.fadeLength, for: .scrollContent)
    .onScrollGeometryChange(for: TVLicenseScroll.self) {
      TVLicenseScroll(
        offset: $0.contentOffset.y + $0.contentInsets.top,
        visible: $0.containerSize.height,
        content: $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom)
    } action: {
      scroll = $1
    }
    .mask {
      VStack(spacing: 0) {
        Rectangle()
        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
          .frame(height: TVLicenseTextLayout.fadeLength)
      }
    }
    .accessibilityIdentifier("licenses.text-body")
  }

  private var hints: some View {
    VStack(alignment: .trailing, spacing: TVLicenseTextLayout.hintGap) {
      hint(.arrowsDownUp, String(localized: "Swipe to scroll", bundle: .putioCore))
      hint(.arrowUUpLeft, String(localized: "Back to return", bundle: .putioCore))
    }
    .accessibilityHidden(true)
  }

  private func hint(_ icon: PutioIcon, _ title: String) -> some View {
    HStack(spacing: PutioTheme.TV.Spacing.xs) {
      Image(putioIcon: icon)
        .resizable()
        .scaledToFit()
        .frame(width: TVLicenseTextLayout.hintIcon, height: TVLicenseTextLayout.hintIcon)
        .foregroundStyle(PutioTheme.TV.Colors.textPrimary)
      Text(title)
        .putioFont(PutioTVTypeScale.caption)
        .foregroundStyle(PutioTheme.TV.Colors.textSecondary)
    }
  }
}

struct TVLicenseScroll: Equatable {
  var offset: CGFloat = 0
  var visible: CGFloat = 0
  var content: CGFloat = 0

  var shown: CGFloat {
    content > 0 ? min(1, visible / content) : 1
  }

  var progress: CGFloat {
    let range = content - visible
    return range > 0 ? min(1, max(0, offset / range)) : 0
  }
}

private struct TVLicenseScrollBar: View {
  let scroll: TVLicenseScroll

  var body: some View {
    GeometryReader { proxy in
      let thumb = min(
        proxy.size.height, max(TVLicenseTextLayout.thumbMinimum, proxy.size.height * scroll.shown))
      Capsule()
        .fill(PutioTheme.TV.Colors.textPrimary.opacity(TVLicenseTextLayout.trackOpacity))
        .overlay(alignment: .top) {
          Capsule()
            .fill(PutioTheme.TV.Colors.textPrimary.opacity(TVLicenseTextLayout.thumbOpacity))
            .frame(height: thumb)
            .offset(y: (proxy.size.height - thumb) * scroll.progress)
        }
    }
    .frame(width: TVLicenseTextLayout.barWidth)
    .opacity(scroll.shown < 1 ? 1 : 0)
    .accessibilityHidden(true)
  }
}

private enum TVLicenseTextLayout {
  static let textWidth: CGFloat = 1320
  static let headerTop: CGFloat = 50
  static let headerGap: CGFloat = 68
  static let paragraphGap: CGFloat = 26
  static let barGap: CGFloat = 56
  static let barTop: CGFloat = 6
  static let barBottom: CGFloat = 24
  static let barWidth: CGFloat = 6
  static let thumbMinimum: CGFloat = 120
  static let trackOpacity = 0.12
  static let thumbOpacity = 0.6
  static let fadeLength: CGFloat = 180
  static let hintGap: CGFloat = 14
  static let hintIcon: CGFloat = 32
  static let body = PutioFontRole(
    fontName: PutioTVTypeScale.rowTitle.fontName, size: 30, lineHeight: 46 / 30,
    textStyle: .body)
  static let heading = PutioFontRole(
    fontName: PutioTVTypeScale.button.fontName, size: 30, lineHeight: 46 / 30,
    textStyle: .body)
}
