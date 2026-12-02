import PutioCore
import SwiftUI

struct PutioFolderTitle: View {
  let title: String
  let barMidX: CGFloat

  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @State private var region = CGRect.zero
  @State private var titleWidth: CGFloat = 0

  var body: some View {
    if horizontalSizeClass == .regular {
      label
        .onGeometryChange(for: CGFloat.self) {
          $0.size.width
        } action: {
          titleWidth = $0
        }
        .padding(.leading, leadingInset ?? 0)
        .frame(maxWidth: .infinity, alignment: leadingInset == nil ? .center : .leading)
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .global)
        } action: {
          region = $0
        }
    } else {
      label
    }
  }

  private var label: some View {
    Text(title)
      .putioFont(PutioTheme.Typography.subheading)
      .foregroundStyle(PutioTheme.Colors.textPrimary)
      .lineLimit(1)
      .truncationMode(.middle)
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("files.title")
  }

  private var leadingInset: CGFloat? {
    let start = barMidX - titleWidth / 2
    guard region.width > 0, titleWidth > 0, start >= region.minX,
      start + titleWidth <= region.maxX
    else { return nil }
    return start - region.minX
  }
}
