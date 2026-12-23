import GoogleCast
import UIKit
import XCTest
@testable import Putio

final class CastResourcesTests: XCTestCase {
    override func setUp() {
        super.setUp()
        if !GCKCastContext.isSharedInstanceInitialized() {
            ChromecastManager.sharedInstance.setup()
        }
    }

    func testTheAppBundleCarriesTheCastResourceBundles() {
        for name in ["GoogleCastCoreResources", "GoogleCastUIResources"] {
            XCTAssertNotNil(Bundle.main.url(forResource: name, withExtension: "bundle"), name)
        }
    }

    func testTheAppManifestCoversTheAPICategoriesGoogleCastDeclares() throws {
        let cast = try XCTUnwrap(Bundle.main.privateFrameworksURL).appendingPathComponent("GoogleCast.framework")
        let castAPIs = try accessedAPIs(in: cast)
        XCTAssertEqual(castAPIs["NSPrivacyAccessedAPICategoryUserDefaults"], ["C56D.1", "CA92.1"])
        let appAPIs = try accessedAPIs(in: Bundle.main.bundleURL)
        XCTAssertEqual(Set(castAPIs.keys).subtracting(appAPIs.keys), [])
    }

    func testTheAppManifestLinksSearchHistoryToTheAccount() throws {
        let types = try XCTUnwrap(manifest(in: Bundle.main.bundleURL)["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let search = try XCTUnwrap(types.first {
            $0["NSPrivacyCollectedDataType"] as? String == "NSPrivacyCollectedDataTypeSearchHistory"
        })
        XCTAssertEqual(search["NSPrivacyCollectedDataTypeLinked"] as? Bool, true)
        XCTAssertEqual(search["NSPrivacyCollectedDataTypeTracking"] as? Bool, false)
    }

    func testTheExpandedCastControlsDrawTheirIcons() {
        let controls = GCKCastContext.sharedInstance().defaultExpandedMediaControlsViewController
        controls.loadViewIfNeeded()
        XCTAssertTrue(hasImage(in: controls.view))
    }

    private func manifest(in directory: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent("PrivacyInfo.xcprivacy"))
        return try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func accessedAPIs(in directory: URL) throws -> [String: Set<String>] {
        let entries = try XCTUnwrap(manifest(in: directory)["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        return try entries.reduce(into: [:]) { result, entry in
            let category = try XCTUnwrap(entry["NSPrivacyAccessedAPIType"] as? String)
            result[category] = Set(try XCTUnwrap(entry["NSPrivacyAccessedAPITypeReasons"] as? [String]))
        }
    }

    private func hasImage(in view: UIView) -> Bool {
        if let button = view as? UIButton, button.currentImage != nil || button.imageView?.image != nil { return true }
        if let imageView = view as? UIImageView, imageView.image != nil { return true }
        return view.subviews.contains { hasImage(in: $0) }
    }
}
