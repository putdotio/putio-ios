import assert from "node:assert/strict";
import test from "node:test";
import { allocate, deliver, groupIDs, identity, inspect, type Identity, type Platform, type Store } from "./beta-delivery.ts";

const plan = identity({ mode: "nightly", sha: "e".repeat(40), version: "4.0.0", build: "301234.1.0" });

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

test("only both confirmed platforms complete the same distribution", () => {
  for (const mode of ["candidate", "nightly"] as const) {
    const intent = { ...plan, mode };
    for (const platform of ["IOS", "TV_OS"] as const) {
      const { store, sends } = fixture(platform, intent);
      assert.equal(deliver(store, "42", platform, intent, ["staff"], "app.ipa"), platform);
      assert.ok(sends[0].includes("--notify"));
      assert.throws(() => deliver(store, "42", platform, intent, ["staff"], "app.ipa"), /reconcile/);
      assert.equal(sends.length, 1);
      assert.throws(() => inspect(store, "42", platform, { ...intent, mode: mode === "nightly" ? "candidate" : "nightly" }, ["staff"]));
    }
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
    const f = fixture("IOS", plan);
    corrupt(f);
    assert.throws(() => deliver(f.store, "42", "IOS", plan, ["staff"], "app.ipa"));
    assert.equal(f.sends.length, 1);
  }
});
