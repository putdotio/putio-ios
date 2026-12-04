# Agent Guide

The put.io iOS app that ships on the App Store: UIKit with Swift packages.
Feature code lives in `Putio/Features/<Area>`; code two areas share goes in
`Putio/Common`.

The SwiftUI rewrite of the iOS, watchOS and tvOS apps lives on `next`, with
its own AGENTS.md. PRs for the rewrite target `next`.

## Work in this repository

- Setup, brand fonts, and private config: [CONTRIBUTING](CONTRIBUTING.md#setup).
- Keep checked-in defaults open-source-safe.
- Route put.io API behavior through the SDK wrapper in `Putio/Common/API`.
- Open and write Realm through the `PutioRealm` helpers, with context strings
  for diagnostics.
- Surface unexpected internal failures with `InternalFailurePresenter`.
- Define every product analytics event in `AnalyticsEvent` and register its keys
  and values in `AnalyticsAllowlist` ([`AnalyticsEvent.swift`](Putio/Common/Analytics/AnalyticsEvent.swift)).
- Product glyphs are [Phosphor Icons](https://github.com/phosphor-icons/core) in
  `Putio/Assets.xcassets/Phosphor` (regular neutral gray by default, fill when
  active; scale with UIKit constraints; the filled yellow folder stays the
  file-browser signature; keep save-to-put.io, download-to-device, and stream or
  play distinct). Brand artwork and `AppIcon*` stay outside Phosphor (1024×1024
  marks copied manually from `@putdotio/design/assets/*`).
- Swift copy goes in `Putio/en.lproj/Localizable.strings`; storyboard and xib
  copy goes in the matching `Putio/en.lproj/*.strings` file.
- Add a dependency only when no platform or SDK option fits. Add it as a Swift
  package pinned to an exact version, then run `mise run acknowledgements-sync`.

## Hazards

- **App Store delivery.** `Beta`, `Release`, `Screenshots`, and `Submit` run from
  `main` with production credentials and mutate TestFlight or App Store Connect
  (`Screenshots` applies metadata, version settings, and screenshots unless run
  as a dry run). Dispatch them only when asked ([workflows](.github/workflows)).
- **Baselines.** Record them only with `mise run screenshots-record`, on the
  ephemeral simulator it creates. A device picked with
  `PUTIO_SIMULATOR_ID=<udid>` keeps its own locale.

## Verification

Default CI lanes (`verify`, script checks, store-image and App Store listing checks) live in [`ci.yml`](.github/workflows/ci.yml). Add the checks below when they apply:

| Change                             | Proof                                                                                                                                                     |
| ---------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Packages or build settings         | `mise run release-launch`; also before dispatching Beta or Release                                                                                        |
| SDK-backed app flow                | `mise run e2e-simulator` before live-account checks; pull-request CI doesn't run it                                                                       |
| Auth, keychain, or signed-in state | `mise run verify` and `mise run run-simulator`                                                                                                            |
| Screen layout or copy              | `mise run screenshots-verify`; `e2e-simulator` skips the screenshot walk                                                                                  |
| Intentional visual change          | Re-record [visual baselines](CONTRIBUTING.md#visual-baselines); also refresh [App Store images](CONTRIBUTING.md#app-store-images) if a store slot changed |
| File previews                      | Smoke-test in a simulator with real image and PDF files                                                                                                   |
| Performance-sensitive work         | Profile it as [Measure Performance](CONTRIBUTING.md#measure-performance) says; run `mise run verify` and `mise run e2e-simulator`                         |
