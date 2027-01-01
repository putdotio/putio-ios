import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { dictionary } from "./beta-delivery.ts";
import type { Ledger } from "./beta-state.ts";

export type Read = (path: string) => unknown;
export const scheduled = (env: NodeJS.ProcessEnv) =>
  env.GITHUB_EVENT_NAME === "workflow_dispatch" && env.GITHUB_ACTOR === "putio-scheduler[bot]";

export function permission(env: NodeJS.ProcessEnv, sha: string) {
  return env.GITHUB_REPOSITORY === "putdotio/putio-ios" && env.GITHUB_REF === "refs/heads/main" &&
    scheduled(env) && env.GITHUB_SHA === sha && /^[a-f0-9]{40}$/.test(sha);
}

export function permitted(state: Ledger, env: NodeJS.ProcessEnv, sha: string) {
  return permission(env, sha) && eligible(state, sha, changed);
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

export function atHead(api: Read, sha: string, reservedNightly = false) {
  if (!/^[a-f0-9]{40}$/.test(sha)) throw new Error("invalid main SHA");
  const head = api("branches/main");
  if (!dictionary(head) || !dictionary(head.commit) || typeof head.commit.sha !== "string" || !/^[a-f0-9]{40}$/.test(head.commit.sha)) throw new Error("invalid main response");
  return head.commit.sha === sha || (reservedNightly && onlyTestsOrDocs(api, sha, head.commit.sha));
}

// Delivery and CI dispatches on main run every check, and `CI result` passes only when all of them did.
export function passed(api: Read, sha: string) {
  const response = api(`actions/runs?branch=main&event=workflow_dispatch&head_sha=${sha}&per_page=100`);
  if (!dictionary(response) || !Array.isArray(response.workflow_runs)) throw new Error("invalid CI response");
  return response.workflow_runs.some((run: unknown) => {
    if (!dictionary(run) || typeof run.id !== "number") throw new Error("invalid CI run");
    if (run.head_sha !== sha || run.head_branch !== "main" || run.event !== "workflow_dispatch") return false;
    const page = api(`actions/runs/${run.id}/jobs?filter=all&per_page=100`);
    if (!dictionary(page) || !Array.isArray(page.jobs)) throw new Error("invalid CI jobs");
    return page.jobs.some((job: unknown) => dictionary(job) && typeof job.name === "string" &&
      /(?:^| \/ )CI result$/.test(job.name) && job.conclusion === "success");
  });
}

export const green = (api: Read, sha: string, reservedNightly = false) =>
  atHead(api, sha, reservedNightly) && passed(api, sha);

export function relevant(path: string) {
  if (/^(docs|Tests|\.github|\.agents|\.claude|screenshots|metadata)\//.test(path)) return false;
  if (/^(?:README|CLAUDE|AGENTS|CONTRIBUTING|DESIGN)\.md$/.test(path) || /^(?:LICENSE|renovate\.json|skills-lock\.json)$/.test(path)) return false;
  if (/^Packages\/[^/]+\/Tests\//.test(path) || /^Tools\/PutioHarness\//.test(path)) return false;
  if (/^scripts\/.*\.test\.ts$/.test(path) || /^scripts\/(?:test|test-harness-interruption|dead-code|verify|doctor|harness)\.sh$/.test(path)) return false;
  if (/^scripts\/(?:formal-session|beta-(?:delivery|journal|nightly|state)|store-images(?:-lock)?)\.ts$/.test(path)) return false;
  if (/^scripts\/(?:store-images\/|(?:upload-dsyms|tag-candidate)\.sh$)/.test(path)) return false;
  if (/^Config\/Store(?:Captions|Screenshots|Images\.lock)\.json$/.test(path)) return false;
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
    return "Release notes unavailable.";
  }
  return lines.join("\n") || "Release notes unavailable.";
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const sha = process.env.RUN_SHA;
  if (process.env.GITHUB_REPOSITORY !== "putdotio/putio-ios" || process.env.RUN_REF !== "refs/heads/main") throw new Error("unexpected delivery source");
  if (!sha || process.env.EXPECTED_SHA !== sha || !/^\d+\.\d+\.\d+$/.test(process.env.VERSION ?? "")) throw new Error("unexpected source or version");
  if (atHead(read, sha)) console.log(`sha=${sha}\npassed=${passed(read, sha)}`);
  else if (!scheduled(process.env)) throw new Error("main moved");
}
