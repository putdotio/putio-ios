import { testerNotes } from "./beta-nightly.ts";
import { createHash } from "node:crypto";
import { parseRemoteVersion } from "./app-store.ts";
import { allocate, checkGroups, dictionary, groupIDs, identity, inspect, verifyRejectedUpload, type Identity, type Mode, type Platform, type Store } from "./beta-delivery.ts";

export type Result = "reserved" | "uploading" | { delivered: string };
type Intent = Identity & { notes?: string; groups: string; IOS: Result; TV_OS: Result };
export type Ledger = {
  revision: number;
  floor: string;
  baseline: Identity;
  receipts: Record<Platform, string> | null;
  pending: Intent | null;
  candidate: Identity | null;
  firstSha?: string;
  firstRejected?: true;
};
export type Journal = { read(): Ledger; save(previous: Ledger, next: Ledger): void };
export const platforms = ["IOS", "TV_OS"] as const;
const digest = (value: string) => createHash("sha256").update(value).digest("hex");
const groupsKey = (groups: string[]) => digest([...groups].sort().join(","));
export const same = (a: Identity | null, b: Identity) => a !== null && a.mode === b.mode && a.sha === b.sha && a.version === b.version && a.build === b.build;

function result(value: unknown): Result {
  if (value === "reserved" || value === "uploading") return value;
  if (dictionary(value) && typeof value.delivered === "string" && /^[a-f0-9]{64}$/.test(value.delivered)) return { delivered: value.delivered };
  throw new Error("invalid delivery result");
}

export function ledger(raw: unknown): Ledger {
  if (!dictionary(raw) || typeof raw.revision !== "number" || !Number.isSafeInteger(raw.revision) || raw.revision < 1 ||
    typeof raw.floor !== "string") throw new Error("missing or malformed delivery state");
  const baseline = identity(raw.baseline);
  const floor = identity({ ...baseline, build: raw.floor }).build;
  const candidate = raw.candidate === null ? null : identity(raw.candidate);
  let pending: Intent | null = null;
  if (raw.pending !== null) {
    const p = raw.pending;
    if (!dictionary(p) || typeof p.groups !== "string" || !/^[a-f0-9]{64}$/.test(p.groups)) throw new Error("invalid pending intent");
    pending = { ...identity(p), groups: p.groups, IOS: result(p.IOS), TV_OS: result(p.TV_OS) };
    if (p.notes !== undefined) {
      if (pending.mode !== "nightly" || typeof p.notes !== "string" || testerNotes(p.notes) !== p.notes) throw new Error("invalid pending notes");
      pending.notes = p.notes;
    }
    if (pending.build !== floor || platforms.every((key) => typeof pending?.[key] === "object") ||
      (pending.mode === "candidate" ? !same(candidate, pending) : candidate !== null)) throw new Error("inconsistent reservation");
  }
  if (candidate && (candidate.mode !== "candidate" || (!pending && !same(candidate, baseline)))) throw new Error("invalid candidate");
  if (floor.localeCompare(baseline.build, "en", { numeric: true }) < 0 || pending?.build === baseline.build) throw new Error("invalid build floor");
  let receipts = null;
  if (raw.receipts !== null) {
    if (!dictionary(raw.receipts)) throw new Error("missing receipts");
    const ios = result({ delivered: raw.receipts.IOS });
    const tv = result({ delivered: raw.receipts.TV_OS });
    if (typeof ios !== "object" || typeof tv !== "object" || ios.delivered === tv.delivered) throw new Error("invalid receipts");
    receipts = { IOS: ios.delivered, TV_OS: tv.delivered };
  }
  if (candidate && !pending && !receipts) throw new Error("missing candidate receipts");
  const firstSha = raw.firstSha;
  if (firstSha !== undefined && (typeof firstSha !== "string" || !/^[a-f0-9]{40}$/.test(firstSha))) throw new Error("invalid first delivery");
  const firstRejected = raw.firstRejected;
  if (firstRejected !== undefined && (firstRejected !== true || !firstSha || pending || candidate)) throw new Error("invalid first rejection");
  return { revision: raw.revision, floor, baseline, pending, candidate, receipts, ...(firstSha ? { firstSha } : {}),
    ...(firstRejected ? { firstRejected } : {}) };
}

export function reserve(state: Ledger, request: { mode: Mode; version: string; sha: string }, groups: string[],
  now: number, replace?: string): Ledger {
  const key = groupsKey(groupIDs(groups.join(",")));
  const current = state.pending;
  if (current) {
    if (same(current, { ...request, build: current.build }) && current.groups === key) return state;
    throw new Error("reconcile pending distribution first");
  }
  if (state.candidate && (request.mode !== "candidate" || replace !== state.candidate.build)) throw new Error("candidate reserved");
  if (replace && state.candidate?.build !== replace) throw new Error("stale replacement");
  if (replace && state.candidate?.version === request.version) throw new Error("replacement requires a new version");
  const plan = identity({ ...request, build: allocate(now, state.floor) });
  return ledger({ ...state, firstRejected: undefined, revision: state.revision + 1, floor: plan.build, candidate: plan.mode === "candidate" ? plan : null,
    pending: { ...plan, groups: key, IOS: "reserved", TV_OS: "reserved" } });
}

export function record(state: Ledger, plan: Identity, platform: Platform, value: Result, notes?: string): Ledger {
  const p = state.pending;
  if (!p || !same(p, plan)) throw new Error("stale intent");
  const prior = p[platform];
  if (typeof prior === "object" || (prior === "reserved") !== (value === "uploading")) throw new Error("invalid artifact transition");
  const pending = { ...p, [platform]: value };
  if (value === "uploading" && notes) pending.notes ??= notes;
  if (typeof pending.IOS === "object" && typeof pending.TV_OS === "object") {
    return ledger({ ...state, revision: state.revision + 1, pending: null, baseline: identity(plan),
      receipts: plan.mode === "candidate" ? { IOS: pending.IOS.delivered, TV_OS: pending.TV_OS.delivered } : null });
  }
  return ledger({ ...state, revision: state.revision + 1, pending });
}

export function rejectFirst(state: Ledger, build: string, store: Store, app: string): Ledger {
  const p = state.pending;
  if (!p || p.mode !== "nightly" || p.sha !== state.firstSha || p.build !== build ||
    platforms.some((key) => typeof p[key] === "object")) {
    throw new Error("expected an unconfirmed first nightly reservation");
  }
  for (const platform of platforms) verifyRejectedUpload(store, app, platform, p, p[platform] === "uploading");
  return ledger({ ...state, revision: state.revision + 1, pending: null, firstRejected: true });
}

export function retirePartialFirst(state: Ledger, build: string, store: Store, app: string, groups: string[]) {
  const p = state.pending;
  if (!p || p.mode !== "nightly" || p.build !== build || p.sha !== state.firstSha || p.groups !== groupsKey(groups) ||
    !platforms.some((key) => typeof p[key] === "object") || !platforms.some((key) => p[key] === "reserved")) {
    throw new Error("expected one confirmed and one unsent first nightly platform");
  }
  checkGroups(store, app, groups);
  for (const platform of platforms) {
    const receipt = p[platform];
    if (typeof receipt === "object") {
      const found = inspect(store, app, platform, p, groups);
      if (found.state !== "delivered" || digest(found.id) !== receipt.delivered) throw new Error("delivery receipt mismatch");
    } else {
      verifyRejectedUpload(store, app, platform, p, false);
    }
  }
  return ledger({ ...state, revision: state.revision + 1, pending: null, firstRejected: true });
}

export function cancel(state: Ledger, build: string): Ledger {
  if (state.pending && platforms.some((key) => state.pending?.[key] === "uploading")) throw new Error("uncertain upload; reconcile first");
  if ((state.pending ?? state.candidate)?.build !== build) throw new Error("stale cancellation");
  return ledger({ ...state, revision: state.revision + 1, pending: null, candidate: null, receipts: null });
}

export function requireCandidate(state: Ledger, plan: Identity, remote?: { store: Store; app: string }) {
  if (state.pending || !same(state.candidate, plan) || !same(state.baseline, plan)) throw new Error("not the active delivered candidate");
  if (remote) for (const platform of platforms) {
    const found = inspect(remote.store, remote.app, platform, plan, []);
    if (found.state !== "delivered" || digest(found.id) !== state.receipts?.[platform]) throw new Error(`${platform} candidate mismatch`);
  }
}

export function release(state: Ledger, build: string, store: Store, app: string): Ledger {
  if (!state.candidate || state.candidate.build !== build) throw new Error("stale release");
  requireCandidate(state, state.candidate);
  for (const platform of platforms) {
    const response = store(["versions", "list", "--app", app, "--platform", platform, "--version", state.candidate.version,
      "--include", "build,appStoreVersionPhasedRelease"]);
    if (!dictionary(response) || !Array.isArray(response.data) || response.data.length !== 1 || !Array.isArray(response.included)) throw new Error("ambiguous release");
    const row: unknown = response.data[0];
    if (!dictionary(row) || !dictionary(row.attributes) || row.attributes.platform !== platform || row.attributes.versionString !== state.candidate.version
      || row.attributes.appVersionState !== "READY_FOR_DISTRIBUTION" || !dictionary(row.relationships)) throw new Error("release not confirmed");
    const phased = parseRemoteVersion(response)?.phasedRelease;
    const link = row.relationships.build;
    if ((phased && phased.state !== "COMPLETE") || !dictionary(link) || !dictionary(link.data) || typeof link.data.id !== "string") {
      throw new Error("phased or uncertain release");
    }
    const id = link.data.id;
    if (digest(id) !== state.receipts?.[platform]) throw new Error("released artifact mismatch");
    const matches = response.included.filter((item: unknown) => dictionary(item) && item.type === "builds" && item.id === id);
    const found: unknown = matches[0];
    if (matches.length !== 1 || !dictionary(found) || !dictionary(found.attributes) || found.attributes.version !== build ||
      found.attributes.buildAudienceType !== "APP_STORE_ELIGIBLE") throw new Error("released build mismatch");
  }
  return cancel(state, build);
}

export class PendingTesting extends Error {}

export function reconcile(journal: Journal, store: Store, app: string, plan: Identity, platform: Platform, groups: string[],
  options: { ipa?: string; confirmAbsent?: boolean; beforeSend: () => void; notes?: string }) {
  let state = journal.read();
  const p = state.pending;
  if (!p && same(state.baseline, plan)) return;
  if (!p || !same(p, plan) || p.groups !== groupsKey(groups)) throw new Error("reservation changed");
  if (typeof p[platform] === "object") return;
  checkGroups(store, app, groups);
  let observation = inspect(store, app, platform, plan, groups);
  const write = (next: Result) => {
    const updated = record(state, plan, platform, next, options.notes);
    journal.save(state, updated);
    state = updated;
  };
  if (p[platform] === "reserved") {
    if (!options.ipa || observation.state !== "absent") throw new Error("fresh reservation requires an archive and unused build number");
    options.beforeSend();
    const notes = p.notes ?? options.notes;
    write("uploading");
    store(["publish", "testflight", "--app", app, "--platform", platform, "--ipa", options.ipa, "--wait", "--timeout", "30m",
      "--group", groups.join(","), "--notify", ...(notes ? ["--test-notes", notes, "--locale", "en-US"] : [])]);
    observation = inspect(store, app, platform, plan, groups);
  } else if (observation.state === "absent" && options.confirmAbsent) {
    write("reserved");
    return;
  } else if (observation.state === "unassigned") {
    options.beforeSend();
    if (journal.read().revision !== state.revision) throw new Error("reservation changed");
    store(["publish", "testflight", "--app", app, "--platform", platform, "--build-id", observation.id,
      "--group", observation.missing.join(","), "--notify"]);
    observation = inspect(store, app, platform, plan, groups);
  }
  if (observation.state === "processing" || observation.state === "awaiting-testing") {
    throw new PendingTesting(`${platform}: ${observation.state}; inspect before retry`);
  }
  if (observation.state !== "delivered") throw new Error(`${platform}: ${observation.state}; inspect before retry`);
  write({ delivered: digest(observation.id) });
  if (!state.pending) return state.baseline;
}
