import Foundation
import ProjectDescription

private struct BrandFontManifest: Decodable {
  struct Font: Decodable {
    let platforms: [String]
  }

  let directory: String
  let files: [String: Font]
}

private func loadBrandFontManifest() -> BrandFontManifest {
  let url = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "Config/BrandFonts.json")
  do {
    return try JSONDecoder().decode(BrandFontManifest.self, from: Data(contentsOf: url))
  } catch {
    fatalError("Config/BrandFonts.json is invalid: \(error)")
  }
}

private let brandFontManifest = loadBrandFontManifest()

private func brandFontIsPresent(_ name: String) -> Bool {
  if case .string(let names) = Environment.putioBrandFonts {
    return names.split(separator: ",").contains(Substring(name))
  }
  return FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appending(path: "\(brandFontManifest.directory)/\(name)").path
  )
}

private func brandFontNames(for platform: String) -> [String] {
  brandFontManifest.files
    .filter { $0.value.platforms.contains(platform) && brandFontIsPresent($0.key) }
    .map(\.key)
    .sorted()
}

private func brandFontResourceElements(for platform: String) -> [ResourceFileElement] {
  brandFontNames(for: platform).map { name in
    .glob(pattern: .relativeToManifest("\(brandFontManifest.directory)/\(name)"))
  }
}

private let openSourceLicenses = ResourceFileElement.glob(
  pattern: .relativeToManifest("Apps/iOS/Generated/OpenSourceLicenses.json"))

private let licenseTexts = ResourceFileElement.folderReference(
  path: .relativeToManifest("Apps/iOS/Generated/Licenses"))

private func privacyManifest(_ platformFolder: String) -> ResourceFileElement {
  .glob(pattern: .relativeToManifest("Apps/\(platformFolder)/Resources/PrivacyInfo.xcprivacy"))
}

private func brandFontInfoPlist(for platform: String) -> Plist.Value {
  .array(brandFontNames(for: platform).map(Plist.Value.string))
}

// Google Cast discovers receivers over Bonjour; the receiver-specific service
// name lets local-network permission scope discovery to one app ID.
// `CC1AD845` is Google's public Default Media Receiver, so the checked-in
// default stays open-source-safe; beta and release builds override it.
private let castBonjourServices: Plist.Value = [
  "_googlecast._tcp",
  "_$(PUTIO_CHROMECAST_RECEIVER_APP_ID)._googlecast._tcp",
  "_$(PUTIO_CAST_RECEIVER_APP_ID)._googlecast._tcp",
]
private let castLocalNetworkUsageDescription: Plist.Value =
  "put.io uses the local network to find Chromecast devices on your Wi-Fi."
private let castBuildSettings: SettingsDictionary = [
  "PUTIO_CHROMECAST_RECEIVER_APP_ID": "CC1AD845",
  "PUTIO_CAST_RECEIVER_APP_ID": "E3A4ADFA",
]

// The put.io OAuth client is supplied per build through this setting and
// read from Info.plist by `PutioRuntimeFactory`; the checked-in value is
// empty so the runtime falls back to the public open-source client; signed
// builds override it.
private let oauthBuildSettings: SettingsDictionary = [
  "PUTIO_OAUTH_CLIENT_ID": ""
]
private let oauthInfoPlist: Plist.Value = "$(PUTIO_OAUTH_CLIENT_ID)"

// The App Store listing behind "Rate put.io on App Store", read by
// `PutioAppStoreReview`. Empty falls back to the 3.x app's listing.
private let appStoreBuildSettings: SettingsDictionary = [
  "PUTIO_APP_STORE_ID": ""
]
private let appStoreInfoPlist: Plist.Value = "$(PUTIO_APP_STORE_ID)"

// Diagnostics, read by `SentryConfiguration`. The checked-in DSN is
// empty, so local and CI builds report nothing; signed builds supply it. Any
// `PUTIO_SENTRY_ENABLED` other than `YES` is the kill switch.
private let sentryBuildSettings: SettingsDictionary = [
  "PUTIO_SENTRY_DSN": "",
  "PUTIO_SENTRY_ENABLED": "YES",
]
// Support messenger, read by `IntercomConfiguration`. The checked-in
// keys are empty, so local and CI builds never start Intercom; signed builds
// supply them. Any `PUTIO_INTERCOM_ENABLED` other than `YES` is the kill switch.
private let intercomBuildSettings: SettingsDictionary = [
  "PUTIO_INTERCOM_API_KEY": "",
  "PUTIO_INTERCOM_APP_ID": "",
  "PUTIO_INTERCOM_ENABLED": "YES",
]
// The Intercom messenger offers attachments, and iOS requires these strings
// for the system APIs the SDK links, as the 3.x app declares them.
private let supportCameraUsage: Plist.Value = "Take photos to attach to support conversations."
private let supportMicrophoneUsage: Plist.Value =
  "Record audio for videos and voice messages you send to put.io support."
private let supportPhotoLibraryUsage: Plist.Value = "Attach photos to support conversations."
private let supportLocationUsage: Plist.Value =
  "Share your location in a support conversation when you choose to."
private let photoLibraryAddUsage: Plist.Value =
  "Save photos and videos from put.io to your library."
private func appVersion() -> String {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "Config/Version.txt")
  do {
    let version = try String(contentsOf: url, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard version.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+/#) != nil else {
      fatalError("Config/Version.txt must contain a three-part version")
    }
    return version
  } catch {
    fatalError("Cannot read Config/Version.txt: \(error)")
  }
}

private let versionBuildSettings: SettingsDictionary = [
  "MARKETING_VERSION": .string(appVersion()),
  "CURRENT_PROJECT_VERSION": "1",
]
private let appIconBuildSettings: SettingsDictionary = [
  "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon"
]
private func artwork(_ platform: String) -> ResourceFileElement {
  .glob(pattern: .relativeToManifest("build/Artwork/\(platform)/*.xcassets"))
}
private let artworkSettings: SettingsDictionary = [
  "PUTIO_ARTWORK": "$(PUTIO_ARTWORK_$(CONFIGURATION))",
  "PUTIO_ARTWORK_Debug": "Blueprint",
  "PUTIO_ARTWORK_Release": "Charcoal",
  "PUTIO_EXCLUDE_Blueprint": "Charcoal.xcassets Starfield.xcassets",
  "PUTIO_EXCLUDE_Charcoal": "Blueprint.xcassets Starfield.xcassets",
  "PUTIO_EXCLUDE_Starfield": "Blueprint.xcassets Charcoal.xcassets",
  "EXCLUDED_SOURCE_FILE_NAMES": "$(PUTIO_EXCLUDE_$(PUTIO_ARTWORK))",
]
private let identityBuildSettings: SettingsDictionary = [
  "PUTIO_IOS_BUNDLE_ID": "io.put.dev.ios",
  "PUTIO_IOS_URL_SCHEME": "putio-dev",
  "PUTIO_TVOS_BUNDLE_ID": "io.put.dev.tvos",
  "PUTIO_IOS_PROVISIONING_PROFILE": "",
  "PUTIO_WATCH_PROVISIONING_PROFILE": "",
  "PUTIO_TVOS_PROVISIONING_PROFILE": "",
]
private func provisioningProfile(_ setting: String) -> SettingsDictionary {
  ["PROVISIONING_PROFILE_SPECIFIER": .string("$(\(setting))")]
}
private let releaseInfoPlist: [String: Plist.Value] = [
  "CFBundleShortVersionString": "$(MARKETING_VERSION)",
  "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
  "ITSAppUsesNonExemptEncryption": false,
]
private func appInfoPlist(_ entries: [String: Plist.Value]) -> InfoPlist {
  .extendingDefault(with: releaseInfoPlist.merging(entries) { $1 })
}
private func sentrySettings(
  releaseEnvironment: String, debug: SettingsDictionary = [:], release: SettingsDictionary = [:]
) -> [Configuration] {
  [
    .debug(
      name: .debug, settings: debug.merging(["PUTIO_SENTRY_ENVIRONMENT": "development"]) { $1 }),
    .release(
      name: .release,
      settings: release.merging(["PUTIO_SENTRY_ENVIRONMENT": .string(releaseEnvironment)]) { $1 }),
  ]
}
private let pushEntitlementKey = "aps-environment"
private let pushEnvironmentSetting = "PUTIO_APS_ENVIRONMENT"
private let iosEntitlements: Entitlements = .dictionary([
  pushEntitlementKey: "$(\(pushEnvironmentSetting))",
  "com.apple.developer.associated-domains": ["applinks:put.io", "applinks:*.put.io"],
])

let project = Project(
  name: "Putio",
  organizationName: "put.io",
  options: .options(automaticSchemesOptions: .disabled),
  packages: [
    .local(path: "Packages/PutioCore")
  ],
  settings: .settings(
    base: versionBuildSettings.merging(identityBuildSettings) { $1 }
      .merging(artworkSettings) { $1 }),
  targets: [
    .target(
      name: "Putio",
      destinations: .iOS,
      product: .app,
      bundleId: "$(PUTIO_IOS_BUNDLE_ID)",
      deploymentTargets: .iOS("26.0"),
      infoPlist: appInfoPlist([
        "CFBundleDisplayName": "put.io",
        "UIAppFonts": brandFontInfoPlist(for: "ios"),
        "UIBackgroundModes": ["audio"],
        "LSApplicationQueriesSchemes": ["vlc-x-callback"],
        "NSBonjourServices": castBonjourServices,
        "NSLocalNetworkUsageDescription": castLocalNetworkUsageDescription,
        "PUTIO_CHROMECAST_RECEIVER_APP_ID": "$(PUTIO_CHROMECAST_RECEIVER_APP_ID)",
        "PUTIO_CAST_RECEIVER_APP_ID": "$(PUTIO_CAST_RECEIVER_APP_ID)",
        "PUTIO_OAUTH_CLIENT_ID": oauthInfoPlist,
        "PUTIO_APP_STORE_ID": appStoreInfoPlist,
        "CFBundleURLTypes": [
          [
            "CFBundleURLName": "putio",
            "CFBundleURLSchemes": ["$(PUTIO_IOS_URL_SCHEME)", "$(PRODUCT_BUNDLE_IDENTIFIER).vlc"],
            "CFBundleTypeRole": "Viewer",
          ]
        ],
        "UILaunchScreen": ["UIColorName": "MoonriseBackground"],
        "PutioArtwork": "$(PUTIO_ARTWORK)",
        "UIUserInterfaceStyle": "Dark",
        "PUTIO_SENTRY_DSN": "$(PUTIO_SENTRY_DSN)",
        "PUTIO_SENTRY_ENABLED": "$(PUTIO_SENTRY_ENABLED)",
        "PUTIO_SENTRY_ENVIRONMENT": "$(PUTIO_SENTRY_ENVIRONMENT)",
        "PUTIO_INTERCOM_API_KEY": "$(PUTIO_INTERCOM_API_KEY)",
        "PUTIO_INTERCOM_APP_ID": "$(PUTIO_INTERCOM_APP_ID)",
        "PUTIO_INTERCOM_ENABLED": "$(PUTIO_INTERCOM_ENABLED)",
        // PutioAppDelegate forwards push to the messenger; keep Intercom from swizzling it.
        "IntercomAutoIntegratePushNotifications": false,
        "NSCameraUsageDescription": supportCameraUsage,
        "NSMicrophoneUsageDescription": supportMicrophoneUsage,
        "NSPhotoLibraryUsageDescription": supportPhotoLibraryUsage,
        "NSLocationWhenInUseUsageDescription": supportLocationUsage,
        "NSPhotoLibraryAddUsageDescription": photoLibraryAddUsage,
      ]),
      resources: .resources(
        brandFontResourceElements(for: "ios") + [
          openSourceLicenses,
          licenseTexts,
          privacyManifest("iOS"),
          artwork("iOS"),
        ]
      ),
      buildableFolders: ["Apps/iOS/Sources", "Apps/Shared/Sources", "Apps/Shared/Telemetry"],
      entitlements: iosEntitlements,
      scripts: [
        .post(
          script: """
            set -euo pipefail
            destination="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/HarnessMedia"
            rm -rf "$destination"
            if [[ "$CONFIGURATION" != "Debug" ]]; then
              exit 0
            fi
            mkdir -p "$destination"
            cp "${SRCROOT}/Tests/HarnessMedia/direct-hls/runtime-proof-invalid.m3u8" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/direct-hls/runtime-proof.m3u8" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/direct-hls/runtime-proof-000.ts" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/audio/runtime-proof-audio.m4a" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/previews/runtime-proof-image.png" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/previews/runtime-proof-poster.jpg" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/previews/runtime-proof-document.pdf" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/previews/runtime-proof-subtitles.srt" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/previews/runtime-proof-long.srt" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/direct-play/runtime-proof-direct.mkv" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/direct-play/runtime-proof-undecodable.mkv" "$destination/"
            mkdir -p "$destination/multi-audio"
            cp "${SRCROOT}"/Tests/HarnessMedia/multi-audio/*.m3u8 "${SRCROOT}"/Tests/HarnessMedia/multi-audio/*.ts \
              "${SRCROOT}"/Tests/HarnessMedia/multi-audio/*.vtt "$destination/multi-audio/"
            mkdir -p "$destination/held"
            cp "${SRCROOT}"/Tests/HarnessMedia/held/*.m3u8 "${SRCROOT}"/Tests/HarnessMedia/held/*.ts \
              "$destination/held/"
            """,
          name: "Bundle runtime-proof media fixtures",
          basedOnDependencyAnalysis: false
        )
      ],
      dependencies: [
        .package(product: "PutioCore"),
        .external(name: "GoogleCast"),
        .external(name: "Sentry"),
        .external(name: "Intercom"),
        .external(name: "AetherEngine"),
      ],
      settings: .settings(
        base: castBuildSettings.merging(oauthBuildSettings) { $1 }
          .merging(appStoreBuildSettings) { $1 }
          .merging(sentryBuildSettings) { $1 }
          .merging(intercomBuildSettings) { $1 }
          .merging(appIconBuildSettings) { $1 }
          .merging(provisioningProfile("PUTIO_IOS_PROVISIONING_PROFILE")) { $1 },
        configurations: sentrySettings(
          releaseEnvironment: "production",
          debug: [pushEnvironmentSetting: "development"],
          release: [pushEnvironmentSetting: "production"]))
    ),
    .target(
      name: "PutioNightly",
      destinations: .iOS,
      product: .app,
      bundleId: "io.put.nightly.ios",
      deploymentTargets: .iOS("26.0"),
      infoPlist: appInfoPlist([
        "CFBundleDisplayName": "put.io Nightly",
        "UIAppFonts": brandFontInfoPlist(for: "ios"),
        "UIBackgroundModes": ["audio"],
        "LSApplicationQueriesSchemes": ["vlc-x-callback"],
        "NSBonjourServices": castBonjourServices,
        "NSLocalNetworkUsageDescription": castLocalNetworkUsageDescription,
        "PUTIO_CHROMECAST_RECEIVER_APP_ID": "$(PUTIO_CHROMECAST_RECEIVER_APP_ID)",
        "PUTIO_CAST_RECEIVER_APP_ID": "$(PUTIO_CAST_RECEIVER_APP_ID)",
        "PUTIO_OAUTH_CLIENT_ID": oauthInfoPlist,
        "PUTIO_APP_STORE_ID": appStoreInfoPlist,
        "UILaunchScreen": ["UIColorName": "MoonriseBackground"],
        "PutioArtwork": "$(PUTIO_ARTWORK)",
        "UIUserInterfaceStyle": "Dark",
        "PUTIO_SENTRY_DSN": "$(PUTIO_SENTRY_DSN)",
        "PUTIO_SENTRY_ENABLED": "$(PUTIO_SENTRY_ENABLED)",
        "PUTIO_SENTRY_ENVIRONMENT": "$(PUTIO_SENTRY_ENVIRONMENT)",
        "PUTIO_INTERCOM_API_KEY": "$(PUTIO_INTERCOM_API_KEY)",
        "PUTIO_INTERCOM_APP_ID": "$(PUTIO_INTERCOM_APP_ID)",
        "PUTIO_INTERCOM_ENABLED": "$(PUTIO_INTERCOM_ENABLED)",
        // PutioAppDelegate forwards push to the messenger; keep Intercom from swizzling it.
        "IntercomAutoIntegratePushNotifications": false,
        "NSCameraUsageDescription": supportCameraUsage,
        "NSMicrophoneUsageDescription": supportMicrophoneUsage,
        "NSPhotoLibraryUsageDescription": supportPhotoLibraryUsage,
        "NSLocationWhenInUseUsageDescription": supportLocationUsage,
        "NSPhotoLibraryAddUsageDescription": photoLibraryAddUsage,
      ]),
      resources: .resources(
        brandFontResourceElements(for: "ios") + [
          openSourceLicenses,
          licenseTexts,
          privacyManifest("iOS"),
          artwork("iOS"),
        ]
      ),
      buildableFolders: ["Apps/iOS/Sources", "Apps/Shared/Sources", "Apps/Shared/Telemetry"],
      dependencies: [
        .package(product: "PutioCore"),
        .external(name: "GoogleCast"),
        .external(name: "Sentry"),
        .external(name: "Intercom"),
        .external(name: "AetherEngine"),
      ],
      settings: .settings(
        base: castBuildSettings.merging(oauthBuildSettings) { $1 }
          .merging(appStoreBuildSettings) { $1 }
          .merging(sentryBuildSettings) { $1 }
          .merging(intercomBuildSettings) { $1 }
          .merging(appIconBuildSettings) { $1 },
        configurations: sentrySettings(releaseEnvironment: "nightly"))
    ),
    .target(
      name: "PutioWatch",
      destinations: .watchOS,
      product: .app,
      bundleId: "$(PUTIO_IOS_BUNDLE_ID).watchkitapp",
      deploymentTargets: .watchOS("26.0"),
      infoPlist: appInfoPlist([
        "CFBundleDisplayName": "put.io",
        "UIAppFonts": brandFontInfoPlist(for: "watchos"),
        "WKApplication": true,
        "WKCompanionAppBundleIdentifier": "$(PUTIO_IOS_BUNDLE_ID)",
        "WKRunsIndependentlyOfCompanionApp": true,
        "WKWatchOnly": false,
      ]),
      resources: .resources(
        brandFontResourceElements(for: "watchos") + [
          privacyManifest("watchOS"), artwork("watchOS"),
        ]),
      buildableFolders: ["Apps/watchOS/Sources", "Apps/Shared/Sources"],
      dependencies: [
        .package(product: "PutioCore")
      ],
      settings: .settings(
        base: provisioningProfile("PUTIO_WATCH_PROVISIONING_PROFILE")
          .merging(appIconBuildSettings) { $1 })
    ),
    .target(
      name: "PutioSnapshotTests",
      destinations: .iOS,
      product: .unitTests,
      bundleId: "io.put.dev.ios.snapshottests",
      deploymentTargets: .iOS("26.0"),
      infoPlist: .default,
      buildableFolders: [
        .folder(
          "Tests/ComponentSnapshots/Sources",
          exceptions: [.exception(excluded: ["**/__Snapshots__"])]
        ),
        "Tests/Shared/SnapshotSupport",
      ],
      dependencies: [
        .package(product: "PutioCore"),
        .external(name: "SnapshotTesting"),
      ]
    ),
    .target(
      name: "PutioFeatureTests",
      destinations: .iOS,
      product: .unitTests,
      bundleId: "io.put.dev.ios.featuretests",
      deploymentTargets: .iOS("26.0"),
      infoPlist: .default,
      buildableFolders: [
        .folder(
          "Tests/iOS/Sources",
          exceptions: [.exception(excluded: ["**/__Snapshots__"])]
        ),
        "Tests/Shared/SnapshotSupport",
        "Tests/Shared/MediaSupport",
      ],
      dependencies: [
        .target(name: "Putio"),
        .package(product: "PutioCore"),
        .external(name: "SnapshotTesting"),
      ]
    ),
    .target(
      name: "PutioUITests",
      destinations: .iOS,
      product: .uiTests,
      bundleId: "io.put.dev.ios.uitests",
      deploymentTargets: .iOS("26.0"),
      infoPlist: .default,
      buildableFolders: ["Tests/iOSUITests/Sources", "Tests/Shared/LocalFiles"],
      dependencies: [
        .target(name: "Putio")
      ]
    ),
    .target(
      name: "PutioTVSnapshotTests",
      destinations: .tvOS,
      product: .unitTests,
      bundleId: "io.put.dev.tvos.snapshottests",
      deploymentTargets: .tvOS("26.0"),
      infoPlist: .default,
      buildableFolders: [
        .folder(
          "Tests/ComponentSnapshots/Sources",
          exceptions: [.exception(excluded: ["**/__Snapshots__"])]
        ),
        "Tests/Shared/SnapshotSupport",
      ],
      // Hosted: tvOS snapshots capture through the app's render server.
      dependencies: [
        .target(name: "PutioTV"),
        .package(product: "PutioCore"),
        .external(name: "SnapshotTesting"),
      ]
    ),
    .target(
      name: "PutioTV",
      destinations: .tvOS,
      product: .app,
      bundleId: "$(PUTIO_TVOS_BUNDLE_ID)",
      deploymentTargets: .tvOS("26.0"),
      infoPlist: appInfoPlist([
        "CFBundleDisplayName": "put.io",
        "UIAppFonts": brandFontInfoPlist(for: "tvos"),
        "PUTIO_OAUTH_CLIENT_ID": oauthInfoPlist,
        "UILaunchStoryboardName": "LaunchScreen",
        "PutioArtwork": "$(PUTIO_ARTWORK)",
        "UIUserInterfaceStyle": "Dark",
        "UIBackgroundModes": ["audio"],
        "LSApplicationQueriesSchemes": ["vlc-x-callback"],
        "PUTIO_SENTRY_DSN": "$(PUTIO_SENTRY_DSN)",
        "PUTIO_SENTRY_ENABLED": "$(PUTIO_SENTRY_ENABLED)",
        "PUTIO_SENTRY_ENVIRONMENT": "$(PUTIO_SENTRY_ENVIRONMENT)",
      ]),
      resources: .resources(
        brandFontResourceElements(for: "tvos") + [
          openSourceLicenses,
          licenseTexts,
          privacyManifest("tvOS"),
          .glob(pattern: .relativeToManifest("Apps/tvOS/Resources/LaunchScreen.storyboard")),
          artwork("tvOS"),
        ]
      ),
      buildableFolders: ["Apps/tvOS/Sources", "Apps/Shared/Sources", "Apps/Shared/Telemetry"],
      scripts: [
        .post(
          script: """
            set -euo pipefail
            destination="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/HarnessMedia"
            rm -rf "$destination"
            if [[ "$CONFIGURATION" != "Debug" ]]; then
              exit 0
            fi
            mkdir -p "$destination/multi-audio"
            cp "${SRCROOT}/Tests/HarnessMedia/direct-hls/runtime-proof.m3u8" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/audio/runtime-proof-audio.m4a" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/direct-hls/runtime-proof-000.ts" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/direct-play/runtime-proof-direct.mkv" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/direct-play/runtime-proof-undecodable.mkv" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/previews/runtime-proof-subtitles.srt" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/previews/runtime-proof-image.png" "$destination/"
            cp "${SRCROOT}/Tests/HarnessMedia/previews/runtime-proof-poster.jpg" "$destination/"
            cp "${SRCROOT}"/Tests/HarnessMedia/multi-audio/*.m3u8 "${SRCROOT}"/Tests/HarnessMedia/multi-audio/*.ts \
              "${SRCROOT}"/Tests/HarnessMedia/multi-audio/*.vtt "$destination/multi-audio/"
            """,
          name: "Bundle playback media fixtures",
          basedOnDependencyAnalysis: false
        )
      ],
      dependencies: [
        .package(product: "PutioCore"),
        .external(name: "Sentry"),
        .external(name: "AetherEngine"),
      ],
      settings: .settings(
        base: oauthBuildSettings.merging(sentryBuildSettings) { $1 }
          .merging(provisioningProfile("PUTIO_TVOS_PROVISIONING_PROFILE")) { $1 }
          .merging([
            "ASSETCATALOG_COMPILER_APPICON_NAME": "App Icon & Top Shelf Image",
            "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "",
          ]) { $1 },
        configurations: sentrySettings(releaseEnvironment: "production"))
    ),
    .target(
      name: "PutioTVFeatureTests",
      destinations: .tvOS,
      product: .unitTests,
      bundleId: "io.put.dev.tvos.featuretests",
      deploymentTargets: .tvOS("26.0"),
      infoPlist: .default,
      buildableFolders: [
        .folder(
          "Tests/tvOS/Sources",
          exceptions: [.exception(excluded: ["**/__Snapshots__"])]
        ),
        "Tests/Shared/SnapshotSupport",
        "Tests/Shared/MediaSupport",
      ],
      dependencies: [
        .target(name: "PutioTV"),
        .package(product: "PutioCore"),
        .external(name: "SnapshotTesting"),
      ]
    ),
    .target(
      name: "PutioTVUITests",
      destinations: .tvOS,
      product: .uiTests,
      bundleId: "io.put.dev.tvos.uitests",
      deploymentTargets: .tvOS("26.0"),
      infoPlist: .default,
      buildableFolders: ["Tests/tvOSUITests/Sources", "Tests/Shared/LocalFiles"],
      dependencies: [
        .target(name: "PutioTV")
      ]
    ),
  ],
  schemes: [
    .scheme(
      name: "Putio",
      buildAction: .buildAction(targets: ["Putio"]),
      testAction: .testPlans(["Tests/Putio.xctestplan", "Tests/PutioJourneys.xctestplan"]),
      runAction: .runAction(executable: "Putio")
    ),
    .scheme(
      name: "PutioNightly",
      buildAction: .buildAction(targets: ["PutioNightly"]),
      runAction: .runAction(executable: "PutioNightly")
    ),
    .scheme(
      name: "PutioWatch",
      buildAction: .buildAction(targets: ["PutioWatch"]),
      runAction: .runAction(executable: "PutioWatch")
    ),
    .scheme(
      name: "PutioTV",
      buildAction: .buildAction(targets: ["PutioTV"]),
      testAction: .testPlans(["Tests/PutioTV.xctestplan", "Tests/PutioTVJourneys.xctestplan"]),
      runAction: .runAction(executable: "PutioTV")
    ),
  ]
)
