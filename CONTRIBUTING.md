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
pnpm strings:android ~/projects/putdotio/putio-android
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

## Apple distribution

[Apple nightly](.github/workflows/nightly.yml) calls [Beta](.github/workflows/beta.yml)
to deliver internal TestFlight builds. Dispatching Beta directly creates a release
candidate unless you select a dry run. See [dispatch permissions](AGENTS.md#hazards).

Nightly checks main at 06:00 Istanbul time. Keep daily delivery off through the first controlled delivery.

Use a trusted, up-to-date main checkout. Confirm the highest historical build across both platforms,
the last commit, version and build actually delivered to both internal groups, and no active candidate.
Check both TestFlight upload steps against the store. A green run can be a dry run.
Check that putio-ci has Variables read and write. Create the `DELIVERY_STATE`
repository variable once with `MODE` set to `candidate` or `nightly`:

```bash
node scripts/beta-journal.ts initialize "$MODE" "$SHA" "$VERSION" "$BUILD" "$FLOOR" no-active-candidate
node scripts/beta-journal.ts inspect
```

Only workflows in `store-main` may update the checkpoint. The variable API has no
conditional writes. Never edit it during a run or restore an old value. Reconcile
missing state with Apple before proceeding. Confirm release signing, tester groups, store permissions and the failure
destination. Confirm this repository has access to the shared, selected-repository organization
secret `SLACK_BOT_TOKEN`. Set repository variables:

```bash
gh variable set SLACK_CHANNEL_ID --body "$CHANNEL_ID"
gh variable set APPLE_INTERNAL_GROUP_IDS --body "$INTERNAL_GROUP_IDS"
gh variable set APPLE_NIGHTLY_ENABLED --body false
```

Use comma-separated internal group IDs. Bump [the app version](Config/Version.txt)
once for all Apple targets. Nightlies use that commit's version and allocate
a new build number. Keep the version open on both platforms.
For the first Starfield delivery, review the exact green main SHA and the diff
from the last confirmed distribution. Arm only that unshipped SHA before the next tick:

```bash
gh variable set APPLE_NIGHTLY_FIRST_SHA --body "$REVIEWED_MAIN_SHA"
```

Wait for the schedule or run `gh workflow run nightly.yml --ref main`.
Both paths share the same one-time permission. The first reservation consumes it.
A moved head cannot use it. Daily enablement alone cannot authorize a manual run.
Clear the variable after the run, including on failure. Inspect both receipts and confirm
artwork, internal delivery, notifications and failure routing before enabling daily runs:

```bash
gh variable delete APPLE_NIGHTLY_FIRST_SHA
node scripts/beta-journal.ts inspect
```

Only after acceptance run `gh variable set APPLE_NIGHTLY_ENABLED --body true`.
To stop, set `gh variable set APPLE_NIGHTLY_ENABLED --body false` and remove any first SHA.
Do not rearm an interrupted first upload. Reconcile it below. If an upload was never sent,
keep daily runs off and the reservation paused until the owner decides how to proceed.
Wait for all writers to finish before recovery. Inspect the journal and both store records.
Do not restart an uncertain upload. For regular deliveries, rerun failed jobs only at the
same main SHA with the same inputs after resolving any uncertain state.
A reporting failure does not require another upload.

If both receipts exist and tagging failed, confirm the active candidate matches the run's
commit, version and build. Retry only **Tag the uploaded commit** from the original Beta run:

```bash
gh run view "$RUN_ID" --json jobs --jq '.jobs[] | [.databaseId, .name, .conclusion]'
gh run rerun --job "$TAG_JOB_ID"
```

The job accepts an identical annotated tag. Investigate a conflicting tag before retrying.
A full rerun cannot reserve the same delivered candidate. Do not cancel or replace it to fix tagging.

For a received upload, use [Confirm Apple delivery](.github/workflows/confirm-delivery.yml)
on main. Select `recover-ios` or `recover-tvos` with the pending build and its
original group IDs. Only the owner runs this workflow. It checks existing builds
without uploading. The second confirmed receipt announces tester access in Slack.
The same check runs after a normal upload. Dry runs, skips and tag retries stay silent.

Run recovery only for an `uploading` platform. If the owner confirms Apple never received
the binary, select `absent-ios` or `absent-tvos` in **Confirm Apple delivery**
with the original group IDs. A missing lookup alone is
insufficient. If main moved after one receipt, leave that receipt intact. Reconcile each
`uploading` platform first. If both receipts now exist, inspect the completed distribution.
Otherwise cancel the partial build explicitly. Start a higher build for both platforms on
green main. The previous complete distribution remains the baseline until both succeed.

Beta reserves a candidate until the owner confirms release or cancels. For replacement,
give Beta the active build in `replace_build` and a fresh version. Review submission or rejection
keeps the reservation. After both platforms release the exact candidate, select
`release` in **Confirm Apple delivery** with the candidate build number.
This records the release and announces it in Slack. Never repeat a store operation to repair a message.
Each platform must report `READY_FOR_DISTRIBUTION`
and either no phased release or a linked `COMPLETE` rollout. For an active, paused, inactive
or uncertain rollout, keep the pause and retry the release check after completion.
For explicit abandonment only, select `cancel` with the exact build in
**Confirm Apple delivery**. Cancellation does not recall a store upload.

## Pull requests

Target `main` for the native rewrite. For changes to the shipping 3.x app,
use `gh pr create --base legacy`.
