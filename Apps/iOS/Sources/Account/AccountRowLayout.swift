import PutioCore
import SwiftUI

extension View {
  func putioAccountCardRow() -> some View {
    modifier(PutioAccountCardRow())
  }
}

private struct PutioAccountCardRow: ViewModifier {
  @PutioScaledMetric(PutioMetricRole(value: 62, relativeTo: .body)) private var minHeight

  func body(content: Content) -> some View {
    content
      .frame(minHeight: minHeight)
      .listRowInsets(.vertical, PutioTheme.Spacing.space0)
  }
}
