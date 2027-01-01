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

const linuxSwiftTag = async (renovate: RecordValue): Promise<string> => {
  const manager = asRecord(arrayAt(renovate, "customManagers", "renovate.json")[0], "customManager");
  const pattern = arrayAt(manager, "matchStrings", "customManager")[0];
  const pin = new RegExp(String(pattern)).exec(await readRepoFile(".github/workflows/ci.yml"))?.groups;
  assert.equal(pin?.depName, "swift", "Renovate finds the image that runs PutioDomain, pinned by tag and digest");
  return pin.currentValue ?? "";
};

test("Renovate updates the default branch and holds the Linux Swift image to the allowed range", async () => {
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

  const current = await linuxSwiftTag(renovate);
  assert.equal(admits(current), true, `the pinned ${current} image stays allowed`);
  for (const tag of ["6.0.0-sample", "6.2.4-sample", "6.3.3-sample"]) {
    assert.equal(admits(tag), true, tag);
  }
  for (const tag of ["6.4.0-sample", "6.10.0-sample", "7.0.0-sample", "5.10.1-sample"]) {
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
