# Telemetry

The iOS and tvOS apps report crashes and errors to Sentry under the account's
Diagnostics choice ([#139](https://github.com/putdotio/putio-ios/issues/139)).

## Diagnostics

| Build setting              | Default                                                                            | Effect                                                                 |
| -------------------------- | ---------------------------------------------------------------------------------- | ---------------------------------------------------------------------- |
| `PUTIO_SENTRY_DSN`         | empty                                                                              | Empty or malformed reports nothing. Events post through `relay.put.io` |
| `PUTIO_SENTRY_ENABLED`     | `YES`                                                                              | Kill switch: any other value reports nothing                           |
| `PUTIO_SENTRY_ENVIRONMENT` | `development` in Debug, `production` in Release (`nightly` for the nightly flavor) | Sentry environment                                                     |

The release is `<bundle id>@<version>+<build>`.
[SentryConfiguration](../Apps/Shared/Telemetry/SentryConfiguration.swift)
reads these from Info.plist and swaps the DSN host for `relay.put.io`, which
forwards only allowlisted project ids.

[PutioDiagnosticsConsent](../Packages/PutioCore/Sources/PutioDomain/Account/DiagnosticsConsent.swift)
follows `diagnostics_enabled`: signed out or not yet answered counts as on, and
the last account answer is kept so a cold launch honors an opt-out before the
session restores. [PutioDiagnostics](../Apps/Shared/Telemetry/PutioDiagnostics.swift)
starts Sentry at launch and on every session change, including the Account ›
Privacy toggle, so turning Diagnostics off closes the SDK in the running app.
A failed restore that keeps the credential leaves the answer as it was.

The apps send no product analytics ([#1454](https://github.com/putdotio/putio-ios/issues/1454)).
Account › Privacy still saves `product_analytics_enabled`. The launch prompt,
[ProductAnalyticsPromptView](../Apps/iOS/Sources/Account/ProductAnalyticsPromptView.swift),
shows only to harness runs that pass `--putio-harness-analytics-prompt`
([HarnessLaunch](../Apps/Shared/Sources/Harness/HarnessLaunch.swift)). There it
asks when `product_analytics_enabled` is off and `/v2/config` has no
`dismissed.product_analytics_prompt`. put.io keeps that document per OAuth app,
so an answer on the web doesn't reach this app; a value the app can't read
counts as answered, and a launch that opens a link skips the ask. Answering
saves the setting, then the key.

Sentry queues envelopes and crash reports under `Caches/io.put.diagnostics`
and uploads them on close and start without running `beforeSend`. Turning
Diagnostics off, or launching with it off, deletes that folder, and a URL
session delegate cancels every upload while it is off.

## What leaves the device

[SentryTelemetry](../Apps/Shared/Telemetry/SentryTelemetry.swift) is the
only file that imports Sentry; `scripts/test.sh` fails on an import anywhere
else in the apps. Breadcrumbs and failed-request capture are off, and the
SDK adds no `sentry-trace` or `baggage` header to app requests. `beforeSend`
drops everything while diagnostics are off; otherwise it rebuilds each event,
crashes and hangs included, from the allowlist in `SentryTelemetry.allowlisted`.
`SentryTelemetryTests` fills every other field with a URL, token, file name,
and title and fails if any is sent.

Player failures and rescues send one anonymous `playback_failure` event, schema
2, shared with put.io's other players. It carries no user and only the tags in
[`PutioPlaybackFailureReport.tagKeys`](../Packages/PutioCore/Sources/PutioDomain/Playback/PlaybackFailureReport.swift);
the allowlist rebuilds its message and fingerprint from those tags.

Other handled failures send one anonymous warning each, built by
[`PutioDiagnosticReport`](../Packages/PutioCore/Sources/PutioDomain/Diagnostics/PutioDiagnosticReport.swift).
The allowlist keeps only its `tagKeys` and rebuilds the message and
fingerprint from them. No event carries a token, user, URL, or file name.

| `telemetry_event`          | Sent when                                                       | Tags                                                      |
| -------------------------- | --------------------------------------------------------------- | --------------------------------------------------------- |
| `session_failure`          | restore, sign-in, or sign-out fails, or put.io ends the session | `phase`, `cause`, `http_status`, `keychain_status`, error |
| `offline_download_failure` | an offline download fails for a reason other than going offline | `cause` (the failure kind), error                         |
| `audio_playback_failure`   | audio cannot start, resolve, or keep playing                    | `phase` (`session`, `resolve`, `engine`), error           |
| `support_login`            | the support messenger rejects the login                         | error                                                     |

"error" is `error_domain` and `error_code`, from the underlying error when
there is one.

App hangs report after 2 seconds, and only when the main thread is fully
blocked. On iOS, MetricKit diagnostics report without the raw payload.
