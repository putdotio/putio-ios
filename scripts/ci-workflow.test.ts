import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmod, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

import picomatch from "picomatch";
import { parse } from "yaml";

type RecordValue = Record<string, unknown>;

const workflowUrl = (name: string): URL =>
  new URL(`../.github/workflows/${name}`, import.meta.url);

const asRecord = (value: unknown, context: string): RecordValue => {
  assert.equal(typeof value, "object", `${context} must be an object`);
  assert.notEqual(value, null, `${context} must not be null`);
  assert.equal(Array.isArray(value), false, `${context} must not be an array`);
  return value as RecordValue;
};

const recordAt = (record: RecordValue, key: string, context: string): RecordValue =>
  asRecord(record[key], `${context}.${key}`);

const arrayAt = (record: RecordValue, key: string, context: string): readonly unknown[] => {
  const value = record[key];
  assert.equal(Array.isArray(value), true, `${context}.${key} must be an array`);
  return value as readonly unknown[];
};

const stringAt = (record: RecordValue, key: string, context: string): string => {
  const value = record[key];
  assert.equal(typeof value, "string", `${context}.${key} must be a string`);
  return value as string;
};

const loadWorkflow = async (name: string): Promise<RecordValue> =>
  asRecord(parse(await readFile(workflowUrl(name), "utf8")) as unknown, name);

test("CI runs only for pull requests into and pushes to main", async () => {
  const workflow = await loadWorkflow("ci.yml");
  assert.equal(workflow.name, "CI");
  assert.match(stringAt(workflow, "run-name", "ci.yml"), /^CI/);

  const triggers = recordAt(workflow, "on", "ci.yml");
  const pullRequest = recordAt(triggers, "pull_request", "ci.yml.on");
  assert.deepEqual(arrayAt(pullRequest, "branches", "ci.yml.on.pull_request"), ["main"]);

  assert.deepEqual(
    arrayAt(pullRequest, "types", "ci.yml.on.pull_request"),
    ["opened", "synchronize", "reopened"],
    "a closing pull request must not cancel the run that verifies its head",
  );

  const push = recordAt(triggers, "push", "ci.yml.on");
  assert.deepEqual(arrayAt(push, "branches", "ci.yml.on.push"), ["main"]);
});

test("CI result passes only when every lane passed or was skipped", async (t) => {
  const workflow = await loadWorkflow("ci.yml");
  const jobs = recordAt(workflow, "jobs", "ci.yml");
  const result = recordAt(jobs, "result", "ci.yml.jobs");
  assert.equal(result.name, "CI result");
  assert.equal(result.if, "always()", "a failed or cancelled lane must still report");
  const lanes = Object.keys(jobs).filter((job) => job !== "result" && job !== "prune-caches");
  assert.deepEqual([...arrayAt(result, "needs", "result")].sort(), lanes.sort(), "CI result needs every lane");

  const step = stepIn(workflow, "result", (value) => typeof value.run === "string");
  assert.equal(recordAt(step, "env", "result step").NEEDS, "${{ toJSON(needs) }}");
  const gate = await stepRunner(t, stringAt(step, "run", "result step"));
  const check = (results: Record<string, string>) =>
    gate({
      PATH: process.env.PATH ?? "",
      NEEDS: JSON.stringify(
        Object.fromEntries(Object.entries(results).map(([job, value]) => [job, { result: value, outputs: {} }])),
      ),
    });

  assert.equal((await check({ changes: "success", tooling: "success", ios: "skipped" })).status, 0);
  assert.equal((await check({ changes: "skipped", tooling: "skipped" })).status, 0);
  for (const blocked of ["failure", "cancelled"]) {
    const run = await check({ changes: "success", tooling: "success", ios: blocked });
    assert.equal(run.status, 1, blocked);
  }
});

type GitHubContext = Readonly<{
  event_name: string;
  ref: string;
  ref_name?: string;
  base_ref?: string;
  repository?: string;
  token?: string;
  run_id: string;
  event: { pull_request?: { number: number }; before?: string; head_commit?: { tree_id: string } };
}>;

// Covers the expression subset these concurrency settings and conditions use
// (`github.*`, quoted strings, `==`, `!=`, `&&`, `||`, `!`, and `cancelled()`,
// which is false here). Property access is null-safe, as in GitHub expressions.
const evaluate = (
  value: unknown,
  github: GitHubContext,
  needs: Record<string, { outputs?: Record<string, string> }> = {},
): unknown => {
  if (typeof value !== "string") return value;
  const run = (expression: string): unknown => {
    assert.match(expression, /^(?:[\w.\-\s'=!&|]|cancelled\(\))+$/, `unsupported expression: ${expression}`);
    const bracketed = expression.replace(/\.([A-Za-z_][\w-]*-[\w-]*)/g, '?.["$1"]');
    const nullSafe = bracketed.replace(/(\w)\.(?=\w)/g, "$1?.");
    return new Function("github", "needs", "cancelled", `return (${nullSafe});`)(github, needs, () => false) as unknown;
  };
  const whole = /^\$\{\{([^}]*)\}\}$/.exec(value);
  if (whole) return run(whole[1] ?? "");
  return value.replace(/\$\{\{([^}]*)\}\}/g, (_, expression: string) => String(run(expression)));
};

const runs = (
  condition: unknown,
  github: GitHubContext,
  needs: Record<string, { outputs?: Record<string, string> }> = {},
): unknown => {
  if (condition === undefined) return true;
  const text = String(condition);
  return evaluate(text.includes("${{") ? text : `\${{ ${text} }}`, github, needs);
};

const pushTo = (branch: string): GitHubContext => ({
  event_name: "push",
  ref: `refs/heads/${branch}`,
  ref_name: branch,
  repository: "putdotio/putio-ios",
  token: "test-token",
  run_id: "1",
  event: {},
});

const pullRequestInto = (base: string): GitHubContext => ({
  ...pushTo(base),
  event_name: "pull_request",
  ref: "refs/pull/7/merge",
  ref_name: "7/merge",
  base_ref: base,
  event: { pull_request: { number: 7 } },
});

const dispatchOn = (branch: string): GitHubContext => ({ ...pushTo(branch), event_name: "workflow_dispatch" });

test("CI cancels a stale pull request run but never a push to main", async () => {
  const workflow = await loadWorkflow("ci.yml");
  const concurrency = recordAt(workflow, "concurrency", "ci.yml");
  const settle = (github: GitHubContext) => ({
    group: evaluate(concurrency.group, github),
    cancelInProgress: evaluate(concurrency["cancel-in-progress"], github),
  });
  const push = (runId: string) =>
    settle({ event_name: "push", ref: "refs/heads/main", run_id: runId, event: {} });
  const pullRequest = (runId: string, ref = "refs/pull/7/merge") =>
    settle({ event_name: "pull_request", ref, run_id: runId, event: { pull_request: { number: 7 } } });

  // A shared group would let a later push cancel, or replace while queued, an
  // earlier one, so that merged commit would get no result of its own.
  assert.notEqual(push("1").group, push("2").group);
  assert.notEqual(push("1").group, pullRequest("2").group);
  assert.equal(pullRequest("3").group, pullRequest("4").group);
  assert.equal(pullRequest("4").cancelInProgress, true);
});

test("each macOS job of a push to main queues behind the running push's same job", async () => {
  const jobs = recordAt(await loadWorkflow("ci.yml"), "jobs", "ci.yml");
  const groups: unknown[] = [];
  for (const job of ["checks", "tvos", "ios", "dead-code", "build"]) {
    const concurrency = recordAt(recordAt(jobs, job, "jobs"), "concurrency", job);
    assert.equal(concurrency["cancel-in-progress"], undefined, `${job} never cancels a running push`);
    const group = (event_name: string, run_id: string) =>
      evaluate(concurrency.group, { event_name, ref: "refs/heads/main", run_id, event: {} });
    assert.equal(group("push", "1"), group("push", "2"), job);
    assert.notEqual(group("pull_request", "1"), group("pull_request", "2"), job);
    assert.notEqual(group("workflow_dispatch", "1"), group("push", "1"), job);
    groups.push(group("push", "1"), group("pull_request", "1"));
  }
  assert.equal(new Set(groups).size, groups.length, "lanes never share a group");
});

const stepIn = (workflow: RecordValue, job: string, match: (step: RecordValue) => boolean): RecordValue => {
  const steps = arrayAt(recordAt(recordAt(workflow, "jobs", "ci.yml"), job, "jobs"), "steps", job);
  const step = steps.map((value) => asRecord(value, `${job} step`)).find(match);
  assert.ok(step, `${job} must have the step`);
  return step;
};

const stepEnv = (step: RecordValue, github: GitHubContext): Record<string, string> =>
  Object.fromEntries(
    Object.entries(recordAt(step, "env", "step")).map(([key, value]) => [key, String(evaluate(value, github) ?? "")]),
  );

const fakeGh = `#!/bin/bash
echo "$*" >> "$GH_LOG"
echo "$FAKE_HEAD_SHA"
`;

const fakeApiGh = `#!/bin/bash
echo "$*" >> "$GH_LOG"
body="$(jq -c --arg path "$2" '.[$path] // empty' <<< "$FAKE_API")"
[[ -n "$body" ]] || exit 1
if [[ "$3" == --jq ]]; then jq -r "$4" <<< "$body"; else echo "$body"; fi
`;

const stepRunner = async (t: test.TestContext, script: string, gh = fakeGh) => {
  const dir = await mkdtemp(join(tmpdir(), "putio-ci-step-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await writeFile(join(dir, "gh"), gh);
  await chmod(join(dir, "gh"), 0o755);
  await writeFile(join(dir, "step.sh"), script);
  const read = (file: string) => readFile(join(dir, file), "utf8");
  return async (env: Record<string, string>) => {
    for (const file of ["gh.log", "output"]) await writeFile(join(dir, file), "");
    const result = spawnSync("bash", ["--noprofile", "--norc", "-e", join(dir, "step.sh")], {
      encoding: "utf8",
      env: { ...env, PATH: `${dir}:${process.env.PATH}`, GH_LOG: join(dir, "gh.log"), GITHUB_OUTPUT: join(dir, "output") },
    });
    assert.equal(result.error, undefined, "bash must be installed");
    return { status: result.status, stderr: result.stderr, calls: await read("gh.log"), output: await read("output") };
  };
};

test("only a push looks up the last verified push on main", async (t) => {
  const step = stepIn(await loadWorkflow("ci.yml"), "changes", (value) => value.id === "base");
  const verified = "a".repeat(40);
  const lookup = await stepRunner(t, stringAt(step, "run", "base"));

  assert.equal(runs(step.if, pushTo("main")), true);
  assert.equal(runs(step.if, pullRequestInto("main")), false, "paths-filter diffs a pull request through the API");
  assert.equal(runs(step.if, dispatchOn("main")), false, "a dispatch classifies no paths");

  const run = await lookup({ ...stepEnv(step, pushTo("main")), FAKE_HEAD_SHA: verified });
  assert.equal(run.status, 0, run.stderr);
  assert.match(
    run.calls,
    /^api repos\/putdotio\/putio-ios\/actions\/workflows\/ci\.yml\/runs\?branch=main&event=push&status=success&per_page=1 /,
  );
  assert.equal(run.output, `sha=${verified}\n`);

  const firstPush = await lookup({ ...stepEnv(step, pushTo("main")), FAKE_HEAD_SHA: "" });
  assert.equal(firstPush.output, "all=true\n", "a branch with no verified push runs every lane");
});

test("a push skips Checks and a test lane that passed on its tree in a pull request run", async (t) => {
  const workflow = await loadWorkflow("ci.yml");
  const step = stepIn(workflow, "changes", (value) => value.id === "passed");
  assert.equal(runs(step.if, pushTo("main")), true);
  assert.equal(runs(step.if, pullRequestInto("main")), false);
  assert.equal(runs(step.if, dispatchOn("main")), false);

  const outputs = recordAt(recordAt(recordAt(workflow, "jobs", "ci.yml"), "changes", "jobs"), "outputs", "changes");
  for (const lane of ["checks", "ios", "tvos", "dead-code"]) {
    assert.ok(
      stringAt(outputs, lane, "outputs").startsWith(`\${{ steps.passed.outputs.${lane} != 'true' && (`),
      `${lane} must skip when it passed on this tree`,
    );
  }
  for (const lane of ["build", "store", "linux", "tooling"]) {
    assert.doesNotMatch(stringAt(outputs, lane, "outputs"), /steps\.passed/, `${lane} follows only its paths`);
  }

  const repository = "putdotio/putio-ios";
  const tree = "c".repeat(40);
  const before = "b".repeat(40);
  const head = "d".repeat(40);
  const push: GitHubContext = { ...pushTo("main"), event: { before, head_commit: { tree_id: tree } } };
  const runsPath = `repos/${repository}/actions/workflows/ci.yml/runs?event=pull_request&per_page=100`;
  const run = (id: number, overrides: RecordValue = {}) => ({
    id,
    head_sha: head,
    head_commit: { tree_id: tree },
    head_repository: { full_name: repository },
    ...overrides,
  });
  const jobs = (conclusions: Record<string, string>) => ({
    jobs: Object.entries(conclusions).map(([name, conclusion]) => ({ name, conclusion })),
  });
  const passed = { Checks: "success", "iOS tests": "success", "tvOS tests": "skipped", Builds: "success", Tooling: "success" };
  const api = (overrides: RecordValue = {}) => ({
    [runsPath]: { workflow_runs: [run(1)] },
    [`repos/${repository}/compare/${before}...${head}`]: { behind_by: 0 },
    [`repos/${repository}/actions/runs/1/jobs`]: jobs(passed),
    ...overrides,
  });
  const lookup = await stepRunner(t, stringAt(step, "run", "passed"), fakeApiGh);
  const find = async (fake: RecordValue, github = push) => {
    const result = await lookup({ ...stepEnv(step, github), FAKE_API: JSON.stringify(fake) });
    assert.equal(result.status, 0, result.stderr);
    return result;
  };

  assert.equal((await find(api())).output, "checks=true\nios=true\n", "Builds and a lane the run skipped still run");
  assert.equal(
    (await find(api({ [`repos/${repository}/actions/runs/1/jobs`]: jobs({ ...passed, "iOS tests": "cancelled" }) }))).output,
    "checks=true\n",
  );
  assert.equal(
    (
      await find(
        api({
          [runsPath]: { workflow_runs: [run(1), run(2)] },
          [`repos/${repository}/actions/runs/2/jobs`]: jobs({ "tvOS tests": "success" }),
        }),
      )
    ).output,
    "checks=true\nios=true\ntvos=true\n",
  );
  assert.equal(
    (await find(api({ [`repos/${repository}/actions/runs/1/jobs`]: jobs({ "Dead code": "success" }) }))).output,
    "dead-code=true\n",
  );

  const none = async (fake: RecordValue, message: string, github = push) =>
    assert.equal((await find(fake, github)).output, "", message);
  await none(api({ [runsPath]: { workflow_runs: [run(1, { head_commit: { tree_id: "e".repeat(40) } })] } }), "another tree");
  await none(api({ [runsPath]: { workflow_runs: [run(1, { head_repository: { full_name: "fork/putio-ios" } })] } }), "a fork");
  await none(api({ [runsPath]: { workflow_runs: [run(1, { head_repository: null })] } }), "a deleted fork");
  await none(
    api({ [`repos/${repository}/compare/${before}...${head}`]: { behind_by: 1 } }),
    "a head behind main was tested merged with a tree this push does not have",
  );
  await none(api({ [`repos/${repository}/compare/${before}...${head}`]: undefined }), "a failed comparison");
  await none(api({ [`repos/${repository}/actions/runs/1/jobs`]: undefined }), "a failed jobs lookup");
  await none({}, "a failed runs lookup");
  const unknownTree = await find(api(), { ...pushTo("main"), event: { before } });
  assert.equal(unknownTree.output, "");
  assert.equal(unknownTree.calls, "", "a push without a tree looks nothing up");
});

test("cache pruning runs only for a hosted push and keeps the newest entries on main", async () => {
  const workflow = await loadWorkflow("ci.yml");
  const job = recordAt(recordAt(workflow, "jobs", "ci.yml"), "prune-caches", "jobs");
  const step = stepIn(workflow, "prune-caches", (value) => value.run === "node scripts/prune-actions-caches.ts");
  const hosted = { changes: { outputs: { "macos-runner": "xcode-27" } } };
  const pool = { changes: { outputs: { "macos-runner": "zebroid-oss-macos" } } };
  assert.equal(runs(job.if, pushTo("main"), hosted), true);
  assert.equal(runs(job.if, pushTo("main"), pool), false, "pool pushes write Falcondev caches, not GitHub Actions caches");
  assert.equal(stepEnv(step, pushTo("main")).PRUNE_REF, "refs/heads/main");
  assert.equal(runs(job.if, pullRequestInto("main"), hosted), false, "a pull request ref names no branch to prune");
  assert.equal(runs(job.if, dispatchOn("main"), hosted), false, "a dispatch saves no caches");
});

const laneFilters = async (): Promise<Map<string, readonly string[]>> => {
  const workflow = await loadWorkflow("ci.yml");
  const changes = recordAt(recordAt(workflow, "jobs", "ci.yml"), "changes", "jobs");
  const step = arrayAt(changes, "steps", "changes")
    .map((value) => asRecord(value, "changes step"))
    .find((value) => value.id === "filter");
  assert.ok(step, "changes must have a filter step");
  const options = recordAt(step, "with", "filter");
  assert.equal(options["predicate-quantifier"], "every");
  const filters = asRecord(parse(stringAt(options, "filters", "filter")) as unknown, "filters");
  return new Map(
    Object.entries(filters).map(([name, patterns]) => [name, [patterns].flat(Infinity) as string[]]),
  );
};

const selectedLanes = (filters: Map<string, readonly string[]>, paths: readonly string[]): string[] =>
  ["checks", "build", "ios", "tvos"].filter((lane) =>
    paths.some((path) => (filters.get(lane) ?? []).every((pattern) => picomatch(pattern, { dot: true })(path))),
  );

test("pull requests start only the macOS lanes their paths reach", async () => {
  const filters = await laneFilters();
  const lanes = (...paths: string[]) => selectedLanes(filters, paths);
  const every = ["checks", "build", "ios", "tvos"];

  assert.deepEqual(lanes("AGENTS.md", "mise-tasks.toml", "scripts/xcode-skills.sh"), []);
  assert.deepEqual(lanes("docs/session.md", ".agents/skills/verify-putio-apple/SKILL.md", "LICENSE"), []);
  assert.deepEqual(lanes("scripts/string-catalog.ts", "scripts/string-catalog.test.ts", "tsconfig.json"), []);
  assert.deepEqual(lanes("renovate.json", ".github/dependabot.yml"), []);
  assert.deepEqual(lanes(".github/workflows/beta.yml", "scripts/beta.ts", "scripts/beta.test.ts"), []);
  assert.deepEqual(lanes(".github/workflows/delivery-ref.yml", ".github/workflows/screenshots.yml", ".github/workflows/submit.yml"), []);
  assert.deepEqual(lanes("scripts/beta-archive.sh", "scripts/install-signing.sh", "scripts/upload-dsyms.sh"), []);
  assert.deepEqual(lanes(".github/workflows/a-new-workflow.yml", ".github/actionlint.yaml", ".github/zizmor.yml", ".gitignore"), []);
  assert.deepEqual(lanes("package.json", "pnpm-lock.yaml", "pnpm-workspace.yaml"), [], "Tooling installs and runs the npm packages");
  assert.deepEqual(lanes("scripts/prune-actions-caches.ts", "scripts/design-token-coverage.json"), []);
  assert.deepEqual(lanes("Apps/iOS/Sources/Files/FileRow.swift"), ["checks", "build", "ios"]);
  assert.deepEqual(lanes("Apps/tvOS/Sources/App.swift"), ["checks", "build", "tvos"]);
  assert.deepEqual(lanes("Tests/iOS/Sources/FileRowTests.swift"), ["checks", "ios"]);
  const gallery = "Tests/ComponentSnapshots/Sources/__Snapshots__/ComponentGallerySnapshotTests";
  assert.deepEqual(lanes(`${gallery}/testFilesPage.ios.png`), ["ios"]);
  assert.deepEqual(lanes(`${gallery}/testFilesPage.tvos.png`), ["tvos"]);
  assert.deepEqual(lanes("Tests/iOS/Sources/Files/__Snapshots__/FilesBrowserRenderingTests/root.1.png"), ["ios"]);
  assert.deepEqual(lanes("Tests/tvOS/Sources/__Snapshots__/TVPlaybackTests/overlay.1.png"), ["tvos"]);
  assert.deepEqual(lanes("Tests/HarnessMedia/audio/a.m4a"), ["build", "ios", "tvos"]);
  assert.deepEqual(lanes("scripts/build.sh", "scripts/release-metadata.ts"), ["build"]);
  assert.deepEqual(lanes("Tools/PutioHarness/Sources/PutioHarness/main.swift"), ["checks", "ios", "tvos"]);
  for (const path of [
    "Packages/PutioCore/Sources/Session.swift",
    "mise.toml",
    "mise.lock",
    "scripts/sync-brand-fonts.ts",
    ".github/workflows/ci.yml",
    ".github/actions/setup-apple/action.yml",
    "an/unlisted/path",
  ]) {
    assert.deepEqual(lanes(path), every, path);
  }
});

test("the dead-code lane runs for Swift sources, their tests, and its own scan", async () => {
  const filters = await laneFilters();
  const reaches = (path: string) =>
    ["dead-code", "dead-code-config"].some((lane) =>
      (filters.get(lane) ?? []).every((pattern) => picomatch(pattern, { dot: true })(path)),
    );
  for (const path of [
    "Apps/iOS/Sources/Files/FileRow.swift",
    "Apps/tvOS/Sources/App.swift",
    "Packages/PutioCore/Sources/Session.swift",
    "Tests/iOS/Sources/FileRowTests.swift",
    "Tools/PutioHarness/Sources/PutioHarness/main.swift",
    "Project.swift",
    ".periphery.yml",
    "scripts/dead-code.sh",
    "scripts/verify.sh",
  ]) {
    assert.equal(reaches(path), true, path);
  }
  for (const path of [
    "AGENTS.md",
    "scripts/build.sh",
    "scripts/test.sh",
    "Tests/HarnessMedia/audio/a.m4a",
    "Tests/iOS/Sources/Files/__Snapshots__/FilesBrowserRenderingTests/root.1.png",
    ".github/workflows/beta.yml",
  ]) {
    assert.equal(reaches(path), false, path);
  }
});

test("no tracked path reaches a macOS lane unclassified", async () => {
  const filters = await laneFilters();
  const listed = spawnSync("git", ["ls-files"], { cwd: new URL("..", import.meta.url), encoding: "utf8" });
  assert.equal(listed.status, 0, listed.stderr);
  const owner = (path: string) =>
    /^(scripts|\.github\/workflows)\//.test(path) ? path : path.split("/").slice(0, path.startsWith(".github/") ? 2 : 1).join("/");
  const reached = new Set(
    listed.stdout.split("\n").filter((path) => path !== "" && selectedLanes(filters, [path]).length > 0).map(owner),
  );
  assert.deepEqual(
    [...reached].sort(),
    [
      ".github/actions",
      ".github/workflows/ci.yml",
      ".xcode-version",
      "Apps",
      "Config",
      "Packages",
      "Project.swift",
      "Tests",
      "Tools",
      "Tuist",
      "Tuist.swift",
      "mise.lock",
      "mise.toml",
      "scripts/build.sh",
      "scripts/check-signing-profile.test.ts",
      "scripts/check-signing-profile.ts",
      "scripts/doctor.sh",
      "scripts/generate.sh",
      "scripts/harness.sh",
      "scripts/open-source-licenses.ts",
      "scripts/release-metadata.ts",
      "scripts/sync-brand-fonts.ts",
      "scripts/test-harness-interruption.sh",
      "scripts/test.sh",
      "scripts/verify.sh",
    ],
    "exclude a new path from the lane filters in ci.yml, or list it here when a macOS lane reads it",
  );
});

test("package.json keeps the scripts the macOS lanes run", async () => {
  const scripts = recordAt(
    asRecord(JSON.parse(await readFile(new URL("../package.json", import.meta.url), "utf8")) as unknown, "package.json"),
    "scripts",
    "package.json",
  );
  const callers = ["../scripts/generate.sh", "../.github/actions/setup-apple/action.yml"];
  const called = (await Promise.all(callers.map((path) => readFile(new URL(path, import.meta.url), "utf8"))))
    .flatMap((source) => [...source.matchAll(/pnpm run ([\w:-]+)/g)].map((match) => match[1] ?? ""));
  const pinned: Record<string, string> = {
    "fonts:setup": "node scripts/sync-brand-fonts.ts",
    "fonts:check": "node scripts/sync-brand-fonts.ts --check",
  };
  assert.ok(called.includes("fonts:setup"), "generate.sh installs the brand fonts through pnpm");
  for (const name of called) {
    assert.equal(scripts[name], pinned[name] ?? "", `package.json skips the macOS lanes, so ${name} changes only with this test`);
  }
});

test("a path that reaches Builds without a test lane builds every shell", async (t) => {
  const filters = await laneFilters();
  const shells = filters.get("shells") ?? [];
  const listed = spawnSync("git", ["ls-files"], { cwd: new URL("..", import.meta.url), encoding: "utf8" });
  assert.equal(listed.status, 0, listed.stderr);
  const buildOnly = listed.stdout
    .split("\n")
    .filter((path) => path !== "" && selectedLanes(filters, [path]).join() === "build");
  assert.deepEqual(buildOnly, ["scripts/build.sh", "scripts/release-metadata.ts"]);
  for (const path of buildOnly) {
    assert.ok(shells.every((pattern) => picomatch(pattern, { dot: true })(path)), `${path} must select every shell`);
  }

  const step = stepIn(await loadWorkflow("ci.yml"), "changes", (value) => value.id === "release-schemes");
  assert.match(stringAt(recordAt(step, "env", "release-schemes"), "VERIFY_ALL", "env"), /steps\.filter\.outputs\.shells == 'true'/);
  const select = await stepRunner(t, stringAt(step, "run", "release-schemes"));
  const every = "schemes=Putio:iOS PutioWatch:watchOS PutioNightly:iOS PutioTV:tvOS\n";
  const tv = { IOS: "false", NIGHTLY: "false", TVOS: "true" };
  assert.equal((await select({ ...tv, VERIFY_ALL: "false" })).output, "schemes=PutioTV:tvOS\n");
  assert.equal((await select({ ...tv, VERIFY_ALL: "true" })).output, every, "a tvOS edit must not narrow a build.sh change");
});

test("a profile selector change runs its decode test on macOS", async () => {
  for (const path of ["scripts/check-signing-profile.ts", "scripts/check-signing-profile.test.ts"]) {
    assert.deepEqual(selectedLanes(await laneFilters(), [path]), ["checks"], path);
  }
  const checks = recordAt(recordAt(await loadWorkflow("ci.yml"), "jobs", "ci.yml"), "checks", "jobs");
  const runs = arrayAt(checks, "steps", "checks").map((step) => asRecord(step, "checks step").run);
  assert.ok(runs.includes("node --test scripts/check-signing-profile.test.ts"), "security and plutil exist only on macOS");
});

test("the Linux lane runs only for PutioCore and its own workflow", async () => {
  const linux = (await laneFilters()).get("linux") ?? [];
  const runs = (path: string) => linux.every((pattern) => picomatch(pattern, { dot: true })(path));

  for (const path of ["Packages/PutioCore/Sources/PutioDomain/Runtime/PutioRuntime.swift", ".github/workflows/ci.yml"]) {
    assert.equal(runs(path), true, path);
  }
  for (const path of ["Apps/iOS/Sources/Files/FileRow.swift", "Tools/PutioHarness/Package.swift", "docs/session.md"]) {
    assert.equal(runs(path), false, path);
  }
});

test("PutioNightly builds only when a path its sources share with Putio can't cover changes", async () => {
  const nightly = (await laneFilters()).get("nightly") ?? [];
  const builds = (path: string) => nightly.every((pattern) => picomatch(pattern, { dot: true })(path));

  for (const path of [
    "Project.swift",
    "Tuist/Package.resolved",
    "Apps/iOS/Resources/Nightly.xcassets/AppIcon.appiconset/Contents.json",
    "Packages/SentrySDK/Package.swift",
    "scripts/build.sh",
    ".github/workflows/ci.yml",
  ]) {
    assert.equal(builds(path), true, path);
  }
  for (const path of [
    "Apps/iOS/Sources/Files/FileRow.swift",
    "Apps/Shared/Sources/Session.swift",
    "Packages/PutioCore/Sources/Session.swift",
    "Apps/tvOS/Sources/App.swift",
  ]) {
    assert.equal(builds(path), false, path);
  }
});
