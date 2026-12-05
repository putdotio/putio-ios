# Distribution

The native SwiftUI rewrite lives on `next`.
[Next CI](../.github/workflows/ci-next.yml) verifies it without signing or publishing,
its [Beta lane](#beta-from-next) signs it and uploads it to TestFlight, its
[Store listing lane](#store-listing-from-next) applies its App Store listing, and
its [Submit lane](#submit-from-next) sends a TestFlight build to App Review.
The App Store app lives on protected `main`, whose workflows own its signing,
versioning, and App Store Connect record. Both lines share the GitHub `release`
Environment.

## Beta from next

[Beta](../.github/workflows/beta.yml) archives Putio and PutioTV from one
commit and uploads both to TestFlight. Putio embeds no Watch app, and the lane
refuses an archive that embeds one. GitHub resolves
`beta.yml` at the dispatched ref, so `--ref next` runs this lane and
`--ref main` runs the App Store app's. `dry_run` defaults to `true`: it signs,
archives, and validates both apps, keeps their dSYMs as a run artifact, and
uploads nothing.

```bash
sha="$(gh api repos/putdotio/putio-ios/branches/next --jq .commit.sha)"
gh workflow run beta.yml --repo putdotio/putio-ios --ref next -f expected_sha="$sha" -f version=<x.y.z>
gh workflow run beta.yml --repo putdotio/putio-ios --ref next -f expected_sha="$sha" -f version=<x.y.z> -f dry_run=false
```

[Delivery ref](../.github/workflows/delivery-ref.yml) fails the run unless it
runs from `next`, `version` looks like `1.0.0`, `expected_sha` is still the head
of `next`, and Next CI passed on that commit's push. It does not wait: dispatch
again once CI passes. [The beta tool](../scripts/beta.ts) owns the rest: the
identities, the release values each app takes, and the archive checks.

Both apps share the bundle ID `io.put.putio` and one App Store Connect record,
so a TestFlight build installs as one app across iPhone and Apple TV.

| App     | OAuth client | Profile type     |
| ------- | ------------ | ---------------- |
| Putio   | 3001         | `IOS_APP_STORE`  |
| PutioTV | 2951         | `TVOS_APP_STORE` |

Both legs set `PUTIO_PRIMARY_APP_ICON` to the starfield nightly artwork:
`AppIconNightly` on iOS and `App Icon & Top Shelf Image Nightly` on tvOS.
Builds for App Review must use each target's default icon. The lane refuses an
archive with any other primary icon.

Both legs upload to the record that `appId` in
[`Config/AppStore.json`](../Config/AppStore.json) names. The iOS leg also writes
it to `PUTIO_APP_STORE_ID`, the listing behind the rating link.

The Environment's `PUTIO_SENTRY_DSN`, `PUTIO_DEVELOPMENT_TEAM`,
`PUTIO_INTERCOM_API_KEY`, `PUTIO_INTERCOM_APP_ID`, and
`PUTIO_CHROMECAST_RECEIVER_APP_ID` reach `xcodebuild` as arguments; tvOS takes
only the first two. A missing, empty, or malformed value stops the leg before it
builds. `PUTIO_APP_IDENTIFIER` and `PUTIO_OAUTH_CLIENT_ID` belong to the App
Store app on `main`; this lane never reads them.

The archive fails unless each app carries its production bundle ID, the
dispatched version and the shared build number, an app icon, every brand font,
its privacy manifest, every framework it links, and each release value, and
carries no harness media, test bundle, or debug dylib. dSYMs go to a 90-day run
artifact and, except on a dry run, to Sentry.

Check the archive path without credentials; it validates the archive and
exports nothing:

```bash
PUTIO_BETA_UNSIGNED=1 PUTIO_DEVELOPMENT_TEAM=<team> PUTIO_SENTRY_DSN=<dsn> \
  ./scripts/beta-archive.sh tvos 1.0.0 1 build/beta/tvos
```

## Store listing from next

[Store listing](../.github/workflows/screenshots.yml) applies the next listing
from [App Store as code](#app-store-as-code) to one App Store version, iOS and
then tvOS, behind the same [Delivery ref](../.github/workflows/delivery-ref.yml)
gate as Beta. `dry_run` defaults to `true`: it plans and previews the screenshot
replacement and changes nothing in App Store Connect. A live run applies metadata
and version settings, creating the version if needed, then replaces the
screenshots. Runs queue one at a time, because both platforms share one record.

```bash
sha="$(gh api repos/putdotio/putio-ios/branches/next --jq .commit.sha)"
gh workflow run screenshots.yml --repo putdotio/putio-ios --ref next -f expected_sha="$sha" -f version=<x.y.z>
gh workflow run screenshots.yml --repo putdotio/putio-ios --ref next -f expected_sha="$sha" -f version=<x.y.z> -f dry_run=false
```

A live run also sets the version's `copyright` from the config and the App Review
demo account from the Environment's `APP_REVIEW_DEMO_ACCOUNT_NAME` and
`APP_REVIEW_DEMO_ACCOUNT_PASSWORD`; `apply` changes nothing while either is
missing or empty. asc creates no review details without a contact, so set App
Review's contact once by hand in App Store Connect before the first live run.

## Submit from next

[Submit](../.github/workflows/submit.yml) sends one TestFlight build to App
Review on iPhone, iPad, and Apple TV, and builds nothing. For each platform it
checks the committed listing, attaches Beta's `build_number` to that platform's
`version`, and validates with warnings as blockers. Neither platform submits
until both validate. Submit and Store listing queue on one lock.

```bash
gh workflow run submit.yml --repo putdotio/putio-ios --ref next -f version=<x.y.z> -f build_number=<build>
gh workflow run submit.yml --repo putdotio/putio-ios --ref next -f version=<x.y.z> -f build_number=<build> -f dry_run=false
```

The run fails unless it runs from `next`, `version` looks like `1.0.0`, and
`build_number` looks like `261205.2112`, as Beta numbers builds. `dry_run`
defaults to `true`: it checks the listing, looks for a rejected submission,
requires the build to be processed, and runs `asc validate` without attaching
the build. It can't prove that the attach succeeds, that strict validation
passes with the build attached, or that App Review accepts the submission.

A rejected submission (`UNRESOLVED_ISSUES`) stops Submit with its ID. Answer App
Review in App Store Connect, then run Submit again.

## Releases from main

`main` is the repository's default branch, so GitHub dispatches its own Beta,
Release, Screenshots, and Submit workflows directly. Their input definitions
on `main` are the source of truth; each takes the current protected-main head
as `expected_sha`:

```bash
sha="$(gh api repos/putdotio/putio-ios/branches/main --jq .commit.sha)"
gh workflow run beta.yml --repo putdotio/putio-ios --ref main -f expected_sha="$sha"
gh workflow run release.yml --repo putdotio/putio-ios --ref main -f expected_sha="$sha" -f version=<x.y.z>
gh workflow run screenshots.yml --repo putdotio/putio-ios --ref main -f expected_sha="$sha" -f app_version=<x.y.z> -f dry_run=true
gh workflow run submit.yml --repo putdotio/putio-ios --ref main -f expected_sha="$sha" -f version=<x.y.z> -f build_number=<build>
```

Release uploads and attaches the build, then tags the commit `v<version>` as
the `putio-ci` App, with an annotated tag that names the build number; it never
submits. Submit sends that build to App Review only when the tag points at the
validated commit and names the build, and dispatching it is the approval. Release, Submit, and Screenshots for one
version share the `app-store-<version>` concurrency group.

Inspect registration without starting a release:

```bash
gh workflow list --repo putdotio/putio-ios
gh workflow view release.yml --repo putdotio/putio-ios --ref main
```

[App Store release tracking](https://github.com/putdotio/putio-ios/issues/149) owns
the App Store rollout.

## App Store as code

[asc](https://asccli.sh) replaces fastlane for App Store delivery
([migration](https://github.com/putdotio/putio-ios/issues/392)). The shipping
line keeps its listing in the repository and CI applies it, so nothing it
manages is edited in App Store Connect:

| What                                                                         | Source                                                                                                           |
| ---------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| Name, description, keywords, URLs, What's New                                | `metadata/` in asc's canonical format; `metadata/version/<version>/en-US.json` carries that version's `whatsNew` |
| Categories                                                                   | `metadata/categories.json`                                                                                       |
| Release type, phased release, copyright, age-rating answers, screenshot sets | `Config/AppStore.json`                                                                                           |
| Screenshots                                                                  | `screenshots/<locale>/`, rendered by the image pipeline                                                          |

A field left out of `metadata/` stays unmanaged: asc never clears it.
[The store tool](../scripts/app-store.ts) reads both and drives asc:

```bash
node scripts/app-store.ts check --version 3.0.0        # offline: metadata, What's New, screenshots
node scripts/app-store.ts plan --version 3.0.0         # read-only diff against App Store Connect
node scripts/app-store.ts apply --version 3.0.0 --confirm
node scripts/app-store.ts validate --version 3.0.0     # asc validate, blockers fail
node scripts/app-store.ts screenshots --version 3.0.0 --dry-run
node scripts/app-store.ts attach --version 3.0.0 --build-number 261205.2112 --dry-run
node scripts/app-store.ts submit --version 3.0.0 --build-number 261205.2112 --confirm
```

`plan` and `screenshots` stop with the version's state when App Store Connect
won't edit it, such as while it waits for or is in review.

The shipping listing and its workflows live on protected `main`. Both lines
read the App Store Connect key from the `release` Environment.

`next` keeps the put.io next listing (app 6843272669) for both platforms on one
record: [`Config/AppStore.json`](../Config/AppStore.json) with `metadata/ios/`
for iOS, which also owns the app-level name, subtitle, privacy URL, categories,
and age rating, and [`Config/AppStore.tvOS.json`](../Config/AppStore.tvOS.json)
with `metadata/tvos/` for tvOS. Pass `--config Config/AppStore.tvOS.json` to
drive tvOS. `initialVersion` marks the first release, which takes no What's New
and no phased release. A config without `screenshots` manages none.

### asc pin and telemetry

[mise.toml](../mise.toml) pins asc and [mise.lock](../mise.lock) holds
each platform's SHA-256, which mise checks before installing. CI installs asc
only through mise, never from Homebrew.

asc sends command telemetry to rork.com by default. 5.15.0 turns it off when
`ASC_TELEMETRY_DISABLED` or `DO_NOT_TRACK` is set. Every workflow that runs asc
sets `ASC_TELEMETRY_DISABLED=1` before its first asc command, and the store
tool sets it for each call. The `App Store tooling` job in
[Next CI](../.github/workflows/ci-next.yml) proves the pin and the opt-out on a
fresh runner. Locally, run `asc telemetry disable` once after installing.

`asc web` subcommands use an Apple ID web session and private endpoints; they
never run in CI.

### Signing

Both lines sign with the Apple Distribution identity in the `release`
Environment and one active App Store profile per bundle ID. On `next`,
[install-signing.sh](../scripts/install-signing.sh) installs the identity in a
keychain the job deletes, and
[check-signing-profile.ts](../scripts/check-signing-profile.ts) picks each
profile from `asc profiles list`: it must name the bundle ID and the identity's
certificate. The lane creates and revokes nothing in App Store Connect, so a new
bundle ID needs its App ID and profile first:

```bash
asc bundle-ids create --identifier io.put.putio --name "putio" --platform IOS
asc certificates list --certificate-type DISTRIBUTION
asc profiles create --name "putio iOS AppStore" --profile-type IOS_APP_STORE --bundle <bundle-id-resource> --certificate <certificate-id>
```

PutioTV's profile is the same command with `TVOS_APP_STORE`.

### App Privacy and App Compliance

App Privacy and China mainland App Compliance (Security Assessment and AIGC
services declarations) are manual steps: the App Store Connect API can't write
them. Update App Privacy in App Store Connect when the privacy manifest changes,
and answer App Compliance declarations per record. Locally,
`asc web privacy plan` and `asc web apps compliance` inspect or update them
through an Apple ID web session.

## Changing branch ownership

The [branch-flip task](https://github.com/putdotio/putio-ios/issues/145) owns
moving the App Store app off `main` and promoting the rewrite. Update the
delivery trust rule, Environment branch policies, and workflow triggers
together. A fixed
`refs/heads/main` rule must not silently follow `main` to a different app line.
