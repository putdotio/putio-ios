import SwiftUI

public struct PutioFileName: View {
  private let name: String

  public init(_ name: String) {
    self.name = name
  }

  public var body: some View {
    if let parts = PutioFileNameParts(name) {
      let shortenings = parts.shortenings
      ViewThatFits(in: .horizontal) {
        ForEach(shortenings, id: \.self) { shortening in
          Text(verbatim: shortening)
            .fixedSize()
        }
        Text(verbatim: parts.lead)
          .truncationMode(.middle)
          .accessibilityLabel(Text(verbatim: name))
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
