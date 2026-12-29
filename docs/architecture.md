# Architecture

Native SwiftUI clients for put.io across iOS, tvOS, and watchOS (`Apps/`), built on a shared Swift package (`Packages/PutioCore`).

## Modules and boundaries

```mermaid
flowchart TD
  iOS["Putio (Apps/iOS)"] --> Core["PutioCore (Apple targets)"]
  tvOS["PutioTV (Apps/tvOS)"] --> Core
  watchOS["PutioWatch (Apps/watchOS)"] --> Core
  Core --> Domain["PutioDomain (pure Swift, Linux-tested)"]
  Core --> SDK["PutioSDK (putio-sdk-swift)"]
  Domain --> SDK

  Sources["Apps/Shared/Sources folder"] -.-> iOS
  Sources -.-> tvOS
  Sources -.-> watchOS
  Telemetry["Apps/Shared/Telemetry folder"] -.-> iOS
  Telemetry -.-> tvOS

  iOS --> Sentry["SentrySDK (SentryTelemetry.swift only)"]
  tvOS --> Sentry
  iOS --> Intercom["Intercom (IntercomSupportClient.swift only)"]
  iOS --> Cast["GoogleCastSDK"]
  iOS --> Aether["AetherEngine"]
  tvOS --> Aether
```

- `PutioDomain` stays free of Apple-only imports so Linux CI tests it directly.
- `Apps/Shared` is no module: each app target compiles its folders, shown dashed. Shared playback code imports `AetherEngine` only where it can, so the watch app builds without it.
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
  signedInUnconfirmed --> signedOut: server or decoding error (retry session check)
  signedInUnconfirmed --> signedOut: expireSession() (401 or invalid_grant/invalid_token)
  signedInUnconfirmed --> signingOut: signOut()

  signedIn --> signedOut: expireSession()
  signedIn --> signingOut: signOut()

  signingOut --> signedOut: revoke + keychain clear (pending intent retries on next launch)
```

- `PutioRuntime` checks `authenticationGeneration` across every suspension so a late response cannot mutate a newer session.
- tvOS saves the approved grant in Keychain before validation so an interrupted sign-in can resume without another code. It validates the token and loads the account before showing signed-in content. A rejected grant expires the session; a failed check offers retry.
- iOS keeps downloads available when a network failure interrupts restore and a saved account exists. Authenticated requests wait for revalidation. Server and decoding errors show recovery instead.
- Leaving a signed-in session disconnects Chromecast on iOS and clears the cached `UserDefaults` account snapshot.

## Deep-link routing (iOS)

[DeepLinks.swift](../Apps/iOS/Sources/App/DeepLinks.swift) handles navigation. The [development app](../Project.swift) registers `putio-dev`; [TestFlight and App Store builds](../scripts/beta.ts) register `putio`. VLC returns to the originating app through `$(PRODUCT_BUNDLE_IDENTIFIER).vlc:///files/<id>`. Keep the `putio://auth` web sign-in callback separate from navigation.

Only the `Putio` target declares `applinks:put.io` and `applinks:*.put.io` in [Project.swift](../Project.swift).

```mermaid
flowchart LR
  URL["Incoming URL (app scheme, VLC return or HTTPS)"] --> Auth{"putio://auth?"}
  Auth -->|yes| WebAuth["ASWebAuthenticationSession"]
  Auth -->|no| Parse["PutioDeepLink.parse"]
  Parse --> Gate{"PutioSessionState"}
  Gate -->|unknown / authenticating / signedOut| Queue["Hold typed route in memory"]
  Gate -->|signingOut| Drop["Ignore"]
  Gate -->|signedIn / signedInUnconfirmed| Resolve["PutioDeepLinkModel.resolve / resolveFile"]
  Resolve --> Dest["PutioDeepLinkDestination (files, downloads, history, account, linkDevice)"]
  Resolve --> Fail["PutioDeepLinkFailure"]
```
