import CoreText
import UIKit

enum BrandFont {
    private static let sansFamily = "GT America"
    private static let monoFamily = "Berkeley Mono Variable"

    private static var didAttemptRegistration = false

    static func registerIfAvailable() {
        guard !didAttemptRegistration else { return }
        didAttemptRegistration = true

        let urls = (Bundle.main.urls(forResourcesWithExtension: "otf", subdirectory: nil) ?? [])
            .filter { url in
                let name = url.lastPathComponent
                return name.hasPrefix("gt-america-") || name.hasPrefix("berkeley-mono-")
            }
        guard !urls.isEmpty else { return }

        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true) { errors, _ in
            for case let error as NSError in errors as NSArray as? [Error] ?? [] {
                let failed = (error.userInfo[kCTFontManagerErrorFontURLsKey as String] as? [URL] ?? [])
                    .map(\.lastPathComponent)
                    .joined(separator: ", ")
                InternalFailurePresenter.log(
                    "BrandFont: registration failed for [\(failed)]: \(error.localizedDescription)",
                    context: "BrandFont.registerIfAvailable",
                    error: error
                )
            }
            return true
        }
    }

    static func sans(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        sansIfAvailable(size: size, weight: weight)
            ?? .systemFont(ofSize: size, weight: weight)
    }

    static func mono(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        monoIfAvailable(size: size, weight: weight)
            ?? .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func sansIfAvailable(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont? {
        brandFont(family: sansFamily, size: size, weight: weight)
    }

    static func monoIfAvailable(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont? {
        registerIfAvailable()

        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: monoFamily,
            .traits: [UIFontDescriptor.TraitKey.weight: weight.rawValue]
        ])
        let font = UIFont(descriptor: descriptor, size: size)
        return font.familyName == monoFamily ? font : nil
    }

    static func isBrandFace(_ font: UIFont) -> Bool {
        font.familyName == sansFamily || font.familyName == monoFamily
    }

    private static func brandFont(family: String, size: CGFloat, weight: UIFont.Weight) -> UIFont? {
        registerIfAvailable()

        let face: String
        switch weight {
        case .black, .heavy:
            face = "Black"
        case .bold, .semibold:
            face = "Bold"
        case .medium:
            face = "Medium"
        default:
            face = "Regular"
        }

        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: family,
            .face: face
        ])

        let font = UIFont(descriptor: descriptor, size: size)
        return font.familyName == family ? font : nil
    }
}
