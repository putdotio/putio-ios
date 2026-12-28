// Model-checks the session lifecycle in Tests/Formal/Session/PutioSession.tla
// with a pinned TLC, then reports drift between the model and the code it
// covers. See .agents/skills/verify-session-lifecycle/SKILL.md.
//
//   node scripts/formal-session.ts [--variant <name>]
//   node scripts/formal-session.ts --digest
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const modelDirectory = join(root, "Tests/Formal/Session");
const skill = join(root, ".agents/skills/verify-session-lifecycle/SKILL.md");
const workDirectory = join(root, "build/formal");

const tlc = {
  version: "1.7.4",
  url: "https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar",
  sha256: "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88",
};
const jar = join(workDirectory, `tla2tools-${tlc.version}.jar`);

const bounds = { MaxGen: 10, MaxGrants: 3 };
const properties = [
  "RemovalOwnsGrant",
  "NoOrphanGrant",
  "SignedInIsSaved",
  "PendingSignOutNeverSignedIn",
  "SessionCheckKeepsCredential",
  "UnconfirmedAccountIsItsCredentials",
] as const;
const variants = [
  "shipped",
  "purgeBeforeIntent",
  "restoreSkipsRemoval",
  "noBootstrapGenerationGuard",
  "restoreIgnoresSignOutIntent",
  "restoreIgnoresKeychainIntent",
  "removeBeforeRevoking",
  "accountSnapshotOutlivesItsCredential",
  "overlappingRevalidation",
] as const;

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
if (!(variants as readonly string[]).includes(variant)) {
  throw new Error(`--variant must be one of: ${variants.join(", ")}`);
}

const digest = (bytes: Uint8Array): string => createHash("sha256").update(bytes).digest("hex");

const ensureJar = async (): Promise<void> => {
  try {
    if (digest(await readFile(jar)) === tlc.sha256) return;
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
  }
  const response = await fetch(tlc.url);
  if (!response.ok) throw new Error(`${tlc.url} returned ${response.status}`);
  const bytes = new Uint8Array(await response.arrayBuffer());
  if (digest(bytes) !== tlc.sha256) throw new Error(`tla2tools.jar ${tlc.version} failed its SHA-256 check`);
  await mkdir(workDirectory, { recursive: true });
  await writeFile(`${jar}.partial`, bytes);
  await rename(`${jar}.partial`, jar);
};

type Outcome = { property: string; passed: boolean; report: string };

const runTLC = async (property: string): Promise<Outcome> => {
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
  const states = join(workDirectory, "states", name);
  await rm(states, { recursive: true, force: true });
  const output = await new Promise<string>((done, fail) => {
    const child = spawn(
      "java",
      // One worker keeps breadth-first order, so a counterexample is a shortest one.
      ["-XX:+UseParallelGC", "-cp", jar, "tlc2.TLC", "-workers", "1", "-deadlock", "-coverage", "60",
        "-metadir", states, "-config", config, "PutioSession.tla"],
      { cwd: modelDirectory },
    );
    let text = "";
    child.stdout.on("data", (chunk) => (text += chunk));
    child.stderr.on("data", (chunk) => (text += chunk));
    child.on("error", fail);
    child.on("close", () => done(text));
  });
  if (output.includes("Model checking completed. No error has been found.")) {
    const dead = Object.keys(steps).filter((action) =>
      new RegExp(`^<${action} line [^>]*>: \\d+:0$`, "m").test(output),
    );
    if (dead.length > 0) {
      throw new Error(`${property}: these model actions never fire: ${dead.join(", ")}`);
    }
    const count = /(\d+) distinct states found, 0 states left/.exec(output)?.[1] ?? "?";
    return { property, passed: true, report: `${property}: holds (${count} distinct states)` };
  }
  if (!output.includes(`Invariant ${property} is violated`)) {
    throw new Error(`TLC did not finish checking ${property}:\n${output}`);
  }
  return { property, passed: false, report: `${property}: VIOLATED\n${counterexample(output)}` };
};

// TLC prints every state in full; keep each step's action and what changed.
const counterexample = (output: string): string => {
  const lines: string[] = [];
  let previous = new Map<string, string>();
  for (const block of output.split(/\nState \d+: /).slice(1)) {
    const [header, ...body] = block.split("\n");
    const action = /^<(\w+) line/.exec(header)?.[1] ?? "Init";
    const current = new Map<string, string>();
    let name = "";
    for (const line of body) {
      const match = /^\/\\ (\w+) = (.*)$/.exec(line);
      if (match) {
        name = match[1];
        current.set(name, match[2]);
      } else if (name && line.startsWith(" ")) {
        current.set(name, `${current.get(name)} ${line.trim()}`);
      } else if (line.trim() === "" || !line.startsWith(" ")) {
        name = "";
      }
    }
    if (action !== "Init") {
      const changed = [...current].filter(([key, value]) => previous.get(key) !== value && key !== "launched");
      const description = steps[action] ?? action;
      lines.push(`  ${lines.length + 1}. ${description}: ${changed.map(([k, v]) => `${k}=${v}`).join(", ")}`);
    }
    previous = current;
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
  await ensureJar();
  console.log(`TLC ${tlc.version}, variant ${variant}, bounds ${JSON.stringify(bounds)}`);
  for (const property of properties) {
    const outcome = await runTLC(property);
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
if (changed || outcomes.some((outcome) => !outcome.passed)) process.exitCode = 1;
