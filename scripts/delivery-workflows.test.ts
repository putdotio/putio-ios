import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmod, cp, mkdir, mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { parse } from "yaml";

type RecordValue = Record<string, unknown>;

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

const ascBinary = process.env.ASC_BIN ?? "asc";
const ascAvailable = spawnSync(ascBinary, ["version"], { env: { ...process.env, ASC_TELEMETRY_DISABLED: "1" } }).status === 0;
const requireAsc = process.env.PUTIO_REQUIRE_ASC === "1";

const loadYaml = async (path: string): Promise<RecordValue> =>
  asRecord(parse(await readFile(new URL(`../${path}`, import.meta.url), "utf8")) as unknown, path);

test("manual delivery validates before entering the release Environment", async () => {
  for (const [name, deliveryJob, needs] of [
    ["beta.yml", "beta", ["validate-ref", "notes"]],
    ["release.yml", "release", "validate-ref"],
  ] as const) {
    const workflow = await loadYaml(`.github/workflows/${name}`);
    const jobs = recordAt(workflow, "jobs", name);
    const validate = recordAt(jobs, "validate-ref", `${name}.jobs`);
    const delivery = recordAt(jobs, deliveryJob, `${name}.jobs`);
    const validationInputs = recordAt(validate, "with", `${name}.validate-ref`);

    assert.equal(validate.uses, "./.github/workflows/delivery-ref.yml");
    assert.equal(validationInputs.expected_sha, "${{ inputs.expected_sha }}");
    assert.equal("environment" in validate, false);
    assert.deepEqual(delivery.needs, needs);
    if (Array.isArray(needs)) assert.equal(delivery.if, "${{ !cancelled() && needs.validate-ref.result == 'success' }}");
    assert.equal(delivery.environment, "release");
    assert.match(JSON.stringify(delivery), /ref.*needs\.validate-ref\.outputs\.sha/);
    assert.doesNotMatch(JSON.stringify(delivery), /ref.*inputs\.expected_sha/);
  }
});

test("notes jobs hold only the notes key and take hand-written notes", async () => {
  for (const [name, jobName, input] of [
    ["beta.yml", "notes", "notes"],
    ["release.yml", "whats-new", "whats_new"],
  ] as const) {
    const workflow = await loadYaml(`.github/workflows/${name}`);
    const job = recordAt(recordAt(workflow, "jobs", name), jobName, `${name}.jobs`);
    assert.equal(job.environment, "beta-notes");
    assert.equal(job["continue-on-error"], true);
    assert.deepEqual(job.permissions, { contents: "read" });
    assert.deepEqual(JSON.stringify(job).match(/secrets\.\w+/g), ["secrets.OPENROUTER_API_KEY"]);
    const writer = arrayAt(job, "steps", jobName).map((step) => asRecord(step, jobName)).find((step) => step.id === "notes");
    assert.match(String(writer?.uses), /actions\/beta-notes@[a-f0-9]{40}$/);
    assert.equal(recordAt(writer ?? {}, "with", jobName).notes, `\${{ inputs.${input} }}`);
    assert.doesNotMatch(JSON.stringify(workflow), /id-token/, name);
    const build = recordAt(recordAt(workflow, "jobs", name), name === "beta.yml" ? "beta" : "release", name);
    const prepare = arrayAt(build, "steps", name).map((step) => asRecord(step, name)).find((step) => /^Prepare (?:beta|release) metadata$/.test(String(step.name)));
    assert.equal(recordAt(prepare ?? {}, "env", name).HAND_WRITTEN_NOTES, `\${{ inputs.${input} }}`);
    const long = spawnSync("bash", ["-eo", "pipefail", "-c", String(prepare?.run)], {
      encoding: "utf8",
      env: { PATH: process.env.PATH, HAND_WRITTEN_NOTES: "x".repeat(4001) },
    });
    assert.equal(long.status, 1);
    assert.match(long.stderr, /must fit App Store Connect's 4000 characters/);
  }
});

test("the shared guard binds manual dispatch to the event SHA on the protected delivery branch", async () => {
  const workflow = await loadYaml(".github/workflows/delivery-ref.yml");
  assert.deepEqual(recordAt(workflow, "permissions", "delivery-ref.yml"), {
    contents: "read",
  });
  const serialized = JSON.stringify(workflow);
  assert.doesNotMatch(serialized, /environment.*release/);
  assert.doesNotMatch(serialized, /secrets\./);
  assert.doesNotMatch(serialized, /actions\/checkout/);
  assert.match(serialized, /EXPECTED_SHA.*RUN_SHA/);
  assert.match(serialized, /\.protected/);
  assert.match(serialized, /current_sha.*RUN_SHA/);
  assert.match(serialized, /refs\/tags\/\$RELEASE_TAG/);
});

test("beta persists the selected TestFlight groups before distribution", async () => {
  const workflow = await loadYaml(".github/workflows/beta.yml");
  const jobs = recordAt(workflow, "jobs", "beta.yml");
  const beta = recordAt(jobs, "beta", "beta.yml.jobs");
  const steps = arrayAt(beta, "steps", "beta.yml.jobs.beta").map((step, index) =>
    asRecord(step, `beta.yml.jobs.beta.steps[${index}]`),
  );
  const metadata = steps.find((step) => step.name === "Prepare beta metadata");
  assert.notEqual(metadata, undefined);
  const run = String(metadata?.run);
  const newlineGuard = run.indexOf("PUTIO_BETA_GROUPS\" == *$'\\n'*");
  const envWrite = run.indexOf('echo "PUTIO_BETA_GROUPS=$PUTIO_BETA_GROUPS"');
  assert.notEqual(newlineGuard, -1);
  assert.notEqual(envWrite, -1);
  assert.ok(newlineGuard < envWrite, "group newline validation must precede the GITHUB_ENV write");
  assert.match(run.slice(newlineGuard, envWrite), /exit 1/);
});

test("every workflow that runs asc turns its telemetry off first", async () => {
  const ascCall = /(?:^|[\s|;&(`"/])asc"?[ \t]+([a-z-][^\n]*)/gm;
  const localOnly = /^(?:telemetry|version|signing\s+keychain\s+delete)\b/;
  const telemetryAssertion = /^\s*asc telemetry status --output json \| jq -e '\.enabled == false(?: and [^'|]*)?'(?:\s*>\s*\/dev\/null)?\s*$/m;
  const commands = (text: string): string => text.split("\n").filter((line) => !/^\s*(?:#|echo\s|printf\s)/.test(line)).join("\n");
  const storeCallAt = (text: string): number => [...text.matchAll(ascCall)].find((call) => !localOnly.test(call[1] ?? ""))?.index ?? -1;
  const storeScripts: string[] = [];
  for (const script of (await readdir(new URL("./", import.meta.url))).sort()) {
    if (script.endsWith(".sh") && storeCallAt(commands(await readFile(new URL(script, import.meta.url), "utf8"))) !== -1) storeScripts.push(script);
  }
  assert.ok(storeScripts.includes("install-signing.sh"), "install-signing.sh is recognized as reaching App Store Connect");
  const storeReaches = (step: RecordValue): number[] => {
    if (typeof step.run !== "string") return [];
    const text = commands(step.run);
    return [storeCallAt(text), ...storeScripts.map((script) => text.indexOf(`scripts/${script}`))].filter((at) => at !== -1);
  };
  const runsAsc = (step: RecordValue): boolean =>
    storeReaches(step).length > 0 ||
    (typeof step.run === "string" && /(?:^|[\s|;&(`"/])(?:asc["\s]|node\s+scripts\/app-store\.ts|PUTIO_REQUIRE_ASC=1)/m.test(step.run));
  const checked = new Set<string>();
  for (const name of (await readdir(new URL("../.github/workflows/", import.meta.url))).sort()) {
    if (!/\.ya?ml$/.test(name)) continue;
    const workflow = await loadYaml(`.github/workflows/${name}`);
    const workflowEnv = workflow.env === undefined ? {} : recordAt(workflow, "env", name);
    for (const [jobName, job] of Object.entries(recordAt(workflow, "jobs", name))) {
      const context = `${name}.jobs.${jobName}`;
      const jobRecord = asRecord(job, context);
      if (jobRecord.steps === undefined) continue;
      const steps = arrayAt(jobRecord, "steps", context).map((step, index) => asRecord(step, `${context}.steps[${index}]`));
      const firstAsc = steps.findIndex(runsAsc);
      if (firstAsc === -1) continue;
      checked.add(`${name}:${jobName}`);
      const install = steps.findIndex((step) => JSON.stringify(step).includes("install-asc.sh"));
      assert.ok(install !== -1 && install <= firstAsc, `${context} installs the pinned asc before running it`);
      const serialized = JSON.stringify(jobRecord);
      assert.doesNotMatch(serialized, /brew install/, `${context} must not install asc from Homebrew`);
      assert.doesNotMatch(serialized, /asc web /, `${context} must not use asc web sessions`);
      const jobEnv = jobRecord.env === undefined ? {} : recordAt(jobRecord, "env", context);
      assert.equal({ ...workflowEnv, ...jobEnv }.ASC_TELEMETRY_DISABLED, "1", `${context} sets ASC_TELEMETRY_DISABLED`);
      steps.forEach((step, index) => {
        if (step.env === undefined) return;
        const stepEnv = recordAt(step, "env", `${context}.steps[${index}]`);
        if ("ASC_TELEMETRY_DISABLED" in stepEnv) assert.equal(stepEnv.ASC_TELEMETRY_DISABLED, "1", `${context}.steps[${index}] keeps ASC_TELEMETRY_DISABLED`);
      });
      steps.forEach((step, index) => {
        if (typeof step.run !== "string") return;
        const stepContext = `${context}.steps[${index}]`;
        const text = commands(step.run);
        const reaches = storeReaches(step);
        if (reaches.length === 0) return;
        const asserted = text.search(telemetryAssertion);
        assert.ok(asserted !== -1 && asserted < Math.min(...reaches), `${stepContext} asserts asc telemetry is off before reaching App Store Connect`);
        const runDefaults = (owner: RecordValue): RecordValue => asRecord(asRecord(owner.defaults ?? {}, "defaults").run ?? {}, "defaults.run");
        const shell = step.shell ?? runDefaults(jobRecord).shell ?? runDefaults(workflow).shell;
        assert.equal(shell, "bash", `${stepContext} runs in bash -e so a failed assertion stops the step`);
        assert.doesNotMatch(text, /\bset\s+(?:[-+][a-z]*\s+)*\+[a-z]*e|\bset\s+\+o\s+errexit/i, `${stepContext} keeps errexit on`);
      });
    }
  }
  for (const job of ["beta.yml:beta", "ci.yml:verify-tooling", "release.yml:release", "release.yml:listing", "screenshots.yml:screenshots", "signing-check.yml:signing", "submit.yml:submit"]) {
    assert.ok(checked.has(job), `${job} runs asc and is checked`);
  }
});

test("submission runs the tagged commit in the release Environment only", async () => {
  const workflow = await loadYaml(".github/workflows/submit.yml");
  assert.deepEqual(Object.keys(recordAt(recordAt(workflow, "on", "submit.yml"), "workflow_dispatch", "submit.yml.on").inputs as RecordValue), ["version", "build_number"]);
  const jobs = recordAt(workflow, "jobs", "submit.yml");
  assert.deepEqual(Object.keys(jobs), ["validate-tag", "submit"]);
  const guard = JSON.stringify(recordAt(jobs, "validate-tag", "submit.yml.jobs"));
  assert.doesNotMatch(guard, /environment|secrets\.|actions\/checkout/, "the tag guard holds nothing worth stealing");
  const submit = recordAt(jobs, "submit", "submit.yml.jobs");
  assert.equal(submit.needs, "validate-tag");
  assert.equal(submit.environment, "release");
  assert.match(JSON.stringify(submit), /ref.*needs\.validate-tag\.outputs\.sha/);
  assert.doesNotMatch(JSON.stringify(workflow), /delivery-ref|expected_sha/, "Submit doesn't need the delivery branch head");
});

test("release tags only after the upload, as putio-ci with nothing else", async () => {
  const workflow = await loadYaml(".github/workflows/release.yml");
  assert.deepEqual(Object.keys(recordAt(workflow, "on", "release.yml")), ["workflow_dispatch"]);
  const tag = recordAt(recordAt(workflow, "jobs", "release.yml"), "tag", "release.yml.jobs");
  assert.deepEqual(tag.needs, ["validate-ref", "release"]);
  assert.equal(tag.environment, "release");
  assert.equal("permissions" in tag, false, "the tag needs the App token, not a broader GITHUB_TOKEN");
  const steps = arrayAt(tag, "steps", "release.yml.jobs.tag").map((step, index) => asRecord(step, `tag.steps[${index}]`));
  const mint = steps[0] ?? {};
  assert.match(String(mint.uses), /^actions\/create-github-app-token@[0-9a-f]{40}$/);
  const raw = await readFile(new URL("../.github/workflows/release.yml", import.meta.url), "utf8");
  assert.match(raw, /create-github-app-token@[0-9a-f]{40} # v\d+\.\d+\.\d+/, "pin carries its version comment");
  assert.deepEqual(recordAt(mint, "with", "tag.steps[0]"), {
    "client-id": "${{ vars.PUTIO_CI_APP_CLIENT_ID }}",
    "private-key": "${{ secrets.PUTIO_CI_APP_PRIVATE_KEY }}",
    owner: "${{ github.repository_owner }}",
    repositories: "${{ github.event.repository.name }}",
    "permission-contents": "write",
  });
  const serialized = JSON.stringify(tag);
  assert.deepEqual([...new Set(serialized.match(/secrets\.[A-Z_]+/g))], ["secrets.PUTIO_CI_APP_PRIVATE_KEY"]);
  assert.doesNotMatch(serialized, /actions\/checkout/);
  assert.match(JSON.stringify(steps[1]), /GH_TOKEN.*steps\.token\.outputs\.token/);
});

test("asc output piped to the summary still fails the step", async () => {
  for (const name of ["beta.yml", "release.yml", "submit.yml", "screenshots.yml"]) {
    const workflow = await loadYaml(`.github/workflows/${name}`);
    assert.deepEqual(recordAt(workflow, "defaults", name), { run: { shell: "bash" } }, `${name} runs bash with pipefail`);
  }
  const pipe = (flags: string[]) => spawnSync("bash", [...flags, "-c", "false | tee /dev/null"]).status;
  assert.equal(pipe(["-e"]), 0);
  assert.equal(pipe(["-eo", "pipefail"]), 1);
});

test("workflows that change one App Store version queue behind each other", async () => {
  for (const [name, input] of [
    ["release.yml", "version"],
    ["submit.yml", "version"],
    ["screenshots.yml", "app_version"],
  ] as const) {
    const concurrency = recordAt(await loadYaml(`.github/workflows/${name}`), "concurrency", name);
    assert.equal(concurrency.group, `app-store-\${{ inputs.${input} }}`, `${name} must share the per-version group`);
    assert.equal(concurrency["cancel-in-progress"], false, `${name} must not cancel a running delivery`);
  }

  const screenshots = await loadYaml(".github/workflows/screenshots.yml");
  const job = recordAt(recordAt(screenshots, "jobs", "screenshots.yml"), "screenshots", "screenshots.yml.jobs");
  const first = asRecord(arrayAt(job, "steps", "screenshots.yml.jobs.screenshots")[0], "screenshots first step");
  for (const [version, ok] of [["3.0.0", true], ["v3.0.0", false], ["3.0", false]] as const) {
    const run = spawnSync("bash", ["-e", "-c", String(first.run)], { env: { ...process.env, APP_VERSION: version } });
    assert.equal(run.status === 0, ok, `screenshots must ${ok ? "accept" : "reject"} ${version} before any other step`);
  }
});

const ascCalls = (run: string): string[][] =>
  run
    .replace(/\\\n\s*/g, " ")
    .split("\n")
    .filter((line) => !/^\s*(?:#|echo\s|printf\s)/.test(line))
    .flatMap((line) => line.split(/[|;&]/))
    .map((segment) => segment.trim().split(/\s+/))
    .filter((words) => words[0] === "asc");

const evaluateIf = (condition: string, context: Record<string, string>): boolean => {
  const expression = condition.replace(/^\s*\$\{\{([\s\S]*)\}\}\s*$/, "$1").trim();
  const token = /\s*(?:(&&|\|\||==|!=|!|\(|\)|\btrue\b|\bfalse\b)|'([^']*)'|(github\.[a-z_]+))/y;
  const operators: Record<string, string> = { "==": "===", "!=": "!==" };
  let js = "";
  while (token.lastIndex < expression.length) {
    const match = token.exec(expression);
    assert.ok(match, `unsupported expression at ${token.lastIndex}: ${expression}`);
    const [, operator, literal, name] = match;
    if (operator !== undefined) js += ` ${operators[operator] ?? operator} `;
    else if (literal !== undefined) js += JSON.stringify(literal);
    else if (name !== undefined) js += JSON.stringify(context[name] ?? "");
  }
  return Boolean(new Function(`return (${js});`)());
};

test("CI verifies pushes to legacy, only those pushes save the compilation cache, and verify jobs hold no actions: write", async () => {
  const ci = await loadYaml(".github/workflows/ci.yml");
  assert.deepEqual(recordAt(recordAt(ci, "on", "ci.yml"), "push", "ci.yml.on").branches, ["legacy"]);
  const ciJobs = recordAt(ci, "jobs", "ci.yml");
  for (const jobName of ["verify-app", "verify-e2e"] as const) {
    const job = recordAt(ciJobs, jobName, "ci.yml.jobs");
    const perms = recordAt(job, "permissions", `ci.yml.jobs.${jobName}`);
    assert.equal(perms.actions, undefined, `${jobName} must not hold actions: write`);
    assert.match(String(job["runs-on"] ?? ""), /\|\|\s*'xcode-27'/, `${jobName} falls back to xcode-27 if changes fails`);
  }
  const verifyE2eSteps = arrayAt(recordAt(ciJobs, "verify-e2e", "ci.yml.jobs"), "steps", "ci.yml.jobs.verify-e2e").map((entry) =>
    asRecord(entry, "step"),
  );
  const e2eIndex = verifyE2eSteps.findIndex((step) => /\bmise run e2e-simulator\b/.test(String(step.run ?? "")));
  const walkIndex = verifyE2eSteps.findIndex((step) => /\bmise run screenshots-verify\b.*--skip-build/.test(String(step.run ?? "")));
  assert.ok(e2eIndex >= 0 && walkIndex > e2eIndex, "verify-e2e builds via e2e-simulator before screenshots-verify -- --skip-build");
  const writers: RecordValue[] = [];
  for (const name of (await readdir(new URL("../.github/workflows/", import.meta.url))).sort()) {
    if (!/\.ya?ml$/.test(name)) continue;
    const workflow = await loadYaml(`.github/workflows/${name}`);
    for (const [jobName, job] of Object.entries(recordAt(workflow, "jobs", name))) {
      const jobRecord = asRecord(job, `${name}.${jobName}`);
      if (jobRecord.steps === undefined) continue;
      for (const step of arrayAt(jobRecord, "steps", jobName).map((entry) => asRecord(entry, "step"))) {
        assert.ok(!/gh cache delete/.test(String(step.run ?? "")), `${name}.${jobName} must not prune caches with gh cache delete`);
        if (String(step.uses ?? "").startsWith("actions/cache/save@")) writers.push(step);
      }
    }
  }
  assert.ok(writers.length >= 2, "verify-app and verify-e2e both save their caches on legacy pushes");
  for (const step of writers) {
    for (const [event, ref, runs] of [
      ["push", "refs/heads/main", false],
      ["push", "refs/heads/legacy", true],
      ["push", "refs/heads/next", false],
      ["push", "refs/heads/feature", false],
      ["pull_request", "refs/pull/1/merge", false],
    ] as const) {
      assert.equal(evaluateIf(String(step.if ?? "true"), { "github.event_name": event, "github.ref": ref }), runs, `${String(step.name)} on ${event} ${ref}`);
    }
  }
});

test("beta queues in its own repo-wide group, apart from the rewrite's Beta", async () => {
  const concurrency = recordAt(await loadYaml(".github/workflows/beta.yml"), "concurrency", "beta.yml");
  assert.equal(concurrency.group, "beta-legacy");
  assert.equal(concurrency["cancel-in-progress"], false, "a second dispatch waits for the running upload");
});

const lane = async (name: string, job: string) => {
  const workflow = await loadYaml(`.github/workflows/${name}`);
  const steps = arrayAt(recordAt(recordAt(workflow, "jobs", name), job, `${name}.jobs`), "steps", job).map((step, index) =>
    asRecord(step, `${name}.${job}.steps[${index}]`),
  );
  const at = (pattern: RegExp) => steps.findIndex((step) => pattern.test(String(step.run ?? "")));
  const call = (command: string) => {
    const index = steps.findIndex((step) => ascCalls(String(step.run ?? "")).some((words) => words.slice(1).join(" ").startsWith(command)));
    assert.ok(index !== -1, `${name} ${job} runs asc ${command}`);
    const words = ascCalls(String(steps[index]?.run)).find((candidate) => candidate.slice(1).join(" ").startsWith(command)) ?? [];
    return { index, step: steps[index] ?? {}, words, line: words.join(" ") };
  };
  return { workflow, steps, at, call };
};

test("beta uploads to TestFlight and hands the build to the Beta group with its tester notes", async () => {
  const { workflow, call } = await lane("beta.yml", "beta");
  const inputs = recordAt(recordAt(recordAt(workflow, "on", "beta.yml"), "workflow_dispatch", "beta.yml.on"), "inputs", "beta.yml.on.workflow_dispatch");
  assert.equal(recordAt(inputs, "groups", "inputs").default, "Beta");
  const notes = recordAt(recordAt(workflow, "jobs", "beta.yml"), "notes", "jobs");
  assert.equal(recordAt(notes, "outputs", "notes").text, "${{ steps.notes.outputs.notes }}");
  const publish = call("publish testflight");
  assert.equal(recordAt(publish.step, "env", "publish").PUTIO_BETA_NOTES, "${{ inputs.notes || needs.notes.outputs.text || 'Bug fixes and improvements.' }}");
  for (const flag of ['--group "$PUTIO_BETA_GROUPS"', '--test-notes "$PUTIO_BETA_NOTES"', "--locale en-US", "--wait", "--notify", "--submit", "--confirm"]) {
    assert.ok(publish.line.includes(` ${flag}`), `publish testflight passes ${flag}`);
  }
  assert.doesNotMatch(publish.line, /--upload-only/, "an upload-only build reaches no group");
  assert.match(String(publish.step.run), /\| tee -a "\$GITHUB_STEP_SUMMARY"/);
});

test("release attaches its build to the version, writes What's New, applies the settings, then validates without submitting", async (t) => {
  const release = await lane("release.yml", "release");
  const publish = release.call("publish appstore");
  for (const flag of ['--ipa "$PUTIO_RELEASE_IPA_PATH"', '--version "$PUTIO_RELEASE_VERSION"', "--wait"]) {
    assert.ok(publish.line.includes(` ${flag}`), `publish appstore passes ${flag}`);
  }
  assert.doesNotMatch(publish.line, /--submit|--dry-run|--metadata-dir/, "Release attaches the build and leaves the listing and review to their own steps");
  assert.match(String(publish.step.run), /\| tee -a "\$GITHUB_STEP_SUMMARY"/);
  const raw = await readFile(new URL("../.github/workflows/release.yml", import.meta.url), "utf8");
  assert.doesNotMatch(raw, /review submit|--strict/, "Submit is the only lane that submits");

  const jobs = recordAt(release.workflow, "jobs", "release.yml");
  assert.equal(recordAt(jobs, "whats-new", "jobs")["continue-on-error"], true, "a failed What's New writer can't hold back the listing");
  const listingJob = recordAt(jobs, "listing", "jobs");
  assert.deepEqual(listingJob.needs, ["validate-ref", "release", "whats-new"]);
  assert.match(String(listingJob.if), /!cancelled\(\)/);
  assert.doesNotMatch(String(listingJob.if), /whats-new/);
  const listing = await lane("release.yml", "listing");
  const whatsNew = listing.steps.findIndex((step) => step.name === "Add What's New to the listing");
  const apply = listing.at(/node scripts\/app-store\.ts apply --version "\$RELEASE_VERSION" --confirm$/m);
  const validate = listing.at(/node scripts\/app-store\.ts validate --version "\$RELEASE_VERSION"$/m);
  assert.ok(whatsNew !== -1 && whatsNew < apply && apply < validate, "What's New, apply, then validate");
  assert.equal(recordAt(listing.steps[whatsNew] ?? {}, "env", "whats-new").WHATS_NEW, "${{ inputs.whats_new || needs.whats-new.outputs.notes || 'Bug fixes and improvements.' }}");

  const dir = await tempDir(t);
  await mkdir(join(dir, "metadata/version/3.0.1"), { recursive: true });
  const file = join(dir, "metadata/version/3.0.1/en-US.json");
  await writeFile(file, JSON.stringify({ description: "Files." }));
  const written = spawnSync("bash", ["-eo", "pipefail", "-c", String(listing.steps[whatsNew]?.run)], {
    cwd: dir,
    encoding: "utf8",
    env: { PATH: process.env.PATH, RELEASE_VERSION: "3.0.1", RUNNER_TEMP: dir, WHATS_NEW: "Faster folders.\n\"Quoted\" too." },
  });
  assert.equal(written.status, 0, written.stderr);
  assert.deepEqual(JSON.parse(await readFile(file, "utf8")), { description: "Files.", whatsNew: "Faster folders.\n\"Quoted\" too." });
});

test("every asc call a delivery lane makes exists in the pinned asc with each flag", { skip: !ascAvailable && !requireAsc && "asc is not installed" }, async () => {
  const flagsByCommand = new Map<string, Set<string>>();
  for (const name of ["beta.yml", "release.yml", "submit.yml", "screenshots.yml", "signing-check.yml"]) {
    const workflow = await loadYaml(`.github/workflows/${name}`);
    for (const [jobName, job] of Object.entries(recordAt(workflow, "jobs", name))) {
      const jobRecord = asRecord(job, `${name}.${jobName}`);
      if (jobRecord.steps === undefined) continue;
      for (const step of arrayAt(jobRecord, "steps", jobName)) {
        for (const words of ascCalls(String(asRecord(step, "step").run ?? ""))) {
          const firstArgument = words.findIndex((word, index) => index > 0 && !/^[a-z][a-z-]*$/.test(word));
          const command = words.slice(1, firstArgument === -1 ? undefined : firstArgument).join(" ");
          const flags = flagsByCommand.get(command) ?? new Set<string>();
          for (const word of words) if (/^--[a-z]/.test(word)) flags.add(word);
          flagsByCommand.set(command, flags);
        }
      }
    }
  }
  for (const expected of ["publish testflight", "publish appstore", "versions attach-build", "review submit", "telemetry status", "signing keychain delete"]) {
    assert.ok(flagsByCommand.has(expected), `a lane runs asc ${expected}`);
  }
  for (const [command, flags] of flagsByCommand) {
    const help = spawnSync(ascBinary, [...command.split(" "), "--help"], { encoding: "utf8", env: { ...process.env, ASC_TELEMETRY_DISABLED: "1" } });
    const known = new Set([...`${help.stdout}${help.stderr}`.matchAll(/^\s+(--[a-z][a-z0-9-]*)/gm)].map(([, flag]) => flag));
    assert.ok(known.size > 0, `asc ${command} --help lists flags`);
    for (const flag of flags) assert.ok(known.has(flag), `asc ${command} has no ${flag}`);
  }
});

test("submit checks committed notes and validates the build it submits", async () => {
  const workflow = await loadYaml(".github/workflows/submit.yml");
  const submit = recordAt(recordAt(workflow, "jobs", "submit.yml"), "submit", "submit.yml.jobs");
  const runs = arrayAt(submit, "steps", "submit").map((step) => String(asRecord(step, "step").run ?? ""));
  const at = (pattern: RegExp) => runs.findIndex((run) => pattern.test(run));
  const check = at(/app-store\.ts check --version/);
  const attach = at(/asc versions attach-build[\s\S]*--build-number "\$BUILD_NUMBER"/);
  const validate = at(/app-store\.ts validate --version "\$VERSION" --strict/);
  const send = at(/asc review submit[\s\S]*--build-number "\$BUILD_NUMBER"/);
  assert.ok(check >= 0 && check < attach && attach < validate && validate < send, "check, attach, validate, submit in order");
});

const stepRun = async (name: string, job: string, step: string): Promise<string> => {
  const workflow = await loadYaml(`.github/workflows/${name}`);
  const steps = arrayAt(recordAt(recordAt(workflow, "jobs", name), job, `${name}.jobs`), "steps", job).map((entry, index) =>
    asRecord(entry, `${job}.steps[${index}]`),
  );
  const found = steps.find((entry) => entry.name === step);
  assert.ok(found, `${name} ${job} has a "${step}" step`);
  return String(found.run);
};

const tempDir = async (t: test.TestContext): Promise<string> => {
  const dir = await mkdtemp(join(tmpdir(), "putio-delivery-test-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  return dir;
};

test("release refuses a version without a listing, or with a committed whatsNew, before building", async (t) => {
  const run = await stepRun("release.yml", "release", "Prepare release metadata");
  const status = async (localization: unknown) => {
    const dir = await tempDir(t);
    await mkdir(join(dir, "metadata/version/3.0.1"), { recursive: true });
    await mkdir(join(dir, "scripts"));
    await cp(fileURLToPath(new URL("build-number.sh", import.meta.url)), join(dir, "scripts/build-number.sh"));
    if (localization !== undefined) await writeFile(join(dir, "metadata/version/3.0.1/en-US.json"), JSON.stringify(localization));
    for (const file of ["env", "output"]) await writeFile(join(dir, file), "");
    return spawnSync("bash", ["-eo", "pipefail", "-c", run], {
      cwd: dir,
      env: { PATH: process.env.PATH, RELEASE_VERSION: "3.0.1", GITHUB_ENV: join(dir, "env"), GITHUB_OUTPUT: join(dir, "output"), RUNNER_TEMP: dir },
    }).status;
  };
  assert.equal(await status({}), 0);
  assert.equal(await status(undefined), 1);
  assert.equal(await status({ whatsNew: "Faster folders." }), 1);
});

test("beta builds the dispatched version and refuses a malformed one before building", async (t) => {
  const workflow = await loadYaml(".github/workflows/beta.yml");
  const inputs = recordAt(recordAt(recordAt(workflow, "on", "beta.yml"), "workflow_dispatch", "beta.yml.on"), "inputs", "beta.yml.on.workflow_dispatch");
  assert.equal(recordAt(inputs, "version", "inputs").required, true);
  const archive = await stepRun("beta.yml", "beta", "Archive and export beta ipa");
  assert.match(archive, /archive-ios\.sh "\$PUTIO_BETA_APP_VERSION"/);
  assert.doesNotMatch(archive, /MARKETING_VERSION|showBuildSettings/, "the project's version never reaches a TestFlight build");

  const run = await stepRun("beta.yml", "beta", "Prepare beta metadata");
  const prepare = async (version: string) => {
    const dir = await tempDir(t);
    await mkdir(join(dir, "scripts"));
    await cp(fileURLToPath(new URL("build-number.sh", import.meta.url)), join(dir, "scripts/build-number.sh"));
    await writeFile(join(dir, "env"), "");
    const { status } = spawnSync("bash", ["-eo", "pipefail", "-c", run], {
      cwd: dir,
      env: { PATH: process.env.PATH, PUTIO_BETA_APP_VERSION: version, PUTIO_BETA_GROUPS: "Beta", PROCESSING_TIMEOUT_MINUTES: "20", GITHUB_ENV: join(dir, "env"), RUNNER_TEMP: dir },
    });
    return { status, env: await readFile(join(dir, "env"), "utf8") };
  };
  const built = await prepare("3.2.1");
  assert.equal(built.status, 0);
  assert.match(built.env, /^PUTIO_BETA_APP_VERSION=3\.2\.1$/m);
  for (const version of ["", "3.2", "v3.2.1", "3.2.1\nX=1"]) assert.equal((await prepare(version)).status, 1, JSON.stringify(version));
});

const fakeGh = `#!/bin/bash
args="$*"
printf '%s\\n' "\${args//$'\\n'/\\\\n}" >> "$GH_LOG"
case "$*" in
  *"--method POST"*"/git/tags"*) echo '{"sha":"t1"}' ;;
  *"--method POST"*) echo '{}' ;;
  *"/git/ref/tags/"*) [ -n "$FAKE_REF" ] || { echo '{"message":"Not Found","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1; }; printf '%s\\n' "$FAKE_REF" ;;
  *"/git/tags/"*) printf '%s\\n' "$FAKE_TAG" ;;
  *"/branches/legacy") printf '%s\\n' "$FAKE_BRANCH" ;;
  *"/branches/"*) echo '{"message":"Branch not found","status":"404"}'; echo "gh: Branch not found (HTTP 404)" >&2; exit 1 ;;
  *"/compare/"*) printf '{"status":"%s"}\\n' "$FAKE_COMPARE" ;;
  *) exit 1 ;;
esac
`;

const SHA = "a".repeat(40);
const annotatedRef = JSON.stringify({ object: { type: "tag", sha: "t1" } });
const lightweightRef = JSON.stringify({ object: { type: "commit", sha: SHA } });
const tagObject = (sha: string, build: string) => JSON.stringify({ tag: "v3.0.1", object: { type: "commit", sha }, message: `put.io 3.0.1\n\nBuild-Number: ${build}\n` });

const runWithGh = async (t: test.TestContext, run: string, env: Record<string, string>) => {
  const dir = await tempDir(t);
  await writeFile(join(dir, "gh"), fakeGh);
  await chmod(join(dir, "gh"), 0o755);
  await writeFile(join(dir, "gh.log"), "");
  const result = spawnSync("bash", ["-eo", "pipefail", "-c", run], {
    encoding: "utf8",
    env: { PATH: `${dir}:${process.env.PATH}`, GH_LOG: join(dir, "gh.log"), GITHUB_REPOSITORY: "putdotio/putio-ios", GITHUB_STEP_SUMMARY: join(dir, "summary"), ...env },
  });
  return { status: result.status, stderr: result.stderr, calls: (await readFile(join(dir, "gh.log"), "utf8")).split("\n").filter(Boolean) };
};

test("release tags with an annotated tag that names the uploaded build", async (t) => {
  const run = await stepRun("release.yml", "tag", "Create v${{ inputs.version }}");
  const env = { RELEASE_VERSION: "3.0.1", SHA, BUILD_NUMBER: "261019.1230" };

  const created = await runWithGh(t, run, { ...env, FAKE_REF: "" });
  assert.equal(created.status, 0, created.stderr);
  const tagPost = created.calls.find((call) => call.includes("--method POST") && call.includes("/git/tags"));
  assert.ok(tagPost, "creates a tag object");
  assert.match(tagPost, new RegExp(`object=${SHA}`));
  assert.match(tagPost, /message=put\.io 3\.0\.1\\n\\nBuild-Number: 261019.1230$/m);
  assert.ok(created.calls.some((call) => call.includes("ref=refs/tags/v3.0.1") && call.includes("sha=t1")), "the ref points at the tag object");

  const rerun = await runWithGh(t, run, { ...env, FAKE_REF: annotatedRef, FAKE_TAG: tagObject(SHA, "261019.1230") });
  assert.equal(rerun.status, 0, rerun.stderr);
  assert.equal(rerun.calls.some((call) => call.includes("--method POST")), false, "a re-run of the same build changes nothing");

  const refusals: [string, string][] = [[annotatedRef, tagObject("b".repeat(40), "261019.1230")], [annotatedRef, tagObject(SHA, "261018.1200")], [lightweightRef, ""]];
  for (const [ref, tag] of refusals) {
    const refused = await runWithGh(t, run, { ...env, FAKE_REF: ref, FAKE_TAG: tag });
    assert.equal(refused.status, 1, `${ref} ${tag}`);
    assert.equal(refused.calls.some((call) => call.includes("--method POST")), false);
  }
});

test("delivery takes the protected legacy head it was dispatched on, or a published v* tag, and nothing else", async (t) => {
  const run = await stepRun("delivery-ref.yml", "validate", "Validate the workflow event ref and SHA");
  const valid = {
    RUN_SHA: SHA, EXPECTED_SHA: SHA, EVENT_NAME: "workflow_dispatch", ALLOW_RELEASE_TAG: "false", RELEASE_TAG: "",
    FAKE_BRANCH: JSON.stringify({ protected: true, commit: { sha: SHA } }),
  };
  const deliver = async (overrides: Record<string, string>) => {
    const dir = await tempDir(t);
    const output = join(dir, "output");
    await writeFile(output, "");
    const result = await runWithGh(t, run, { ...valid, GITHUB_OUTPUT: output, ...overrides });
    return { ...result, output: await readFile(output, "utf8") };
  };

  const approved = await deliver({ RUN_REF: "refs/heads/legacy" });
  assert.equal(approved.status, 0, approved.stderr);
  assert.equal(approved.output, `sha=${SHA}\n`);
  assert.deepEqual(approved.calls, ["api repos/putdotio/putio-ios/branches/legacy"], "legacy is checked against its protected head");
  const release = { EVENT_NAME: "release", ALLOW_RELEASE_TAG: "true", EXPECTED_SHA: "" };
  const tag = await deliver({ ...release, RUN_REF: "refs/tags/v3.0.1", RELEASE_TAG: "v3.0.1" });
  assert.equal(tag.status, 0, tag.stderr);
  assert.equal(tag.output, `sha=${SHA}\n`, "a caller that allows release tags still takes one");
  assert.deepEqual(tag.calls, [], "a release tag needs no branch lookup");

  const refusals: [string, Record<string, string>, RegExp][] = [
    ["a dispatch from main", { RUN_REF: "refs/heads/main" }, /accepts only protected legacy.*, not refs\/heads\/main$/m],
    ["a dispatch from next", { RUN_REF: "refs/heads/next" }, /accepts only protected legacy.*, not refs\/heads\/next$/m],
    ["a dispatch from a feature branch", { RUN_REF: "refs/heads/feature" }, /accepts only protected legacy.*, not refs\/heads\/feature$/m],
    ["a release tag the caller doesn't allow", { RUN_REF: "refs/tags/v3.0.1", EVENT_NAME: "release", RELEASE_TAG: "v3.0.1" }, /accepts only protected legacy.*, not refs\/tags\/v3\.0\.1$/m],
    ["a release tag that isn't semantic", { ...release, RUN_REF: "refs/tags/vfoo", RELEASE_TAG: "vfoo" }, /exact semantic v\* tag ref/],
    ["a release tag that isn't the run ref", { ...release, RUN_REF: "refs/tags/v3.0.1", RELEASE_TAG: "v3.0.2" }, /exact semantic v\* tag ref/],
    ["a dispatch without expected_sha", { RUN_REF: "refs/heads/legacy", EXPECTED_SHA: "" }, /requires an exact expected_sha/],
    ["a branch that moved before the run", { RUN_REF: "refs/heads/legacy", EXPECTED_SHA: "b".repeat(40) }, /moved before the delivery workflow was created/],
    ["a branch that moved during the run", { RUN_REF: "refs/heads/legacy", FAKE_BRANCH: JSON.stringify({ protected: true, commit: { sha: "c".repeat(40) } }) }, /current head of the protected delivery branch/],
    ["an unprotected branch", { RUN_REF: "refs/heads/legacy", FAKE_BRANCH: JSON.stringify({ protected: false, commit: { sha: SHA } }) }, /current head of the protected delivery branch/],
  ];
  for (const [name, overrides, reason] of refusals) {
    const refused = await deliver(overrides);
    assert.equal(refused.status, 1, name);
    assert.match(refused.stderr, reason, name);
    assert.equal(refused.output, "", `${name} approves no commit`);
  }
});

test("submit takes the commit an annotated Release tag on protected legacy names for the build", async (t) => {
  const run = await stepRun("submit.yml", "validate-tag", "Resolve the release tag on protected legacy");
  const head = "c".repeat(40);
  const valid = {
    RUN_REF: "refs/heads/legacy", VERSION: "3.0.1", BUILD_NUMBER: "261019.1230",
    FAKE_REF: annotatedRef, FAKE_TAG: tagObject(SHA, "261019.1230"),
    FAKE_BRANCH: JSON.stringify({ protected: true, commit: { sha: head } }), FAKE_COMPARE: "ahead",
  };
  const submit = async (overrides: Record<string, string>) => {
    const dir = await tempDir(t);
    const output = join(dir, "output");
    await writeFile(output, "");
    const result = await runWithGh(t, run, { ...valid, GITHUB_OUTPUT: output, ...overrides });
    return { ...result, output: await readFile(output, "utf8") };
  };

  const later = await submit({});
  assert.equal(later.status, 0, later.stderr);
  assert.equal(later.output, `sha=${SHA}\n`, "an unrelated commit on legacy after the tag doesn't block it, and Submit checks out the tag");
  assert.ok(later.calls.includes("api repos/putdotio/putio-ios/branches/legacy"), "legacy vouches for the tag");
  assert.ok(later.calls.some((call) => call.includes(`/compare/${SHA}...${head}`)), "the tag must be an ancestor of the legacy head, not the reverse");
  assert.equal((await submit({ FAKE_COMPARE: "identical" })).status, 0, "the tag at the legacy head");

  const refusals: [string, Record<string, string>, RegExp][] = [
    ["a missing tag", { FAKE_REF: "" }, /does not exist/],
    ["a lightweight tag", { FAKE_REF: lightweightRef }, /not an annotated Release tag/],
    ["a tag object named for another version", { FAKE_TAG: tagObject(SHA, "261019.1230").replace('"v3.0.1"', '"v3.0.2"') }, /not the tag Release creates/],
    ["a tag message Release didn't write", { FAKE_TAG: tagObject(SHA, "261019.1230").replace("put.io 3.0.1", "hand-made") }, /not the tag Release creates/],
    ["a wrong Build-Number", { FAKE_TAG: tagObject(SHA, "261018.1200") }, /does not name build/],
    ["a longer Build-Number", { FAKE_TAG: tagObject(SHA, "261019.12300") }, /does not name build/],
    ["a tagged commit behind no legacy head", { FAKE_COMPARE: "diverged" }, /not on protected legacy/],
    ["a tagged commit ahead of legacy", { FAKE_COMPARE: "behind" }, /not on protected legacy/],
    ["an unprotected legacy", { FAKE_BRANCH: JSON.stringify({ protected: false, commit: { sha: head } }) }, /legacy is not protected/],
    ["a dispatch from main", { RUN_REF: "refs/heads/main" }, /only from protected legacy, not refs\/heads\/main$/m],
    ["a dispatch from next", { RUN_REF: "refs/heads/next" }, /only from protected legacy, not refs\/heads\/next$/m],
    ["a dispatch from a feature branch", { RUN_REF: "refs/heads/feature" }, /only from protected legacy, not refs\/heads\/feature$/m],
  ];
  for (const [name, overrides, reason] of refusals) {
    const refused = await submit(overrides);
    assert.equal(refused.status, 1, name);
    assert.match(refused.stderr, reason, name);
    assert.equal(refused.output, "", `${name} approves no commit`);
  }
});

test("delivery workflows and every script they run route to the tooling lane, where their tests run", async () => {
  const script = fileURLToPath(new URL("./ci-affected.sh", import.meta.url));
  const workflows = ["beta.yml", "release.yml", "screenshots.yml", "submit.yml", "delivery-ref.yml", "signing-check.yml"].map((name) => `.github/workflows/${name}`);
  const callers = [...workflows, "scripts/archive-ios.sh", "scripts/install-signing.sh"];
  const sources = await Promise.all(callers.map((path) => readFile(new URL(`../${path}`, import.meta.url), "utf8")));
  const scripts = new Set(sources.flatMap((source) => [...source.matchAll(/(scripts\/[\w.-]+\.(?:sh|ts))/g)].flatMap((match) => match[1] ?? [])));
  for (const expected of ["scripts/build-number.sh", "scripts/check-embedded-frameworks.sh", "scripts/upload-dsyms.sh", "scripts/install-signing.sh"]) {
    assert.ok(scripts.has(expected), `${expected} among ${[...scripts].join(" ")}`);
  }
  for (const path of [...workflows, ...scripts, "scripts/check-signing-profile.ts"]) {
    const result = spawnSync("sh", [script], { encoding: "utf8", input: `${path}\n` });
    assert.match(result.stdout, /^tooling=true$/m, path);
  }
});

test("build numbers stay two dotted parts that Google Cast accepts and App Store Connect sorts by time", async (t) => {
  const dir = await tempDir(t);
  await writeFile(join(dir, "date"), '#!/bin/sh\necho "$FAKE_NOW"\n');
  await chmod(join(dir, "date"), 0o755);
  const buildNumber = (now: string) => {
    const result = spawnSync("bash", [fileURLToPath(new URL("./build-number.sh", import.meta.url))], {
      encoding: "utf8",
      env: { PATH: `${dir}:${process.env.PATH}`, FAKE_NOW: now },
    });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.trim();
  };
  const builds = ["261109 0905", "261109 1838", "261109 2359", "261110 0000", "261110 0005"].map(buildNumber);

  assert.deepEqual(builds, ["261109.905", "261109.1838", "261109.2359", "261110.0", "261110.5"]);
  for (const build of builds) assert.match(build, /^[0-9]{1,6}\.[0-9]{1,6}$/);
  const order = builds.map((build) => build.split(".").map(Number)).map(([day = 0, minute = 0]) => day * 10_000 + minute);
  assert.deepEqual(order, [...new Set(order)].sort((a, b) => a - b), "each build sorts above the one before it");
});

test("macOS delivery checkouts keep no GitHub token on disk", async () => {
  for (const [name, job] of [["beta.yml", "beta"], ["release.yml", "release"]] as const) {
    const workflow = await loadYaml(`.github/workflows/${name}`);
    const steps = arrayAt(recordAt(recordAt(workflow, "jobs", name), job, name), "steps", job).map((step) => asRecord(step, "step"));
    const checkouts = steps.filter((step) => String(step.uses).startsWith("actions/checkout@"));
    assert.equal(checkouts.length, 1, name);
    assert.equal(recordAt(checkouts[0] ?? {}, "with", name)["persist-credentials"], false, name);
  }
});

test("nothing runs fastlane or match: Beta and Release sign with asc and the release Environment's p12", async () => {
  await assert.rejects(readFile(new URL("../fastlane/Fastfile", import.meta.url)), { code: "ENOENT" });
  for (const file of [".github/actions/load-ios-release-secrets/action.yml", "scripts/archive-ios.sh"]) {
    assert.doesNotMatch(await readFile(new URL(`../${file}`, import.meta.url), "utf8"), /fastlane|MATCH_|PUTIO_APPLE_ID|PUTIO_ITC_TEAM_ID/i, file);
  }
  for (const [name, job] of [["beta.yml", "beta"], ["release.yml", "release"]] as const) {
    const raw = await readFile(new URL(`../.github/workflows/${name}`, import.meta.url), "utf8");
    assert.doesNotMatch(raw, /fastlane|MATCH_|PUTIO_APPLE_ID|PUTIO_ITC_TEAM_ID/i, name);
    const workflow = await loadYaml(`.github/workflows/${name}`);
    const steps = arrayAt(recordAt(recordAt(workflow, "jobs", name), job, name), "steps", job).map((step) => asRecord(step, "step"));
    const at = (pattern: RegExp) => steps.findIndex((step) => pattern.test(String(step.run ?? "")));
    const asc = at(/install-asc\.sh/);
    const signing = at(/scripts\/install-signing\.sh/);
    const archive = at(/scripts\/archive-ios\.sh/);
    const cleanup = at(/asc signing keychain delete --keychain "\$PUTIO_SIGNING_KEYCHAIN"/);
    assert.ok(asc >= 0 && asc < signing && signing < archive && archive < cleanup, `${name}: asc, signing, archive, then delete the keychain`);
    assert.equal(cleanup, steps.length - 1, `${name}: deleting the keychain can't hold back the upload`);
    assert.match(String(steps[cleanup]?.if), /always\(\)/);
    assert.deepEqual(
      Object.entries(recordAt(steps[signing] ?? {}, "env", name)).filter(([key]) => key.startsWith("APPLE_")),
      [["APPLE_DISTRIBUTION_P12", "${{ secrets.APPLE_DISTRIBUTION_P12 }}"], ["APPLE_DISTRIBUTION_P12_PASSWORD", "${{ secrets.APPLE_DISTRIBUTION_P12_PASSWORD }}"]],
    );
  }
});

const fakeXcodebuild = `#!/bin/bash
echo "$*" >> "$XCODEBUILD_LOG"
mode="\${@: -1}"
[ "$1" = -exportArchive ] && mode=export
while [ "$#" -gt 0 ]; do
  case "$mode:$1" in
    archive:-archivePath)
      for name in Putio.app Sentry.framework; do
        mkdir -p "$2/dSYMs/$name.dSYM/Contents/Resources/DWARF"
        echo "dwarf for $name" > "$2/dSYMs/$name.dSYM/Contents/Resources/DWARF/\${name%.*}"
      done
      mkdir -p "$2/Products/Applications/Putio.app/Frameworks/Sentry.framework"
      touch "$2/Products/Applications/Putio.app/Putio" "$2/Products/Applications/Putio.app/Frameworks/Sentry.framework/Sentry"
      ;;
    export:-exportOptionsPlist) cp "$2" "$EXPORT_OPTIONS" ;;
    export:-exportPath) mkdir -p "$2" && touch "$2/Putio.ipa" ;;
  esac
  shift
done
`;

const archiveFixture = async (t: test.TestContext) => {
  const dir = await tempDir(t);
  await writeFile(join(dir, "xcodebuild"), fakeXcodebuild);
  await writeFile(join(dir, "plutil"), "#!/bin/sh\n");
  await writeFile(join(dir, "otool"), `#!/bin/sh\necho "$2:"\nfor framework in Sentry $FAKE_LINKED_FRAMEWORKS; do echo "\t@rpath/$framework.framework/$framework (compatibility version 1.0.0)"; done\n`);
  for (const tool of ["xcodebuild", "plutil", "otool"]) await chmod(join(dir, tool), 0o755);
  const run = (env: Record<string, string>) =>
    spawnSync("bash", [fileURLToPath(new URL("./archive-ios.sh", import.meta.url)), "3.0.1", "1", join(dir, "a.ipa"), join(dir, "dsyms")], {
      encoding: "utf8",
      env: {
        PATH: `${dir}:${process.env.PATH}`, XCODEBUILD_LOG: join(dir, "xcodebuild.log"), EXPORT_OPTIONS: join(dir, "ExportOptions.plist"),
        PUTIO_APP_IDENTIFIER: "com.example.app", PUTIO_DEVELOPMENT_TEAM: "TEAM123456", PUTIO_PRIMARY_APP_ICON: "AppIcon", ...env,
      },
    });
  return { dir, run };
};

test("the archive keeps every dSYM after it removes the xcarchive", async (t) => {
  const { dir, run } = await archiveFixture(t);
  const result = run({ PUTIO_PROVISIONING_PROFILE_UUID: "12345678-1234-1234-1234-123456789ABC" });
  assert.equal(result.status, 0, result.stderr);
  const archivePath = /-archivePath (\S+)/.exec(await readFile(join(dir, "xcodebuild.log"), "utf8"))?.[1];
  assert.ok(archivePath);
  await assert.rejects(readFile(join(archivePath, "dSYMs/Putio.app.dSYM/Contents/Resources/DWARF/Putio")), { code: "ENOENT" });
  assert.equal(await readFile(join(dir, "dsyms/Putio.app.dSYM/Contents/Resources/DWARF/Putio"), "utf8"), "dwarf for Putio.app\n");
  assert.equal(await readFile(join(dir, "dsyms/Sentry.framework.dSYM/Contents/Resources/DWARF/Sentry"), "utf8"), "dwarf for Sentry.framework\n");
});

test("the archive stops before export when the app links a framework it doesn't embed", async (t) => {
  const { dir, run } = await archiveFixture(t);
  const result = run({ PUTIO_PROVISIONING_PROFILE_UUID: "12345678-1234-1234-1234-123456789ABC", FAKE_LINKED_FRAMEWORKS: "RealmSwift" });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /links @rpath\/RealmSwift\.framework\/RealmSwift but does not embed it/);
  assert.doesNotMatch(await readFile(join(dir, "xcodebuild.log"), "utf8"), /-exportArchive/);
});

test("the archive signs and exports with the profile install-signing.sh checked", async (t) => {
  const { dir, run: archive } = await archiveFixture(t);

  const missing = archive({});
  assert.notEqual(missing.status, 0);
  assert.match(missing.stderr, /PUTIO_PROVISIONING_PROFILE_UUID/, "an archive without the checked profile stops before xcodebuild");

  const uuid = "12345678-1234-1234-1234-123456789ABC";
  const signed = archive({ PUTIO_PROVISIONING_PROFILE_UUID: uuid });
  assert.equal(signed.status, 0, signed.stderr);
  const log = await readFile(join(dir, "xcodebuild.log"), "utf8");
  assert.match(log, new RegExp(`archive.*PUTIO_PROVISIONING_PROFILE_SPECIFIER=${uuid}|PUTIO_PROVISIONING_PROFILE_SPECIFIER=${uuid}.*archive`));
  assert.doesNotMatch(log, /(^| )PROVISIONING_PROFILE_SPECIFIER=/m, "a command-line profile would also reach the package targets");
  assert.match(await readFile(join(dir, "ExportOptions.plist"), "utf8"), new RegExp(`<key>com\\.example\\.app</key>\\s*<string>${uuid}</string>`));
});

test("screenshots upload the listing after a failed Plan and leave submission readiness to Submit", async () => {
  const workflow = await loadYaml(".github/workflows/screenshots.yml");
  const job = recordAt(recordAt(workflow, "jobs", "screenshots.yml"), "screenshots", "screenshots.yml.jobs");
  const steps = arrayAt(job, "steps", "screenshots").map((step) => asRecord(step, "step"));
  const named = (name: string) => steps.find((step) => step.name === name) ?? {};
  assert.equal(named("Plan").id, "plan");
  assert.match(String(named("Upload the current App Store Connect listing").if), /!cancelled\(\)/);
  assert.ok(!steps.some((step) => /app-store\.ts validate/.test(String(step.run ?? ""))), "the listing lane runs before a build is attached");
});

const validSentryDsn = "https://synthetickey@o0.ingest.example.invalid/5282170";

const releasePreflight = async () => {
  const action = await loadYaml(".github/actions/load-ios-release-secrets/action.yml");
  const steps = arrayAt(recordAt(action, "runs", "action.yml"), "steps", "action.yml.runs");
  const preflight = steps
    .map((step, index) => asRecord(step, `action.yml.runs.steps[${index}]`))
    .find((step) => step.name === "Require release environment secrets");
  assert.ok(preflight, "action.yml must have a 'Require release environment secrets' step");
  const run = String(preflight.run);
  const secrets = Object.fromEntries([...run.matchAll(/^\s+([A-Z][A-Z0-9_]*)$/gm)].map(([, name]) => [name, "synthetic"]));
  return (overrides: Record<string, string>) =>
    spawnSync("bash", ["-c", run], {
      encoding: "utf8",
      env: { PATH: process.env.PATH, ...secrets, PUTIO_SENTRY_DSN: validSentryDsn, ...overrides },
    });
};

test("release builds fail without a Sentry DSN for project ios", async () => {
  const preflight = await releasePreflight();
  const status = (dsn: string) => preflight({ PUTIO_SENTRY_DSN: dsn }).status;

  assert.equal(status(validSentryDsn), 0);
  for (const dsn of [
    "",
    "not a dsn",
    "https://synthetickey@o0.ingest.example.invalid/5282171",
    "https://synthetickey@o0.ingest.example.invalid?x=/5282170",
  ]) {
    assert.equal(status(dsn), 1, dsn);
  }
});

test("release builds fail without well-formed Intercom keys", async () => {
  const preflight = await releasePreflight();

  for (const name of ["PUTIO_INTERCOM_API_KEY", "PUTIO_INTERCOM_APP_ID"]) {
    assert.equal(preflight({ [name]: "Synthetic.key_0:a-z" }).status, 0, name);
    for (const value of ["", "null", "canary value", "canary\n", "'canary'", "canary/key"]) {
      const result = preflight({ [name]: value });
      assert.equal(result.status, 1, `${name}=${JSON.stringify(value)}`);
      assert.match(result.stderr, new RegExp(name));
      assert.doesNotMatch(result.stdout + result.stderr, /canary/, "the preflight must not print the value");
    }
  }
});

test("the dSYM upload sends the kept symbols to Sentry putio/ios and fails loudly without them", async (t) => {
  const dir = await tempDir(t);
  await writeFile(join(dir, "sentry-cli"), '#!/bin/bash\necho "${SENTRY_ORG-unset} ${SENTRY_PROJECT-unset} $*" >> "$SENTRY_LOG"\nexit "${FAKE_SENTRY_STATUS:-0}"\n');
  await chmod(join(dir, "sentry-cli"), 0o755);
  const dsyms = join(dir, "dsyms");
  await mkdir(join(dsyms, "Putio.app.dSYM/Contents/Resources/DWARF"), { recursive: true });
  await mkdir(join(dir, "empty"));
  const summary = join(dir, "summary.md");
  const upload = async (env: Record<string, string>, path = dsyms) => {
    await writeFile(join(dir, "sentry.log"), "");
    await writeFile(summary, "");
    const result = spawnSync(fileURLToPath(new URL("./upload-dsyms.sh", import.meta.url)), [path], {
      encoding: "utf8",
      env: { PATH: `${dir}:${process.env.PATH}`, SENTRY_LOG: join(dir, "sentry.log"), GITHUB_STEP_SUMMARY: summary, SENTRY_AUTH_TOKEN: "synthetic", ...env },
    });
    return { ...result, calls: (await readFile(join(dir, "sentry.log"), "utf8")).split("\n").filter(Boolean), summary: await readFile(summary, "utf8") };
  };

  const expected = [`unset unset debug-files upload --org putio --project ios --wait-for 600 ${dsyms}`];
  for (const [name, env] of [
    ["no organization in the environment", {}],
    ["an unset repository variable", { SENTRY_ORG: "" }],
    ["another organization or project", { SENTRY_ORG: "example", SENTRY_PROJECT: "example" }],
  ] as const) {
    const uploaded = await upload(env);
    assert.equal(uploaded.status, 0, `${name}: ${uploaded.stdout}`);
    assert.deepEqual(uploaded.calls, expected, name);
    assert.equal(uploaded.summary, "", name);
  }

  const refusals: [string, Record<string, string>, string, RegExp][] = [
    ["an empty token", { SENTRY_AUTH_TOKEN: "" }, dsyms, /SENTRY_AUTH_TOKEN is empty/],
    ["no app dSYM", {}, join(dir, "empty"), /no Putio\.app\.dSYM/],
  ];
  for (const [name, env, path, reason] of refusals) {
    const refused = await upload(env, path);
    assert.equal(refused.status, 1, name);
    assert.match(refused.stdout, new RegExp(`^::error title=Sentry dSYM upload::.*${reason.source}`, "m"), name);
    assert.match(refused.summary, reason, `${name} shows in the job summary`);
    assert.deepEqual(refused.calls, [], `${name} calls no sentry-cli`);
  }

  const failed = await upload({ FAKE_SENTRY_STATUS: "1" });
  assert.equal(failed.status, 1);
  assert.match(failed.stdout, /^::error title=Sentry dSYM upload::sentry-cli could not upload/m);
  assert.match(failed.summary, /Sentry dSYM upload failed[\s\S]*sentry-cli could not upload/, "a failed upload shows in the job summary");
});

test("Beta and Release keep the archive's dSYMs and upload them without holding back the App Store build", async () => {
  assert.match(await readFile(new URL("../mise.toml", import.meta.url), "utf8"), /^sentry-cli = "\d+\.\d+\.\d+"$/m);
  for (const [name, job, dsymPath] of [["beta.yml", "beta", "PUTIO_BETA_DSYM_PATH"], ["release.yml", "release", "PUTIO_RELEASE_DSYM_PATH"]] as const) {
    const workflow = await loadYaml(`.github/workflows/${name}`);
    const steps = arrayAt(recordAt(recordAt(workflow, "jobs", name), job, name), "steps", job).map((step) => asRecord(step, "step"));
    const at = (predicate: (step: RecordValue) => boolean) => steps.findIndex(predicate);
    const archive = at((step) => /scripts\/archive-ios\.sh/.test(String(step.run ?? "")));
    const appStore = at((step) => /asc publish (testflight|appstore)/.test(String(step.run ?? "")));
    const keep = at((step) => String(step.uses).startsWith("actions/upload-artifact@"));
    const sentry = at((step) => /scripts\/upload-dsyms\.sh/.test(String(step.run ?? "")));
    const cleanup = steps.length - 1;
    assert.ok(archive >= 0 && keep === archive + 1 && sentry === keep + 1 && sentry < appStore && appStore < cleanup, `${name}: archive, keep, Sentry, App Store upload, cleanup`);

    assert.match(String(steps[archive]?.run), new RegExp(`archive-ios\\.sh .*"\\$${dsymPath}"$`, "m"), `${name} archives its dSYMs to ${dsymPath}`);
    for (const step of [steps[keep], steps[sentry]]) {
      assert.equal(step?.["continue-on-error"], true, `${name} ${String(step?.name)} can't fail the delivery`);
    }
    assert.equal(recordAt(steps[keep] ?? {}, "with", name).path, `\${{ env.${dsymPath} }}`);
    assert.equal(recordAt(steps[keep] ?? {}, "with", name)["if-no-files-found"], "error");
    assert.equal(recordAt(steps[keep] ?? {}, "with", name)["retention-days"], 90, `${name} keeps the dSYMs for the longest retention`);
    const env = recordAt(steps[sentry] ?? {}, "env", name);
    assert.equal(env.SENTRY_AUTH_TOKEN, "${{ secrets.SENTRY_AUTH_TOKEN }}");
    assert.deepEqual(Object.keys(env), ["SENTRY_AUTH_TOKEN"], `${name} leaves the Sentry organization and project to the script`);
    assert.match(String(steps[sentry]?.run), /^mise install sentry-cli$/m);
    assert.match(String(steps[sentry]?.run), new RegExp(`mise exec sentry-cli -- \\./scripts/upload-dsyms\\.sh "\\$${dsymPath}"`));
  }
});
