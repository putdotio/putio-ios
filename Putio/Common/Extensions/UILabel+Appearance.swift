import ObjectiveC
import UIKit

extension UILabel {
    open override func awakeFromNib() {
        super.awakeFromNib()
        applyBrandFontIfAvailable()
    }

    func applyBrandFontIfAvailable(weight: UIFont.Weight? = nil) {
        guard !BrandFont.isBrandFace(font) else { return }

        let descriptor = font.fontDescriptor

        if weight == nil,
           let styleName = descriptor.object(forKey: .textStyle) as? String,
           let role = Self.brandRole(for: UIFont.TextStyle(rawValue: styleName)),
           let brandFont = BrandTypography.fontIfAvailable(role) {
            font = brandFont
            adjustsFontForContentSizeCategory = true
            return
        }

        let resolved = weight ?? Self.brandWeight(from: descriptor)
        guard let brandFont = BrandFont.sansIfAvailable(size: font.pointSize, weight: resolved) else { return }
        font = brandFont
    }

    private static var brandTraitRegistrationKey: UInt8 = 0

    func applyBrandStyle(_ role: BrandTypography.Role) {
        if let prior = objc_getAssociatedObject(self, &UILabel.brandTraitRegistrationKey) as? UITraitChangeRegistration {
            unregisterForTraitChanges(prior)
            objc_setAssociatedObject(self, &UILabel.brandTraitRegistrationKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }

        guard BrandTypography.styleIfAvailable(role) != nil, text?.isEmpty == false else { return }

        applyBrandStyleAttributes(role)
        let registration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (label: UILabel, _: UITraitCollection) in
            label.applyBrandStyleAttributes(role)
        }
        objc_setAssociatedObject(self, &UILabel.brandTraitRegistrationKey, registration, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func applyBrandStyleAttributes(_ role: BrandTypography.Role) {
        guard let style = BrandTypography.styleIfAvailable(role, compatibleWith: traitCollection),
              let source = attributedText?.string ?? text, !source.isEmpty else { return }

        font = style.font
        adjustsFontForContentSizeCategory = false

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = style.lineHeightMultiple
        paragraph.alignment = textAlignment
        paragraph.lineBreakMode = lineBreakMode

        var attributes: [NSAttributedString.Key: Any] = [
            .font: style.font,
            .paragraphStyle: paragraph
        ]
        if style.tracking != 0 { attributes[.kern] = style.tracking }
        if let textColor { attributes[.foregroundColor] = textColor }

        let display = style.isUppercase ? source.localizedUppercase : source
        attributedText = NSAttributedString(string: display, attributes: attributes)
    }

    static func brandWeight(from descriptor: UIFontDescriptor) -> UIFont.Weight {
        let traits = descriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        let raw = (traits?[.weight] as? NSNumber)?.doubleValue ?? Double(UIFont.Weight.regular.rawValue)
        return UIFont.Weight(rawValue: CGFloat(raw))
    }

    private static func brandRole(for style: UIFont.TextStyle) -> BrandTypography.Role? {
        switch style {
        case .extraLargeTitle, .extraLargeTitle2: return .display
        case .largeTitle: return .h1
        case .title1: return .h2
        case .title2: return .h3
        case .title3, .headline: return .h4
        case .body, .callout, .subheadline: return .body
        case .footnote, .caption1, .caption2: return .small
        default: return nil
        }
    }
}
