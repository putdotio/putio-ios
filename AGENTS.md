# Agent Guide

Native SwiftUI rewrite of the put.io apps for iOS, watchOS, and tvOS, on
`main`. The 3.x UIKit app lives on `legacy`. Platform UI and lifecycle belong
in `Apps`; shared models, session, API, and feature logic belong in
`Packages/PutioCore`.

## Work in this repository

- Run `mise run bootstrap` in a fresh checkout or worktree.
- Before SwiftUI, App Intents, test-migration, or Instruments work, run
  `mise run xcode-skills` once per worktree. It links the installed Xcode's
  agent skills into the checkout, untracked; never commit them. If the export
  hangs, skip it and say so.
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

- **App Store delivery.** [Beta](.github/workflows/beta.yml),
  [Store listing](.github/workflows/screenshots.yml), and
  [Submit](.github/workflows/submit.yml) mutate TestFlight or App Store Connect
  with production credentials. Only the owner dispatches them; agents never do.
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

`mise run verify` is the full gate; pass lanes from
[`scripts/verify.sh`](scripts/verify.sh) to run a subset in order. Code changes pass the lanes they affect plus
the focused proof below; runtime changes also exercise the affected shell
through the [verify-putio-apple][verify] skill. Proof and journey
commands need a clean committed worktree and write under ignored `build/proof/`.
Report skipped or unavailable checks.
Merge a pull request only when `CI result` is green on its final head.

| Change                              | Focused proof                                                                                                          |
| ----------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| Docs only                           | `pnpm run markdown:check`; check web links and commands                                                                |
| Shared logic                        | `swift test --package-path Packages/PutioCore`                                                                         |
| Session lifecycle                   | `mise run formal-session`; see [verify-session-lifecycle][session-model]                                               |
| Tooling scripts, tokens, or fonts   | `pnpm run verify`                                                                                                      |
| App Store tool or asc pin           | `pnpm run verify`, then `PUTIO_REQUIRE_ASC=1 node --test scripts/app-store.test.ts` with the pinned asc on `PATH`      |
| Manifest or dependency graph        | `mise run build`                                                                                                       |
| Shell logic, components, or theming | `mise run harness -- test --platform <ios\|tvos>`; intentional visual changes require inspected, re-recorded baselines |
| iOS Files browser                   | `mise run harness -- journey --platform ios --scenario files-browser`                                                  |
| tvOS shell or sign-in               | `mise run harness -- journey --platform tvos --scenario device-sign-in`                                                |
| tvOS design boards                  | `mise run harness -- journey --platform tvos --boards <ids>`                                                           |
| Recorded platform proof             | `mise run harness -- proof --platform <ios\|watchos\|tvos\|all>`                                                       |
| tvOS device launch and rendering    | `mise run harness -- proof --platform tvos --device <udid>` on a [paired Apple TV][apple-tv]                           |
| iOS redesign                        | [Redesign proof](#redesign-proof)                                                                                      |

Upload reviewed screenshots or recordings with
`gh pr comment <n> --attach ./file.png`; never commit them.

### Redesign proof

- Pass the affected lanes and the journey that exercises the behaviour.
- Capture every board the issue names on iPhone and iPad with
  `mise run harness -- journey --platform ios --boards <ids> --xxl`, plus Duo
  folded and open when it names Duo boards. The xxL capture covers each screen
  it adds or restyles.
- The pull request carries one table: board id, device, capture, differences.
  "None" is a valid difference; an empty cell is not.
- A screen that only rearranges designed content, such as an iPad or Duo
  layout, ships with a capture and names the boards it rearranges. A new layout
  waits for a board.
- Board wording is approved iOS copy. A board string with no Android key is
  `ios-only` with its reason; a string on no board stops the change.
- Changes target `main`. No TestFlight build or release is part of the proof.

[verify]: .agents/skills/verify-putio-apple/SKILL.md
[live-account]: .agents/skills/verify-putio-apple/references/live-account.md
[apple-tv]: .agents/skills/verify-putio-apple/references/apple-tv-device.md
[session-model]: .agents/skills/verify-session-lifecycle/SKILL.md
