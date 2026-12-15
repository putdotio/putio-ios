import assert from "node:assert/strict";
import test from "node:test";
import { identity, type Mode } from "./beta-delivery.ts";
import { cancel, ledger, platforms, record, reserve, type Ledger, type Result } from "./beta-state.ts";

const request = (mode: Mode) => ({ mode, version: "4.0.0", sha: (mode === "candidate" ? "a" : "b").repeat(40) });
const start = ledger({ revision: 1, baseline: { ...request("candidate"), build: "1" }, floor: "1", pending: null, candidate: null, receipts: null });

function explore(unsafe: boolean) {
  const queue = [{ state: start, trace: [] as string[] }];
  const seen = new Set<string>();
  for (const { state, trace } of queue) {
    const key = JSON.stringify({ ...state, revision: 0 });
    if (seen.has(key)) continue;
    seen.add(key);
    if (trace.length >= 10) continue;
    const next = (event: string, result: Ledger) => queue.push({ state: result, trace: [...trace, event] });
    for (const mode of ["nightly", "candidate"] as const) {
      const blocked = state.pending !== null && state.pending.mode !== mode || mode === "nightly" && state.candidate !== null;
      let result: Ledger;
      try {
        const input = unsafe && mode === "candidate" && state.pending?.mode === "nightly" ? { ...state, pending: null } : state;
        const replacing = !state.pending && mode === "candidate" ? state.candidate?.build : undefined;
        const version = replacing ? `4.0.${state.revision}` : state.pending?.version ?? request(mode).version;
        result = reserve(input, { ...request(mode), version }, ["staff"], 1, replacing);
      } catch (error) {
        if (!blocked) throw error;
        continue;
      }
      if (blocked) return [...trace, mode];
      if (mode === "candidate") assert.ok(result.candidate);
      assert.deepEqual(result.baseline, state.baseline);
      next(mode, result);
    }
    const p = state.pending;
    if (p) for (const platform of platforms) {
      const prior: Result = p[platform];
      if (typeof prior !== "string") continue;
      const other: Result = p[platform === "IOS" ? "TV_OS" : "IOS"];
      if (prior === "uploading") {
        next(`absence:${platform}`, record(state, p, platform, "reserved"));
        assert.throws(() => record(state, p, platform, "uploading"));
      }
      const after = record(state, p, platform, prior === "reserved" ? "uploading" : { delivered: (platform === "IOS" ? "1" : "2").repeat(64) });
      const done: boolean = prior === "uploading" && typeof other === "object";
      assert.deepEqual(after.baseline, done ? identity(p) : state.baseline, trace.join("/"));
      assert.equal(after.pending === null, done);
      assert.deepEqual(after.candidate, state.candidate);
      next(`${prior}:${platform}`, after);
    }
    if (p || state.candidate) {
      if (p && platforms.some((k) => p[k] === "uploading")) assert.throws(() => cancel(state, state.floor));
      else next("cancel", cancel(state, state.floor));
    }
  }
  assert.ok(seen.size > 100);
  return null;
}

test("bounded writer interleavings preserve pause, single claims and the complete baseline", () => {
  const counterexample = explore(true);
  assert.deepEqual(counterexample, ["nightly", "candidate"]);
  const pending = reserve(start, request("nightly"), ["staff"], 1);
  assert.throws(() => reserve(pending, request("candidate"), ["staff"], 1), /reconcile/);
  assert.equal(explore(false), null);
});
