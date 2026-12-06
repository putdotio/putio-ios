import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmod, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

import { parse } from "yaml";

type Env = Readonly<Record<string, string>>;
type Step = Readonly<{
  id?: string;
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
  if?: string;
  environment?: string;
  env?: Env;
  strategy?: { matrix?: { include?: { config?: string }[] } };
  steps?: Step[];
}>;
type Workflow = Readonly<{
  on: Record<string, { inputs?: Record<string, { default?: unknown }> }>;
  concurrency?: { group?: string; "cancel-in-progress"?: boolean };
  env?: Env;
  jobs: Record<string, Job>;
}>;

const load = async (name: string): Promise<Workflow> =>
  parse(await readFile(new URL(`../.github/workflows/${name}`, import.meta.url), "utf8")) as Workflow;

const beta = await load("beta.yml");
const listing = await load("screenshots.yml");
const submit = await load("submit.yml");
const deliveryRef = await load("delivery-ref.yml");
const betaSteps = beta.jobs.archive?.steps ?? [];
const listingSteps = listing.jobs.listing?.steps ?? [];
const attachSteps = submit.jobs.attach?.steps ?? [];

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
  for (const [file, workflow] of [["beta.yml", beta], ["screenshots.yml", listing], ["submit.yml", submit]] as const) {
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

test("a submit dry run attaches and submits nothing", () => {
  assert.equal(submit.on.workflow_dispatch?.inputs?.dry_run?.default, true);
  const preview = attachSteps.find((step) => /app-store\.ts attach .*--dry-run/.test(step.run ?? ""));
  assert.equal(preview?.if, "inputs.dry_run");
  const writes = Object.entries(submit.jobs).flatMap(([name, job]) =>
    (job.steps ?? []).filter((step) => /--confirm/.test(step.run ?? "")).map((step) => ({ job, name, step })),
  );
  assert.deepEqual(writes.map(({ name }) => name), ["attach", "submit"]);
  for (const { job, name, step } of writes) {
    assert.ok([step.if, job.if].includes("${{ !inputs.dry_run }}"), `${name} ${step.name}`);
  }
});

test("both platforms pass strict validation before either submits", () => {
  const platforms = ["Config/AppStore.json", "Config/AppStore.tvOS.json"];
  for (const name of ["attach", "submit"]) {
    assert.deepEqual(submit.jobs[name]?.strategy?.matrix?.include?.map((leg) => leg.config), platforms, name);
  }
  assert.equal(submit.jobs.submit?.needs, "attach");
  assert.equal(submit.jobs.submit?.if, "${{ !inputs.dry_run }}", "a status function would let a failed leg submit");
});

const fakeGh = `#!/bin/bash
echo "$*" >> "$GH_LOG"
case "$2" in
  */branches/*) echo "$FAKE_HEAD" ;;
  */actions/workflows/ci-next.yml/runs*) echo "$FAKE_PASSED" ;;
  *) exit 1 ;;
esac
`;

const stepRunner = async (t: test.TestContext, script: string) => {
  const dir = await mkdtemp(join(tmpdir(), "putio-delivery-step-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await writeFile(join(dir, "gh"), fakeGh);
  await chmod(join(dir, "gh"), 0o755);
  await writeFile(join(dir, "step.sh"), script);
  const read = (file: string) => readFile(join(dir, file), "utf8");
  return async (env: Env) => {
    for (const file of ["gh.log", "output"]) await writeFile(join(dir, file), "");
    const result = spawnSync("bash", ["--noprofile", "--norc", "-eo", "pipefail", join(dir, "step.sh")], {
      encoding: "utf8",
      env: { ...env, PATH: `${dir}:${process.env.PATH}`, GH_LOG: join(dir, "gh.log"), GITHUB_OUTPUT: join(dir, "output") },
    });
    assert.equal(result.error, undefined, "bash must be installed");
    return { status: result.status, stderr: result.stderr, calls: await read("gh.log"), output: await read("output") };
  };
};

const deliveryBranches = ["refs/heads/next", "refs/heads/main"];
const refusedRefs = ["refs/heads/feature/flip", "refs/heads/legacy", "refs/heads/mainline", "refs/tags/v4.0.0", "refs/pull/7/merge"];

test("the delivery ref gate admits either delivery branch name at its head and refuses every other ref", async (t) => {
  const gate = deliveryRef.jobs.validate?.steps?.find((step) => step.id === "validate");
  assert.equal(gate?.env?.RUN_REF, "${{ github.ref }}");
  assert.equal(gate?.env?.RUN_SHA, "${{ github.sha }}");
  const sha = "a".repeat(40);
  const execute = await stepRunner(t, gate?.run ?? "");
  const validate = (ref: string, head = sha) =>
    execute({
      GH_TOKEN: "test-token",
      GITHUB_REPOSITORY: "putdotio/putio-ios",
      EXPECTED_SHA: sha,
      VERSION: "4.0.0",
      RUN_REF: ref,
      RUN_SHA: sha,
      FAKE_HEAD: head,
      FAKE_PASSED: "1",
    });

  for (const ref of deliveryBranches) {
    const branch = ref.replace("refs/heads/", "");
    const run = await validate(ref);
    assert.equal(run.status, 0, `${ref}: ${run.stderr}`);
    assert.match(run.calls, new RegExp(`^api repos/putdotio/putio-ios/branches/${branch} --jq \\.commit\\.sha$`, "m"), ref);
    assert.equal(run.output, `sha=${sha}\n`, ref);

    const moved = await validate(ref, "b".repeat(40));
    assert.equal(moved.status, 1, ref);
    assert.match(moved.stderr, new RegExp(`^${branch} moved to b{40} after this run started$`, "m"), ref);
    assert.equal(moved.output, "", ref);
  }

  for (const ref of refusedRefs) {
    const run = await validate(ref);
    assert.equal(run.status, 1, ref);
    assert.match(run.stderr, /^Delivery runs only from the protected delivery branch, not /m, ref);
    assert.equal(run.calls, "", `${ref} asks GitHub nothing`);
    assert.equal(run.output, "", ref);
  }
});

test("Submit runs only from either delivery branch name, and the release Environment loads only after that check", async (t) => {
  const gate = submit.jobs.inputs;
  assert.equal(gate?.environment, undefined);
  const step = gate?.steps?.find((value) => value.env?.RUN_REF !== undefined);
  assert.equal(step?.env?.RUN_REF, "${{ github.ref }}");
  const execute = await stepRunner(t, step?.run ?? "");
  const check = (ref: string) => execute({ RUN_REF: ref, VERSION: "4.0.0", BUILD_NUMBER: "261205.2112" });
  for (const ref of deliveryBranches) {
    const run = await check(ref);
    assert.equal(run.status, 0, `${ref}: ${run.stderr}`);
  }
  for (const ref of refusedRefs) {
    const run = await check(ref);
    assert.equal(run.status, 1, ref);
    assert.match(run.stderr, /^Submit runs only from the protected delivery branch, not /m, ref);
  }

  const released = Object.entries(submit.jobs).filter(([, job]) => job.environment === "release");
  assert.deepEqual(released.map(([name]) => name), ["attach", "submit"]);
  assert.equal(submit.jobs.attach?.needs, "inputs");
});

test("Store listing and Submit queue on one lock and never cancel each other", () => {
  for (const workflow of [listing, submit]) assert.deepEqual(workflow.concurrency, { group: "store-next", "cancel-in-progress": false });
});
