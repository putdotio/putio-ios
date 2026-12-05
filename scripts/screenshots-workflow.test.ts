import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

import { parse } from "yaml";

type Step = Readonly<{ name?: string; if?: string; uses?: string; run?: string; with?: Record<string, unknown> }>;
type Job = Readonly<{ uses?: string; needs?: string | string[]; environment?: string; steps?: Step[] }>;
type Workflow = Readonly<{
  on: Record<string, { inputs?: Record<string, { default?: unknown }> }>;
  jobs: Record<string, Job>;
}>;

const workflow = parse(await readFile(new URL("../.github/workflows/screenshots.yml", import.meta.url), "utf8")) as Workflow;
const steps = workflow.jobs.listing?.steps ?? [];

test("a dry run changes nothing in App Store Connect", () => {
  assert.equal(workflow.on.workflow_dispatch?.inputs?.dry_run?.default, true);
  const writes = steps.filter((step) => /--confirm/.test(step.run ?? ""));
  assert.equal(writes.length, 2);
  for (const step of writes) assert.equal(step.if, "${{ !inputs.dry_run }}", step.name);
  const preview = steps.find((step) => /screenshots .*--dry-run/.test(step.run ?? ""));
  assert.equal(preview?.if, "inputs.dry_run");
});

test("the version exists before its screenshots replace the set", () => {
  const apply = steps.findIndex((step) => /app-store\.ts apply .*--confirm/.test(step.run ?? ""));
  const upload = steps.findIndex((step) => /app-store\.ts screenshots .*--confirm/.test(step.run ?? ""));
  assert.ok(apply >= 0 && upload > apply);
});

test("the release Environment loads only after the ref gate, for the SHA it validated", () => {
  const gate = Object.keys(workflow.jobs).find((name) => workflow.jobs[name]?.uses === "./.github/workflows/delivery-ref.yml");
  assert.ok(gate);
  const released = Object.entries(workflow.jobs).filter(([, job]) => job.environment === "release");
  assert.ok(released.length > 0);
  for (const [name, job] of released) {
    assert.ok([job.needs].flat().includes(gate), name);
    const checkout = job.steps?.find((step) => /actions\/checkout@/.test(step.uses ?? ""));
    assert.equal(checkout?.with?.ref, `\${{ needs.${gate}.outputs.sha }}`, name);
  }
});
