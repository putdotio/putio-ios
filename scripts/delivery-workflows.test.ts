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

const load = async (name: string): Promise<Workflow> =>
  parse(await readFile(new URL(`../.github/workflows/${name}`, import.meta.url), "utf8")) as Workflow;

const beta = await load("beta.yml");
const listing = await load("screenshots.yml");
const betaSteps = beta.jobs.archive?.steps ?? [];
const listingSteps = listing.jobs.listing?.steps ?? [];

test("a beta dry run uploads nothing, and only the uploads skip", () => {
  assert.equal(beta.on.workflow_dispatch?.inputs?.dry_run?.default, true);
  const uploads = betaSteps.filter((step) => /asc publish|upload-dsyms/.test(step.run ?? ""));
  assert.equal(uploads.length, 2);
  assert.deepEqual(betaSteps.filter((step) => /inputs\.dry_run/.test(step.if ?? "")), uploads);
  for (const upload of uploads) assert.equal(upload.if, "${{ !inputs.dry_run }}", upload.name);
});

test("a listing dry run changes nothing in App Store Connect", () => {
  assert.equal(listing.on.workflow_dispatch?.inputs?.dry_run?.default, true);
  const writes = listingSteps.filter((step) => /--confirm/.test(step.run ?? ""));
  assert.equal(writes.length, 2);
  for (const step of writes) assert.equal(step.if, "${{ !inputs.dry_run }}", step.name);
  const preview = listingSteps.find((step) => /screenshots .*--dry-run/.test(step.run ?? ""));
  assert.equal(preview?.if, "inputs.dry_run");
});

test("the listing version exists before its screenshots replace the set", () => {
  const apply = listingSteps.findIndex((step) => /app-store\.ts apply .*--confirm/.test(step.run ?? ""));
  const upload = listingSteps.findIndex((step) => /app-store\.ts screenshots .*--confirm/.test(step.run ?? ""));
  assert.ok(apply >= 0 && upload > apply);
});

test("the release Environment loads only after the ref gate, for the SHA it validated", () => {
  for (const [file, workflow] of [["beta.yml", beta], ["screenshots.yml", listing]] as const) {
    const gate = Object.keys(workflow.jobs).find((name) => workflow.jobs[name]?.uses === "./.github/workflows/delivery-ref.yml");
    assert.ok(gate, file);
    const released = Object.entries(workflow.jobs).filter(([, job]) => job.environment === "release");
    assert.ok(released.length > 0, file);
    for (const [name, job] of released) {
      assert.ok([job.needs].flat().includes(gate), `${file} ${name}`);
      const checkout = job.steps?.find((step) => /actions\/checkout@/.test(step.uses ?? ""));
      assert.equal(checkout?.with?.ref, `\${{ needs.${gate}.outputs.sha }}`, `${file} ${name}`);
    }
  }
});
