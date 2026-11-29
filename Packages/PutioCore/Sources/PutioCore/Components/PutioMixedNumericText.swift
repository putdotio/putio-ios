#if os(iOS) || os(watchOS)
  import SwiftUI

  public struct PutioMixedNumericText: View {
    private let text: String
    private let numerals: [String]
    @PutioScaledMetric private var size: CGFloat

    public init(_ text: String, numerals: [String]) {
      self.text = text
      self.numerals = numerals
      _size = PutioScaledMetric(PutioNumericTextLayout.size)
    }

    public var body: some View {
      Text(Self.attributed(text, numerals: numerals, size: size))
        .putioFont(PutioTheme.Typography.caption)
    }

    static func attributed(_ text: String, numerals: [String], size: CGFloat) -> AttributedString {
      var string = AttributedString(text)
      var searchStart = string.startIndex
      for numeral in numerals where !numeral.isEmpty {
        guard let range = string[searchStart...].range(of: numeral) else { continue }
        var part = PutioNumericText.spaced(numeral, size: size)
        part.font = PutioTheme.Typography.numeric.base.font.monospacedDigit()
        string.replaceSubrange(range, with: part)
        guard let placed = string[searchStart...].range(of: numeral) else { break }
        searchStart = placed.upperBound
      }
      return string
    }
  }
#endif
