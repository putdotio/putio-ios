# Distribution

The native SwiftUI rewrite lives on `main`.
[Next CI](../.github/workflows/ci-next.yml) verifies it without signing or publishing,
its [Beta lane](#beta-from-main) signs it and uploads it to TestFlight, its
[Store listing lane](#store-listing-from-main) applies its App Store listing, and
its [Submit lane](#submit-from-main) sends a TestFlight build to App Review.
The 3.x App Store app lives on protected `legacy`, whose workflows own its
signing, versioning, and App Store Connect record. Both lines share the GitHub
`release` Environment.

## Beta from main

[Beta](../.github/workflows/beta.yml) archives Putio and PutioTV from one
commit and uploads both to TestFlight. Putio embeds no Watch app, and the lane
refuses an archive that embeds one. GitHub resolves
`beta.yml` at the dispatched ref, so `--ref main` runs this lane and
`--ref legacy` runs the 3.x app's. `dry_run` defaults to `true`: it signs,
archives, and validates both apps, keeps their dSYMs as a run artifact, and
uploads nothing.

```bash
sha="$(gh api repos/putdotio/putio-ios/branches/main --jq .commit.sha)"
gh workflow run beta.yml --repo putdotio/putio-ios --ref main -f expected_sha="$sha" -f version=<x.y.z>
gh workflow run beta.yml --repo putdotio/putio-ios --ref main -f expected_sha="$sha" -f version=<x.y.z> -f dry_run=false
```

[Delivery ref](../.github/workflows/delivery-ref.yml) fails the run unless it
runs from `main`, `version` looks like `1.0.0`, `expected_sha` is still the head
of `main`, and Next CI passed on that commit's push. It does not wait: dispatch
again once CI passes. [The beta tool](../scripts/beta.ts) owns the rest: the
identities, the release values each app takes, and the archive checks.

Both apps share the bundle ID `io.put.putio` and one App Store Connect record,
so a TestFlight build installs as one app across iPhone and Apple TV.

| App     | OAuth client | Profile type     |
| ------- | ------------ | ---------------- |
| Putio   | 3001         | `IOS_APP_STORE`  |
| PutioTV | 2951         | `TVOS_APP_STORE` |

Both legs build each target's App Store icon, so the build testers install is
the build App Review sees. The lane refuses an archive with any other primary
icon.

Both legs upload to the record that `appId` in
[`Config/AppStore.json`](../Config/AppStore.json) names. The iOS leg also writes
it to `PUTIO_APP_STORE_ID`, the listing behind the rating link.

The Environment's `PUTIO_SENTRY_DSN`, `PUTIO_DEVELOPMENT_TEAM`,
`PUTIO_INTERCOM_API_KEY`, `PUTIO_INTERCOM_APP_ID`, and
`PUTIO_CHROMECAST_RECEIVER_APP_ID` reach `xcodebuild` as arguments; tvOS takes
only the first two. A missing, empty, or malformed value stops the leg before it
builds. `PUTIO_APP_IDENTIFIER` and `PUTIO_OAUTH_CLIENT_ID` belong to the 3.x
app on `legacy`; this lane never reads them.

The archive fails unless each app carries its production bundle ID, the
dispatched version and the shared build number, an app icon, every brand font,
its privacy manifest, every framework it links, and each release value, and
carries no harness media, test bundle, or debug dylib. dSYMs go to a 90-day run
artifact and, except on a dry run, to Sentry.

After both apps upload, the lane tags the commit `v<version>-<build>` as the
`putio-ci` App, with an annotated tag that names the build number. A dry run
creates no tag. [The tag tool](../scripts/release-tag.ts) refuses a tag that
exists for another commit or build. The tag maps a TestFlight build to its
commit:

```bash
git fetch origin tag v<version>-<build>
git rev-list -n 1 v<version>-<build>
```

Check the archive path without credentials; it validates the archive and
exports nothing:

```bash
PUTIO_BETA_UNSIGNED=1 PUTIO_DEVELOPMENT_TEAM=<team> PUTIO_SENTRY_DSN=<dsn> \
  ./scripts/beta-archive.sh tvos 1.0.0 1 build/beta/tvos
```

## Store listing from main

[Store listing](../.github/workflows/screenshots.yml) applies the put.io next
listing from [App Store as code](#app-store-as-code) to one App Store version, iOS and
then tvOS, behind the same [Delivery ref](../.github/workflows/delivery-ref.yml)
gate as Beta. `dry_run` defaults to `true`: it plans and previews the screenshot
replacement and changes nothing in App Store Connect. A live run applies metadata,
version settings, copyright, and App Review details, creating the version if
needed, then replaces the screenshots. Runs queue one at a time, because both
platforms share one record. asc creates no review details without a contact, so
set App Review's contact once by hand in App Store Connect before the first live
run.

```bash
sha="$(gh api repos/putdotio/putio-ios/branches/main --jq .commit.sha)"
gh workflow run screenshots.yml --repo putdotio/putio-ios --ref main -f expected_sha="$sha" -f version=<x.y.z>
gh workflow run screenshots.yml --repo putdotio/putio-ios --ref main -f expected_sha="$sha" -f version=<x.y.z> -f dry_run=false
```

## Submit from main

[Submit](../.github/workflows/submit.yml) sends one TestFlight build to App
Review on iPhone, iPad, and Apple TV, and builds nothing. Neither platform
submits until both pass strict validation with the build attached.

```bash
gh workflow run submit.yml --repo putdotio/putio-ios --ref main -f version=<x.y.z> -f build_number=<build>
gh workflow run submit.yml --repo putdotio/putio-ios --ref main -f version=<x.y.z> -f build_number=<build> -f dry_run=false
```

Submit takes only a build Beta tagged: `v<version>-<build>` must be the
annotated tag that names the build, on a commit of protected `main`. After both
platforms submit, the lane tags that commit `v<version>` as the `putio-ci` App,
with the build number. When a later build of the same version goes to App
Review, the tag moves to it; build tags never move.

`dry_run` defaults to `true` and attaches nothing, so it can't prove the checks
that need the build attached. After a rejection, answer App Review in App Store
Connect, then rerun. When one platform submits and the other fails, use **Re-run
failed jobs** on that run: a new dispatch stops at the version already in review.

## Releases from legacy

`legacy` keeps the 3.x app's own Beta, Release, Screenshots, and Submit
workflows, and their input definitions there are the source of truth. Always
pass `--ref legacy`: without it, `beta.yml`, `screenshots.yml`, and
`submit.yml` run the rewrite's lanes from `main`. Beta, Release, and Screenshots
take the current protected `legacy` head as `expected_sha`:

```bash
sha="$(gh api repos/putdotio/putio-ios/branches/legacy --jq .commit.sha)"
gh workflow run beta.yml --repo putdotio/putio-ios --ref legacy -f expected_sha="$sha" -f version=<x.y.z>
gh workflow run release.yml --repo putdotio/putio-ios --ref legacy -f expected_sha="$sha" -f version=<x.y.z>
gh workflow run screenshots.yml --repo putdotio/putio-ios --ref legacy -f expected_sha="$sha" -f app_version=<x.y.z> -f dry_run=true
gh workflow run submit.yml --repo putdotio/putio-ios --ref legacy -f version=<x.y.z> -f build_number=<build>
```

Release uploads and attaches the build, then tags the commit `v<version>` as
the `putio-ci` App, with an annotated tag that names the build number; it never
submits. Submit sends that build to App Review only when the tag points at the
validated commit and names the build, and dispatching it is the approval. Release, Submit, and Screenshots for one
version share the `app-store-<version>` concurrency group.

Inspect registration without starting a release:

```bash
gh workflow list --repo putdotio/putio-ios
gh workflow view release.yml --repo putdotio/putio-ios --ref legacy
```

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

The 3.x listing and its workflows live on protected `legacy`. Both lines
read the App Store Connect key from the `release` Environment.

`main` keeps the put.io next listing (app 6843272669) for both platforms on one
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
Environment and one active App Store profile per bundle ID. On `main`,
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
