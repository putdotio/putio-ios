import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

import { parse } from "yaml";

type RecordValue = Record<string, unknown>;

const asRecord = (value: unknown, context: string): RecordValue => {
  assert.equal(typeof value, "object", `${context} must be an object`);
  assert.notEqual(value, null, `${context} must not be null`);
  assert.equal(Array.isArray(value), false, `${context} must not be an array`);
  return value as RecordValue;
};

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

const readRepoFile = (path: string): Promise<string> => readFile(new URL(`../${path}`, import.meta.url), "utf8");

const linuxSwiftTag = async (): Promise<string> => {
  const workflow = asRecord(parse(await readRepoFile(".github/workflows/ci-next.yml")) as unknown, "ci-next.yml");
  const images = Object.entries(asRecord(workflow.jobs, "ci-next.yml.jobs")).flatMap(([name, job]) => {
    const container = asRecord(job, name).container;
    if (container === undefined) return [];
    if (typeof container === "string") return [container];
    return [stringAt(asRecord(container, `${name}.container`), "image", name)];
  });
  const swift = images.filter((image) => image.startsWith("swift:"));
  assert.equal(swift.length, 1, "one job runs PutioDomain in the swift image");
  const tag = /^swift:([^@]+)@sha256:[0-9a-f]{64}$/.exec(swift[0] ?? "")?.[1];
  assert.ok(tag, "the swift image is pinned by tag and digest");
  return tag;
};

test("Renovate updates the default branch and holds the Linux Swift image below 6.4", async () => {
  const renovate = asRecord(JSON.parse(await readRepoFile("renovate.json")) as unknown, "renovate.json");
  assert.equal(renovate.baseBranchPatterns, undefined, "Renovate targets the default branch");
  assert.equal(renovate.baseBranches, undefined, "Renovate targets the default branch");

  const rules = arrayAt(renovate, "packageRules", "renovate.json").map((rule, index) =>
    asRecord(rule, `renovate.json.packageRules[${index}]`),
  );
  const swiftRules = rules.filter(
    (rule) =>
      arrayAt(rule, "matchDatasources", "rule").includes("docker") &&
      arrayAt(rule, "matchPackageNames", "rule").includes("swift"),
  );
  assert.equal(swiftRules.length, 1, "one rule limits the swift image");
  const allowed = /^\/(.+)\/$/.exec(stringAt(swiftRules[0] ?? {}, "allowedVersions", "swift rule"))?.[1];
  assert.ok(allowed, "allowedVersions is a regex");
  const admits = (tag: string) => new RegExp(allowed).test(tag);

  const current = await linuxSwiftTag();
  assert.equal(admits(current), true, `the pinned ${current} image stays allowed`);
  for (const tag of ["6.0.3-bookworm", "6.2.4-noble", "6.3.3"]) {
    assert.equal(admits(tag), true, tag);
  }
  for (const tag of ["6.4.0-bookworm", "6.4.3-bookworm", "6.4.3", "6.10.0", "7.0.0-bookworm", "5.10.1-jammy"]) {
    assert.equal(admits(tag), false, tag);
  }
});

const dependabotUpdates = async (): Promise<RecordValue[]> => {
  const config = asRecord(parse(await readRepoFile(".github/dependabot.yml")) as unknown, "dependabot.yml");
  assert.equal(config.version, 2);
  return arrayAt(config, "updates", "dependabot.yml").map((update, index) =>
    asRecord(update, `dependabot.yml.updates[${index}]`),
  );
};

test("Dependabot opens 3.x version updates against legacy", async () => {
  const updates = await dependabotUpdates();
  assert.deepEqual(
    updates.map((update) => stringAt(update, "package-ecosystem", "update")),
    ["github-actions", "swift", "npm"],
  );
  for (const update of updates) {
    assert.equal(update["target-branch"], "legacy", `${String(update["package-ecosystem"])} targets legacy`);
  }
});

test("Dependabot proposes no gtm-session-fetcher majors that GoogleCast cannot resolve", async () => {
  const swift = (await dependabotUpdates()).find((update) => update["package-ecosystem"] === "swift");
  assert.ok(swift, "dependabot.yml has a swift block");
  assert.deepEqual(
    arrayAt(swift, "ignore", "swift").filter(
      (rule) => asRecord(rule, "swift ignore")["dependency-name"] === "github.com/google/gtm-session-fetcher",
    ),
    [{ "dependency-name": "github.com/google/gtm-session-fetcher", "update-types": ["version-update:semver-major"] }],
  );
});
