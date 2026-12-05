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

const workflow = parse(await readFile(new URL("../.github/workflows/beta.yml", import.meta.url), "utf8")) as Workflow;
const steps = workflow.jobs.archive?.steps ?? [];

test("a dry run uploads nothing, and only the uploads skip", () => {
  assert.equal(workflow.on.workflow_dispatch?.inputs?.dry_run?.default, true);
  const uploads = steps.filter((step) => /asc publish|upload-dsyms/.test(step.run ?? ""));
  assert.equal(uploads.length, 2);
  assert.deepEqual(steps.filter((step) => /inputs\.dry_run/.test(step.if ?? "")), uploads);
  for (const upload of uploads) assert.equal(upload.if, "${{ !inputs.dry_run }}", upload.name);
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
