---------------------------- MODULE PutioSession ----------------------------
(***************************************************************************)
(* PutioSessionStore (Packages/PutioCore/Sources/PutioDomain/Session/      *)
(* PutioSessionStore.swift) as the shipped iOS and tvOS screens drive it.  *)
(*                                                                         *)
(* The store runs on the main actor, so the code between two `await`s is   *)
(* one atomic step here. Each `await` is a pending record in `flows`; the  *)
(* server answers flows in any order, and the app may relaunch at any      *)
(* time. Grants are put.io OAuth grants; `live` holds the ones put.io      *)
(* still accepts.                                                          *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets

CONSTANTS
  MaxGen,     \* bound on authenticationGeneration
  MaxGrants,  \* bound on grants put.io issues
  Variant     \* "shipped", or a scratch break used as a negative control

None == 0
Grants == 1..MaxGrants
\* .signedOut(.restoreFailed(cause, message:)), one state per cause.
RestoreFailed == {"restoreStorage", "restoreCheck"}
\* .signedIn and .signedInUnconfirmed: the signed-in shell is on screen.
InShell == {"signedIn", "signedInUnconfirmed"}

VARIABLES
  removal,
  state,          \* PutioSessionState; only signed-out reasons that change behavior are kept apart
  gen,            \* authenticationGeneration
  keychain,       \* PutioTokenStore contents
  sdkTok,         \* sdk.config.token
  intent,         \* PutioSignOutIntentStore: a sign-out has not finished its cleanup
  mark,           \* PutioTokenStore.markSignOutPending(): the same intent on the saved credential
  snapshot,       \* PutioAccountSnapshotStore: the grant whose account is saved in defaults
  oauthGen,       \* pendingOAuthGeneration
  device,         \* deviceCodeSignIn
  live,           \* grants put.io accepts
  issued,         \* grants put.io has issued
  excused,        \* grants the app drops by documented design (see NoOrphanGrant)
  flows,          \* one record per suspended `await`
  launched        \* the launch restore() has run in this process

vars == <<removal, state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen, device,
          live, issued, excused, flows, launched>>

Flow(k, g, t) == [k |-> k, g |-> g, t |-> t]

Init ==
  /\ removal = None
  /\ state = "unknown"
  /\ gen = 0
  /\ keychain = None
  /\ sdkTok = None
  /\ intent = FALSE
  /\ mark = FALSE
  /\ snapshot = None
  /\ oauthGen = None
  /\ device = "none"
  /\ live = {}
  /\ issued = {}
  /\ excused = {}
  /\ flows = {}
  /\ launched = FALSE

NewGrant == CHOOSE t \in Grants \ issued : \A u \in Grants \ issued : t <= u
CanIssue == issued # Grants
CanAdvance == gen < MaxGen

\* abandonPendingSignIn() followed by advanceAuthenticationGeneration(),
\* leaving device-code sign-in in `next`.
AdvanceWithDevice(next) ==
  /\ CanAdvance
  /\ gen' = gen + 1
  /\ oauthGen' = None
  /\ device' = next

AbandonAndAdvance == AdvanceWithDevice("none")

\* expireSession().
\* `try? tokenStore.clear()` may fail and leave the saved token behind. The
\* saved account goes either way.
EndSession ==
  /\ AbandonAndAdvance
  /\ sdkTok' = None
  /\ \/ keychain' = None /\ mark' = FALSE
     \/ UNCHANGED <<keychain, mark>>
  /\ snapshot' = None
  /\ state' = "signedOut"

\* storeSignInToken(token, generation), entered with the flow set `rest`.
\* A saved token replaces the credential an unfinished sign-out kept for
\* revocation, and ends that sign-out's cleanup.
StoreToken(t, g, rest, nextCheck) ==
  /\ sdkTok' = t
  /\ snapshot' = IF Variant = "accountSnapshotOutlivesItsCredential" THEN snapshot ELSE None
  /\ \/ /\ removal = None
        /\ keychain' = t
        /\ intent' = FALSE
        /\ mark' = FALSE
        /\ flows' = rest \cup {Flow(nextCheck, g, t)}
        /\ excused' = excused \cup (IF intent \/ mark THEN {keychain} \ {None, t} ELSE {})
     \/ /\ UNCHANGED <<keychain, intent, mark>>
        \* Best effort: `_ = try? await sdk.logout()`.
        /\ flows' = rest \cup {Flow("revokeNew", g, t)}
        /\ excused' = excused \cup {t}

-----------------------------------------------------------------------------
(* endOrHold(after:): only network failures allow cached offline access.   *)
(* Server and decoding failures always offer retry with the saved token.  *)
HoldUnconfirmed ==
  \/ /\ snapshot # None
     /\ state' = "signedInUnconfirmed"
     /\ UNCHANGED sdkTok
  \/ /\ state' = "restoreCheck"
     /\ sdkTok' = None

(* restore(): at launch (state .unknown), from the restore-failed screen's *)
(* "Try again", and from retryUnreadableRestore() after a keychain failure *)
(* on scene activation or protected data. The state does not change while  *)
(* it validates. A call while one runs waits for it (`restoration`).       *)
(* checkSavedSession(token:generation:) takes the validateToken answer,    *)
(* for restore() and for revalidate().                                     *)
(* With the sign-out intent set, or the saved credential marked, it runs   *)
(* finishSignOut(token:generation:) on the saved credential instead.       *)
RestoreStart ==
  /\ UNCHANGED removal
  /\ removal = None \/ Variant = "restoreSkipsRemoval"
  /\ \/ state = "unknown" /\ ~launched
     \/ state \in RestoreFailed
  /\ ~\E f \in flows : f.g = gen /\ f.k \in {"validate", "bootstrap", "logout"}
  /\ launched' = TRUE
  /\ AbandonAndAdvance
  /\ IF intent /\ Variant # "restoreIgnoresSignOutIntent"
     THEN \/ /\ sdkTok' = None                 \* tokenStore.read() throws
             /\ state' = "signedOut"
             /\ mark' \in IF keychain # None THEN {TRUE, mark} ELSE {mark}
             /\ UNCHANGED <<keychain, intent, flows, snapshot>>
          \/ /\ keychain # None                \* revoke the saved credential
             /\ sdkTok' = keychain
             /\ mark' \in {TRUE, mark}          \* `try? tokenStore.markSignOutPending()`
             /\ flows' = flows \cup {Flow("logout", gen + 1, keychain)}
             /\ UNCHANGED <<state, keychain, intent, snapshot>>
          \/ /\ keychain = None                \* nothing to revoke: tokenStore.clear()
             /\ sdkTok' = None
             /\ state' = "signedOut"
             /\ intent' \in {FALSE, TRUE}
             /\ UNCHANGED <<keychain, mark, flows, snapshot>>
     ELSE \/ /\ sdkTok' = None                   \* tokenStore.read() throws
             /\ state' = "restoreStorage"
             /\ UNCHANGED <<keychain, intent, mark, flows, snapshot>>
          \/ /\ keychain = None                   \* no saved token: the saved account goes
             /\ sdkTok' = None
             /\ snapshot' = None
             /\ state' = "signedOut"
             /\ UNCHANGED <<keychain, intent, mark, flows>>
          \/ /\ keychain # None                   \* marked: finishSignOut on the saved credential
             /\ mark /\ Variant # "restoreIgnoresKeychainIntent"
             /\ intent' = TRUE
             /\ sdkTok' = keychain
             /\ flows' = flows \cup {Flow("logout", gen + 1, keychain)}
             /\ UNCHANGED <<state, keychain, mark, snapshot>>
          \/ /\ keychain # None
             /\ ~mark \/ Variant = "restoreIgnoresKeychainIntent"
             /\ sdkTok' = keychain
             /\ flows' = flows \cup {Flow("validate", gen + 1, keychain)}
             /\ UNCHANGED <<state, keychain, intent, mark, snapshot>>
  /\ UNCHANGED <<live, issued, excused>>

ValidateAnswer(f) ==
  /\ f.k = "validate"
  /\ LET rest == flows \ {f} IN
     IF f.g # gen
     THEN /\ flows' = rest
          /\ UNCHANGED <<state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen, device,
                         live, issued, excused, launched>>
     ELSE \/ /\ f.t \in live                     \* valid: bootstrap
             /\ flows' = rest \cup {Flow("bootstrap", f.g, f.t)}
             /\ UNCHANGED <<state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen, device,
                            live, issued, excused, launched>>
          \/ /\ f.t \notin live                  \* invalid or rejected: expireSession()
             /\ EndSession
             /\ flows' = rest
             /\ UNCHANGED <<intent, live, issued, excused, launched>>
          \/ /\ flows' = rest                    \* transient failure keeps the token
             /\ HoldUnconfirmed
             /\ device' = "none"
             /\ UNCHANGED <<gen, keychain, intent, mark, snapshot, oauthGen,
                            live, issued, excused, launched>>

(* bootstrap(failure:generation:) *)
BootstrapAnswer(f) ==
  /\ f.k = "bootstrap"
  /\ LET rest == flows \ {f} IN
     \/ /\ f.t \in live                          \* account loaded: apply(account)
        /\ flows' = rest
        /\ IF f.g = gen \/ Variant = "noBootstrapGenerationGuard"
           THEN state' = "signedIn" /\ snapshot' = f.t   \* confirm(_:) saves the account
           ELSE UNCHANGED <<state, snapshot>>
        /\ device' = IF f.g = gen THEN "none" ELSE device
        /\ UNCHANGED <<gen, keychain, sdkTok, intent, mark, oauthGen,
                       live, issued, excused, launched>>
     \/ /\ f.t \notin live                       \* rejected: expireSession()
        /\ flows' = rest
        /\ IF f.g = gen
           THEN /\ EndSession
                /\ UNCHANGED intent
           ELSE UNCHANGED <<state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen, device>>
        /\ UNCHANGED <<live, issued, excused, launched>>
     \/ /\ flows' = rest                         \* transient failure keeps the saved token
        /\ IF f.g = gen
           THEN HoldUnconfirmed
           ELSE UNCHANGED <<sdkTok, state>>
        /\ device' = IF f.g = gen THEN "none" ELSE device
        /\ UNCHANGED <<gen, keychain, intent, mark, snapshot, oauthGen,
                       live, issued, excused, launched>>

(* revalidate(): the scene activates, the network returns, or a request    *)
(* starts while the shell is unconfirmed. The generation stays, so         *)
(* overlapping calls are one flow.                                         *)
Revalidate ==
  /\ UNCHANGED removal
  /\ state = "signedInUnconfirmed"
  /\ \/ Variant = "overlappingRevalidation"
     \/ ~\E f \in flows : f.g = gen /\ f.k \in {"validate", "bootstrap"}
  /\ flows' = flows \cup {Flow("validate", gen, sdkTok)}
  /\ UNCHANGED <<state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen, device,
                 live, issued, excused, launched>>

(* discardUnrestoredCredential(): "Sign in again" on the restore-failed    *)
(* screen. The abandoned grant is not revoked (docs/session.md).           *)
Discard ==
  /\ UNCHANGED removal
  /\ state \in RestoreFailed
  /\ AbandonAndAdvance
  /\ sdkTok' = None
  /\ \/ /\ removal = None
        /\ keychain' = None
        /\ mark' = FALSE
        /\ snapshot' = None
        /\ excused' = excused \cup ({keychain} \ {None})
        /\ state' = "signedOut"
     \/ /\ UNCHANGED <<keychain, mark, snapshot, excused>>   \* tokenStore.clear() throws
        /\ state' = "restoreStorage"
  /\ UNCHANGED <<intent, live, issued, flows, launched>>

-----------------------------------------------------------------------------
(* Web sign-in on iOS: beginSignIn(), then ASWebAuthenticationSession,     *)
(* then completeSignIn(callbackURL:), cancelSignIn() or failSignIn(_:).    *)
BeginSignIn ==
  /\ UNCHANGED removal
  /\ state \in {"signedOut", "authFailed"}
  /\ CanAdvance
  /\ gen' = gen + 1
  /\ oauthGen' = gen + 1
  /\ state' = "authenticating"
  /\ UNCHANGED <<keychain, sdkTok, intent, mark, snapshot, device,
                 live, issued, excused, flows, launched>>

WebSignInPending == state = "authenticating" /\ oauthGen = gen /\ oauthGen # None

CancelOrFailSignIn ==
  /\ UNCHANGED removal
  /\ WebSignInPending
  /\ AbandonAndAdvance
  /\ \/ /\ state' = "signedOut"               \* cancelSignIn()
        /\ UNCHANGED sdkTok
     \/ /\ state' = "authFailed"              \* failSignIn(_:)
        /\ sdkTok' = None
  /\ UNCHANGED <<keychain, intent, mark, snapshot, live, issued, excused, flows, launched>>

\* failSignIn(_:) after beginSignIn() threw before the web sign-in opened.
FailBeforeSignIn ==
  /\ UNCHANGED removal
  /\ state \in {"signedOut", "authFailed"}
  /\ AbandonAndAdvance
  /\ sdkTok' = None
  /\ state' = "authFailed"
  /\ UNCHANGED <<keychain, intent, mark, snapshot, live, issued, excused, flows, launched>>

CompleteSignIn ==
  /\ UNCHANGED removal
  /\ WebSignInPending
  /\ oauthGen' = None
  /\ \/ /\ sdkTok' = None                     \* callback rejected
        /\ state' = "authFailed"
        /\ UNCHANGED <<keychain, intent, mark, snapshot, live, issued, excused, flows>>
     \/ /\ CanIssue                           \* put.io granted a token
        /\ LET t == NewGrant IN
           /\ issued' = issued \cup {t}
           /\ live' = live \cup {t}
           /\ StoreToken(t, gen, flows, "bootstrap")
           /\ UNCHANGED state
  /\ UNCHANGED <<gen, device, launched>>

-----------------------------------------------------------------------------
(* Device-code sign-in on tvOS: signInWithDeviceCode() and                 *)
(* runDeviceCodeSignIn(generation:).                                       *)
DeviceStart ==
  /\ UNCHANGED removal
  /\ \/ state \in {"signedOut", "authFailed"}
     \/ state = "authenticating" /\ device \in {"awaiting", "expired"}
  /\ AdvanceWithDevice("fetching")
  /\ state' = "authenticating"
  /\ flows' = flows \cup {Flow("code", gen + 1, None)}
  /\ UNCHANGED <<keychain, sdkTok, intent, mark, snapshot, live, issued, excused, launched>>

CodeAnswer(f) ==
  /\ f.k = "code"
  /\ LET rest == flows \ {f} IN
     IF f.g # gen
     THEN /\ flows' = rest
          /\ UNCHANGED <<state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen, device,
                         live, issued, excused, launched>>
     ELSE \/ /\ device' = "awaiting"
             /\ flows' = rest \cup {Flow("approval", f.g, None)}
             /\ UNCHANGED <<state, sdkTok>>
          \/ /\ device' = "rateLimited"
             /\ flows' = rest \cup {Flow("rateWait", f.g, None)}
             /\ UNCHANGED <<state, sdkTok>>
          \/ /\ device' = "none"
             /\ flows' = rest
             /\ sdkTok' = None
             /\ state' = "authFailed"
  /\ UNCHANGED <<gen, keychain, intent, mark, snapshot, oauthGen, live, issued, excused, launched>>

\* waitOutRateLimit(_:generation:): put.io answered 429 or the request
\* budget is spent; the code is asked for again once the wait ends.
RateWaitAnswer(f) ==
  /\ f.k = "rateWait"
  /\ LET rest == flows \ {f} IN
     IF f.g # gen
     THEN /\ flows' = rest
          /\ UNCHANGED device
     ELSE /\ device' = "fetching"
          /\ flows' = rest \cup {Flow("code", f.g, None)}
  /\ UNCHANGED <<state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen,
                 live, issued, excused, launched>>

\* A cancelled flow gets no grant here: put.io issuing a token to an
\* abandoned device code is out of scope.
ApprovalAnswer(f) ==
  /\ f.k = "approval"
  /\ LET rest == flows \ {f} IN
     IF f.g # gen
     THEN /\ flows' = rest
          /\ UNCHANGED <<state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen, device,
                         live, issued, excused, launched>>
     ELSE \/ /\ device' = "expired"
             /\ flows' = rest
             /\ UNCHANGED <<state, keychain, intent, mark, snapshot, sdkTok, live, issued, excused>>
          \/ /\ device' = "none"
             /\ flows' = rest
             /\ sdkTok' = None
             /\ state' = "authFailed"
             /\ UNCHANGED <<keychain, intent, mark, snapshot, live, issued, excused>>
          \/ /\ CanIssue
             /\ device' = "signingIn"
             /\ LET t == NewGrant IN
                /\ issued' = issued \cup {t}
                /\ live' = live \cup {t}
                /\ StoreToken(t, f.g, rest, "validate")
             /\ UNCHANGED state
  /\ UNCHANGED <<gen, oauthGen, launched>>

RevokeNewAnswer(f) ==
  /\ f.k = "revokeNew"
  /\ flows' = flows \ {f}
  /\ live' \in {live \ {f.t}, live}           \* logout succeeds or fails
  /\ sdkTok' = IF sdkTok = f.t THEN None ELSE sdkTok
  /\ state' = IF f.g = gen THEN "authFailed" ELSE state
  /\ device' = IF f.g = gen THEN "none" ELSE device
  /\ UNCHANGED <<gen, keychain, intent, mark, snapshot, oauthGen, issued, excused, launched>>

-----------------------------------------------------------------------------
(* signOut(): from Account in the shell. The intent persists before        *)
(* cleanup starts, in defaults and best effort on the saved credential;    *)
(* finishSignOut(token:generation:) revokes, then removes the credential,  *)
(* and both answers land on the welcome.                                   *)
SignOutStart ==
  /\ UNCHANGED removal
  /\ state \in InShell
  /\ sdkTok # None                               \* SignedInIsSaved
  /\ AbandonAndAdvance
  /\ intent' = TRUE
  /\ snapshot' = IF Variant = "accountSnapshotOutlivesItsCredential" THEN snapshot ELSE None
  /\ state' = "signingOut"
  /\ IF Variant = "removeBeforeRevoking"
     THEN keychain' = None /\ mark' = FALSE
     ELSE keychain' = keychain /\ mark' \in {TRUE, mark}
  /\ flows' = flows \cup {Flow("logout", gen + 1, sdkTok)}
  /\ UNCHANGED <<sdkTok, live, issued, excused, launched>>

LogoutAnswer(f) ==
  /\ f.k = "logout"
  /\ flows' = flows \ {f}
  /\ \E revoked \in BOOLEAN :
       \* put.io revokes a live grant, rejects a dead one, or fails transiently.
       /\ live' = IF revoked THEN live \ {f.t} ELSE live
       /\ IF f.g # gen
          THEN UNCHANGED <<state, sdkTok, keychain, intent, mark>>
          ELSE /\ sdkTok' = None
               /\ state' = "signedOut"
               /\ IF revoked
                  THEN \/ /\ keychain' = None
                          /\ mark' = FALSE
                          /\ intent' = FALSE
                       \/ UNCHANGED <<keychain, intent, mark>>   \* tokenStore.clear() throws
                  ELSE UNCHANGED <<keychain, intent, mark>>
  /\ UNCHANGED <<gen, snapshot, oauthGen, device, issued, excused, launched>>

-----------------------------------------------------------------------------
(* The rest of the world.                                                  *)

\* The user revokes a grant on put.io, or changes their password.
ServerRevokes ==
  /\ UNCHANGED removal
  /\ \E t \in live : live' = live \ {t}
  /\ UNCHANGED <<state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen, device,
                 issued, excused, flows, launched>>

\* PutioRuntime.performAuthenticatedOperation or refreshAccount() sees the
\* credential rejected and calls expireSession(). An unconfirmed session
\* sends no request: PutioRuntime.requireConfirmedSession() revalidates first.
AuthenticatedRequestRejected ==
  /\ UNCHANGED removal
  /\ state = "signedIn"
  /\ sdkTok \notin live
  /\ EndSession
  /\ UNCHANGED <<intent, live, issued, excused, flows, launched>>

\* The user destroys the account on put.io: every grant dies.
AccountDestroyed ==
  /\ UNCHANGED removal
  /\ live # {}
  /\ live' = {}
  /\ UNCHANGED <<state, gen, keychain, sdkTok, intent, mark, snapshot, oauthGen, device,
                 issued, excused, flows, launched>>

\* The process ends. The keychain, the sign-out intent, and the saved
\* account persist.
Relaunch ==
  /\ UNCHANGED removal
  /\ state' = "unknown"
  /\ sdkTok' = None
  /\ oauthGen' = None
  /\ device' = "none"
  /\ flows' = {}
  /\ launched' = FALSE
  /\ UNCHANGED <<gen, keychain, intent, mark, snapshot, live, issued, excused>>

\* The app is deleted and installed again: UserDefaults, with the sign-out
\* intent and the saved account, is gone; the keychain item and its mark
\* survive.
Reinstall ==
  /\ UNCHANGED removal
  /\ state' = "unknown"
  /\ sdkTok' = None
  /\ oauthGen' = None
  /\ device' = "none"
  /\ flows' = {}
  /\ launched' = FALSE
  /\ intent' = FALSE
  /\ snapshot' = None
  /\ UNCHANGED <<gen, keychain, mark, live, issued, excused>>

\* One named step per kind of answer, so a counterexample names it.
ValidateDone ==
  /\ UNCHANGED removal
  /\ \E f \in flows : ValidateAnswer(f)
BootstrapDone ==
  /\ UNCHANGED removal
  /\ \E f \in flows : BootstrapAnswer(f)
CodeDone ==
  /\ UNCHANGED removal
  /\ \E f \in flows : CodeAnswer(f)
RateWaitDone ==
  /\ UNCHANGED removal
  /\ \E f \in flows : RateWaitAnswer(f)
ApprovalDone ==
  /\ UNCHANGED removal
  /\ \E f \in flows : ApprovalAnswer(f)
RevokeNewDone ==
  /\ UNCHANGED removal
  /\ \E f \in flows : RevokeNewAnswer(f)
LogoutDone ==
  /\ UNCHANGED removal
  /\ \E f \in flows : LogoutAnswer(f)

RemoveStart ==
  /\ state \in InShell
  /\ AbandonAndAdvance
  /\ removal' = sdkTok
  /\ mark' = (Variant # "purgeBeforeIntent")
  /\ intent' = FALSE
  /\ state' = "signingOut"
  /\ UNCHANGED <<snapshot, sdkTok, keychain, live, issued, excused, flows, launched>>

ResumeRemoval ==
  /\ removal # None
  /\ state \in {"unknown", "restoreStorage", "removalFailed"}
  /\ AbandonAndAdvance
  /\ launched' = TRUE
  /\ state' \in {"signingOut", "restoreStorage"}
  /\ UNCHANGED <<sdkTok, snapshot, keychain, mark, intent, live, issued, excused, flows, removal>>

RemovalFailed ==
  /\ removal # None
  /\ state = "signingOut"
  /\ state' = "removalFailed"
  /\ sdkTok' = None
  /\ intent' = FALSE
  /\ snapshot' = None
  /\ UNCHANGED <<gen, keychain, mark, oauthGen, device, live, issued, excused, flows, launched, removal>>

RemovalDone ==
  /\ removal # None
  /\ state = "signingOut"
  /\ removal' = None
  /\ intent' = FALSE
  /\ snapshot' = None
  /\ sdkTok' = keychain
  /\ flows' = flows \cup {Flow("logout", gen, keychain)}
  /\ UNCHANGED <<state, gen, keychain, mark, oauthGen, device, live, issued, excused, launched>>

Next ==
  \/ RemoveStart
  \/ ResumeRemoval
  \/ RemovalFailed
  \/ RemovalDone
  \/ RestoreStart
  \/ Revalidate
  \/ Discard
  \/ BeginSignIn
  \/ CancelOrFailSignIn
  \/ FailBeforeSignIn
  \/ CompleteSignIn
  \/ DeviceStart
  \/ SignOutStart
  \/ ServerRevokes
  \/ AuthenticatedRequestRejected
  \/ AccountDestroyed
  \/ Relaunch
  \/ Reinstall
  \/ ValidateDone
  \/ BootstrapDone
  \/ CodeDone
  \/ RateWaitDone
  \/ ApprovalDone
  \/ RevokeNewDone
  \/ LogoutDone

RemovalOwnsGrant ==
  removal # None =>
    /\ mark
    /\ keychain = removal
    /\ state \in {"unknown", "restoreStorage", "removalFailed", "signingOut"}
    /\ ~\E f \in flows : f.k = "logout" /\ f.t = removal

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
(* Properties                                                              *)

\* Where the app still holds a grant it can revoke or restore later.
Held ==
  ({keychain} \cup {f.t : f \in flows}
    \cup (IF state \in InShell THEN {sdkTok} ELSE {})) \ {None}

\* Every grant put.io still accepts stays in the app's hands until it is
\* revoked, except where docs/session.md drops it on purpose: the user
\* discards an unrestorable credential, a best-effort revocation of an
\* unsaved grant fails, or a new sign-in replaces the credential an
\* unfinished sign-out kept for revocation.
NoOrphanGrant == live \subseteq Held \cup excused

\* Signed in means the session's token is the saved one, so a relaunch
\* restores the same session.
SignedInIsSaved == state \in InShell => (sdkTok # None /\ keychain = sdkTok)

\* A sign-out that did not finish never brings the account back, even
\* after a reinstall wipes the intent in defaults.
PendingSignOutNeverSignedIn == (intent \/ mark) => state \notin InShell

\* Session-check recovery keeps the credential that "Try again" restores.
SessionCheckKeepsCredential == state = "restoreCheck" => keychain # None

\* The account an unconfirmed shell shows was saved under the credential it
\* holds, never under one a sign-out or a new sign-in replaced.
UnconfirmedAccountIsItsCredentials ==
  state = "signedInUnconfirmed" => (snapshot # None /\ snapshot = keychain)

TypeOK ==
  /\ removal \in Grants \cup {None}
  /\ state \in {"unknown", "signedOut", "removalFailed", "restoreStorage", "restoreCheck", "authFailed",
                "authenticating", "signedIn", "signedInUnconfirmed", "signingOut"}
  /\ gen \in 0..MaxGen
  /\ keychain \in Grants \cup {None}
  /\ sdkTok \in Grants \cup {None}
  /\ intent \in BOOLEAN
  /\ mark \in BOOLEAN
  /\ mark => keychain # None
  /\ snapshot \in Grants \cup {None}
  /\ device \in {"none", "fetching", "awaiting", "expired", "rateLimited", "signingIn"}
  /\ live \subseteq issued
=============================================================================
