import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";

export type Mode = "candidate" | "nightly";
export type Platform = "IOS" | "TV_OS";
export type Identity = { mode: Mode; sha: string; version: string; build: string };
export type Store = (args: string[]) => unknown;

export function dictionary(input: unknown): input is Record<string, unknown> {
  return typeof input === "object" && input !== null && !Array.isArray(input);
}

export function identity(value: unknown): Identity {
  if (!dictionary(value)) throw new Error("missing delivery identity");
  const { mode, sha, version, build } = value;
  if ((mode !== "candidate" && mode !== "nightly") || typeof sha !== "string" || !/^[a-f0-9]{40}$/.test(sha)
    || typeof version !== "string" || !/^\d+\.\d+\.\d+$/.test(version)
    || typeof build !== "string" || !/^[1-9]\d{0,5}(?:\.(?:0|[1-9]\d{0,5})){0,2}$/.test(build)) {
    throw new Error("invalid delivery identity");
  }
  return { mode, sha, version, build };
}

export function allocate(now: number, floor: string): string {
  const [a, b = 0, c = 0] = identity({ mode: "candidate", sha: "0".repeat(40), version: "1.0.0", build: floor }).build.split(".").map(Number);
  const secondsPerBlock = 1_000_000n;
  const ticksPerSecond = 10_000n;
  const seconds = BigInt(a) * secondsPerBlock + BigInt(b);
  const tick = BigInt(c) + 1n;
  const next = seconds * ticksPerSecond + (tick < ticksPerSecond ? tick : ticksPerSecond);
  const clock = 300_000n * secondsPerBlock * ticksPerSecond + BigInt(now) * (ticksPerSecond / 1000n);
  const n = next > clock ? next : clock;
  const totalSeconds = n / ticksPerSecond;
  const block = totalSeconds / secondsPerBlock;
  if (block > 999_999n) throw new Error("build numbers exhausted");
  return `${block}.${totalSeconds % secondsPerBlock}.${n % ticksPerSecond}`;
}

export const asc: Store = (args) => JSON.parse(execFileSync("asc", [...args, "--output", "json"], {
  encoding: "utf8", timeout: args[0] === "publish" ? 1_920_000 : 90_000, maxBuffer: 8_388_608,
  env: { ...process.env, ASC_TELEMETRY_DISABLED: "1", ASC_SKILLS_AUTO_CHECK: "0" },
}));

export function groupIDs(raw: string): string[] {
  const ids = raw.split(",").map((x) => x.trim());
  if (ids.some((id) => !/^[a-zA-Z0-9][a-zA-Z0-9-]*$/.test(id)) || new Set(ids).size !== ids.length) {
    throw new Error("supply distinct internal group IDs");
  }
  return ids;
}

export function checkGroups(store: Store, app: string, groups: string[]): void {
  const listing = store(["testflight", "groups", "list", "--app", app, "--paginate"]);
  if (!dictionary(listing) || !Array.isArray(listing.data) || !groups.length) throw new Error("missing groups");
  const data: unknown[] = listing.data;
  for (const id of groups) {
    const matches = data.filter((row) => dictionary(row) && row.id === id);
    const group = matches[0];
    if (matches.length !== 1 || !dictionary(group) || !dictionary(group.attributes) || group.attributes.isInternalGroup !== true) {
      throw new Error("unknown or external TestFlight group");
    }
  }
}

function related(build: Record<string, unknown>, included: unknown[], name: string, type: string) {
  const link = dictionary(build.relationships) && build.relationships[name];
  if (!dictionary(link) || !dictionary(link.data) || link.data.type !== type || typeof link.data.id !== "string") {
    throw new Error(`missing ${name} relationship`);
  }
  const id = link.data.id;
  const matches = included.filter((row) => dictionary(row) && row.type === type && row.id === id);
  const row = matches[0];
  if (matches.length !== 1 || !dictionary(row) || !dictionary(row.attributes)) throw new Error(`ambiguous ${name}`);
  return row.attributes;
}

export class ExpiredBuild extends Error {}

export function inspect(store: Store, app: string, platform: Platform, plan: Identity, groups: string[]) {
  const result = store(["builds", "list", "--app", app, "--platform", platform, "--version", plan.version,
    "--build-number", plan.build, "--processing-state", "all", "--include", "preReleaseVersion,buildBetaDetail"]);
  if (!dictionary(result) || !Array.isArray(result.data) || (dictionary(result.links) && result.links.next)) throw new Error("incomplete build lookup");
  if (result.data.length === 0) return { state: "absent" } as const;
  const build: unknown = result.data[0];
  if (result.data.length !== 1 || !dictionary(build) || build.type !== "builds" || typeof build.id !== "string" || !build.id
    || !dictionary(build.attributes) || build.attributes.version !== plan.build || !Array.isArray(result.included)) {
    throw new Error("ambiguous or mismatched build");
  }
  const version = related(build, result.included, "preReleaseVersion", "preReleaseVersions");
  if (version.platform !== platform || version.version !== plan.version) throw new Error("wrong platform or marketing version");
  const { processingState, expired, buildAudienceType } = build.attributes;
  if (expired === true) throw new ExpiredBuild(`${platform}: invalid build (expired)`);
  if (processingState === "PROCESSING") return { state: "processing", id: build.id } as const;
  if (processingState !== "VALID" || expired !== false ||
    buildAudienceType !== (plan.mode === "nightly" ? "INTERNAL_ONLY" : "APP_STORE_ELIGIBLE")) {
    throw new Error("invalid build or wrong audience");
  }
  const detail = dictionary(build.relationships) && build.relationships.buildBetaDetail;
  if (detail == null || (dictionary(detail) && detail.data == null)) {
    return { state: "awaiting-testing", id: build.id } as const;
  }
  const beta = related(build, result.included, "buildBetaDetail", "buildBetaDetails");
  const lookup = store(["builds", "groups", "list", "--build-id", build.id]);
  if (!dictionary(lookup) || lookup.complete !== true || lookup.appId !== app || lookup.buildId !== build.id ||
    !Array.isArray(lookup.groups) || lookup.groupCount !== lookup.groups.length) throw new Error("incomplete group membership");
  const ids = new Set<string>();
  for (const group of lookup.groups) {
    if (!dictionary(group) || group.type !== "internal" || typeof group.id !== "string" || ids.has(group.id)) throw new Error("invalid or external membership");
    ids.add(group.id);
  }
  const missing = groups.filter((id) => !ids.has(id));
  if (missing.length) return { state: "unassigned", id: build.id, missing } as const;
  if (!ids.size) throw new Error("internal testing group missing");
  if (beta.internalBuildState === "READY_FOR_BETA_TESTING" || beta.internalBuildState === "PROCESSING") {
    return { state: "awaiting-testing", id: build.id } as const;
  }
  if (beta.internalBuildState !== "IN_BETA_TESTING") throw new Error("internal testing not confirmed");
  return { state: "delivered", id: build.id } as const;
}

export function verifyRejectedUpload(store: Store, app: string, platform: Platform, plan: Identity, sent: boolean) {
  const uploads = store(["builds", "uploads", "list", "--app", app, "--platform", platform,
    "--cf-bundle-short-version", plan.version, "--cf-bundle-version", plan.build]);
  if (!dictionary(uploads) || !Array.isArray(uploads.data) || (dictionary(uploads.links) && uploads.links.next) ||
    uploads.data.length !== (sent ? 1 : 0)) throw new Error(`${platform}: unexpected upload history`);
  if (sent) {
    const row: unknown = uploads.data[0];
    if (!dictionary(row) || row.type !== "buildUploads" || typeof row.id !== "string" || !row.id ||
      !dictionary(row.attributes) || row.attributes.platform !== platform ||
      row.attributes.cfBundleShortVersionString !== plan.version || row.attributes.cfBundleVersion !== plan.build ||
      !dictionary(row.attributes.state) || row.attributes.state.state !== "FAILED") {
      throw new Error(`${platform}: Apple has not confirmed rejection of this upload`);
    }
  }
  if (inspect(store, app, platform, plan, []).state !== "absent") throw new Error(`${platform}: build exists`);
}

export function application(): string {
  const config: unknown = JSON.parse(readFileSync("Config/AppStore.json", "utf8"));
  if (!dictionary(config) || typeof config.appId !== "string" || !/^\d+$/.test(config.appId)) throw new Error("invalid app");
  return config.appId;
}
