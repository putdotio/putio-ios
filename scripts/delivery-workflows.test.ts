import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { chmod, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { parse } from "yaml";

type Env = Readonly<Record<string, string>>;
type Step = Readonly<{
  id?: string;
  name?: string;
  if?: string;
  uses?: string;
  run?: string;
  "continue-on-error"?: boolean;
  with?: Record<string, unknown>;
  env?: Env;
}>;
type Job = Readonly<{
  "runs-on"?: string;
  uses?: string;
  needs?: string | string[];
  if?: string;
  environment?: string;
  permissions?: Record<string, string>;
  outputs?: Record<string, string>;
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
const nightly = await load("nightly.yml");
const betaSteps = beta.jobs.archive?.steps ?? [];
const listingSteps = listing.jobs.listing?.steps ?? [];
const attachSteps = submit.jobs.attach?.steps ?? [];

test("beta archives restore no verification caches", async () => {
  const archive = beta.jobs.archive;
  assert.equal(archive.environment, "release");
  const setup = archive.steps?.find((step) => step.uses?.startsWith("./"));
  assert.equal(setup?.uses, "./.github/actions/setup-apple/toolchain");
  const action = parse(await readFile(new URL(`../${setup.uses}/action.yml`, import.meta.url), "utf8")) as {
    inputs: { cache: { default: string } }; runs: { steps: Step[] };
  };
  assert.equal(setup.with?.cache ?? action.inputs.cache.default, "false");
  const steps = [...(archive.steps ?? []), ...action.runs.steps];
  assert.deepEqual(steps.filter((step) => step.uses?.startsWith("actions/cache")), []);
  assert.ok(steps.every((step) => !step.run?.includes("seed-mise.sh")));
  assert.equal(steps.find((step) => step.uses?.startsWith("jdx/mise-action@"))?.with?.cache, "${{ inputs.cache }}");
});

test("Apple checks seed only the pinned mise and reject a corrupt mirror response", async (t) => {
  const root = new URL("../.github/actions/setup-apple/", import.meta.url);
  const steps = async (file: string) =>
    (parse(await readFile(new URL(file, root), "utf8")) as { runs: { steps: Step[] } }).runs.steps;
  const setup = await steps("action.yml");
  const seed = setup.findIndex((step) => step.run?.includes("seed-mise.sh"));
  assert.ok(seed >= 0 && setup[seed + 1]?.uses === "./.github/actions/setup-apple/toolchain");
  const installer = (await steps("toolchain/action.yml")).find((step) => step.uses?.startsWith("jdx/mise-action@"));
  assert.ok(installer?.with?.version);
  const script = new URL("seed-mise.sh", root);
  const seedText = await readFile(script, "utf8");
  assert.ok(!seedText.includes(`version=${installer.with.version}`), "seed-mise must read the toolchain pin");
  assert.match(seedText, /toolchain\/action\.yml/);

  const dir = await mkdtemp(join(tmpdir(), "mise-seed-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const run = (registry: string) => spawnSync("bash", [fileURLToPath(script)], {
    encoding: "utf8",
    env: { PATH: `${dir}:/usr/bin:/bin`, HOME: dir, RUNNER_TEMP: dir, NPM_CONFIG_REGISTRY: registry },
  });
  const registry = "http://zci-cache:47401/npm/";
  await writeFile(join(dir, "curl"), "#!/bin/sh\nexit 28\n", { mode: 0o755 });
  assert.equal(run(registry).status, 0);
  await writeFile(join(dir, "curl"), "#!/bin/sh\nprintf corrupt\n");
  assert.equal(run("").status, 0);
  assert.equal(run("http://other/npm/").status, 0);
  const bad = run(registry);
  assert.notEqual(bad.status, 0);
  assert.match(bad.stdout + bad.stderr, /FAILED/);
  await assert.rejects(readFile(join(dir, ".local/share/mise/bin/mise")), { code: "ENOENT" });
});

test("one dependency install gates the reservation and both archives gate the first upload", async () => {
  assert.equal(beta.jobs.archive.strategy, undefined);
  const commands = betaSteps.filter((step) => step.run);
  const order = commands.flatMap((step) => step.run?.match(/pnpm install --frozen-lockfile|generate\.sh|beta-journal\.ts begin|install-signing\.sh|beta-archive\.sh (?:ios|tvos)|beta-journal\.ts deliver/g) ?? []);
  assert.deepEqual(order, ["pnpm install --frozen-lockfile", "generate.sh", "beta-journal.ts begin", "install-signing.sh",
    "beta-archive.sh ios", "beta-archive.sh tvos", "beta-journal.ts deliver", "beta-journal.ts deliver"]);
  const generate = commands.find((step) => step.run?.includes("generate.sh"));
  assert.ok(generate && !generate.if);
  assert.ok(!generate["continue-on-error"]);
  assert.equal(betaSteps.find((step) => step.id === "inputs")?.if, undefined);
  assert.equal(beta.jobs.archive.outputs?.receipt, "${{ steps.ios.outputs.receipt || steps.tvos.outputs.receipt }}");
  assert.equal(betaSteps.find((step) => step.run?.includes("install-signing.sh"))?.run, "./scripts/install-signing.sh both");
  assert.doesNotMatch(JSON.stringify(generate), /secrets\./);
  for (const step of commands.filter((s) => s.run?.includes("beta-archive.sh"))) {
    assert.equal(step.env?.PUTIO_BETA_PREPARED, "1");
    assert.ok(!step["continue-on-error"]);
  }
});

test("failed generation stops preflight and prepared archives never fetch again", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "beta-preflight-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await mkdir(join(dir, "scripts"));
  const script = await readFile(new URL("./beta-archive.sh", import.meta.url), "utf8");
  await writeFile(join(dir, "scripts/beta-archive.sh"), script, { mode: 0o755 });
  for (const [name, code] of [["node", 0], ["pnpm", 0], ["scripts/generate.sh", 42], ["xcodebuild", 43]] as const) {
    await writeFile(join(dir, name), `#!/bin/sh\nexit ${code}\n`, { mode: 0o755 });
  }
  const run = (step: Step, prepared?: string) => spawnSync("bash", ["-eo", "pipefail", "-c", step.run ?? ""], {
    cwd: dir, env: { PATH: `${dir}:/usr/bin:/bin`, RUNNER_TEMP: dir, PUTIO_BETA_VERSION: "4.0.0",
      PUTIO_BETA_BUILD_NUMBER: "123", PUTIO_BETA_PREPARED: prepared },
  }).status;
  const preflight = betaSteps.find((step) => step.run?.includes("generate.sh"));
  assert.ok(preflight);
  assert.equal(run(preflight), 42);
  for (const step of betaSteps.filter((s) => s.run?.includes("beta-archive.sh"))) {
    assert.equal(run(step), 42);
    assert.equal(run(step, step.env?.PUTIO_BETA_PREPARED), 43);
  }
});

test("beta checks upstream before signing and rejects a moved FFmpegBuild-SPM tag", async (t) => {
  const fetch = betaSteps.find((step) => step.id === "ffmpeg");
  assert.ok(fetch?.run);
  assert.ok(betaSteps.indexOf(fetch) < betaSteps.findIndex((step) => step.run?.includes("install-signing.sh")));
  const dir = await mkdtemp(join(tmpdir(), "beta-dependencies-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const git = (...args: string[]) => execFileSync("git", args, {
    cwd: dir, encoding: "utf8", env: { PATH: process.env.PATH, GIT_CONFIG_GLOBAL: "/dev/null" },
  }).trim();
  git("init", "-q");
  const commit = () => git("-c", "user.name=test", "-c", "user.email=test@example.org", "commit", "--allow-empty", "-qm", "fixture");
  commit();
  commit();
  const revision = git("rev-parse", "HEAD");
  git("tag", "1.2.3");
  await mkdir(join(dir, "Tuist"));
  const location = execFileSync("jq", ["-er", '.pins[] | select(.identity == "ffmpegbuild-spm") | .location', "Tuist/Package.resolved"],
    { encoding: "utf8" }).trim();
  assert.equal(location, "https://github.com/superuser404notfound/FFmpegBuild-SPM");
  await writeFile(join(dir, "Tuist/Package.resolved"), JSON.stringify({
    pins: [{ identity: "ffmpegbuild-spm", location, state: { version: "1.2.3", revision } }],
  }));
  const run = () => spawnSync("bash", ["-eo", "pipefail", "-c", fetch.run ?? ""], {
    cwd: dir, encoding: "utf8", env: {
      PATH: process.env.PATH, RUNNER_TEMP: dir, GIT_ALLOW_PROTOCOL: "file",
      GIT_CONFIG_COUNT: "1", GIT_CONFIG_KEY_0: `url.file://${dir}.insteadOf`, GIT_CONFIG_VALUE_0: location,
    },
  });
  const result = run();
  assert.equal(result.status, 0, result.stderr);
  git("tag", "-f", "1.2.3", "HEAD^");
  assert.equal(run().status, 1);
});

test("a manual nightly cannot queue a writer, mint signing credentials or notify Slack", () => {
  assert.deepEqual(nightly.on, { workflow_dispatch: { inputs: { preview_base: {
    description: "Generate notes only since this commit. Skip distribution and Slack.",
    type: "string", required: false,
  } } } });
  assert.equal(nightly.concurrency, undefined);
  const { plan, notes, distribute, report } = nightly.jobs;
  for (const gate of [plan, beta.jobs.ref, listing.jobs.ref, submit.jobs.inputs]) {
    assert.match(gate.if ?? "", /github.repository == 'putdotio\/putio-ios' && github.ref == 'refs\/heads\/main'/);
  }
  for (const gate of [plan, beta.jobs.ref]) {
    assert.match(gate.if ?? "", /github.actor == 'putio-scheduler\[bot\]'/);
  }
  assert.doesNotMatch(JSON.stringify(plan), /secrets\.|environment":/);
  assert.equal(notes.environment, "beta-notes");
  assert.deepEqual(notes.permissions, { contents: "read" });
  assert.match(plan.if ?? "", /inputs.preview_base == ''/);
  assert.match(report.if ?? "", /!inputs.preview_base/);
  assert.deepEqual(JSON.stringify(notes).match(/secrets\.\w+/g), ["secrets.OPENROUTER_API_KEY"]);
  assert.match(notes.if ?? "", /outputs.eligible == 'true'/);
  const action = notes.steps?.find((s) => s.id === "notes");
  assert.equal(action?.with?.base, "${{ inputs.preview_base || needs.plan.outputs.base }}");
  assert.equal(action?.with?.notes, undefined);
  assert.equal(action?.with?.["openrouter-api-key"], "${{ secrets.OPENROUTER_API_KEY }}");
  assert.equal(action?.with?.["opencode-client-id"], undefined);
  assert.equal(distribute.uses, "./.github/workflows/beta.yml");
  assert.equal(beta.env?.PUTIO_BETA_MODE, "${{ inputs.base && 'nightly' || 'candidate' }}");
  assert.match(beta.jobs.ref.if ?? "", /inputs.base && github.workflow == 'Apple nightly'/);
  assert.deepEqual(distribute.needs, ["plan", "notes"]);
  assert.equal(distribute.if, "needs.plan.outputs.eligible == 'true'");
  assert.match(report.if ?? "", /^failure\(\) && github.repository == 'putdotio\/putio-ios' && github.ref == 'refs\/heads\/main'/);
  assert.deepEqual(report.needs, ["plan", "notes", "distribute"]);
  assert.equal(report.steps?.length, 1);
  assert.match(report.steps?.[0].uses ?? "", /actions\/notify@[a-f0-9]{40}$/);
  const alert = report.steps?.[0].with;
  assert.equal(alert?.event, "failure");
  assert.match(String(alert?.stage), /needs\.plan\.result.*needs\.notes\.result.*distribution/);
  assert.match(action?.uses ?? "", /actions\/beta-notes@[a-f0-9]{40}$/);
});

test("only a new journal receipt can announce a build or public release", async () => {
  const confirmation = await load("confirm-delivery.yml");
  assert.equal(confirmation.concurrency?.group, beta.concurrency?.group);
  assert.equal(confirmation.on.workflow_dispatch?.inputs?.confirmed?.default, false);
  assert.match(confirmation.jobs.confirm.if ?? "", /refs\/heads\/main.*inputs.confirmed/);
  assert.doesNotMatch(JSON.stringify(confirmation), /beta-archive|beta-journal\.ts (deliver|begin)|publish testflight/);
  const recovery = confirmation.jobs.announce;
  assert.equal(recovery.steps?.[0].with?.notes, "${{ fromJSON(needs.confirm.outputs.receipt).notes }}");
  assert.equal(recovery.if, "needs.confirm.outputs.receipt != ''");
  assert.equal(recovery.steps?.[0].with?.event, "${{ fromJSON(needs.confirm.outputs.receipt).event }}");
  for (const [job, event] of [[beta.jobs.announce, "candidate-ready"], [nightly.jobs.announce, "nightly-ready"]] as const) {
    assert.match(job.if ?? "", /outputs\.receipt != ''/);
    assert.deepEqual(job.permissions, {});
    assert.equal(job.steps?.[0].with?.event, event);
    assert.match(String(job.steps?.[0].with?.commit), /outputs\.receipt\).sha/);
  }
  assert.match(beta.jobs.announce.if ?? "", /workflow_dispatch.*!inputs\.base.*!inputs\.dry_run/);
  assert.doesNotMatch(JSON.stringify([submit, beta.jobs.tag]), /actions\/notify@/);
});

test("each archive retains its own symbols even if the next archive fails", () => {
  for (const platform of ["ios", "tvos"]) {
    const start = betaSteps.findIndex((step) => step.run?.includes(`beta-archive.sh ${platform}`));
    const end = betaSteps.findIndex((step, index) => index > start && /beta-archive.sh|beta-journal.ts deliver/.test(step.run ?? ""));
    const steps = betaSteps.slice(start + 1, end);
    assert.ok(steps.some((step) => step.with?.path === `\${{ runner.temp }}/beta/${platform}/dSYMs`));
    assert.ok(steps.some((step) => step.run?.includes(`upload-dsyms "$RUNNER_TEMP/beta/${platform}/dSYMs"`)));
  }
});

test("a beta dry run archives both apps without minting tokens or publishing", () => {
  assert.equal(beta.on.workflow_dispatch?.inputs?.dry_run?.default, true);
  const uploads = betaSteps.filter((step) => /beta-journal.ts deliver|upload-dsyms/.test(step.run ?? ""));
  assert.equal(uploads.length, 4);
  assert.equal(betaSteps.find((step) => step.id === "reserve")?.if, "${{ !inputs.dry_run }}");
  for (const step of betaSteps.filter((s) => /install-signing|beta-archive/.test(s.run ?? ""))) {
    assert.equal(step.if, "steps.inputs.outputs.build-number != ''");
  }
  for (const step of [...uploads, ...betaSteps.filter((s) => s.id?.endsWith("-token"))]) {
    assert.equal(step.if, "${{ !inputs.dry_run && steps.inputs.outputs.build-number != '' }}");
  }
  for (const [id, platform] of [["ios", "IOS"], ["tvos", "TV_OS"]]) {
    const upload = uploads.find((step) => step.id === id);
    assert.equal(upload?.env?.ASC_PLATFORM, platform);
    assert.equal(upload?.env?.CHECKPOINT_TOKEN, `\${{ steps.${id}-token.outputs.token }}`);
    assert.equal(upload?.run, `node scripts/beta-journal.ts deliver "$RUNNER_TEMP/beta/${id}/${id}.ipa"`);
  }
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
      const sha: string = `\${{ needs.${gate}.outputs.sha }}`;
      const checkout = job.steps?.find((step) => /actions\/checkout@/.test(step.uses ?? ""));
      if (checkout) assert.equal(checkout.with?.ref, sha, `${file} ${name}`);
      else assert.ok(job.steps?.some((step) => step.env?.SHA === sha), `${file} ${name} acts on the validated SHA`);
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
  assert.deepEqual(submit.jobs.submit?.needs, ["inputs", "attach"]);
  assert.equal(submit.jobs.submit?.if, "${{ !inputs.dry_run }}", "a status function would let a failed leg submit");
});

const fakeGh = `#!/bin/bash
echo "$*" >> "$GH_LOG"
case "$2" in
  */branches/*) printf '{"commit":{"sha":"%s"}}\\n' "$FAKE_HEAD" ;;
  */actions/workflows/ci.yml/runs*) echo "$FAKE_PASSED" ;;
  *) exit 1 ;;
esac
`;

const fakeTagGh = `#!/bin/bash
echo "$*" >> "$GH_LOG"
not_found='{"message":"Not Found","status":"404"}'
case "$*" in
  *"/git/tags -f"*) echo '{"sha":"${"c".repeat(40)}"}' ;;
  *"/git/refs -f"*) exit "\${FAKE_REF_STATUS:-0}" ;;
  *"/git/matching-refs/tags/v --paginate"*) printf '%s\\n' $FAKE_REFS ;;
  *"/git/ref/tags/"*) [ -n "$FAKE_REF" ] || { echo "\${FAKE_REF_ERROR-$not_found}"; exit 1; }; echo "$FAKE_REF" ;;
  *"/git/tags/"*)
    [ -n "$FAKE_TAG" ] || exit 1
    case "$*" in *"--jq .message"*) jq -r .message <<< "$FAKE_TAG" ;; *) echo "$FAKE_TAG" ;; esac ;;
  *) exit 1 ;;
esac
`;

const stepRunner = async (t: test.TestContext, script: string, gh = fakeGh) => {
  const dir = await mkdtemp(join(tmpdir(), "putio-delivery-step-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await writeFile(join(dir, "gh"), gh);
  await chmod(join(dir, "gh"), 0o755);
  await writeFile(join(dir, "step.sh"), script);
  const read = (file: string) => readFile(join(dir, file), "utf8");
  return async (env: Env) => {
    for (const file of ["gh.log", "output", "summary"]) await writeFile(join(dir, file), "");
    const result = spawnSync("bash", ["--noprofile", "--norc", "-eo", "pipefail", join(dir, "step.sh")], {
      encoding: "utf8",
      env: {
        ...env,
        PATH: `${dir}:${process.env.PATH}`,
        GH_LOG: join(dir, "gh.log"),
        GITHUB_OUTPUT: join(dir, "output"),
        GITHUB_STEP_SUMMARY: join(dir, "summary"),
      },
    });
    assert.equal(result.error, undefined, "bash must be installed");
    return {
      status: result.status,
      stderr: result.stderr,
      calls: await read("gh.log"),
      output: await read("output"),
      summary: await read("summary"),
    };
  };
};

test("main registers the legacy-only delivery workflows but can only refuse to run them", async (t) => {
  for (const [file, name] of [["release.yml", "Release"], ["signing-check.yml", "Signing Check"]] as const) {
    const workflow = await load(file);
    const refusal = `${name} runs only from legacy; pass --ref legacy`;
    const run = `echo "${refusal}" >&2\nexit 1\n`;
    assert.deepEqual(workflow, {
      name,
      on: { workflow_dispatch: null },
      permissions: {},
      jobs: {
        refuse: {
          name: "Refuse to run outside legacy",
          "runs-on": workflow.jobs.refuse?.["runs-on"],
          "timeout-minutes": 5,
          steps: [{ name: "Point to the legacy workflow", run }],
        },
      },
    }, `${file} holds no input, permission, Environment, secret or delivery step`);
    const execute = await stepRunner(t, workflow.jobs.refuse?.steps?.[0]?.run ?? "");
    const refused = await execute({});
    assert.equal(refused.status, 1, file);
    assert.equal(refused.stderr, `${refusal}\n`, file);
    assert.equal(refused.calls, "", file);
  }
});

const refusedRefs = [
  "refs/heads/next",
  "refs/heads/legacy",
  "refs/heads/feature/flip",
  "refs/heads/mainline",
  "refs/tags/v4.0.0",
  "refs/pull/7/merge",
];

test("the delivery ref gate admits main at its head and refuses every other ref", async (t) => {
  const gate = deliveryRef.jobs.validate?.steps?.find((step) => step.id === "validate");
  assert.equal(gate?.env?.RUN_REF, "${{ github.ref }}");
  assert.equal(gate?.env?.RUN_SHA, "${{ github.sha }}");
  const sha = "a".repeat(40);
  const execute = await stepRunner(t, gate?.run ?? "");
  const validate = (ref: string, head = sha, actor = "altaywtf") =>
    execute({
      GH_TOKEN: "test-token",
      GITHUB_REPOSITORY: "putdotio/putio-ios",
      EXPECTED_SHA: sha,
      VERSION: "4.0.0",
      RUN_REF: ref,
      GITHUB_EVENT_NAME: "workflow_dispatch",
      GITHUB_ACTOR: actor,
      RUN_SHA: sha,
      FAKE_HEAD: head,
      FAKE_PASSED: JSON.stringify({ workflow_runs: [{ head_sha: sha, head_branch: "main", event: "push",
        head_repository: { full_name: "putdotio/putio-ios" }, status: "completed", conclusion: "success" }] }),
    });

  const admitted = await validate("refs/heads/main");
  assert.equal(admitted.status, 0, admitted.stderr);
  assert.match(admitted.calls, /^api repos\/putdotio\/putio-ios\/branches\/main$/m);
  assert.equal(admitted.output, `sha=${sha}\n`);

  const moved = await validate("refs/heads/main", "b".repeat(40));
  assert.equal(moved.status, 1);
  assert.match(moved.stderr, /main moved/);
  assert.equal(moved.output, "");
  const stale = await validate("refs/heads/main", "b".repeat(40), "putio-scheduler[bot]");
  assert.equal(stale.status, 0, stale.stderr);
  assert.equal(stale.output, "");
  assert.equal(beta.jobs.archive.if, "needs.ref.outputs.sha != ''");

  for (const ref of refusedRefs) {
    const run = await validate(ref);
    assert.equal(run.status, 1, ref);
    assert.match(run.stderr, /^Delivery runs only from main, not /m, ref);
    assert.equal(run.calls, "", `${ref} asks GitHub nothing`);
    assert.equal(run.output, "", ref);
  }
});

test("Submit runs only from main, and the release Environment loads only after that check", async (t) => {
  const gate = submit.jobs.inputs;
  assert.equal(gate?.environment, undefined);
  const step = gate?.steps?.find((value) => value.env?.RUN_REF !== undefined);
  assert.equal(step?.env?.RUN_REF, "${{ github.ref }}");
  const execute = await stepRunner(t, step?.run ?? "");
  const check = (ref: string) => execute({ RUN_REF: ref, VERSION: "4.0.0" });
  const main = await check("refs/heads/main");
  assert.equal(main.status, 0, main.stderr);
  for (const ref of refusedRefs) {
    const run = await check(ref);
    assert.equal(run.status, 1, ref);
    assert.match(run.stderr, /^Submit runs only from main, not /m, ref);
  }

  const released = Object.entries(submit.jobs).filter(([, job]) => job.environment === "release");
  assert.deepEqual(released.map(([name]) => name), ["attach", "submit"]);
  assert.equal(submit.jobs.attach?.needs, "inputs");
});

test("Store listing and Submit queue on one lock and never cancel each other", () => {
  for (const workflow of [listing, submit]) assert.deepEqual(workflow.concurrency, { group: "store-main", queue: "max" });
});

const tagSha = "a".repeat(40);
const tagEnv = { GH_TOKEN: "test-token", GITHUB_REPOSITORY: "putdotio/putio-ios", VERSION: "4.0.1" };
const annotatedRef = JSON.stringify({ object: { type: "tag", sha: "d".repeat(40) } });
const tagObject = (commit: string, build: string, version = "4.0.1") =>
  JSON.stringify({ object: { type: "commit", sha: commit }, message: `put.io ${version}\n\nBuild-Number: ${build}\nArtwork: Charcoal\nSource: ${commit}` });

test("Beta refuses a version that already has an upload, before it builds", async (t) => {
  const job = beta.jobs.archive;
  assert.equal(job?.needs, "ref", "the ref gate checks the version's shape first");
  assert.deepEqual(
    beta.concurrency,
    { group: "store-main", queue: "max" },
    "a second Beta of one version must queue until the first has tagged it",
  );
  const step = job?.steps?.find((value) => /git\/ref\/tags\/v\$VERSION/.test(value.run ?? ""));
  assert.ok(step && betaSteps.indexOf(step) < betaSteps.findIndex((s) => s.id === "inputs"));
  assert.equal(step?.if, "${{ !inputs.dry_run && github.event_name == 'workflow_dispatch' && !inputs.base }}");
  assert.equal(step?.env?.VERSION, "${{ inputs.version }}");
  const execute = await stepRunner(t, step?.run ?? "", fakeTagGh);
  const fresh = await execute({ ...tagEnv, FAKE_REF: "" });
  assert.equal(fresh.status, 0, fresh.stderr);
  assert.equal(fresh.calls, "api repos/putdotio/putio-ios/git/ref/tags/v4.0.1\n");
  const taken = await execute({ ...tagEnv, FAKE_REF: annotatedRef });
  assert.equal(taken.status, 1);
  assert.match(taken.stderr, /^v4\.0\.1 already names an upload; one version is one upload, so dispatch the next version$/m);
  for (const error of ['{"message":"API rate limit exceeded","status":"403"}', "<html>502</html>", ""]) {
    const unknown = await execute({ ...tagEnv, FAKE_REF: "", FAKE_REF_ERROR: error });
    assert.equal(unknown.status, 1, `a lookup that fails with ${error || "no body"} proves no free version`);
    assert.match(unknown.stderr, /^could not look up v4\.0\.1$/m);
  }
});

test("Beta tags the uploaded commit once with the workflow token, and never on a dry run", async (t) => {
  const job = beta.jobs.tag;
  assert.equal(job?.if, "${{ !inputs.dry_run && github.event_name == 'workflow_dispatch' && !inputs.base }}", "only an owner candidate can consume the tag");
  assert.deepEqual(job?.needs, ["ref", "archive"]);
  assert.deepEqual(job.permissions, { contents: "write", "id-token": "write" });
  assert.equal(beta.jobs.archive.permissions?.contents, "read");
  const create = job?.steps?.find((step) => step.run === "bash scripts/tag-candidate.sh");
  assert.ok(create);
  assert.deepEqual(create?.env, {
    GH_TOKEN: "${{ github.token }}",
    VERSION: "${{ inputs.version }}",
    BUILD_NUMBER: "${{ needs.archive.outputs.build-number }}",
    SHA: "${{ needs.ref.outputs.sha }}",
  });
  assert.equal(beta.jobs.archive.outputs?.["build-number"], "${{ steps.inputs.outputs.build-number }}");
  for (const step of betaSteps.filter((s) => /beta-archive|beta-journal.ts deliver/.test(s.run ?? ""))) {
    assert.equal(step.env?.PUTIO_BETA_BUILD_NUMBER, beta.jobs.archive.outputs?.["build-number"]);
  }
  assert.equal(beta.jobs.archive?.env?.PUTIO_BETA_VERSION, create?.env?.VERSION);

  const execute = await stepRunner(t, create?.run ?? "", fakeTagGh);
  const run = (env: Env) => execute({ ...tagEnv, BUILD_NUMBER: "261206.1512", SHA: tagSha, FAKE_REF: "", ...env });
  const posts = (calls: string) => calls.split("\n").filter((line) => line.includes("--method POST"));

  const created = await run({});
  assert.equal(created.status, 0, created.stderr);
  assert.ok(
    created.calls.includes(
      `api --method POST repos/putdotio/putio-ios/git/tags -f tag=v4.0.1 -f object=${tagSha} -f type=commit -f message=put.io 4.0.1\n\nBuild-Number: 261206.1512\nArtwork: Charcoal\nSource: ${tagSha}\n`,
    ),
    created.calls,
  );
  assert.ok(created.calls.includes(`api --method POST repos/putdotio/putio-ios/git/refs -f ref=refs/tags/v4.0.1 -f sha=${"c".repeat(40)}\n`));
  assert.equal(created.summary, `- Tagged \`v4.0.1\` at \`${tagSha}\` (build 261206.1512)\n`);

  const rerun = await run({ FAKE_REF: annotatedRef, FAKE_TAG: tagObject(tagSha, "261206.1512") });
  assert.equal(rerun.status, 0, rerun.stderr);
  assert.deepEqual(posts(rerun.calls), []);

  const refused: [Env, RegExp][] = [
    [{ FAKE_REF_ERROR: '{"status":"403"}' }, /could not look up v4\.0\.1/],
    [{ FAKE_REF_ERROR: "" }, /could not look up v4\.0\.1/],
    [{ FAKE_REF: annotatedRef, FAKE_TAG: tagObject(tagSha, "261206.1512").replace("commit", "tag") }, /another commit or build/],
    [{ FAKE_REF: annotatedRef, FAKE_TAG: tagObject("b".repeat(40), "261206.1512") }, /^v4\.0\.1 already exists for another commit or build$/m],
    [{ FAKE_REF: annotatedRef, FAKE_TAG: tagObject(tagSha, "261206.1513") }, /^v4\.0\.1 already exists for another commit or build$/m],
    [{ FAKE_REF: annotatedRef, FAKE_TAG: tagObject(tagSha, "261206.15120") }, /^v4\.0\.1 already exists for another commit or build$/m],
    [{ FAKE_REF: JSON.stringify({ object: { type: "commit", sha: tagSha } }) }, /^v4\.0\.1 already exists without a build number$/m],
  ];
  for (const [env, reason] of refused) {
    const result = await run(env);
    assert.equal(result.status, 1, JSON.stringify(env));
    assert.match(result.stderr, reason);
    assert.deepEqual(posts(result.calls), []);
    assert.equal(result.summary, "");
  }

  const failed = await run({ FAKE_REF_STATUS: "1" });
  assert.equal(failed.status, 1);
  assert.equal(failed.summary, "");
  const retry = await run({});
  assert.equal(retry.status, 0, retry.stderr);
  assert.equal(retry.summary, created.summary);
  const steps = job.steps ?? [];
  const guard = steps.findIndex((step) => step.run === "node scripts/beta-journal.ts candidate");
  assert.ok(guard >= 0 && guard < steps.indexOf(create));
  assert.doesNotMatch(JSON.stringify(steps), /beta-journal\.ts (begin|deliver)|beta-archive|publish testflight/);
});

test("only recovery of the same active pair can run Beta's tag writer", async (t) => {
  const { confirm, tag } = (await load("confirm-delivery.yml")).jobs;
  assert.equal(confirm.permissions?.contents, "read");
  assert.equal(confirm.outputs?.candidate, "${{ steps.delivery.outputs.candidate }}");
  assert.equal(tag.needs, "confirm");
  assert.equal(tag.if, "needs.confirm.outputs.candidate != ''");
  assert.deepEqual(tag.permissions, beta.jobs.tag.permissions);
  assert.doesNotMatch(JSON.stringify(tag), /secrets\.|ASC_|APPSTORE/);
  const steps = tag.steps ?? [];
  const guard = steps.find((step) => step.id === "candidate");
  const writer = steps.at(-1);
  assert.ok(guard?.run && writer?.run && steps.indexOf(guard) < steps.indexOf(writer));
  assert.equal(writer.run, "bash scripts/tag-candidate.sh");
  assert.deepEqual(writer.env, {
    GH_TOKEN: "${{ github.token }}", SHA: "${{ steps.candidate.outputs.sha }}",
    VERSION: "${{ steps.candidate.outputs.version }}", BUILD_NUMBER: "${{ steps.candidate.outputs.build }}",
  });
  assert.equal(guard.env?.RECOVERED_CANDIDATE, "${{ needs.confirm.outputs.candidate }}");
  assert.equal(guard.env?.BUILD, "${{ inputs.build }}");
  const run = await stepRunner(t, guard.run, `#!/bin/bash
echo "$*" >> "$GH_LOG"
[[ "$*" == "api --method GET repos/putdotio/putio-ios/actions/variables/DELIVERY_STATE" && "$GH_TOKEN" == checkpoint ]] || exit 1
echo "$VARIABLE"
`);
  const baseline = { mode: "candidate", sha: tagSha, version: "4.0.1", build: "261206.1512" };
  const receipts = { IOS: "1".repeat(64), TV_OS: "2".repeat(64) };
  const state = { revision: 7, floor: baseline.build, candidate: baseline, baseline, pending: null, receipts };
  const check = (changes: object, build = baseline.build) => run({
    GITHUB_ACTIONS: "true", GITHUB_REF: "refs/heads/main", CHECKPOINT_TOKEN: "checkpoint", BUILD: build,
    RECOVERED_CANDIDATE: JSON.stringify({ ...baseline, receipts }),
    VARIABLE: JSON.stringify({ name: "DELIVERY_STATE", value: JSON.stringify({ ...state, ...changes }) }),
  });
  const current = await check({});
  assert.equal(current.status, 0, current.stderr);
  assert.equal(current.output, `sha=${tagSha}\nversion=4.0.1\nbuild=261206.1512\n`);
  for (const changes of [
    { candidate: null }, { receipts: null }, { receipts: { ...receipts, IOS: "3".repeat(64) } },
    ...[{ sha: "b".repeat(40) }, { version: "4.0.2" }, { build: "261206.1511" }].map((fields) =>
      ({ baseline: { ...baseline, ...fields }, candidate: { ...baseline, ...fields } })),
  ]) {
    const result = await check(changes);
    assert.notEqual(result.status, 0);
    assert.equal(result.output, "");
  }
  assert.notEqual((await check({}, "261206.1513")).status, 0);
});

test("Submit ships only the newest tagged upload and reads its build number from the tag", async (t) => {
  assert.equal(submit.on.workflow_dispatch?.inputs?.build_number, undefined, "the tag names the build");
  const job = submit.jobs.inputs;
  assert.equal(job?.outputs?.build_number, "${{ steps.tag.outputs.build_number }}");
  for (const name of ["attach", "submit"]) {
    assert.equal(submit.jobs[name]?.env?.BUILD_NUMBER, "${{ needs.inputs.outputs.build_number }}", name);
    assert.ok([submit.jobs[name]?.needs].flat().includes("inputs"), name);
  }
  const step = job?.steps?.find((value) => value.id === "tag");
  assert.equal(step?.env?.VERSION, "${{ inputs.version }}");
  assert.equal(step?.if, undefined, "a dry run checks the tag too");
  assert.ok((job?.steps ?? []).findIndex((value) => value.env?.RUN_REF !== undefined) < (job?.steps ?? []).indexOf(step as Step));

  const execute = await stepRunner(t, step?.run ?? "", fakeTagGh);
  const refs = "refs/tags/v3.0.0+93 refs/tags/v3.2.0 refs/tags/v4.0.0 refs/tags/v4.0.1 refs/tags/v4.0.1-rc";
  const run = (env: Env) =>
    execute({ ...tagEnv, FAKE_REFS: refs, FAKE_REF: annotatedRef, FAKE_TAG: tagObject(tagSha, "261206.1512"), ...env });

  const newest = await run({});
  assert.equal(newest.status, 0, newest.stderr);
  assert.equal(newest.output, `sha=${tagSha}\nbuild_number=261206.1512\n`);
  assert.equal(newest.summary, "- `v4.0.1` names build 261206.1512\n");
  assert.doesNotMatch(newest.calls, /--method/);

  const numeric = await run({ VERSION: "4.0.10", FAKE_TAG: tagObject(tagSha, "301234.1.0", "4.0.10"), FAKE_REFS: `${refs} refs/tags/v4.0.9 refs/tags/v4.0.10` });
  assert.equal(numeric.status, 0, numeric.stderr);

  const refused: [Env, RegExp][] = [
    [{ VERSION: "4.0.0" }, /^v4\.0\.0 is not the newest upload; v4\.0\.1 is$/m],
    [{ VERSION: "4.0.9", FAKE_REFS: `${refs} refs/tags/v4.0.9 refs/tags/v4.0.10` }, /^v4\.0\.9 is not the newest upload; v4\.0\.10 is$/m],
    [{ VERSION: "4.0.2" }, /^v4\.0\.2 is not the newest upload; v4\.0\.1 is$/m],
    [{ FAKE_REFS: "" }, /^v4\.0\.1 is not the newest upload; no version is$/m],
    [{ FAKE_REF: JSON.stringify({ object: { type: "commit", sha: tagSha } }) }, /^v4\.0\.1 is not the annotated tag Beta creates, so it names no build$/m],
    [{ FAKE_TAG: JSON.stringify({ object: { type: "commit", sha: tagSha }, message: "put.io 4.0.1" }) }, /^v4\.0\.1 names no build number$/m],
    [{ FAKE_TAG: tagObject(tagSha, "latest") }, /^v4\.0\.1 names no build number$/m],
    [{ FAKE_TAG: tagObject(tagSha, "301234.1.0").replace("Charcoal", "Starfield") }, /candidate identity mismatch/],
    [{ FAKE_TAG: tagObject(tagSha, "301234.1.0").replace(tagSha, "d".repeat(40)) }, /candidate identity mismatch/],
    [{ FAKE_TAG: tagObject(tagSha, "301234.1.0", "4.0.2") }, /candidate identity mismatch/],
  ];
  for (const [env, reason] of refused) {
    const result = await run(env);
    assert.equal(result.status, 1, JSON.stringify(env));
    assert.match(result.stderr, reason);
    assert.equal(result.output, "");
  }
});

test("only serialized delivery jobs mint scoped checkpoint tokens", async () => {
  const reached: string[] = [];
  const confirm = await load("confirm-delivery.yml");
  assert.deepEqual(nightly.jobs.distribute.permissions, { actions: "read", contents: "write", "id-token": "write" });
  for (const [file, workflow] of [["beta", beta], ["listing", listing], ["submit", submit], ["ref", deliveryRef], ["confirm", confirm], ["nightly", nightly]] as const) {
    assert.doesNotMatch(JSON.stringify(workflow), /PUTIO_CI_APP_/, file);
    for (const [name, job] of Object.entries(workflow.jobs)) {
      for (const step of job.steps ?? []) {
        if (!step.uses?.startsWith("actions/create-github-app-token")) continue;
        assert.match(step.uses ?? "", /^actions\/create-github-app-token@[a-f0-9]{40}$/);
        assert.equal(workflow.concurrency?.group, "store-main");
        assert.equal(job.environment, "release");
        assert.equal(job.permissions?.["id-token"], "write");
        assert.deepEqual(step.with, {
          "client-id": "${{ vars.PUTIO_IOS_RELEASER_CLIENT_ID }}",
          "private-key": "",
          owner: "${{ github.repository_owner }}",
          repositories: "${{ github.event.repository.name }}",
          "permission-metadata": "read",
        });
        reached.push(`${file} ${name} ${step.id} ${step.env?.["INPUT_PERMISSION-ACTIONS-VARIABLES"]}`);
      }
    }
  }
  assert.deepEqual(reached, [
    "beta archive reserve write", "beta archive ios-token write", "beta archive tvos-token write",
    "beta tag checkpoint read", "listing listing checkpoint read", "submit attach checkpoint read",
    "submit submit checkpoint read", "confirm confirm checkpoint write", "confirm tag checkpoint read",
  ]);
});
