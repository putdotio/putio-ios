---
name: verify-session-lifecycle
description: Model-check put.io sign-in, restore, sign-out, and expiry in PutioSessionStore with TLA+. Use when a change touches PutioSessionStore, the session-generation checks, keychain token handling, revocation, or the screens that call sign-in, restore, or sign-out.
---

# Verify the session lifecycle

[PutioSession.tla](../../../Tests/Formal/Session/PutioSession.tla) models
`PutioSessionStore` as the shipped iOS and tvOS screens drive it. Everystate checks
every order of user actions, server answers, put.io revocations, app
relaunches, and reinstalls within the bounds below.

## Properties

- **`RemovalOwnsGrant`:** pending removal keeps its marked credential outside
  the signed-in shell until local cleanup finishes. Check `purgeBeforeIntent`
  and `restoreSkipsRemoval` for counterexamples.
- **`NoOrphanGrant`:** every grant put.io still accepts stays in the app: in
  the keychain, in a pending request, or as the signed-in token. Harm: a live
  session the app can no longer revoke stays under "Where you're signed in".
- **`SignedInIsSaved`:** while signed in, the SDK token is the saved token.
  Harm: a relaunch restores a different session, or none.
  `overlappingRevalidation` lets a second check clear the SDK token while the first loads the account.
- **`PendingSignOutNeverSignedIn`:** while the sign-out intent is set, in
  defaults or on the saved credential, the account is never signed in. Harm: a
  sign-out that did not finish brings the account back on reopen or after a
  reinstall.
- **`SessionCheckKeepsCredential`:** session-check recovery keeps the saved
  credential. Harm: "Try again" has nothing to restore.
- **`UnconfirmedAccountIsItsCredentials`:** an unconfirmed shell shows the
  account saved under the credential it holds. Harm: a launch that cannot reach
  put.io opens another account's downloads.

`NoOrphanGrant` allows the drops that [session lifecycle](../../../docs/architecture.md#session-lifecycle)
makes on purpose: the user discards an unrestorable credential, a best-effort
revocation of an unsaved grant fails, or a new sign-in replaces the credential
an unfinished sign-out kept for revocation.

## Run

```bash
pnpm install --frozen-lockfile
mise run formal-session
```

The task runs each broken variant first. Everystate must exit 12 with the
[expected invariant](../../../scripts/formal-session.ts) and a trace.
The shipped model then runs once per property with `TypeOK`. Each run must
exit 0 with `status: ok` and an empty queue.
It exits nonzero on a violation, on drift, or when a model action has missing
or zero coverage. An action that never fires means the model
skips the code it names, so fix the action before you trust a pass.

Every property must hold. Report any other result.

For a negative control, run `mise run formal-session -- --variant purgeBeforeIntent`.
Expect a nonzero exit and a `RemovalOwnsGrant` counterexample. A checker error
does not count as a counterexample.

## Read a violation

The script prints the shortest counterexample, one line per step, in the
code's words. For each step, find the code it names:

- The code cannot take that step: the model is wrong. Fix the model action.
- The code can take that step: it is a bug. Report it with the steps. Do not
  change the property or the model to make it pass.

## When the code changes

The script fails when the covered files no longer hash to the sync digest
below, and prints the new digest.

1. Read the change's diff of each covered file, for example
   `git diff origin/main -- <files>`.
2. If the change alters a step, update the matching action in the model. Each
   action names its Swift function. A screen file matters only when it changes
   which session method it calls, or from which state.
3. Run `mise run formal-session`.
4. Show that a property still fails on a broken model, for example
   `-- --variant restoreIgnoresSignOutIntent`,
   `-- --variant restoreIgnoresKeychainIntent`,
   `-- --variant removeBeforeRevoking`, or
   `-- --variant accountSnapshotOutlivesItsCredential`.
5. Set the sync digest below to the one the script printed.

## Scope

- Bounds: 10 generation changes, 3 grants.
- One atomic step per main-actor segment between `await`s.
- Callers act as the shipped screens do: `cancelSignIn()` only during web
  sign-in, `failSignIn(_:)` during web sign-in or after `beginSignIn()` throws, `restore()` only at launch, from "Try again", and from
  `retryUnreadableRestore()` in `restoreStorage`,
  `revalidate()` only from an unconfirmed shell,
  `signOut()` only from Account.
- put.io accepts exactly the grants it issued and has not revoked. A grant
  issued to an abandoned web or device-code sign-in is out of scope.
- Not covered: account refresh ordering, preference staleness, Chromecast
  cleanup, and token handling inside `PutioSDK`.

## Coverage

Sync digest: `38a13770f54b195e9c25440057a09136760591a44be43dbd03e23cd37e6a958c`

- `Packages/PutioCore/Sources/PutioDomain/Session/PutioSessionStore.swift` (all session transitions)
- `Packages/PutioCore/Sources/PutioDomain/Session/PutioSignOutIntentStore.swift` (persisted sign-out intent)
- `Packages/PutioCore/Sources/PutioDomain/Session/PutioTokenStore.swift` (token store contract)
- `Packages/PutioCore/Sources/PutioDomain/Session/PutioAccountSnapshotStore.swift` (saved account)
- `Packages/PutioCore/Sources/PutioCore/Session/PutioKeychainTokenStore.swift` (sign-out mark on the saved credential)
- `Packages/PutioCore/Sources/PutioDomain/Runtime/PutioRuntime.swift` (`performAuthenticatedOperation`)
- `Apps/iOS/Sources/Session/WelcomeScreen.swift` (web sign-in, restore retry, discard)
- `Apps/iOS/Sources/App/SessionRootView.swift` (launch restore, revalidation)
- `Apps/iOS/Sources/Account/AccountView.swift` (sign-out)
- `Apps/tvOS/Sources/Session/TVSignIn.swift` (device-code sign-in, restore retry, discard)
- `Apps/tvOS/Sources/App/TVSessionRootView.swift` (launch restore)
- `Apps/tvOS/Sources/Account/TVAccount.swift` (sign-out)
