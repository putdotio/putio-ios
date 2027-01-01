import assert from "node:assert/strict";
import { spawnSync, type SpawnSyncReturns } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

import { parse } from "yaml";

type Job = Readonly<{
  name?: string;
  if?: string;
  needs?: readonly string[];
  "runs-on": string;
  steps: readonly Readonly<{ id?: string; name?: string; if?: string; run?: string; env?: Readonly<Record<string, string>> }>[];
}>;

const ci = parse(await readFile(new URL("../.github/workflows/ci.yml", import.meta.url), "utf8")) as Readonly<{
  on: Readonly<Record<string, unknown>>;
  concurrency: Readonly<Record<string, string>>;
  jobs: Readonly<Record<string, Job>>;
}>;
const { verify, ...macJobs } = ci.jobs;

test("CI runs for pull requests into main, delivery and dispatches, never for a push", () => {
  assert.deepEqual(ci.on, { pull_request: { branches: ["main"] }, workflow_call: null, workflow_dispatch: null });
});

test("a pull request runs only verify, and every other run adds the Mac jobs", () => {
  assert.deepEqual(Object.keys(macJobs), ["checks", "tvos", "ios", "dead-code", "build"]);
  for (const [name, job] of Object.entries(macJobs)) assert.equal(job.if, "github.event_name != 'pull_request'", name);
  assert.match(verify?.["runs-on"] ?? "", /^ubuntu-/);
});

test("a new push cancels the stale pull request run and nothing else", () => {
  assert.equal(ci.concurrency.group, "main-ci-${{ github.event.pull_request.number || github.run_id }}");
  assert.equal(ci.concurrency["cancel-in-progress"], "${{ github.event_name == 'pull_request' }}");
});

test("outside a pull request verify fails unless every Mac job passed", () => {
  assert.equal(verify?.name, undefined, "the job id is the check name");
  assert.equal(verify.if, "always()", "a skipped or failed Mac job must still report");
  assert.deepEqual([...(verify.needs ?? [])].sort(), Object.keys(macJobs).sort());

  const step = verify.steps[0];
  assert.equal(step?.if, "github.event_name != 'pull_request'");
  assert.equal(step.env?.NEEDS, "${{ toJSON(needs) }}");
  const gate = (ios: string) =>
    spawnSync("bash", ["-e", "-c", step.run ?? ""], {
      env: { PATH: process.env.PATH, NEEDS: JSON.stringify({ build: { result: "success" }, ios: { result: ios } }) },
    }).status;
  assert.equal(gate("success"), 0);
  for (const blocked of ["failure", "cancelled", "skipped"]) assert.equal(gate(blocked), 1, blocked);
});

test("verify reports the PutioDomain verdict from the background run", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "putio-domain-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const start = verify?.steps.find((step) => step.id === "domain")?.run ?? "";
  const finish = verify?.steps.find((step) => step.name === "Test PutioDomain on Linux");
  assert.equal(finish?.if, "${{ !cancelled() && steps.domain.outcome == 'success' }}");
  for (const status of [0, 1]) {
    await writeFile(join(dir, "docker"), `#!/bin/sh\necho tests ran\nexit ${status}\n`, { mode: 0o755 });
    await rm(join(dir, "domain.status"), { force: true });
    const verdict: SpawnSyncReturns<string> = spawnSync("bash", ["-e", "-c", `${start}\n${finish?.run}`], {
      encoding: "utf8",
      timeout: 20_000,
      env: { PATH: `${dir}:${process.env.PATH}`, RUNNER_TEMP: dir, SWIFT_IMAGE: "swift" },
    });
    assert.equal(verdict.status, status);
    assert.equal(verdict.stdout, "tests ran\n");
  }
});

test("the profile decode test runs on macOS", () => {
  const runs = macJobs.checks?.steps.map((step) => step.run);
  assert.ok(runs?.includes("node --test scripts/check-signing-profile.test.ts"), "security and plutil exist only on macOS");
});
