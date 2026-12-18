# Contributing

## Setup

Install the Xcode named in [.xcode-version](.xcode-version) with its matching
iOS, watchOS, and tvOS Simulator runtimes and the iPhone Duo runtime, plus
[mise](https://mise.jdx.dev). CI and the local doctor both read that file; the
doctor also checks runtimes and device types against the selected Xcode.

```bash
mise install
mise run bootstrap
mise run open
```

[mise.toml](mise.toml) pins the tooling, and [mise-tasks.toml](mise-tasks.toml)
defines the tasks. Bootstrap installs
dependencies, generates the workspace, and checks the host. It needs no Tuist
account, application secret, or signing material.

`mise install` also installs the pinned [asc](https://asccli.sh) CLI for App
Store work. Turn its telemetry off once:

```bash
asc telemetry disable
```

After changing a tool pin in `mise.toml` or `mise-tasks.toml`, run `mise lock`
and commit `mise.lock`; CI installs only locked tools.

For a machine-readable prerequisite report:

```bash
mise run doctor -- --output json
```

## Development

The platform shells in [Apps](Apps) own UI and lifecycle behavior;
[PutioCore](Packages/PutioCore) owns shared logic. Use Swift Package Manager for
dependencies. [Project.swift](Project.swift) owns targets, schemes, bundle
identifiers, and build settings; generated Xcode projects and workspaces are
disposable.

See [Architecture](docs/architecture.md) for module boundaries, session
lifecycle, and deep-link routing. Unit tests for PutioCore and iOS mirror their
source domain folders; tvOS, UI, and snapshot test targets stay flat.

Run `mise run generate` after manifest or dependency changes. Files added inside
existing `buildableFolders` appear without regeneration. The
[generation script](scripts/generate.sh) includes the standard-SwiftPM workaround
for Tuist's local GoogleCastSDK resolution failure. Use that command for normal
development; a standalone dependency install needs
`TUIST_USE_SWIFTERPM=0 tuist install`.

### Design tokens

Follow [Design Principles](DESIGN.md) when changing UI. Token values belong in
[putio-design](https://github.com/putdotio/putio-design), except the iOS text
sizes, which [DESIGN.md](DESIGN.md#ios) assigns to this repository; it consumes
the version pinned in [package.json](package.json) and [pnpm-lock.yaml](pnpm-lock.yaml).

After changing tokens upstream, bump the package here, classify new tokens in
[the coverage manifest](scripts/design-token-coverage.json), and run:

```bash
mise run tokens
```

Commit the lockfile, coverage manifest, and generated output together. Edit the
[generator](scripts/generate-design-tokens.ts) when the adapter needs to change;
do not hand-edit its Swift or asset output. Verification rejects unclassified
tokens and generated drift.

### Copy

User-facing strings live in String Catalogs, keyed by their English text: the
[iOS catalog](Apps/iOS/Sources/Localizable.xcstrings) and the
[PutioCore catalog](Packages/PutioCore/Sources/PutioDomain/Resources/Localizable.xcstrings),
which PutioDomain looks up with `bundle: .module` and PutioCore, the tvOS
and shared app code with `bundle: .putioCore`. iOS looks up a string that
PutioCore already has with `bundle: .putioCore`; a key lives in one catalog
only. Each key's comment records its
Android string as `android: <key>`, `android: <key> | differs: <reason>`, or
`ios-only: <reason>`. The `tooling` lane runs
[the catalog check](scripts/string-catalog.ts) against the
[Android snapshot](Config/AndroidStrings.json); refresh the snapshot from a
putio-android checkout:

```bash
pnpm strings:android <path-to-putio-android-checkout>
```

### Brand fonts

Run `mise run bootstrap` in each new worktree. Both bootstrap and `mise run generate`
download missing or damaged brand fonts before generating the workspace.
If the font host is unavailable, the app uses system fonts. To repair only the
fonts:

```bash
mise run fonts-setup
```

[Config/BrandFonts.json](Config/BrandFonts.json) owns download locations, checksums,
and destination platforms. Font binaries remain ignored. `mise run verify-fonts`
checks installed files. Tests render without fonts, but native-face assertions
and brand-baseline comparisons skip; recording brand baselines requires the
fonts. CI installs them and sets `PUTIO_REQUIRE_BRAND_FONTS=1`, so a missing face
fails there instead of skipping.

## Verification

```bash
mise run verify
```

The [verification script](scripts/verify.sh) owns the full gate and its lanes;
pass lanes to run a subset in order, as in `mise run verify checks tvos`. The
`ios` and `tvos` lanes run the [iOS](Tests/Putio.xctestplan) and
[tvOS](Tests/PutioTV.xctestplan) test plans, as ⌘U on the `Putio` and `PutioTV`
schemes does. Tasks live in [mise-tasks.toml](mise-tasks.toml). Keep generation
and verification secret-free.

The `tooling` lane includes the oxfmt Markdown check; `pnpm exec oxfmt "**/*.md"`
fixes findings. [.oxfmtrc.json](.oxfmtrc.json) skips each upstream skill in
[skills-lock.json](skills-lock.json), which keeps its upstream content; add a
newly installed one there. Repository-owned skills, such as `verify-putio-apple`,
are checked.

`mise run dead-code` builds both app shells with their tests, PutioCore, and the
harness, then runs [Periphery](.periphery.yml) over them. Any finding fails it,
and CI runs it as the `dead-code` lane. Test callers count as uses, so delete a
production API that only tests call, and move those tests onto the production
path. Periphery reports a `@State` property used only through its `$` binding as
unused; mark it `// periphery:ignore`.

For runtime changes, exercise the affected shell through the
[headless harness](.agents/skills/verify-putio-apple/SKILL.md); the
[proof table](AGENTS.md#verification-and-completion) maps change types to the
required journey or snapshot command. Proof and journey commands require a clean
committed worktree. Publishing artifacts is a separate action; the pull request
template names the upload route, and media never goes in the branch.

## Pull requests

Target `main` for the native rewrite. For changes to the shipping 3.x app,
use `gh pr create --base legacy`.

## Apple distribution

[Verification](#verification) and pull requests need no TestFlight or App Store access.

Use [Apple nightly](.github/workflows/nightly.yml) for internal TestFlight builds.
Starting [Beta](.github/workflows/beta.yml) directly creates a release candidate
unless you select a dry run. Check [who can start each workflow](AGENTS.md#hazards).

Set [the app version](Config/Version.txt) once for all Apple targets.
Keep that version open on iOS and tvOS. Each nightly gets a new build number.

### Set up delivery once

Use a trusted checkout of current `main`. Verify signing, App Store Connect access,
and `putio-ci` read and write access to Actions variables.

Before creating `DELIVERY_STATE`, confirm there is no active candidate or pending upload.
Match the last successful iOS and tvOS uploads to both TestFlight records.
A green workflow alone can be a dry run. Use the delivered commit, version, build
and mode (`candidate` or `nightly`). Set `FLOOR` to the highest build ever used
on either platform.

```bash
node scripts/beta-journal.ts initialize "$MODE" "$SHA" "$VERSION" "$BUILD" "$FLOOR" no-active-candidate
node scripts/beta-journal.ts inspect
```

Only workflows in `store-main` may update this checkpoint. GitHub cannot reject
stale variable writes. Never restore an old value or edit the checkpoint during
a run. If it disappears, reconcile both platforms with Apple before continuing.

For [tester notes](https://github.com/putdotio/.github#actionsbeta-notes), restrict
the `beta-notes` environment to `main`. Store a dedicated inference key from a
BYOK-only workspace as the `OPENROUTER_API_KEY` environment secret.
Without it, the action uses filtered change titles.

Verify access to the organization secret `SLACK_BOT_TOKEN`. Confirm the Slack
channel for delivery and failure alerts and the comma-separated internal group IDs.

```bash
gh variable set SLACK_CHANNEL_ID --body "$CHANNEL_ID"
gh variable set APPLE_INTERNAL_GROUP_IDS --body "$INTERNAL_GROUP_IDS"
gh variable set APPLE_NIGHTLY_ENABLED --body false
```

### Run the first nightly

Keep daily delivery off. Review the changes since the last confirmed delivery.
Pin the full SHA of the unshipped `main` commit after its push CI passes:

```bash
gh variable set APPLE_NIGHTLY_FIRST_SHA --body "$REVIEWED_MAIN_SHA"
```

Run `gh workflow run nightly.yml --ref main` or wait for 06:00 Istanbul time.
Both paths use the same pin. The first reservation consumes it, even if delivery
fails. Daily delivery alone cannot authorize a manual run.

After reservation, only test and documentation changes can land on `main`
without stopping the uploads. The pinned commit still needs green CI. After the run,
even on failure, clear the pin and inspect the checkpoint:

```bash
gh variable delete APPLE_NIGHTLY_FIRST_SHA
node scripts/beta-journal.ts inspect
```

Match `baseline` to the pinned commit and both TestFlight builds. Confirm `pending`
is empty, testers have access, and both apps use Starfield artwork. Check notifications
and the failure channel. [Only candidates retain receipts](scripts/beta-state.ts).

- After acceptance, enable daily delivery with `gh variable set APPLE_NIGHTLY_ENABLED --body true`.
- To stop, run `gh variable set APPLE_NIGHTLY_ENABLED --body false` and clear any first-run pin.

### Recover an interrupted delivery

Wait for all `store-main` workflows to finish. Run `node scripts/beta-journal.ts inspect`
and check both TestFlight records. Never repeat a store operation to repair a notification.

If the first nightly stopped before uploading or Apple marked every attempted
upload **Failed**, keep daily delivery off and clear the pin. Verify that neither
platform has a build and that unsent platforms have no upload record. In
[Confirm Apple delivery](.github/workflows/confirm-delivery.yml) on `main`, the owner
selects `reject-first` with the exact build number and leaves groups blank.
After verification, [pin a different green commit](#run-the-first-nightly).
The reserved number remains the build floor.

For each `uploading` platform, the owner runs
[Confirm Apple delivery](.github/workflows/confirm-delivery.yml) on `main` with
the pending build and original group IDs:

- If Apple received the build, select `recover-ios` or `recover-tvos`.
- If the owner confirms Apple never received it, select `absent-ios` or `absent-tvos`.
  A missing search result alone is insufficient. Leave uncertain uploads paused.

Keep any confirmed receipt. If both platforms finish, verify the new `baseline`.
Otherwise:

- **First nightly, one delivered and one reserved:** Keep daily delivery off and
  clear the pin. Use `retire-partial-first` with the exact build and original
  groups. It checks the delivered receipt and requires no upload or build for
  the reserved platform. The existing build stays available to testers. Pin
  a different green commit for a new pair above the reserved number.
- **Same `main` commit, regular delivery:** Retry only failed jobs with the original inputs.
- **`main` moved:** Once no platform is `uploading`, the owner can cancel the partial
  build and start a higher build for both platforms on green `main`. The last complete
  delivery remains the baseline.

### Manage a release candidate

Submission and rejection keep the candidate reserved. To replace it, give Beta
the active build in `replace_build` and a new version.

If tagging fails, match both receipts and the active candidate to the original
Beta run's commit, version and build. Investigate any conflicting tag.
Retry only **Tag the uploaded commit** from that run:

```bash
gh run view "$RUN_ID" --json jobs --jq '.jobs[] | [.databaseId, .name, .conclusion]'
gh run rerun --job "$TAG_JOB_ID"
```

Keep the candidate reserved while repairing its tag. In **Confirm Apple delivery**,
use the exact build number:

- `release` announces the release in Slack. Wait until both platforms report
  `READY_FOR_DISTRIBUTION` for that candidate and any phased rollout is `COMPLETE`.
  If either status is uncertain, keep the reservation and check again later.
- `cancel` abandons the reservation. It cannot recall a store upload.
