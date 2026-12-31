import assert from "node:assert/strict";
import test from "node:test";
import { allocate, groupIDs, identity, inspect, type Identity, type Platform, type Store } from "./beta-delivery.ts";
import { cancel, ledger, reconcile, reject, release, requireCandidate, reserve, type Journal, type Ledger } from "./beta-state.ts";
import { confirmDelivery, github, recover } from "./beta-journal.ts";
import { eligible, testerNotes } from "./beta-nightly.ts";

const plan = identity({ mode: "nightly", sha: "e".repeat(40), version: "4.0.0", build: "301234.1.0" });

function initial() {
  return ledger({ revision: 1, baseline: { ...plan, build: "1" }, floor: "1", pending: null, candidate: null, receipts: null });
}

function memory(start: Ledger): Journal {
  let state = start;
  return { read: () => state, save: (old, next) => {
    assert.equal(old.revision, state.revision);
    state = ledger(JSON.parse(JSON.stringify(next)));
  } };
}

const begin = (intent: Identity) => reserve(initial(), intent, ["staff"], 1);
const options = { ipa: "app.ipa", beforeSend() {} };
function deliver(store: Store, app: string, platform: Platform, intent: Identity, groups: string[], ipa: string) {
  const start = begin(intent);
  return reconcile(memory(start), store, app, { ...intent, build: start.floor }, platform, groups, { ...options, ipa });
}

test("new reservations fit TestFlight even after a rejected 20-character build", () => {
  const rejected = "301797.426494.868000";
  const now = 1_797_426_494_868;
  for (const floor of ["261205.957", rejected, "301797.999999.9999"]) {
    const state = ledger({ ...initial(), floor });
    const next = reserve(state, plan, ["staff"], now);
    assert.ok(next.floor.length <= 18, next.floor);
    assert.ok(next.floor.localeCompare(floor, "en", { numeric: true }) > 0);
    assert.equal(ledger(JSON.parse(JSON.stringify(next))).pending?.build, next.floor);
  }
});

test("retries and candidate replacement advance past the reserved number even if the clock rolls back", () => {
  const first = allocate(Date.UTC(2026, 11, 15), "261215.1200");
  const second = allocate(Date.UTC(2026, 11, 15), first);
  const third = allocate(1, second);
  assert.ok(first.localeCompare(second, "en", { numeric: true }) < 0);
  assert.ok(second.localeCompare(third, "en", { numeric: true }) < 0);
  assert.equal(allocate(1, "400000.999999.999999"), "400001.0.0");
  assert.throws(() => allocate(1, "999999.999999.999999"));
  assert.throws(() => allocate(1, "unknown"));
});

function fixture(platform: Platform, intent: Identity) {
  const attributes = { version: intent.build, processingState: "VALID", expired: false,
    buildAudienceType: intent.mode === "nightly" ? "INTERNAL_ONLY" : "APP_STORE_ELIGIBLE" };
  const release = { platform, version: intent.version };
  const detail = { internalBuildState: "IN_BETA_TESTING" };
  const data = [{ type: "builds", id: platform, attributes, relationships: {
    preReleaseVersion: { data: { type: "preReleaseVersions", id: "v" } },
    buildBetaDetail: { data: { type: "buildBetaDetails", id: "d" } },
  } }];
  const included = [
    { type: "preReleaseVersions", id: "v", attributes: release },
    { type: "buildBetaDetails", id: "d", attributes: detail },
  ];
  const membership = { complete: true, appId: "42", buildId: platform, groupCount: 1, groups: [{ type: "internal", id: "staff" }] };
  const group = { id: "staff", attributes: { isInternalGroup: true } };
  const sends: string[][] = [];
  const store: Store = (args) => {
    switch (args.slice(0, 2).join(" ")) {
      case "testflight groups": return { data: [group] };
      case "builds list": return sends.length ? { data, included } : { data: [] };
      case "builds groups": return membership;
      case "publish testflight": sends.push(args); return {};
      default: throw new Error("unexpected command");
    }
  };
  return { attributes, release, detail, membership, group, sends, store, data };
}

test("recovery checks both Apple receipts and retries only the candidate tag after the checkpoint", async () => {
  for (const mode of ["nightly", "candidate"] as const) {
    const start = begin({ ...plan, mode });
    const intent = identity(start.pending);
    const ios = fixture("IOS", intent);
    const tv = fixture("TV_OS", intent);
    const store: Store = (args) => {
      assert.notEqual(args[0], "publish");
      return (args.includes("TV_OS") ? tv : ios).store(args);
    };
    const journal = memory(ledger({ ...start, pending: { ...start.pending, IOS: "uploading", TV_OS: "uploading" } }));
    ios.sends.push([]);
    tv.sends.push([]);
    const run = (platform: Platform, build = intent.build, decision?: string) =>
      recover(journal, store, "42", build, platform, "staff", decision);
    assert.equal((await run("IOS")).candidate, undefined);
    assert.ok(journal.read().pending);
    const result = await run("TV_OS");
    assert.deepEqual(result.delivered, intent);
    if (mode === "nightly") {
      assert.equal(result.candidate, undefined);
      await assert.rejects(run("TV_OS"));
      continue;
    }
    const state = journal.read();
    const candidate = JSON.stringify({ ...intent, receipts: state.receipts });
    assert.equal(result.candidate, candidate);
    assert.deepEqual(await run("IOS"), { candidate });
    assert.equal(journal.read(), state);
    await assert.rejects(run("IOS", "1"), /wrong candidate build/);
    await assert.rejects(run("IOS", intent.build, "confirmed-absent"), /wrong pending build/);
    const swapped = memory(ledger({ ...state, receipts: { IOS: state.receipts?.TV_OS, TV_OS: state.receipts?.IOS } }));
    await assert.rejects(recover(swapped, store, "42", intent.build, "TV_OS", "staff"), /IOS candidate mismatch/);
    tv.attributes.expired = true;
    await assert.rejects(run("IOS"), /invalid build/);
  }
});

test("an absence check that finds the last build delivered also emits the candidate tag", async () => {
  const start = begin({ ...plan, mode: "candidate" });
  const intent = identity(start.pending);
  const ios = fixture("IOS", intent);
  const tv = fixture("TV_OS", intent);
  ios.sends.push([]);
  tv.sends.push([]);
  const journal = memory(ledger({ ...start, pending: { ...start.pending, IOS: "uploading", TV_OS: "uploading" } }));
  const store: Store = (args) => (args.includes("TV_OS") ? tv : ios).store(args);
  await recover(journal, store, "42", intent.build, "TV_OS", "staff");
  const result = await recover(journal, store, "42", intent.build, "IOS", "staff", "confirmed-absent");
  assert.deepEqual(result.delivered, intent);
  assert.equal(result.candidate, JSON.stringify({ ...intent, receipts: journal.read().receipts }));
});

test("an expired first build blocks tagging but does not strand the last upload", async () => {
  for (const first of ["IOS", "TV_OS"] as const) {
    const start = begin({ ...plan, mode: "candidate" });
    const intent = identity(start.pending);
    const ios = fixture("IOS", intent);
    const tv = fixture("TV_OS", intent);
    ios.sends.push([]);
    tv.sends.push([]);
    const journal = memory(ledger({ ...start, pending: { ...start.pending, IOS: "uploading", TV_OS: "uploading" } }));
    const store: Store = (args) => (args.includes("TV_OS") ? tv : ios).store(args);
    await recover(journal, store, "42", intent.build, first, "staff");
    (first === "IOS" ? ios : tv).attributes.expired = true;
    const retry = () => recover(journal, store, "42", intent.build, first === "IOS" ? "TV_OS" : "IOS", "staff");
    await assert.rejects(retry(), /expired/);
    assert.equal(journal.read().pending, null);
    assert.ok(journal.read().receipts);
    await assert.rejects(retry(), /expired/);
    assert.equal(cancel(journal.read(), intent.build).candidate, null);
  }
});

test("a failed receipt check leaves the final recovery and announcement retryable", async () => {
  const start = begin({ ...plan, mode: "candidate" });
  const intent = identity(start.pending);
  const ios = fixture("IOS", intent);
  const tv = fixture("TV_OS", intent);
  ios.sends.push([]);
  tv.sends.push([]);
  const journal = memory(ledger({ ...start, pending: { ...start.pending, IOS: "uploading", TV_OS: "uploading" } }));
  const store: Store = (args) => (args.includes("TV_OS") ? tv : ios).store(args);
  await recover(journal, store, "42", intent.build, "IOS", "staff");
  const pending = journal.read();
  await assert.rejects(recover(journal, (args) => {
    if (args.includes("IOS")) throw new Error("Apple timeout");
    return store(args);
  }, "42", intent.build, "TV_OS", "staff"), /Apple timeout/);
  assert.equal(journal.read(), pending);
  const retry = await recover(journal, store, "42", intent.build, "TV_OS", "staff");
  assert.deepEqual(retry.delivered, intent);
  assert.ok(retry.candidate);
  assert.equal((await recover(journal, store, "42", intent.build, "TV_OS", "staff")).delivered, undefined);
});

test("rejecting a half-delivered nightly checks only the platform that did not arrive", () => {
  const start = begin(plan);
  const intent = identity(start.pending);
  const journal = memory(start);
  const ios = fixture("IOS", intent);
  reconcile(journal, ios.store, "42", intent, "IOS", ["staff"], options);
  const store = (rows: unknown[]): Store => (args) => {
    assert.ok(args.includes("TV_OS"));
    return { data: rows };
  };
  assert.throws(() => reject(journal.read(), intent.build, store([{}]), "42"), /TV_OS/);
  const rejected = reject(journal.read(), intent.build, store([]), "42");
  assert.equal(rejected.pending, null);
  assert.deepEqual(rejected.baseline, start.baseline);
  assert.equal(rejected.floor, intent.build);
});

test("rejecting an unsent nightly needs empty upload and build records on both platforms", () => {
  const state = begin(plan);
  const checked = new Set<string>();
  const store = (conflict?: string): Store => (args) => {
    const lookup = `${args[1]}:${args[args.indexOf("--platform") + 1]}`;
    checked.add(lookup);
    return { data: conflict === lookup ? [{ id: "unexpected" }] : [] };
  };
  const recovered = reject(state, state.floor, store(), "42");
  assert.deepEqual(checked, new Set(["uploads:IOS", "list:IOS", "uploads:TV_OS", "list:TV_OS"]));
  assert.equal(recovered.pending, null);
  assert.equal(recovered.floor, state.floor);
  assert.deepEqual(recovered.baseline, state.baseline);
  for (const conflict of checked) assert.throws(() => reject(state, state.floor, store(conflict), "42"), /upload|build/);
});

test("rejecting a nightly needs an exact terminal failure and no build on either platform", () => {
  const start = begin(plan);
  const state = ledger({ ...start, pending: { ...start.pending, IOS: "uploading" } });
  const attributes = { platform: "IOS", cfBundleVersion: start.floor, cfBundleShortVersionString: plan.version, state: { state: "FAILED" } };
  const upload = { type: "buildUploads", id: "upload-1", attributes };
  const store = (history: unknown, other: unknown = { data: [] }, builds: unknown = { data: [] }): Store => (args) => {
    assert.equal(args[0], "builds");
    if (args[1] === "list") return builds;
    assert.deepEqual(args.slice(1, 5), ["uploads", "list", "--app", "42"]);
    return args.includes("IOS") ? history : other;
  };
  const failed = { data: [upload] };
  for (const history of [{ data: [] }, { data: [upload, upload] }, { ...failed, links: { next: "more" } },
    ...[{ platform: "TV_OS" }, { cfBundleVersion: "1" }, { cfBundleShortVersionString: "1.0.0" },
      { state: { state: "PROCESSING" } }, { state: { state: "COMPLETE" } }, { state: null }]
      .map((change) => ({ data: [{ ...upload, attributes: { ...attributes, ...change } }] }))]) {
    assert.throws(() => reject(state, state.floor, store(history), "42"), /upload|rejection/);
  }
  assert.throws(() => reject(state, state.floor, store(failed, failed), "42"), /TV_OS/);
  assert.throws(() => reject(state, state.floor, store(failed, undefined, { data: [{}] }), "42"), /build/);
  assert.throws(() => reject(start, state.floor, store(failed), "42"), /IOS/);
  assert.throws(() => reject(begin({ ...plan, mode: "candidate" }), state.floor, store(failed), "42"), /pending nightly/);
  assert.throws(() => reject(state, "1", store(failed), "42"), /pending nightly/);
  const recovered = reject(state, state.floor, store(failed), "42");
  assert.throws(() => reject(recovered, state.floor, store(failed), "42"), /pending nightly/);
});

test("only both confirmed platforms complete the same distribution", () => {
  for (const mode of ["candidate", "nightly"] as const) {
    const start = begin({ ...plan, mode });
    const intent = { ...plan, mode, build: start.floor };
    const journal = memory(start);
    for (const platform of ["IOS", "TV_OS"] as const) {
      const { store, sends } = fixture(platform, intent);
      const confirmed = reconcile(journal, store, "42", intent, platform, ["staff"], options);
      assert.deepEqual(confirmed, platform === "IOS" ? undefined : intent);
      assert.ok(sends[0].includes("--notify"));
      assert.equal(reconcile(journal, store, "42", intent, platform, ["staff"], options), undefined);
      assert.equal(journal.read().baseline.build, platform === "IOS" ? "1" : intent.build);
      assert.equal(sends.length, 1);
      assert.throws(() => inspect(store, "42", platform, { ...intent, mode: mode === "nightly" ? "candidate" : "nightly" }, ["staff"]));
    }
    assert.equal(journal.read().pending, null);
    if (mode === "candidate") requireCandidate(journal.read(), intent);
  }
});

test("an external or missing tester group blocks the upload", () => {
  for (const invalid of ["", "staff,", "staff,staff", "--external"]) assert.throws(() => groupIDs(invalid));
  const { group, sends, store } = fixture("IOS", plan);
  group.attributes.isInternalGroup = false;
  assert.throws(() => deliver(store, "42", "IOS", plan, ["staff"], "app.ipa"), /external/);
  assert.equal(sends.length, 0);
});

test("a successful upload is insufficient evidence of matching tester delivery", () => {
  const corruptions: ((x: ReturnType<typeof fixture>) => void)[] = [
    (x) => { x.attributes.processingState = "PROCESSING"; },
    (x) => { x.attributes.expired = true; },
    (x) => { x.attributes.version = "1"; },
    (x) => { x.attributes.buildAudienceType = "APP_STORE_ELIGIBLE"; },
    (x) => { x.detail.internalBuildState = "READY_FOR_BETA_TESTING"; },
    (x) => { x.release.platform = "TV_OS"; },
    (x) => { x.release.version = "4.0.1"; },
    (x) => { x.membership.complete = false; },
    (x) => { x.membership.groups[0].id = "other"; },
    (x) => { x.membership.groups[0].type = "external"; },
    (x) => { x.data.push(x.data[0]); },
  ];
  for (const corrupt of corruptions) {
    const f = fixture("IOS", { ...plan, build: begin(plan).floor });
    corrupt(f);
    assert.throws(() => deliver(f.store, "42", "IOS", plan, ["staff"], "app.ipa"));
    assert.equal(f.sends.length, 1);
  }
});

test("a valid upload can appear before Apple links its TestFlight details", async () => {
  for (const link of [undefined, null, { data: null }, { links: {} }]) {
    const start = begin(plan);
    const intent = identity(start.pending);
    const journal = memory(start);
    const f = fixture("IOS", intent);
    let waits = 0;
    const store: Store = (args) => {
      if (args[0] === "builds" && args[1] === "list" && f.sends.length && !waits) {
        return { data: f.data.map((build) => ({
          ...build, relationships: { ...build.relationships, buildBetaDetail: link },
        })), included: [{ type: "preReleaseVersions", id: "v", attributes: f.release }] };
      }
      return f.store(args);
    };
    await confirmDelivery(journal, store, "42", intent, "IOS", ["staff"], options, async () => {
      assert.equal(journal.read().pending?.IOS, "uploading");
      waits++;
    });
    assert.equal(waits, 1);
    assert.equal(f.sends.length, 1);
    assert.equal(typeof journal.read().pending?.IOS, "object");
  }
});

test("TestFlight propagation only retries reads, never another upload or group assignment", async () => {
  const start = begin(plan);
  const intent = identity(start.pending);
  const journal = memory(start);
  const f = fixture("IOS", intent);
  f.detail.internalBuildState = "READY_FOR_BETA_TESTING";
  let waits = 0;
  await confirmDelivery(journal, f.store, "42", intent, "IOS", ["staff"], options, async () => {
    assert.equal(journal.read().pending?.IOS, "uploading");
    if (++waits === 2) f.detail.internalBuildState = "IN_BETA_TESTING";
  });
  assert.equal(waits, 2);
  assert.equal(f.sends.length, 1);
  assert.equal(typeof journal.read().pending?.IOS, "object");
  const tv = fixture("TV_OS", intent);
  tv.detail.internalBuildState = "PROCESSING";
  await assert.rejects(confirmDelivery(journal, tv.store, "42", intent, "TV_OS", ["staff"], options, async () => {
    assert.ok(++waits < 30);
  }), /processing|testing/);
  assert.equal(tv.sends.length, 1);
  assert.equal(journal.read().pending?.TV_OS, "uploading");
  const recovered = await confirmDelivery(journal, tv.store, "42", intent, "TV_OS", ["staff"], {
    beforeSend: () => assert.fail("recovery cannot publish"),
  }, async () => {
    assert.equal(journal.read().pending?.TV_OS, "uploading");
    tv.detail.internalBuildState = "IN_BETA_TESTING";
  });
  assert.deepEqual(recovered, intent);
  assert.equal(journal.read().pending, null);
  assert.equal(tv.sends.length, 1);
});

test("crash after upload and lost response reconcile without a second upload", () => {
  const start = begin(plan);
  const intent = { ...plan, build: start.floor };
  const journal = memory(start);
  const f = fixture("IOS", intent);
  const attempt = (store: Store) => reconcile(journal, store, "42", intent, "IOS", ["staff"], options);
  assert.throws(() => attempt((args) => {
    const response = f.store(args);
    if (args[0] === "publish") throw new Error("lost response");
    return response;
  }), /lost response/);
  assert.equal(journal.read().pending?.IOS, "uploading");
  assert.throws(() => cancel(journal.read(), intent.build));
  assert.throws(() => attempt(() => { throw new Error("offline"); }));
  assert.throws(() => attempt(fixture("IOS", intent).store), /absent/);
  f.attributes.processingState = "PROCESSING";
  assert.throws(() => attempt(f.store), /processing/);
  f.attributes.processingState = "VALID";
  attempt(f.store);
  assert.equal(f.sends.length, 1);
  assert.equal(journal.read().pending?.TV_OS, "reserved");
  assert.equal(journal.read().baseline.build, "1");
});

test("retrying an interrupted nightly reconciles both platforms and skips the completed range", () => {
  const start = begin({ ...plan, sha: "f".repeat(40) });
  const intent = identity(start.pending);
  const journal = memory(start);
  const ios = fixture("IOS", intent);
  const tv = fixture("TV_OS", intent);
  const attempt = (store: Store) => {
    if (!eligible(journal.read(), intent.sha, () => ["Project.swift"])) return;
    const config = { ...options, notes: testerNotes("• Fixed a playback issue.") };
    reconcile(journal, ios.store, "42", intent, "IOS", ["staff"], config);
    reconcile(journal, store, "42", intent, "TV_OS", ["staff"], config);
  };
  assert.throws(() => attempt((args) => {
    const response = tv.store(args);
    if (args[0] === "publish") throw new Error("interrupted");
    return response;
  }), /interrupted/);
  const partial = journal.read();
  assert.throws(() => reserve(partial, { ...intent, mode: "candidate" }, ["staff"], 2));
  assert.equal(partial.baseline.build, "1");
  assert.equal(partial.pending?.TV_OS, "uploading");
  assert.equal(ledger(JSON.parse(JSON.stringify(partial))).pending?.notes, "• Fixed a playback issue.");
  attempt(tv.store);
  attempt(tv.store);
  assert.deepEqual(journal.read().baseline, intent);
  for (const platform of [ios, tv]) {
    assert.equal(platform.sends.length, 1);
    assert.ok(platform.sends[0].includes("--test-notes"));
  }
});

test("writer conflicts fail before a stale claim can send", () => {
  const state = initial();
  const file = { name: "DELIVERY_STATE", value: JSON.stringify(state) };
  let acknowledged = false;
  const journal = github((method, path, body) => {
    assert.equal(path, "actions/variables/DELIVERY_STATE");
    if (method === "GET") return file;
    assert.equal(method, "PATCH");
    assert.deepEqual(body, { value: JSON.stringify(begin(plan)) });
    if (!acknowledged) throw new Error("503 unavailable");
  });
  const input = journal.read();
  assert.throws(() => journal.save(input, begin(plan)), /503/);
  acknowledged = true;
  assert.throws(() => journal.save(input, begin(plan)), /unconfirmed/);
  file.value = JSON.stringify(begin({ ...plan, mode: "candidate" }));
  assert.throws(() => journal.save(input, begin(plan)), /changed/);
  assert.throws(() => ledger({ ...state, baseline: null }));
});

test("failed tagging keeps the delivered candidate and blocks a full retry", () => {
  const journal = memory(begin({ ...plan, mode: "candidate" }));
  const intent = identity(journal.read().pending);
  const ios = fixture("IOS", intent);
  const tv = fixture("TV_OS", intent);
  const archive = () => {
    reconcile(journal, ios.store, "42", intent, "IOS", ["staff"], options);
    reconcile(journal, tv.store, "42", intent, "TV_OS", ["staff"], options);
  };
  archive();
  const delivered = journal.read();
  requireCandidate(delivered, intent);
  assert.throws(() => reserve(delivered, intent, ["staff"], 2), /candidate reserved/);
  assert.throws(() => reserve(delivered, intent, ["staff"], 2, intent.build), /new version/);
  assert.equal(eligible(delivered, "f".repeat(40), () => assert.fail()), false);
  archive();
  requireCandidate(journal.read(), intent);
  assert.equal(journal.read(), delivered);
  assert.deepEqual([ios.sends.length, tv.sends.length], [1, 1]);
});

test("main advancing after one receipt needs explicit abandonment and a new number", () => {
  const journal = memory(begin({ ...plan, sha: "a".repeat(40) }));
  const intent = identity(journal.read().pending);
  const ios = fixture("IOS", intent);
  const tv = fixture("TV_OS", intent);
  reconcile(journal, ios.store, "42", intent, "IOS", ["staff"], options);
  const partial = journal.read();
  const next = { ...intent, sha: "b".repeat(40) };
  assert.throws(() => eligible(partial, next.sha, () => []), /interrupted/);
  assert.throws(() => reserve(partial, next, ["staff"], 2), /reconcile/);
  assert.throws(() => reconcile(journal, tv.store, "42", intent, "TV_OS", ["staff"], {
    ...options, beforeSend() { throw new Error("main moved"); },
  }), /main moved/);
  assert.equal(journal.read(), partial);
  assert.deepEqual([ios.sends.length, tv.sends.length], [1, 0]);
  const checked: string[] = [];
  const cleared = reject(partial, intent.build, (args) => {
    assert.ok(args.includes("TV_OS") && args.includes(intent.build));
    checked.push(args[1]);
    return { data: [] };
  }, "42");
  assert.deepEqual(checked, ["uploads", "list"]);
  assert.equal(eligible(cleared, next.sha, () => ["Apps/iOS/App.swift"]), true);
  const resumed = reserve(cleared, next, ["staff"], 1);
  assert.deepEqual(reserve(cancel(partial, intent.build), next, ["staff"], 1), resumed);
  assert.deepEqual(resumed.baseline, initial().baseline);
  assert.equal(resumed.floor, allocate(1, intent.build));
  assert.equal(resumed.pending?.IOS, "reserved");
});

test("both exact builds must be released with no rollout or a confirmed complete rollout", () => {
  const start = begin({ ...plan, mode: "candidate" });
  const intent = identity(start.pending);
  const journal = memory(start);
  for (const platform of ["IOS", "TV_OS"] as const) {
    reconcile(journal, fixture(platform, intent).store, "42", intent, platform, ["staff"], options);
  }
  const state = journal.read();
  const status = (tv: string, phased: unknown = null, resources: unknown[] = []): Store => (args) => {
    const id = args[args.indexOf("--platform") + 1];
    return { data: [{ id: `version-${id}`, attributes: { platform: id, versionString: intent.version, appVersionState: id === "IOS" ? "READY_FOR_DISTRIBUTION" : tv },
      relationships: { build: { data: { id } }, appStoreVersionPhasedRelease: { data: id === "IOS" ? null : phased } } }],
      included: [{ type: "builds", id, attributes: { version: intent.build, buildAudienceType: "APP_STORE_ELIGIBLE" } }, ...resources] };
  };
  for (const value of ["WAITING_FOR_REVIEW", "REJECTED", "PENDING_DEVELOPER_RELEASE"]) {
    assert.throws(() => release(state, intent.build, status(value), "42"));
  }
  assert.throws(() => release(state, intent.build, status("READY_FOR_DISTRIBUTION", { id: "halted" }), "42"));
  const link = { type: "appStoreVersionPhasedReleases", id: "rollout" };
  const phase = (phasedReleaseState: string) => ({ ...link, attributes: { phasedReleaseState } });
  const complete = phase("COMPLETE");
  for (const resources of [[], [{ ...complete, id: "other" }], [complete, phase("PAUSED")],
    ...["INACTIVE", "PAUSED", "ACTIVE", "UNKNOWN"].map((value) => [phase(value)])]) {
    assert.throws(() => release(state, intent.build, status("READY_FOR_DISTRIBUTION", link, resources), "42"));
    assert.deepEqual(state.candidate, intent);
  }
  assert.equal(release(state, intent.build, status("READY_FOR_DISTRIBUTION", link, [complete]), "42").candidate, null);
  assert.equal(release(state, intent.build, status("READY_FOR_DISTRIBUTION"), "42").candidate, null);
  const replaced = reserve(state, { ...intent, version: "4.0.1" }, ["staff"], 2, intent.build);
  assert.throws(() => requireCandidate(replaced, intent));
  assert.throws(() => reserve(replaced, plan, ["staff"], 3));
  assert.throws(() => cancel(replaced, intent.build));
  assert.equal(cancel(replaced, replaced.floor).candidate, null);
});
