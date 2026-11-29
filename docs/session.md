# Session lifecycle

[PutioSessionStore](../Packages/PutioCore/Sources/PutioDomain/Session/PutioSessionStore.swift)
owns authentication state and saved credentials. The shared
[PutioRuntime](../Packages/PutioCore/Sources/PutioDomain/Runtime/PutioRuntime.swift)
checks the session generation around authenticated operations so a late response
cannot change a newer session. Keep that check after every suspension before
applying a session-sensitive result.

On iOS, leaving the signed-in session stops Chromecast playback and disconnects
the receiver. This includes sign-out attempts that fail and session expiry,
which is also how an account destroyed on put.io ends. The session root owns
this cleanup so it still runs when
the signed-in shell disappears. A new sign-in gets fresh Cast preferences.

## Saved credential failures

Restore recovery names its cause: `secureStorage` when the keychain cannot read
or remove the credential, `sessionCheck` when put.io cannot confirm the session
for a reason other than rejecting it. A rejection still ends in the expired
state. put.io rejects the token with a 401, or a 403 whose error type is
`invalid_grant` or `invalid_token`; any other 403 keeps the session.

If the keychain cannot be read at launch, restore fails with a retry and keeps
the saved token; both web and device-code sign-in are blocked until restore
succeeds or rejects the credential. A network failure during restore keeps the
token the same way; with a saved account it opens an
[unconfirmed session](#unconfirmed-sessions) instead of recovery. The recovery
screens' retry re-runs restore with the saved
token and never starts a browser sign-in. After a keychain failure, the shells
also run `retryUnreadableRestore()` when the scene activates and when protected
data becomes available, so an unlock restores without a tap. Only the user can abandon the saved
credential: the secondary action calls `discardUnrestoredCredential()`, which
removes it from the keychain; iOS then opens sign-in. The abandoned grant is
not revoked; it stays listed under "Logged-in apps" until revoked
there. If removal fails, restore recovery stays with the `secureStorage` cause.

If a new sign-in saves its token but the account then fails to load for a
non-authentication reason, the store enters the same recovery with the
`sessionCheck` cause. A fresh sign-in would overwrite a grant that put.io still
accepts.

If a new sign-in cannot save its token, the store revokes the new grant on a best-effort basis
and fails sign-in. Expiry removes the saved token on a best-effort basis. A copy
left behind fails validation on the next restore, which removes it again.

## Unconfirmed sessions

iOS saves the account snapshot in `UserDefaults` each time put.io confirms it.
When restore cannot reach put.io and that snapshot exists, the store enters
`signedInUnconfirmed` with the saved token, so the shell opens and finished
downloads play. Without a snapshot, as after a reinstall or on tvOS, restore
recovery applies.

- Read the account for the shell through `PutioSessionState.account`, which
  covers both signed-in states.
- `revalidate()` runs the session check again without advancing the session
  generation; a rejection expires the session. The iOS root calls it when the
  network returns, and account refresh calls it when the scene activates.
- Send requests through `performAuthenticatedOperation`, which revalidates
  first and drops the request if the session generation changed meanwhile.
  While put.io stays unreachable the request fails without being sent, as
  offline for folder loads and as transient otherwise: the download token and
  the support identity are empty until put.io confirms the session.
- Hold background work that would fail that way until
  `PutioSessionState.isConfirmed`, then start it: the offline queue keeps
  downloads queued, and the shell loads the app config again.
- Sign-out, expiry, discarding the credential, a new sign-in, and a restore
  that finds no saved token remove the snapshot, so it never outlives its
  credential.

## Sign-out recovery

Sign-out saves its intent in `UserDefaults` and marks the saved credential in
the keychain, then revokes the server session and removes the credential. The
mark survives a reinstall that wipes `UserDefaults`, so restore treats a marked
credential as a pending sign-out. If the mark cannot be written, a reinstall
can still restore that credential. A failed revocation keeps the credential so
a later launch can still revoke it. The intent clears only when both steps
succeed; put.io rejecting the token counts as revoked.

The user lands on the welcome either way, with no failure screen. While the
intent is set, launch skips restore and retries the cleanup instead, so a
sign-out that did not finish never restores the account. An unreadable
credential stays until a later launch can read it.

Sign-in from the welcome stays available. Saving its token replaces the
credential and clears the intent; the replaced grant is not revoked and stays
listed under "Logged-in apps". The
[session tests](../Packages/PutioCore/Tests/PutioDomainTests/Session/PutioSessionStoreTests.swift)
cover each failure.
