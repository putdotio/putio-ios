import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import test from "node:test";

import { parse } from "yaml";

type Job = Readonly<{
  name: string;
  if?: string;
  needs?: readonly string[];
  "runs-on": string;
  steps: readonly Readonly<{ run?: string; env?: Readonly<Record<string, string>> }>[];
}>;

const ci = parse(await readFile(new URL("../.github/workflows/ci.yml", import.meta.url), "utf8")) as Readonly<{
  on: Readonly<Record<string, unknown>>;
  concurrency: Readonly<Record<string, string>>;
  jobs: Readonly<Record<string, Job>>;
}>;
const { result, ...lanes } = ci.jobs;
const linux = ["tooling", "linux"];
const fullRunOnly = "github.event_name != 'pull_request'";

test("CI runs for pull requests into main, delivery and dispatches, never for a push", () => {
  assert.deepEqual(ci.on, { pull_request: { branches: ["main"] }, workflow_call: null, workflow_dispatch: null });
});

test("a pull request runs the Linux jobs and every other run adds the Mac jobs", () => {
  for (const [name, job] of Object.entries(lanes)) {
    assert.equal(job.if, linux.includes(name) ? undefined : fullRunOnly, name);
    assert.equal(job["runs-on"].startsWith("ubuntu-"), linux.includes(name), name);
  }
  assert.deepEqual(Object.keys(lanes), [...linux, "checks", "tvos", "ios", "dead-code", "build"]);
});

test("a new push cancels the stale pull request run and nothing else", () => {
  assert.equal(ci.concurrency.group, "main-ci-${{ github.event.pull_request.number || github.run_id }}");
  assert.equal(ci.concurrency["cancel-in-progress"], "${{ github.event_name == 'pull_request' }}");
});

test("CI result needs every job, and only a pull request may skip one", () => {
  assert.equal(result?.name, "CI result");
  assert.equal(result.if, "always()", "a failed or cancelled job must still report");
  assert.deepEqual([...(result.needs ?? [])].sort(), Object.keys(lanes).sort());

  const step = result.steps[0];
  assert.equal(step?.env?.NEEDS, "${{ toJSON(needs) }}");
  assert.equal(step.env.MAY_SKIP, "${{ github.event_name == 'pull_request' }}");
  const gate = (maySkip: boolean, ios: string) =>
    spawnSync("bash", ["-e", "-c", step.run ?? "exit 9"], {
      encoding: "utf8",
      env: {
        PATH: process.env.PATH,
        MAY_SKIP: String(maySkip),
        NEEDS: JSON.stringify({ tooling: { result: "success", outputs: {} }, ios: { result: ios, outputs: {} } }),
      },
    }).status;
  for (const maySkip of [true, false]) {
    assert.equal(gate(maySkip, "success"), 0);
    for (const blocked of ["failure", "cancelled"]) assert.equal(gate(maySkip, blocked), 1, blocked);
  }
  assert.equal(gate(true, "skipped"), 0);
  assert.equal(gate(false, "skipped"), 1, "a full run with a skipped job is no pass");
});

test("the profile decode test runs on macOS", () => {
  const runs = lanes.checks?.steps.map((step) => step.run);
  assert.ok(runs?.includes("node --test scripts/check-signing-profile.test.ts"), "security and plutil exist only on macOS");
});
