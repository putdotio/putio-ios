import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { dictionary } from "./beta-delivery.ts";
import type { Ledger } from "./beta-state.ts";

export type Read = (path: string) => unknown;
export function permission(env: NodeJS.ProcessEnv, sha: string) {
  if (env.GITHUB_REPOSITORY !== "putdotio/putio-ios" || env.GITHUB_REF !== "refs/heads/main" ||
    (env.GITHUB_EVENT_NAME !== "schedule" && env.GITHUB_EVENT_NAME !== "workflow_dispatch") ||
    env.GITHUB_SHA !== sha || !/^[a-f0-9]{40}$/.test(sha)) return;
  if (env.APPLE_NIGHTLY_FIRST_SHA) {
    if (env.APPLE_NIGHTLY_FIRST_SHA === sha && env.APPLE_NIGHTLY_ENABLED !== "true") return "first";
    return;
  }
  if (env.GITHUB_EVENT_NAME === "schedule" && env.APPLE_NIGHTLY_ENABLED === "true") return "daily";
}

export function permitted(state: Ledger, env: NodeJS.ProcessEnv, sha: string) {
  const access = permission(env, sha);
  if (!access) return false;
  if (state.firstRejected && (access !== "first" || state.firstSha === sha)) return false;
  if (access === "first" && (state.pending || (state.firstSha && !state.firstRejected))) return false;
  return eligible(state, sha, changed);
}

export const read: Read = (path) => JSON.parse(execFileSync("gh", ["api", `repos/putdotio/putio-ios/${path}`],
  { encoding: "utf8", timeout: 30_000 }));

function onlyTestsOrDocs(api: Read, sha: string, head: string) {
  const comparison = api(`compare/${sha}...${head}`);
  const safe = (path: unknown) => typeof path === "string" && /^(?:Tests\/|docs\/|(?:README|CONTRIBUTING|DESIGN)\.md$)/.test(path);
  return dictionary(comparison) && comparison.status === "ahead" && Array.isArray(comparison.files) &&
    comparison.files.length > 0 && comparison.files.length < 300 &&
    comparison.files.every((file: unknown) => dictionary(file) && safe(file.filename) &&
      (file.previous_filename === undefined || safe(file.previous_filename)));
}

export function green(api: Read, sha: string, reservedNightly = false) {
  if (!/^[a-f0-9]{40}$/.test(sha)) throw new Error("invalid main SHA");
  const head = api("branches/main");
  if (!dictionary(head) || !dictionary(head.commit) || typeof head.commit.sha !== "string" || !/^[a-f0-9]{40}$/.test(head.commit.sha)) throw new Error("invalid main response");
  if (head.commit.sha !== sha && !(reservedNightly && onlyTestsOrDocs(api, sha, head.commit.sha))) return false;
  const response = api(`actions/workflows/ci.yml/runs?branch=main&event=push&head_sha=${sha}&per_page=1`);
  if (!dictionary(response) || !Array.isArray(response.workflow_runs)) throw new Error("invalid CI response");
  if (response.workflow_runs.length === 0) return false;
  const current: unknown = response.workflow_runs[0];
  if (!dictionary(current) || !dictionary(current.head_repository) || typeof current.status !== "string") throw new Error("invalid CI verdict");
  return current.head_repository.full_name === "putdotio/putio-ios" && current.head_branch === "main" &&
    current.head_sha === sha && current.event === "push" && current.status === "completed" && current.conclusion === "success";
}

export function relevant(path: string) {
  if (/^(docs|Tests|\.github|\.agents|\.claude|screenshots|metadata)\//.test(path)) return false;
  if (/^(?:README|CLAUDE|AGENTS|CONTRIBUTING|DESIGN)\.md$/.test(path) || /^(?:LICENSE|renovate\.json|skills-lock\.json)$/.test(path)) return false;
  if (/^Packages\/[^/]+\/Tests\//.test(path) || /^Tools\/PutioHarness\//.test(path)) return false;
  if (/^scripts\/.*\.test\.ts$/.test(path) || /^scripts\/(?:test|test-harness-interruption|dead-code|verify|doctor|harness)\.sh$/.test(path)) return false;
  if (/^scripts\/(?:prune-actions-caches|formal-session)\.ts$/.test(path)) return false;
  return true;
}

export function changed(base: string, head: string) {
  execFileSync("git", ["merge-base", "--is-ancestor", base, head]);
  return execFileSync("git", ["diff", "--no-renames", "--name-only", "-z", base, head, "--"],
    { encoding: "utf8", maxBuffer: 16_777_216 }).split("\0").filter(Boolean);
}

export function eligible(state: Ledger, head: string, paths: typeof changed) {
  if (state.candidate) return false;
  if (state.pending && state.pending.sha !== head) throw new Error("inspect the interrupted distribution before changing commits");
  if (state.baseline.sha === head) return false;
  return paths(state.baseline.sha, head).some(relevant);
}

export function testerNotes(input: string) {
  const lines = input.trim().split(/\r?\n/);
  if (lines.length > 12 || input.length > 4000 || lines.some((line) =>
    line.length > 450 || /https?:|[\x00-\x1f@<>`]|(?:token|password|secret|credential|private key|internal\/|\/Users\/)|[A-Za-z0-9_/-]{32,}/i.test(line))) {
    return "Bug fixes and improvements.";
  }
  return lines.join("\n") || "Bug fixes and improvements.";
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const sha = process.env.RUN_SHA;
  if (process.env.GITHUB_REPOSITORY !== "putdotio/putio-ios" || process.env.RUN_REF !== "refs/heads/main") throw new Error("unexpected delivery source");
  if (!sha || process.env.EXPECTED_SHA !== sha || !/^\d+\.\d+\.\d+$/.test(process.env.VERSION ?? "")) throw new Error("unexpected source or version");
  if (green(read, sha)) console.log(`sha=${sha}`);
  else if (process.env.GITHUB_EVENT_NAME !== "schedule") throw new Error("main moved or its current push CI has not passed");
}
