import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { eligible, green, permission, permitted, relevant, testerNotes } from "./beta-nightly.ts";
import { ledger, reserve } from "./beta-state.ts";

const sha = "e".repeat(40);
const baseline = { sha: "a".repeat(40), mode: "candidate", version: "4.0.0", build: "1" };
const initial = ledger({ baseline, floor: "1", revision: 1, candidate: null, pending: null, receipts: null });

test("the first scheduled tick needs one exact unshipped main SHA and cannot replay a claim", () => {
  const env = { GITHUB_EVENT_NAME: "schedule", GITHUB_REF: "refs/heads/main", GITHUB_SHA: sha,
    GITHUB_REPOSITORY: "putdotio/putio-ios", APPLE_NIGHTLY_FIRST_SHA: sha };
  assert.equal(permission(env, sha), "first");
  assert.equal(permission({ ...env, APPLE_NIGHTLY_ENABLED: "false" }, sha), "first");
  assert.equal(permission({ ...env, APPLE_NIGHTLY_ENABLED: "true", APPLE_NIGHTLY_FIRST_SHA: "" }, sha), "daily");
  assert.equal(permission({ ...env, GITHUB_EVENT_NAME: "workflow_dispatch", APPLE_NIGHTLY_ENABLED: "true", APPLE_NIGHTLY_FIRST_SHA: "" }, sha), undefined);
  for (const change of [{ APPLE_NIGHTLY_FIRST_SHA: "" }, { APPLE_NIGHTLY_FIRST_SHA: baseline.sha },
    { GITHUB_SHA: baseline.sha }, { GITHUB_EVENT_NAME: "push" }, { GITHUB_REF: "refs/heads/dev" },
    { GITHUB_REPOSITORY: "fork/putio-ios" }, { APPLE_NIGHTLY_ENABLED: "true" }]) {
    assert.equal(permission({ ...env, ...change }, sha), undefined);
  }
  assert.equal(permitted({ ...initial, baseline: { ...initial.baseline, sha } }, env, sha), false);
  const pending = reserve(initial, { mode: "nightly", sha, version: baseline.version }, ["staff"], 1);
  assert.equal(permitted(pending, env, sha), false);
  assert.equal(permitted(ledger({ ...initial, firstSha: sha }), env, sha), false);
  assert.equal(permitted(ledger({ ...initial, firstSha: sha, firstRejected: true }), env, sha), false);
  assert.equal(permitted(ledger({ ...initial, firstSha: baseline.sha, firstRejected: true }),
    { ...env, APPLE_NIGHTLY_FIRST_SHA: "", APPLE_NIGHTLY_ENABLED: "true" }, sha), false);
  assert.throws(() => ledger({ ...initial, firstRejected: true }));
  assert.throws(() => ledger({ ...initial, firstSha: "unknown" }));
});

test("disabled planning and dry runs never access a journal, store or notifier", () => {
  for (const command of ["plan", "begin"]) {
    const run = spawnSync(process.execPath, ["scripts/beta-journal.ts", command], {
      encoding: "utf8", env: { PATH: "", DRY_RUN: "true" },
    });
    assert.equal(run.status, 0, run.stderr);
    if (command === "plan") assert.equal(run.stdout, "");
    else assert.match(run.stdout, /^build-number=/);
  }
});

test("the latest push verdict must be successful on this repository, branch and SHA", () => {
  const pass = { head_sha: sha, head_branch: "main", head_repository: { full_name: "putdotio/putio-ios" },
    status: "completed", conclusion: "success", event: "push" };
  const check = (runs: unknown[]) => green((path) => {
    if (path === "branches/main") return { commit: { sha } };
    assert.match(path, /branch=main&event=push&head_sha=e{40}&per_page=1$/);
    return { workflow_runs: runs };
  }, sha);
  assert.ok(check([pass]));
  for (const change of [{ status: "queued" }, { status: "in_progress" }, { conclusion: "failure" }, { event: "pull_request" },
    { head_branch: "other" }, { head_sha: baseline.sha }, { head_repository: { full_name: "fork/putio-ios" } }]) {
    assert.equal(check([{ ...pass, ...change }, pass]), false);
  }
  assert.equal(check([]), false);
  assert.equal(green(() => ({ commit: { sha: baseline.sha } }), sha), false);
  assert.throws(() => green(() => { throw new Error("503"); }, sha), /503/);
  assert.throws(() => check([{}]), /verdict/);
});

test("unknown inputs ship; docs, tests and CI alone do not", () => {
  const skip = ["Tests/iOS/Files.swift", "Packages/PutioCore/Tests/A.swift", "scripts/a.test.ts", "docs/intro.md", "README.md",
    ".github/workflows/ci.yml", "scripts/verify.sh", "Tools/PutioHarness/Sources/Harness.swift"];
  for (const path of skip) assert.equal(relevant(path), false, path);
  for (const path of ["Apps/iOS/Sources/Localizable.xcstrings", "Packages/PutioCore/Sources/Core.swift", "Tuist/Package.resolved",
    "Project.swift", "pnpm-lock.yaml", "scripts/artwork.swift", "Apps/tvOS/Resources/X.png", "new/input"]) {
    assert.equal(eligible(initial, sha, () => [...skip, path]), true, path);
  }
  assert.equal(eligible(initial, sha, () => skip), false);
  assert.equal(eligible(initial, baseline.sha, () => assert.fail()), false);
  const pending = reserve(initial, { mode: "nightly", sha, version: baseline.version }, ["staff"], 1);
  assert.throws(() => eligible(pending, "c".repeat(40), () => []), /interrupted/);
  assert.equal(eligible(reserve(initial, { mode: "candidate", sha, version: baseline.version }, ["staff"], 1), sha, () => assert.fail()), false);
});

test("only reserved nightlies tolerate a descendant with exclusively test or documentation changes", () => {
  const after = "c".repeat(40);
  const allowed = (files: unknown[], status = "ahead", conclusion = "success") => green((path) => {
    if (path === "branches/main") return { commit: { sha: after } };
    if (path === `compare/${sha}...${after}`) return { status, files };
    assert.match(path, new RegExp(`head_sha=${sha}`));
    return { workflow_runs: [{ head_sha: sha, head_branch: "main", head_repository: { full_name: "putdotio/putio-ios" },
      status: "completed", conclusion, event: "push" }] };
  }, sha, true);
  const tests = { filename: "Tests/iOS/Sources/Offline/OfflineDownloadsTests.swift" };
  assert.ok(allowed([tests, { filename: "CONTRIBUTING.md" }]));
  assert.ok(!allowed([tests], "diverged"));
  assert.ok(!allowed([tests], "ahead", "failure"));
  assert.ok(!allowed([{ ...tests, previous_filename: "Apps/iOS/App.swift" }]));
  assert.ok(!allowed([{ filename: ".github/workflows/beta.yml" }]));
  assert.ok(!allowed(Array(300).fill(tests)));
  assert.ok(!allowed([]));
});

test("the planner checks the real Git range and consumes a fresh pin once after a verified rejection", (t) => {
  const cwd = mkdtempSync(join(tmpdir(), "nightly-diff-"));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const git = (...args: string[]) => execFileSync("git", args, { cwd, encoding: "utf8" }).trim();
  git("init", "-q");
  writeFileSync(join(cwd, "App.swift"), "import SwiftUI");
  git("add", ".");
  const commit = () => git("-c", "user.email=test@example.com", "-c", "user.name=test", "-c", "commit.gpgsign=false", "commit", "-qm", "test");
  commit();
  const base = git("rev-parse", "HEAD");
  mkdirSync(join(cwd, "docs"));
  git("mv", "App.swift", "docs/App.swift");
  commit();
  const env = { ...process.env, GIT_DIR: join(cwd, ".git"), GIT_WORK_TREE: cwd };
  const run = (start: string) => spawnSync(process.execPath, ["--input-type=module", "-e",
    `import {changed} from './scripts/beta-nightly.ts'; console.log(JSON.stringify(changed('${start}', 'HEAD')))`],
    { env, encoding: "utf8" });
  assert.deepEqual(JSON.parse(run(base).stdout), ["App.swift", "docs/App.swift"]);
  assert.notEqual(run(sha).status, 0);

  mkdirSync(join(cwd, "Config"));
  writeFileSync(join(cwd, "Config/Version.txt"), "5.0.0\n");
  git("add", "Config/Version.txt");
  commit();
  const head = git("rev-parse", "HEAD");
  const file = join(cwd, "state.json");
  writeFileSync(file, JSON.stringify({ ...initial, baseline: { ...initial.baseline, sha: base } }));
  writeFileSync(join(cwd, "gh"), `#!${process.execPath}
const fs = require("node:fs");
const sha = process.env.GITHUB_SHA;
const path = process.argv.at(-1);
const show = value => console.log(JSON.stringify(value));
if (path.endsWith("branches/main")) show({commit: {sha}});
else if (path.includes("ci.yml/runs?")) show({workflow_runs: [{head_sha:sha,head_branch:"main",
  head_repository:{full_name:"putdotio/putio-ios"},status:"completed",conclusion:"success",event:"push"}]});
else if (path.endsWith("actions/variables/DELIVERY_STATE") && process.env.GH_TOKEN === "fixture") {
  show({name:"DELIVERY_STATE",value:fs.readFileSync(process.env.FILE,"utf8")});
} else if (path === "-" && process.argv.includes("PATCH") && process.env.GH_TOKEN === "fixture") {
  const body = JSON.parse(fs.readFileSync(0));
  fs.writeFileSync(process.env.FILE,body.value);
} else process.exit(2);
`, { mode: 0o755 });
  const invoke = (command: string, first: string, event = "workflow_dispatch", ...args: string[]) => {
    const result = spawnSync(process.execPath, [join(process.cwd(), "scripts/beta-journal.ts"), command, ...args], {
      cwd, encoding: "utf8", env: {
        GIT_DIR: env.GIT_DIR, GIT_WORK_TREE: cwd, FILE: file, PATH: `${cwd}:/usr/bin:/bin`,
        GITHUB_SHA: head, SHA: head, GITHUB_REF: "refs/heads/main", GITHUB_EVENT_NAME: event,
        GITHUB_REPOSITORY: "putdotio/putio-ios", APPLE_NIGHTLY_FIRST_SHA: first,
        GITHUB_ACTIONS: "true", CHECKPOINT_TOKEN: "fixture", DELIVERY_STATE: readFileSync(file, "utf8"),
        PUTIO_BETA_MODE: "nightly", PUTIO_BETA_VERSION: "5.0.0", DRY_RUN: "false",
        NOTES_BASE: base, BETA_GROUPS: "staff",
      },
    });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout;
  };
  assert.equal(invoke("plan", base), "");
  assert.match(invoke("plan", head, "schedule"), /eligible=true/);
  assert.match(invoke("plan", head), /version=5\.0\.0\neligible=true/);
  assert.match(invoke("begin", head), /build-number=/);
  assert.match(invoke("inspect", head), new RegExp(`"firstSha": "${head}"`));
  assert.equal(invoke("plan", head), "");
  assert.equal(invoke("begin", head), "");
  assert.equal(invoke("begin", head, "schedule"), "");

  const rejected = "301797.426494.868000";
  const state = JSON.parse(readFileSync(file, "utf8"));
  state.floor = state.pending.build = rejected;
  state.firstSha = state.pending.sha = sha;
  state.pending.IOS = "uploading";
  writeFileSync(file, JSON.stringify(state));
  writeFileSync(join(cwd, "Config/AppStore.json"), JSON.stringify({ appId: "42" }));
  writeFileSync(join(cwd, "asc"), `#!${process.execPath}
const args = process.argv.slice(2);
const value = flag => args[args.indexOf(flag) + 1];
if (value("--app") !== "42" || args[0] !== "builds") process.exit(1);
if (args[1] === "list") console.log('{"data":[]}');
else if (args[1] === "uploads" && args[2] === "list") {
  const platform = value("--platform");
  console.log(JSON.stringify({data: platform === "TV_OS" ? [] : [{
    type:"buildUploads", id:"upload-1", attributes:{platform, cfBundleVersion:"${rejected}",
      cfBundleShortVersionString:"5.0.0", state:{state:"FAILED"}}
  }]}));
} else process.exit(1);
`, { mode: 0o755 });
  assert.equal(invoke("reject-first", "", "workflow_dispatch", rejected), "");
  const recovered = JSON.parse(invoke("inspect", ""));
  assert.equal(recovered.floor, rejected);
  assert.equal(recovered.pending, null);
  assert.deepEqual(recovered.baseline, state.baseline);
  assert.equal(invoke("plan", ""), "");
  assert.match(invoke("plan", head), /eligible=true/);
  assert.match(invoke("begin", head), /build-number=/);
  const replacement = JSON.parse(invoke("inspect", head));
  assert.equal(replacement.firstSha, head);
  assert.equal(replacement.firstRejected, undefined);
  assert.ok(replacement.floor.length <= 18 && replacement.floor.localeCompare(rejected, "en", { numeric: true }) > 0);
  assert.equal(invoke("begin", head), "");
});

test("notes cannot forward secrets, links or excessive output", () => {
  const good = "• Open folders faster.\n• Resume video playback.";
  assert.equal(testerNotes(good), good);
  for (const text of ["", "secret", "https://example.com", "a".repeat(4001), "mail@example.com", "/Users/name/file", "a\0b"]) {
    assert.equal(testerNotes(text), "Bug fixes and improvements.");
  }
});
