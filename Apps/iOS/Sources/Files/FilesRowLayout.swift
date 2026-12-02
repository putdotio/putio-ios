import PutioCore
import SwiftUI

extension View {
  func putioFilesRowLabel() -> some View {
    modifier(PutioFilesRowLabel())
  }

  func putioFilesRowPitch() -> some View {
    modifier(PutioFilesRowPitch())
  }

  func putioCompactFilesRowPitch() -> some View {
    modifier(PutioCompactFilesRowPitch())
  }

  func putioFilesColumnRowInsets() -> some View {
    modifier(PutioFilesColumnRowInsets())
  }

  func putioFilesListMargins() -> some View {
    modifier(PutioFilesListMargins())
  }

  func putioStackFilesList() -> some View {
    modifier(PutioStackFilesList())
  }
}

extension EnvironmentValues {
  @Entry var putioFilesWideList = false
}

private struct PutioFilesListMargins: ViewModifier {
  @Environment(\.putioFilesWideList) private var wideList

  func body(content: Content) -> some View {
    content.safeAreaPadding(.horizontal, wideList ? PutioFilesRowLayout.wideListMargin : 0)
  }
}

private struct PutioFilesColumnRowInsets: ViewModifier {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.putioFilesWideList) private var wideList

  func body(content: Content) -> some View {
    content.listRowInsets(
      .horizontal,
      horizontalSizeClass == .regular && !wideList ? PutioFilesRowLayout.columnRowInset : nil)
  }
}

private struct PutioStackFilesList: ViewModifier {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  func body(content: Content) -> some View {
    content.environment(\.putioFilesWideList, horizontalSizeClass == .regular)
  }
}

private struct PutioCompactFilesRowPitch: ViewModifier {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.putioFilesWideList) private var wideList
  @PutioScaledMetric(PutioFilesRowLayout.minHeight) private var minHeight

  func body(content: Content) -> some View {
    if wideList {
      content
        .listRowInsets(.horizontal, PutioFilesRowLayout.wideRowInset)
        .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
    } else if horizontalSizeClass == .regular {
      content
    } else {
      content
        .frame(minHeight: minHeight)
        .listRowInsets(.vertical, PutioTheme.Spacing.space0)
    }
  }
}

private enum PutioFilesRowLayout {
  static let minHeight = PutioMetricRole(value: 60, relativeTo: .body)
  static let wideListMargin: CGFloat = 24
  static let wideRowInset = PutioTheme.Spacing.space3 + PutioTheme.Spacing.space1
  static let columnRowInset = PutioTheme.Spacing.space3
}

private struct PutioFilesRowLabel: ViewModifier {
  @PutioScaledMetric(PutioFilesRowLayout.minHeight) private var minHeight

  func body(content: Content) -> some View {
    content.frame(minHeight: minHeight)
  }
}

private struct PutioFilesRowPitch: ViewModifier {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.putioFilesWideList) private var wideList

  func body(content: Content) -> some View {
    if wideList {
      content
        .listRowInsets(.vertical, PutioTheme.Spacing.space0)
        .listRowInsets(.horizontal, PutioFilesRowLayout.wideRowInset)
        .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
    } else if horizontalSizeClass == .regular {
      content
        .listRowInsets(.vertical, PutioTheme.Spacing.space0)
        .listRowInsets(.horizontal, PutioFilesRowLayout.columnRowInset)
        .alignmentGuide(.listRowSeparatorLeading) { -$0.width }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width * 2 }
    } else {
      content
        .listRowInsets(.vertical, PutioTheme.Spacing.space0)
    }
  }
}
