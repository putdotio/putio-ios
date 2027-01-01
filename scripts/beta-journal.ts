import { execFileSync } from "node:child_process";
import { appendFileSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { setTimeout as delay } from "node:timers/promises";
import { allocate, application, asc, dictionary, ExpiredBuild, groupIDs, identity, type Identity, type Mode, type Store } from "./beta-delivery.ts";
import { cancel, ledger, PendingTesting, reconcile, reject, release, requireCandidate, reserve, type Journal, type Ledger } from "./beta-state.ts";
import { atHead, green, permission, permitted, read, testerNotes } from "./beta-nightly.ts";

type Git = (method: "GET" | "POST" | "PATCH", path: string, body?: unknown) => unknown;
const path = "actions/variables/DELIVERY_STATE";
const git: Git = (method, endpoint, body) => {
  const repository = process.env.GITHUB_REPOSITORY ?? "putdotio/putio-ios";
  if (repository !== "putdotio/putio-ios") throw new Error("unexpected delivery repository");
  const env = { ...process.env };
  if (endpoint === path && env.GITHUB_ACTIONS) {
    if (!env.CHECKPOINT_TOKEN || env.GITHUB_REF !== "refs/heads/main") throw new Error("missing main checkpoint authority");
    env.GH_TOKEN = env.CHECKPOINT_TOKEN;
  } else if (method === "PATCH") throw new Error("use the serialized delivery workflow");
  const raw = execFileSync("gh", ["api", "--method", method, `repos/${repository}/${endpoint}`, ...(body ? ["--input", "-"] : [])],
    { input: JSON.stringify(body), encoding: "utf8", timeout: 30_000, env });
  return raw.trim() ? JSON.parse(raw) : undefined;
};

const content = (state: Ledger) => JSON.stringify(ledger(state));
export function github(api: Git): Journal {
  function read() {
    const variable = api("GET", path);
    if (!dictionary(variable) || variable.name !== "DELIVERY_STATE" || typeof variable.value !== "string") throw new Error("unreadable checkpoint");
    return ledger(JSON.parse(variable.value));
  }
  return {
    read,
    save(previous, next) {
      if (next.revision !== previous.revision + 1) throw new Error("invalid revision");
      if (content(read()) !== content(previous)) throw new Error("distribution state changed");
      const value = content(next);
      api("PATCH", path, { value });
      if (content(read()) !== value) throw new Error("unconfirmed checkpoint write");
    },
  };
}

function ready(sha: string, nightly: boolean) {
  if (nightly && !permission(process.env, sha)) throw new Error("only putio-scheduler starts nightlies");
  if (!green(read, sha, nightly)) throw new Error("main moved or its current CI is not green");
}

export async function confirmDelivery(...args: [...Parameters<typeof reconcile>, (() => Promise<void>)?]) {
  const [journal, store, app, plan, platform, groups, options, wait = () => delay(30_000)] = args;
  const readOnly = { beforeSend() { throw new Error("confirmation cannot publish"); } };
  for (let attempt = 0; ; attempt++) {
    try {
      return reconcile(journal, store, app, plan, platform, groups, attempt === 0 ? options : readOnly);
    } catch (error) {
      if (!(error instanceof PendingTesting) || attempt >= 20) throw error;
      await wait();
    }
  }
}

function candidateReceipt(state: Ledger, build: string, plan: Identity, remote?: { store: Store; app: string }) {
  if (plan.build !== build || !state.receipts) throw new Error("wrong candidate build");
  requireCandidate(state, plan, remote);
  return JSON.stringify({ ...identity(plan), receipts: state.receipts });
}

export async function recover(journal: Journal, store: Store, app: string, build: string, platform: string, groups: string, decision?: string) {
  const state = journal.read();
  if (platform !== "IOS" && platform !== "TV_OS") throw new Error("wrong platform");
  // The checkpoint may have committed before Beta or a previous recovery could tag it.
  if (!state.pending && !decision) return { candidate: candidateReceipt(state, build, state.baseline, { store, app }) };
  if (!state.pending || state.pending.build !== build) throw new Error("wrong pending build");
  let candidate: string | undefined;
  const recovery: Journal = {
    read: () => journal.read(),
    save(previous, next) {
      // Verify before committing the last receipt so a store timeout leaves recovery retryable.
      if (!next.pending && next.baseline.mode === "candidate") {
        try {
          candidate = candidateReceipt(next, build, next.baseline, { store, app });
        } catch (error) {
          // Expiry is permanent. Keep both confirmed uploads so the owner can cancel the pair.
          if (error instanceof ExpiredBuild) journal.save(previous, next);
          throw error;
        }
      }
      journal.save(previous, next);
    },
  };
  const delivered = await confirmDelivery(recovery, store, app, state.pending, platform, groupIDs(groups),
    { confirmAbsent: decision === "confirmed-absent", beforeSend: () => { throw new Error("recovery cannot publish"); } });
  return { delivered, notes: state.pending.notes, candidate };
}

function mode(raw: string | undefined): Mode {
  if (raw === "candidate" || raw === "nightly") return raw;
  throw new Error("missing delivery mode");
}

async function main([command, arg, ...rest]: string[], env: NodeJS.ProcessEnv) {
  const journal = github(git);
  function notify(receipt: Identity | undefined, notes?: string) {
    if (!receipt || !env.GITHUB_OUTPUT) return;
    const event = command === "release" ? "release-live" : `${receipt.mode}-ready`;
    appendFileSync(env.GITHUB_OUTPUT, `receipt=${JSON.stringify({ ...identity(receipt), event, notes })}\n`);
  }
  if (command === "initialize") {
    const [sha, version, build, floor, confirmation] = rest;
    const baseline = identity({ mode: arg, sha, version, build });
    const state = ledger({ baseline, revision: 1, floor, candidate: null, pending: null, receipts: null });
    if (confirmation !== "no-active-candidate") throw new Error("confirm that no candidate is active");
    const head = git("GET", "branches/main");
    if (!dictionary(head) || !dictionary(head.commit)) throw new Error("cannot resolve main");
    const comparison = git("GET", `compare/${sha}...${head.commit.sha}`);
    if (!dictionary(comparison) || !["ahead", "identical"].includes(String(comparison.status))) throw new Error("baseline not on main");
    git("POST", "actions/variables", { name: "DELIVERY_STATE", value: content(state) });
    return;
  }
  if (command === "begin" && env.DRY_RUN === "true") {
    console.log(`build-number=${allocate(Date.now(), "1")}`);
    return;
  }
  if (command === "plan" && (!permission(env, env.GITHUB_SHA ?? "") || !atHead(read, env.GITHUB_SHA ?? ""))) return;
  if (command === "recover") {
    const [platform, groups, decision] = rest;
    const result = await recover(journal, asc, application(), arg, platform, groups, decision);
    notify(result.delivered, result.notes);
    if (result.candidate && env.GITHUB_OUTPUT) appendFileSync(env.GITHUB_OUTPUT, `candidate=${result.candidate}\n`);
    return;
  }
  const state = command === "plan" ? ledger(JSON.parse(env.DELIVERY_STATE ?? "")) : journal.read();
  if (command === "plan") {
    if (!permitted(state, env, env.GITHUB_SHA ?? "")) return;
    const version = readFileSync("Config/Version.txt", "utf8").trim();
    if (state.pending && state.pending.version !== version) throw new Error("reconcile the pending version before delivery");
    identity({ ...state.baseline, version });
    console.log(`base=${state.baseline.sha}\nversion=${version}\neligible=true`);
    return;
  }
  if (command === "inspect") return console.log(JSON.stringify(state, null, 2));
  if (command === "cancel" || command === "reject" || command === "release") {
    if (!arg) throw new Error("supply the exact reserved build");
    if (command === "cancel") return journal.save(state, cancel(state, arg));
    if (command === "reject") return journal.save(state, reject(state, arg, asc, application()));
    const released = release(state, arg, asc, application());
    journal.save(state, released);
    return notify(released.baseline);
  }
  if (command === "recovered-candidate") {
    if (candidateReceipt(state, arg, state.baseline) !== env.RECOVERED_CANDIDATE) throw new Error("recovered candidate changed");
    const { sha, version, build } = state.baseline;
    return console.log(`sha=${sha}\nversion=${version}\nbuild=${build}`);
  }
  if (command === "listing") {
    if (state.pending || (state.candidate && state.candidate.version !== env.STORE_VERSION)) throw new Error("listing conflicts with delivery");
    return;
  }
  const version = env.PUTIO_BETA_VERSION;
  const sha = env.SHA;
  if (!sha || !version) throw new Error("missing source or version");
  const request = { mode: mode(env.PUTIO_BETA_MODE), version, sha };
  if (command === "begin") {
    if (env.DRY_RUN !== "false") throw new Error("expected an explicit distribution request");
    const nightly = request.mode === "nightly";
    if (nightly && (state.baseline.sha !== env.NOTES_BASE || !permitted(state, env, sha))) return;
    if (nightly) {
      if (!green(read, sha)) return;
    } else ready(sha, false);
    const next = reserve(state, request, groupIDs(env.BETA_GROUPS ?? ""), Date.now(), env.REPLACE_BUILD || undefined);
    if (next !== state) journal.save(state, next);
    console.log(`build-number=${next.floor}`);
    return;
  }
  const plan = identity({ ...request, build: env.PUTIO_BETA_BUILD_NUMBER });
  if (command === "candidate") return requireCandidate(state, plan);
  if (command === "submit") return requireCandidate(state, plan, { store: asc, app: application() });
  const platform = env.ASC_PLATFORM;
  if (command !== "deliver" || !arg || (platform !== "IOS" && platform !== "TV_OS")) throw new Error("invalid journal command");
  const notes = plan.mode === "nightly" ? state.pending?.notes ?? testerNotes(env.TEST_NOTES ?? "") : undefined;
  const delivered = await confirmDelivery(journal, asc, application(), plan, platform, groupIDs(env.BETA_GROUPS ?? ""), {
    ipa: arg, beforeSend: () => ready(sha, plan.mode === "nightly"),
    notes,
  });
  notify(delivered, notes);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await main(process.argv.slice(2), process.env);
