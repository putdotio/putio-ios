import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

import { parse } from "yaml";

type Env = Readonly<Record<string, string>>;
type Step = Readonly<{
  name?: string;
  if?: string;
  uses?: string;
  run?: string;
  with?: Record<string, unknown>;
  env?: Env;
}>;
type Job = Readonly<{
  uses?: string;
  needs?: string | string[];
  environment?: string;
  env?: Env;
  steps?: Step[];
}>;
type Workflow = Readonly<{
  on: Record<string, { inputs?: Record<string, { default?: unknown }> }>;
  env?: Env;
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

test("the App Review demo account reaches only the step that applies the listing", () => {
  const reached: string[] = [];
  for (const [file, workflow] of [["beta.yml", beta], ["screenshots.yml", listing]] as const) {
    const scopes: [string, Env | undefined][] = [[file, workflow.env]];
    for (const [name, job] of Object.entries(workflow.jobs)) {
      scopes.push([`${file} ${name}`, job.env]);
      for (const step of job.steps ?? []) scopes.push([`${file} ${name} ${step.name}`, step.env]);
    }
    for (const [scope, env] of scopes) {
      if (Object.keys(env ?? {}).some((key) => key.startsWith("APP_REVIEW_DEMO_ACCOUNT_"))) reached.push(scope);
    }
  }
  const apply = listingSteps.find((step) => /app-store\.ts apply /.test(step.run ?? ""));
  assert.deepEqual(reached, [`screenshots.yml listing ${apply?.name}`]);
  assert.deepEqual(Object.keys(apply?.env ?? {}).filter((key) => key.startsWith("APP_REVIEW_")), [
    "APP_REVIEW_DEMO_ACCOUNT_NAME",
    "APP_REVIEW_DEMO_ACCOUNT_PASSWORD",
  ]);
});
