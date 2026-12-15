import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { eligible, green, relevant, testerNotes } from "./beta-nightly.ts";
import { ledger, reserve } from "./beta-state.ts";

const sha = "e".repeat(40);
const baseline = { sha: "a".repeat(40), mode: "candidate", version: "4.0.0", build: "1" };
const initial = ledger({ baseline, floor: "1", revision: 1, candidate: null, pending: null, receipts: null });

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

test("the real range includes a product file moved into docs and rejects an unresolved baseline", (t) => {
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
});

test("notes cannot forward secrets, links or excessive output", () => {
  const good = "• Open folders faster.\n• Resume video playback.";
  assert.equal(testerNotes(good), good);
  for (const text of ["", "secret", "https://example.com", "a".repeat(4001), "mail@example.com", "/Users/name/file", "a\0b"]) {
    assert.equal(testerNotes(text), "Bug fixes and improvements.");
  }
});
