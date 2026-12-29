# Agent Guide

Native SwiftUI rewrite of the put.io apps for iOS, watchOS, and tvOS, on
`main`. The 3.x UIKit app lives on `legacy`. Platform UI and lifecycle belong
in `Apps`; shared models, session, API, and feature logic belong in
`Packages/PutioCore`.

## Work in this repository

- Run `mise run bootstrap` in a fresh checkout or worktree.
- Edit targets, schemes, and settings in `Project.swift`, `Tuist.swift`, and
  `Tuist/Package.swift`; edit test-plan targets and variables in
  `Tests/*.xctestplan`. Tuist is local generation only; hosted cache,
  analytics, previews, and account-backed features are out of scope.
- Follow [Design Principles](DESIGN.md) for UI. Change tokens through
  [the contributor workflow](CONTRIBUTING.md#design-tokens), then regenerate;
  never hand-edit generated Swift or asset catalogs.
- Module boundaries, session lifecycle, and deep-link routing live in
  [architecture](docs/architecture.md).
- Keep `PutioDomain` free of Apple-only imports: Linux CI runs its tests, and
  PutioCore declares its Apple targets only on Apple hosts.
- Keep `Sentry` imports inside `Apps/Shared/Telemetry/SentryTelemetry.swift` and
  `Intercom` imports inside `Apps/iOS/Sources/Support/IntercomSupportClient.swift`
  (`scripts/test.sh` enforces both).
- Keep checked-in defaults, generation, and verification usable without accounts,
  tokens, secrets, or downloaded brand fonts.

## Hazards

- **Apple distribution.** AWS starts [Apple nightly](.github/workflows/nightly.yml)
  daily through the `putio-scheduler` App. A manual run only previews notes.
  Only the owner may start these workflows directly:
  [Beta](.github/workflows/beta.yml), [Store listing](.github/workflows/screenshots.yml),
  [Submit](.github/workflows/submit.yml), and [Confirm Apple delivery](.github/workflows/confirm-delivery.yml).
- **Shared test account.** Live journeys and `live-fixture` use the `devs-auto`
  put.io CLI profile ([live account][live-account]),
  shared with the web, Android, and TV harnesses. Each live journey approves a
  real grant and revokes it on sign-out; an interrupted approval can leave one
  live, and the harness names the manual revocation. The Account > Security
  capture lists every app on that account, so review captures before uploading
  them.
- **Activation codes are scarce.** put.io allows 10 code requests per 15
  minutes per IP, shared by every lane and harness on the network, and each
  blocked request extends the ban. Harness simulator launches show a seeded
  code; a tvOS launch with no scenario (Xcode, a paired Apple TV) and the
  live journeys request real ones.
- **Simulators and devices.** The harness creates, shuts down, and deletes its
  own uniquely named simulators headlessly; keep automation headless too, never
  through Simulator.app. If cleanup fails, delete only the run's reported
  UDIDs. Physical Apple TV builds use automatic provisioning and may register
  the device with the development team.
- **One verify per worktree.** Verify lanes share `build/DerivedData`.

## Verification and completion

Follow the [checks for this change](./CONTRIBUTING.md#verification). Merge only when `CI result` is green on the final head.

[live-account]: .agents/skills/verify-putio-apple/references/live-account.md
