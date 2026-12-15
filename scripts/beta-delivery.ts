import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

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
  const next = BigInt(a) * 1_000_000_000_000n + BigInt(b) * 1_000_000n + BigInt(c) + 1n;
  const clock = BigInt(now) * 1_000n + 300_000_000_000_000_000n;
  const n = next > clock ? next : clock;
  if (n >= 1_000_000_000_000_000_000n) throw new Error("build numbers exhausted");
  return `${n / 1_000_000_000_000n}.${n / 1_000_000n % 1_000_000n}.${n % 1_000_000n}`;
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
  if (processingState === "PROCESSING") return { state: "processing", id: build.id } as const;
  if (processingState !== "VALID" || expired !== false ||
    buildAudienceType !== (plan.mode === "nightly" ? "INTERNAL_ONLY" : "APP_STORE_ELIGIBLE")) {
    throw new Error("invalid build or wrong audience");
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
  if (!ids.size || beta.internalBuildState !== "IN_BETA_TESTING") throw new Error("internal testing not confirmed");
  return { state: "delivered", id: build.id } as const;
}

export function application(): string {
  const config: unknown = JSON.parse(readFileSync("Config/AppStore.json", "utf8"));
  if (!dictionary(config) || typeof config.appId !== "string" || !/^\d+$/.test(config.appId)) throw new Error("invalid app");
  return config.appId;
}

export function deliver(store: Store, app: string, platform: Platform, plan: Identity, groups: string[], ipa: string) {
  checkGroups(store, app, groups);
  const existing = inspect(store, app, platform, plan, groups);
  if (existing.state !== "absent") throw new Error("build already exists; reconcile before retry");
  store(["publish", "testflight", "--app", app, "--platform", platform, "--ipa", ipa, "--wait", "--timeout", "30m",
    "--group", groups.join(","), "--notify"]);
  const final = inspect(store, app, platform, plan, groups);
  if (final.state !== "delivered") throw new Error(`${platform} delivery not confirmed: ${final.state}`);
  return final.id;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [command, ipa] = process.argv.slice(2);
  const env = process.env;
  if (command === "number") console.log(`build-number=${allocate(Date.now(), env.BUILD_FLOOR || "1")}`);
  else {
    const plan = identity({ mode: env.PUTIO_BETA_MODE, sha: env.SHA, version: env.PUTIO_BETA_VERSION, build: env.PUTIO_BETA_BUILD_NUMBER });
    const app = application();
    if (command === "deliver" && ipa && (env.ASC_PLATFORM === "IOS" || env.ASC_PLATFORM === "TV_OS")) {
      deliver(asc, app, env.ASC_PLATFORM, plan, groupIDs(env.BETA_GROUPS ?? ""), ipa);
    } else if (command === "candidate" && plan.mode === "candidate") {
      for (const platform of ["IOS", "TV_OS"] as const) {
        if (inspect(asc, app, platform, plan, []).state !== "delivered") throw new Error(`${platform} candidate not confirmed`);
      }
    } else throw new Error("invalid delivery command");
  }
}
