// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "PutioDependencies",
  dependencies: [
    .package(path: "../Packages/GoogleCastSDK"),
    .package(path: "../Packages/SentrySDK"),
    .package(url: "https://github.com/intercom/intercom-ios-sp", exact: "19.14.1"),
    .package(
      url: "https://github.com/superuser404notfound/AetherEngine",
      revision: "242fb1b527d044c71d677351d92e6531fdf310ac"),
    .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
  ]
)
