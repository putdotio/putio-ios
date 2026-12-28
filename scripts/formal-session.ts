// Model-checks the session lifecycle in Tests/Formal/Session/PutioSession.tla
// with everystate, then reports drift between the model and the code it
// covers. See .agents/skills/verify-session-lifecycle/SKILL.md.
//
//   node scripts/formal-session.ts [--variant <name>]
//   node scripts/formal-session.ts --digest
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const modelDirectory = join(root, "Tests/Formal/Session");
const skill = join(root, ".agents/skills/verify-session-lifecycle/SKILL.md");
const workDirectory = join(root, "build/formal");

const checker = join(root, "node_modules/.bin/everystate");

const bounds = { MaxGen: 10, MaxGrants: 3 };
const properties = [
  "RemovalOwnsGrant",
  "NoOrphanGrant",
  "SignedInIsSaved",
  "PendingSignOutNeverSignedIn",
  "SessionCheckKeepsCredential",
  "UnconfirmedAccountIsItsCredentials",
] as const;
const controls = {
  purgeBeforeIntent: "RemovalOwnsGrant",
  restoreSkipsRemoval: "RemovalOwnsGrant",
  noBootstrapGenerationGuard: "SignedInIsSaved",
  restoreIgnoresSignOutIntent: "PendingSignOutNeverSignedIn",
  restoreIgnoresKeychainIntent: "PendingSignOutNeverSignedIn",
  removeBeforeRevoking: "NoOrphanGrant",
  accountSnapshotOutlivesItsCredential: "UnconfirmedAccountIsItsCredentials",
  overlappingRevalidation: "SignedInIsSaved",
} satisfies Record<string, (typeof properties)[number]>;

// Model actions in the code's words, for counterexamples.
const steps: Readonly<Record<string, string>> = {
  RestoreStart: "restore() reads the keychain, or finishes a pending or marked sign-out",
  Revalidate: "revalidate() asks put.io about an unconfirmed session again",
  ValidateDone: "checkSavedSession() gets the validateToken answer",
  BootstrapDone: "bootstrap() gets the account answer",
  Discard: "discardUnrestoredCredential() (Sign in again)",
  BeginSignIn: "beginSignIn() opens the web sign-in",
  CancelOrFailSignIn: "cancelSignIn() or failSignIn() ends the web sign-in",
  FailBeforeSignIn: "failSignIn() after beginSignIn() threw",
  CompleteSignIn: "completeSignIn(callbackURL:) gets a grant and calls storeSignInToken()",
  DeviceStart: "signInWithDeviceCode() asks for a code",
  CodeDone: "runDeviceCodeSignIn() gets the activation code",
  RateWaitDone: "waitOutRateLimit() ends its wait and asks for a code again",
  ApprovalDone: "runDeviceCodeSignIn() gets the approval, keeps the code signing in, and calls storeSignInToken()",
  RevokeNewDone: "storeSignInToken() gets the best-effort logout answer",
  RemoveStart: "signOutRemovingDownloads() records the owner before any deletion",
  ResumeRemoval: "restore() reads the interrupted removal",
  RemovalFailed: "removal fails and retains the marked credential",
  RemovalDone: "removal completes before revocation",
  SignOutStart: "signOut() saves its intent, marks the credential, and calls logout",
  LogoutDone: "finishSignOut() gets the logout answer and clears the keychain",
  ServerRevokes: "the user revokes a grant on put.io",
  AuthenticatedRequestRejected: "a request is rejected and expireSession() runs",
  AccountDestroyed: "the user destroys the account on put.io",
  Relaunch: "the app quits and relaunches",
  Reinstall: "the app is deleted and reinstalled: defaults wiped, keychain kept",
};

const { values } = parseArgs({
  options: {
    variant: { type: "string", default: "shipped" },
    digest: { type: "boolean", default: false },
  },
});
const variant = values.variant ?? "shipped";
if (variant !== "shipped" && !Object.hasOwn(controls, variant)) {
  throw new Error(`--variant must be one of: shipped, ${Object.keys(controls).join(", ")}`);
}

type Outcome = { violation?: string; report: string };

const check = async (variant: string, property: string): Promise<Outcome> => {
  const name = `${property}-${variant}`;
  const config = join(workDirectory, `${name}.cfg`);
  await writeFile(
    config,
    [
      "CONSTANTS",
      ...Object.entries(bounds).map(([name, value]) => `  ${name} = ${value}`),
      `  Variant = "${variant}"`,
      "SPECIFICATION Spec",
      "INVARIANTS TypeOK " + property,
      "",
    ].join("\n"),
  );
  const run = spawnSync(checker,
    ["-json", "-workers", "1", "-deadlock", "-coverage", "60", "-config", config, "PutioSession.tla"],
    { cwd: modelDirectory, encoding: "utf8", env: { ...process.env, EVERYSTATE_BINARY: undefined } },
  );
  if (run.error) throw run.error;
  if (run.status !== 0 && run.status !== 12) {
    throw new Error(`everystate stopped checking ${property} (${run.signal ?? run.status}):\n${run.stderr}${run.stdout}`);
  }
  const result = JSON.parse(run.stdout);
  if (run.status === 0) {
    assert.equal(result.status, "ok");
    assert.equal(result.queue, 0);
    assert(Number.isSafeInteger(result.distinct) && result.distinct > 0);
    const missing = new Set(Object.keys(steps));
    for (const { label, generated } of result.coverage) {
      const action = /^<(\w+) line /.exec(label)?.[1];
      if (action && Number.isSafeInteger(generated) && generated > 0) missing.delete(action);
    }
    if (missing.size) throw new Error(`${property}: missing action coverage: ${[...missing].join(", ")}`);
    return { report: `${property}: holds (${result.distinct} distinct states)` };
  }
  // TypeOK runs alongside each property and can fail first in a broken variant.
  assert(result.name === property || result.name === "TypeOK");
  const violation = result.name === property ? property : `TypeOK (checking ${property})`;
  // Every control breaks a transition. A broken initial state cannot prove it fired.
  if (result.status === "invariant-init") {
    assert(Array.isArray(result.trace) && result.trace.length === 1);
    throw new Error(`${variant}: ${violation}: VIOLATED in initial state: ${JSON.stringify(result.trace[0].state)}`);
  }
  assert.equal(result.status, "invariant");
  assert(Array.isArray(result.trace) && result.trace.length > 1);
  return { violation: result.name, report: `${violation}: VIOLATED\n${counterexample(result.trace)}` };
};

const counterexample = (trace: Array<{ action: string | null; state: Record<string, string> }>): string => {
  const lines: string[] = [];
  for (let i = 1; i < trace.length; i++) {
    const { action, state } = trace[i];
    assert(action && Object.hasOwn(steps, action), `Unknown trace action: ${action}`);
    const previous = trace[i - 1].state;
    const changed = Object.entries(state).filter(([key, value]) => previous[key] !== value && key !== "launched");
    lines.push(`  ${i}. ${steps[action]}: ${changed.map(([k, v]) => `${k}=${v}`).join(", ")}`);
  }
  return lines.join("\n");
};

// The model describes the covered code whose contents hash to the skill's
// sync digest. A digest, unlike a commit, survives rebases and squash merges.
const drift = async (): Promise<string | undefined> => {
  const text = await readFile(skill, "utf8");
  const sync = /^Sync digest: `([0-9a-f]{64})`/m.exec(text)?.[1];
  const coverage = text.split(/^## /m).find((section) => section.startsWith("Coverage"));
  const files = [...(coverage ?? "").matchAll(/^- `([^`]+)`/gm)].map((match) => match[1]);
  if (!sync || files.length === 0) throw new Error(`${skill} lacks its sync digest or coverage list`);
  const hash = createHash("sha256");
  for (const file of [...files].sort()) {
    hash.update(`${file}\0`).update(await readFile(join(root, file))).update("\0");
  }
  const current = hash.digest("hex");
  return current === sync ? undefined : current;
};

const outcomes: Outcome[] = [];
if (!values.digest) {
  await mkdir(workDirectory, { recursive: true });
  console.log(`everystate, variant ${variant}, bounds ${JSON.stringify(bounds)}`);
  if (variant === "shipped") {
    for (const [control, expected] of Object.entries(controls)) {
      const outcome = await check(control, expected);
      assert.equal(outcome.violation, expected, `${control} must break ${expected}: ${outcome.report}`);
      console.log(`${control}: caught ${expected}`);
    }
  }
  for (const property of properties) {
    const outcome = await check(variant, property);
    console.log(outcome.report);
    outcomes.push(outcome);
  }
}
const changed = await drift();
if (changed) {
  console.log(
    "Covered code changed since the model was last checked against it.\n" +
      `Check the model against the covered files, then set the skill's sync digest to ${changed}.`,
  );
}
if (values.digest && !changed) console.log("The covered files match the sync digest.");
if (changed || outcomes.some((outcome) => outcome.violation)) process.exitCode = 1;
