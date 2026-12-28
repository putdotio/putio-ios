import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { copyFile, mkdir, mkdtemp, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import test from "node:test";

test("a control that fails before its first action reports the initial state", async (t) => {
  const root = await mkdtemp(join(tmpdir(), "session-init-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const repo = resolve(import.meta.dirname, "..");
  const model = "Tests/Formal/Session/PutioSession.tla";
  const runner = "scripts/formal-session.ts";
  await mkdir(join(root, "Tests/Formal/Session"), { recursive: true });
  await mkdir(join(root, "scripts"));
  await symlink(join(repo, "node_modules"), join(root, "node_modules"));
  await copyFile(join(repo, runner), join(root, runner));
  const source = await readFile(join(repo, model), "utf8");
  const broken = source.replace("RemovalOwnsGrant ==\n  removal # None =>", "RemovalOwnsGrant ==\n  TRUE =>");
  assert.notEqual(broken, source);
  await writeFile(join(root, model), broken);
  const run = spawnSync(process.execPath, [runner], { cwd: root, encoding: "utf8", timeout: 15000 });
  assert.equal(run.status, 1, run.stderr);
  assert.match(run.stderr, /purgeBeforeIntent: RemovalOwnsGrant: VIOLATED in initial state: .*"gen":"0"/);
});
