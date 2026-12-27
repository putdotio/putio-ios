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

### Local put.io server

A Debug build of the iOS or tvOS app can use a put.io server on your machine.
Pass these launch arguments:

```bash
xcrun simctl launch <udid> io.put.dev.ios \
  --putio-local-server http://127.0.0.1:7888 \
  --putio-local-server-token <token>
```

The address takes only `127.0.0.1` or `localhost` with a port. Leave out the
token to sign in with a device code on tvOS. The app keeps this sign-in in
memory, so it ends when the app stops.

An installed app belongs to put.io or to a local server, never to both. The
first start decides. The app stops at launch when you start it the other way:
delete it or use a fresh simulator. Release builds do not contain the setting;
`mise run build` checks each app for it.

For an offline Files journey, put `putemu` version `0.10.1` or later
on `PATH`. Run either command from a clean, committed checkout:

```bash
mise run harness -- journey --platform ios --scenario local-files
mise run harness -- journey --platform tvos --scenario local-files
```

Each run starts its own simulator and emulator on a free port. The app moves a
file into Films, trashes it, retries a refused restore and relaunches. The test
reads both folders and Trash independently. The harness checks the request log
and saves the refusal and recovery screens under `build/proof/`.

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
