import Foundation
import SwiftUI

public struct PutioFileRow: View {
  private let model: PutioFileRowModel
  private let showsIcon: Bool
  private let presentation: PutioDownloadPresentation
  private let showsDownloadControl: Bool
  private let onDownloadAction: (PutioDownloadAction) -> Void
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  #if !os(tvOS)
    @Environment(\.putioIsSelecting) private var isSelecting
  #endif

  @PutioScaledMetric private var iconSize: CGFloat
  @PutioScaledMetric private var contentGap: CGFloat
  @PutioScaledMetric private var textGap: CGFloat
  #if os(tvOS)
    @PutioScaledMetric private var indicatorSize: CGFloat
  #else
    @PutioScaledMetric private var markerSize: CGFloat
    @PutioScaledMetric private var separatorGap: CGFloat
    @PutioScaledMetric private var leadWidth: CGFloat
    @PutioScaledMetric private var leadGap: CGFloat
  #endif

  public init(
    _ model: PutioFileRowModel,
    showsIcon: Bool = true,
    downloadContext: PutioDownloadPresentation.Context = .downloads,
    showsDownloadControl: Bool = true,
    onDownloadAction: @escaping (PutioDownloadAction) -> Void = { _ in }
  ) {
    self.model = model
    self.showsIcon = showsIcon
    presentation = PutioDownloadPresentation(model.downloadState, context: downloadContext)
    self.showsDownloadControl = showsDownloadControl
    self.onDownloadAction = onDownloadAction
    _iconSize = PutioScaledMetric(PutioFileRowLayout.iconSize)
    _contentGap = PutioScaledMetric(PutioTheme.ScaledMetrics.contentGap)
    _textGap = PutioScaledMetric(PutioFileRowLayout.textGap)
    #if os(tvOS)
      _indicatorSize = PutioScaledMetric(PutioFileRowLayout.indicatorSize)
    #else
      _markerSize = PutioScaledMetric(PutioFileRowLayout.markerSize)
      _separatorGap = PutioScaledMetric(PutioFileRowLayout.separatorGap)
      _leadWidth = PutioScaledMetric(PutioFileRowLayout.leadWidth)
      _leadGap = PutioScaledMetric(PutioFileRowLayout.leadGap)
    #endif
  }

  public var body: some View {
    #if os(tvOS)
      content
        .frame(minHeight: PutioFileRowLayout.contentHeight)
        .padding(.vertical, PutioTheme.TV.Spacing.small)
        .padding(.horizontal, PutioFileRowLayout.horizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    #else
      content
        .opacity(presentation.dimsRow ? PutioFileRowLayout.dimmedOpacity : 1)
    #endif
  }

  private var wrapsDetails: Bool {
    dynamicTypeSize > .large
  }

  private func detail(_ text: String) -> some View {
    Text(text)
      .putioFont(PutioFileRowLayout.detailFont)
      .foregroundStyle(PutioFileRowLayout.secondaryStyle)
      .lineLimit(wrapsDetails ? nil : 1)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var glyph: some View {
    Image(putioIcon: model.icon)
      .resizable()
      .scaledToFit()
      .frame(width: iconSize, height: iconSize)
      .foregroundStyle(PutioFileRowLayout.iconStyle)
  }

  @ViewBuilder private var leading: some View {
    #if os(tvOS)
      HStack(spacing: contentGap) {
        if showsIcon { glyph }
        text
      }
    #else
      HStack(spacing: leadGap) {
        if showsIcon { glyph.frame(width: leadWidth) }
        text
      }
    #endif
  }

  private var content: some View {
    HStack(spacing: contentGap) {
      leading
      if !dynamicTypeSize.isAccessibilitySize {
        Spacer(minLength: contentGap)
      }
      trailing
    }
  }

  private var text: some View {
    VStack(alignment: .leading, spacing: textGap) {
      name
        .putioFont(PutioFileRowLayout.nameFont)
        .foregroundStyle(PutioFileRowLayout.primaryStyle)
        .fixedSize(horizontal: false, vertical: true)
      #if os(tvOS)
        if model.detailText != nil {
          HStack(spacing: PutioTheme.TV.Spacing.xs) {
            if let size = model.sizeText {
              Text(size)
                .putioFont(PutioFileRowLayout.sizeFont)
                .foregroundStyle(PutioFileRowLayout.secondaryStyle)
                .lineLimit(1)
              if model.dateText != nil { detail("·").accessibilityHidden(true) }
            }
            if let date = model.dateText { detail(date) }
            if let mark = model.playbackMark {
              detail("·").accessibilityHidden(true)
              Image(putioIcon: mark.icon)
                .resizable()
                .scaledToFit()
                .frame(width: indicatorSize, height: indicatorSize)
                .foregroundStyle(PutioFileRowLayout.secondaryStyle)
                .opacity(mark.opacity)
                .accessibilityLabel(mark.label)
            }
          }
        }
      #else
        secondLine
      #endif
      if let secondaryText = model.secondaryText {
        detail(secondaryText)
      }
    }
    .frame(
      maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
  }

  @ViewBuilder private var name: some View {
    #if os(tvOS)
      Text(model.name)
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
        .truncationMode(.middle)
    #else
      if dynamicTypeSize.isAccessibilitySize {
        Text(model.name)
          .lineLimit(3)
          .truncationMode(.middle)
      } else {
        PutioFileName(model.name)
      }
    #endif
  }

  @ViewBuilder private var trailing: some View {
    #if os(tvOS)
      if model.kind == .folder, model.showsDisclosure {
        Image(putioIcon: .caretRight)
          .resizable()
          .scaledToFit()
          .frame(width: indicatorSize, height: indicatorSize)
          .foregroundStyle(PutioFileRowLayout.secondaryStyle)
      }
    #else
      if !isSelecting, showsDownloadControl {
        PutioDownloadStateButton(
          presentation: presentation, fileName: model.name, onAction: onDownloadAction)
      }
    #endif
  }

  #if !os(tvOS)
    @ViewBuilder private var secondLine: some View {
      if !presentation.statusLine.isEmpty {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .firstTextBaseline, spacing: separatorGap) {
            ForEach(Array(presentation.statusLine.enumerated()), id: \.offset) { index, segment in
              if index > 0 {
                separator(statusColor)
              }
              segmentText(segment.text, isNumeric: segment.isNumeric, color: statusColor)
                .fixedSize()
            }
          }
          VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(presentation.statusLine.enumerated()), id: \.offset) { _, segment in
              segmentText(segment.text, isNumeric: segment.isNumeric, color: statusColor)
            }
          }
        }
      } else if model.locationText != nil || model.sizeText != nil || model.dateText != nil
        || model.isOnDevice || model.playbackMark != nil
      {
        if wrapsDetails, model.locationText == nil {
          ViewThatFits(in: .horizontal) {
            detailLine.fixedSize()
            VStack(alignment: .leading, spacing: 0) {
              if let sizeText = model.sizeText {
                segmentText(sizeText, isNumeric: true, color: PutioTheme.Colors.textSecondary)
              }
              HStack(alignment: .firstTextBaseline, spacing: separatorGap) {
                dateAndMarkers
              }
            }
          }
        } else {
          detailLine
        }
      }
    }

    private var detailLine: some View {
      HStack(alignment: .firstTextBaseline, spacing: separatorGap) {
        if let locationText = model.locationText {
          segmentText(locationText, isNumeric: false, color: PutioTheme.Colors.textSecondary)
            .layoutPriority(-1)
        }
        if model.locationText != nil, model.sizeText != nil || model.dateText != nil {
          separator(PutioTheme.Colors.textSecondary)
        }
        if let sizeText = model.sizeText {
          segmentText(sizeText, isNumeric: true, color: PutioTheme.Colors.textSecondary)
        }
        if model.sizeText != nil, model.dateText != nil {
          separator(PutioTheme.Colors.textSecondary)
        }
        dateAndMarkers
      }
    }

    @ViewBuilder private var dateAndMarkers: some View {
      if let dateText = model.dateText {
        if model.dateNumerals.isEmpty {
          segmentText(dateText, isNumeric: false, color: PutioTheme.Colors.textSecondary)
        } else {
          mixedText(dateText, numerals: model.dateNumerals)
        }
      }
      if model.isOnDevice {
        marker(.arrowCircleDownFill)
          .accessibilityLabel(onDeviceLabel)
      }
      if let mark = model.playbackMark {
        marker(mark.icon)
          .opacity(mark.opacity)
          .accessibilityLabel(mark.label)
      }
    }

    private var onDeviceLabel: Text {
      #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
          return Text("On this iPad", bundle: .putioCore)
        }
      #endif
      return Text("On this iPhone", bundle: .putioCore)
    }

    private var statusColor: Color {
      switch presentation.tone {
      case .secondary: PutioTheme.Colors.textSecondary
      case .destructive: PutioTheme.Colors.destructive
      }
    }

    @ViewBuilder
    private func segmentText(_ text: String, isNumeric: Bool, color: Color) -> some View {
      if isNumeric {
        numericText(text)
          .foregroundStyle(color)
          .lineLimit(wrapsDetails ? nil : 1)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text(text)
          .putioFont(PutioFileRowLayout.captionFont)
          .foregroundStyle(color)
          .lineLimit(wrapsDetails ? nil : 1)
          .fixedSize(horizontal: false, vertical: true)
      }
    }

    @ViewBuilder
    private func mixedText(_ text: String, numerals: [String]) -> some View {
      #if os(iOS) || os(watchOS)
        PutioMixedNumericText(text, numerals: numerals)
          .foregroundStyle(PutioTheme.Colors.textSecondary)
          .lineLimit(wrapsDetails ? nil : 1)
          .fixedSize(horizontal: false, vertical: true)
      #else
        segmentText(text, isNumeric: false, color: PutioTheme.Colors.textSecondary)
      #endif
    }

    @ViewBuilder
    private func numericText(_ text: String) -> some View {
      #if os(iOS) || os(watchOS)
        PutioNumericText(text)
      #else
        Text(text).putioFont(PutioFileRowLayout.detailFont)
      #endif
    }

    private func separator(_ color: Color) -> some View {
      Text(verbatim: "·")
        .putioFont(PutioFileRowLayout.captionFont)
        .foregroundStyle(color)
        .accessibilityHidden(true)
    }

    private func marker(_ icon: PutioIcon) -> some View {
      Image(putioIcon: icon)
        .resizable()
        .scaledToFit()
        .frame(width: markerSize, height: markerSize)
        .foregroundStyle(PutioTheme.Colors.textSecondary)
        .alignmentGuide(.firstTextBaseline) { dimensions in
          dimensions.height * PutioFileRowLayout.markerBaselineRatio
        }
    }
  #endif
}

extension PutioPlaybackMark {
  var label: Text {
    isPlayed ? Text("Played", bundle: .putioCore) : Text("Started", bundle: .putioCore)
  }
}

enum PutioFileRowLayout {
  #if os(tvOS)
    static let nameFont = PutioTVTypeScale.rowTitle
    static let detailFont = PutioTabularFontRole(base: PutioTVTypeScale.caption)
    static let sizeFont = PutioTVTypeScale.numeric
    static let iconSize = PutioMetricRole(value: 40, relativeTo: .body)
    static let indicatorSize = PutioMetricRole(
      value: PutioTVTypeScale.caption.size,
      relativeTo: .body
    )
    static let horizontalPadding: CGFloat = 24
    static let textGap = PutioMetricRole(value: 0, relativeTo: .caption)
    static let contentHeight =
      nameFont.size * nameFont.lineHeight + sizeFont.size * sizeFont.lineHeight
    static let primaryStyle = PutioTVRowForeground.putioRowPrimary
    static let secondaryStyle = PutioTVRowForeground.putioRowSecondary
    static let iconStyle = PutioTVRowForeground.putioRowIcon
  #else
    static let primaryStyle = PutioTheme.Colors.textPrimary
    static let secondaryStyle = PutioTheme.Colors.textSecondary
    static let iconStyle = PutioTheme.Components.FileRow.icon
    static let nameFont = PutioTheme.Typography.body
    static let textGap = PutioTheme.ScaledMetrics.compactContentGap
    static let captionFont = PutioTheme.Typography.caption
    #if os(iOS) || os(watchOS)
      static let detailFont = PutioTheme.Typography.numeric
    #else
      static let detailFont = PutioTheme.Typography.caption
    #endif
    static let iconSize = PutioMetricRole(value: 28, relativeTo: .body)
    static let leadWidth = PutioMetricRole(value: 32, relativeTo: .body)
    static let leadGap = PutioMetricRole(value: 12, relativeTo: .body)
    static let markerSize = PutioMetricRole(
      value: PutioTheme.Typography.sizeSm, relativeTo: .caption)
    static let separatorGap = PutioMetricRole(value: 6, relativeTo: .caption)
    static let dimmedOpacity = 0.4
    static let markerBaselineRatio = 0.85
  #endif
}
