import SwiftUI

public struct PutioFileName: View {
  private let name: String

  public init(_ name: String) {
    self.name = name
  }

  public var body: some View {
    if let parts = PutioFileNameParts(name) {
      HStack(spacing: 0) {
        Text(verbatim: parts.lead)
          .truncationMode(.head)
          .layoutPriority(2)
        Text(verbatim: parts.middle)
          .truncationMode(.tail)
        Text(verbatim: parts.tail)
          .truncationMode(.head)
          .layoutPriority(1)
      }
      .lineLimit(1)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: name))
      .accessibilityAddTraits(.isStaticText)
    } else {
      Text(verbatim: name)
        .lineLimit(1)
        .truncationMode(.middle)
    }
  }
}
