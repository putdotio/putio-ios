import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

import { parse } from "yaml";

type Step = Readonly<{ name?: string; id?: string; if?: string; run?: string; env?: Record<string, string> }>;
type Job = Readonly<{
  needs?: string;
  environment?: string;
  permissions?: Record<string, string>;
  strategy?: { "max-parallel"?: number; matrix?: { include?: Record<string, string>[] } };
  steps?: Step[];
}>;
type Workflow = Readonly<{
  on: Record<string, { inputs?: Record<string, { required?: boolean; default?: unknown; type?: string }> }>;
  permissions: Record<string, string>;
  concurrency: Record<string, unknown>;
  env: Record<string, string>;
  jobs: Record<string, Job>;
}>;

const workflow = parse(await readFile(new URL("../.github/workflows/screenshots.yml", import.meta.url), "utf8")) as Workflow;
const validate = workflow.jobs.validate;
const listing = workflow.jobs.listing;
assert.ok(validate && listing);
const steps = listing.steps ?? [];

test("the store listing starts only by hand and defaults to a dry run", () => {
  assert.deepEqual(Object.keys(workflow.on), ["workflow_dispatch"]);
  const inputs = workflow.on.workflow_dispatch?.inputs ?? {};
  assert.equal(inputs.expected_sha?.required, true);
  assert.equal(inputs.version?.required, true);
  assert.equal(inputs.dry_run?.type, "boolean");
  assert.equal(inputs.dry_run?.default, true);
  assert.deepEqual(workflow.permissions, { contents: "read" });
  assert.equal(workflow.concurrency["cancel-in-progress"], false);
  assert.equal(workflow.env.ASC_TELEMETRY_DISABLED, "1");
});

test("the listing runs from the verified head of next, one app at a time", () => {
  assert.equal(validate.environment, undefined, "the ref check holds no release secret");
  assert.match(validate.steps?.find((step) => step.id === "dispatch")?.run ?? "", /node scripts\/beta\.ts check-ref/);
  assert.equal(listing.needs, "validate");
  assert.equal(listing.environment, "release");
  assert.equal(listing.strategy?.["max-parallel"], 1);
  assert.deepEqual(
    listing.strategy?.matrix?.include?.map((entry) => entry.config),
    ["Config/AppStore.json", "Config/AppStore.tvOS.json"],
  );
});

test("a dry run changes nothing in App Store Connect", () => {
  for (const step of steps.filter((step) => /--confirm/.test(step.run ?? ""))) {
    assert.equal(step.if, "${{ !inputs.dry_run }}", step.name);
  }
  const preview = steps.find((step) => /screenshots .*--dry-run/.test(step.run ?? ""));
  assert.equal(preview?.if, "inputs.dry_run");
});

test("the version exists before its screenshots replace the set", () => {
  const apply = steps.findIndex((step) => /app-store\.ts apply .*--confirm/.test(step.run ?? ""));
  const upload = steps.findIndex((step) => /app-store\.ts screenshots .*--confirm/.test(step.run ?? ""));
  assert.ok(apply >= 0 && upload > apply);
});

test("only App Store Connect steps receive the API key", () => {
  for (const step of steps) {
    const usesKey = step.env?.ASC_PRIVATE_KEY !== undefined;
    assert.equal(usesKey, /node scripts\/app-store\.ts/.test(step.run ?? ""), step.name);
  }
});
