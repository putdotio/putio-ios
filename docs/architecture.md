# Architecture

Native SwiftUI clients for put.io across iOS, tvOS, and watchOS (`Apps/`), built on a shared Swift package (`Packages/PutioCore`).

## Modules and boundaries

```mermaid
flowchart TD
  iOS["Putio (Apps/iOS)"] --> Shared["Apps/Shared (Telemetry, Harness)"]
  tvOS["PutioTV (Apps/tvOS)"] --> Shared
  watchOS["PutioWatch (Apps/watchOS)"] --> Core["PutioCore (Apple targets)"]

  iOS --> Core
  tvOS --> Core
  Shared --> Domain["PutioDomain (pure Swift, Linux-tested)"]
  Core --> Domain

  Domain --> SDK["PutioSDK (putio-sdk-swift)"]
  Shared --> Sentry["SentrySDK (SentryTelemetry.swift only)"]
  iOS --> Intercom["Intercom (IntercomSupportClient.swift only)"]
  iOS --> Cast["GoogleCastSDK"]
  iOS --> Aether["AetherEngine + AVPlayer"]
  tvOS --> Aether
```

- `PutioDomain` stays free of Apple-only imports so Linux CI tests it directly.
- [SentryTelemetry.swift](../Apps/Shared/Telemetry/SentryTelemetry.swift) is the sole `Sentry` importer and [IntercomSupportClient.swift](../Apps/iOS/Sources/Support/IntercomSupportClient.swift) is the sole `Intercom` importer (`scripts/test.sh` enforces both).
- Diagnostics gate through [PutioDiagnosticsConsent](../Packages/PutioCore/Sources/PutioDomain/Account/DiagnosticsConsent.swift) (`Caches/io.put.diagnostics` is deleted on opt-out), route via `relay.put.io`, and strip unlisted fields in `SentryTelemetry.allowlisted`.
- [SupportMessenger.swift](../Apps/iOS/Sources/Support/SupportMessenger.swift) serializes Intercom login and logout on session changes using `user_hash` for `platform=ios`, falling back to support email while unavailable.

## Session lifecycle

Owned by [PutioSessionStore](../Packages/PutioCore/Sources/PutioDomain/Session/PutioSessionStore.swift) and guarded by [PutioRuntime](../Packages/PutioCore/Sources/PutioDomain/Runtime/PutioRuntime.swift).

```mermaid
stateDiagram-v2
  [*] --> unknown
  unknown --> signedIn: restore() confirmed
  unknown --> signedInUnconfirmed: restore() offline with saved snapshot
  unknown --> signedOut: restore() empty, rejected, or restoreFailed(secureStorage | sessionCheck)

  signedOut --> unknown: retryUnreadableRestore()
  signedOut --> signedOut: discardUnrestoredCredential()
  signedOut --> authenticating: beginSignIn() / signInWithDeviceCode()

  authenticating --> signedIn: completeSignIn() / device code approved
  authenticating --> signedOut: cancelSignIn() / failSignIn() / restoreFailed(sessionCheck)

  signedInUnconfirmed --> signedIn: revalidate() confirmed
  signedInUnconfirmed --> signedOut: expireSession() (401 or invalid_grant/invalid_token)
  signedInUnconfirmed --> signingOut: signOut()

  signedIn --> signedOut: expireSession()
  signedIn --> signingOut: signOut()

  signingOut --> signedOut: revoke + keychain clear (pending intent retries on next launch)
```

- `PutioRuntime` checks `authenticationGeneration` across every suspension so a late response cannot mutate a newer session.
- Leaving a signed-in session disconnects Chromecast on iOS and clears the cached `UserDefaults` account snapshot.

## Deep-link routing (iOS)

Owned by [DeepLinks.swift](../Apps/iOS/Sources/App/DeepLinks.swift); only the `Putio` target registers the `putio` scheme and the `applinks` associated domains in [Project.swift](../Project.swift).

```mermaid
flowchart LR
  URL["Incoming URL (putio:// or https://*.put.io)"] --> Auth{"putio://auth?"}
  Auth -->|yes| WebAuth["ASWebAuthenticationSession"]
  Auth -->|no| Parse["PutioDeepLink.parse"]
  Parse --> Gate{"PutioSessionState"}
  Gate -->|unknown / authenticating / signedOut| Queue["Hold typed route in memory"]
  Gate -->|signingOut| Drop["Ignore"]
  Gate -->|signedIn / signedInUnconfirmed| Resolve["PutioDeepLinkModel.resolve / resolveFile"]
  Resolve --> Dest["PutioDeepLinkDestination (files, downloads, history, account, linkDevice)"]
  Resolve --> Fail["PutioDeepLinkFailure"]
```
