import assert from "node:assert/strict";
import { mkdir, mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import {
  bundledTextsPath,
  bundleTexts,
  buildManifest,
  configPath,
  licensesDirectory,
  parseConfig,
  resolvedPins,
  resolveRepository,
  vendoredLicenses,
} from "./open-source-licenses.ts";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");

const configText = await readFile(join(root, configPath), "utf8");
const config = () => parseConfig(JSON.parse(configText));
const vendored = await vendoredLicenses(root);

test("every bundled package in the resolved graph gets one notice with its resolved version", async () => {
  const resolved = await resolveRepository(root);
  const manifest = buildManifest(config(), resolved, vendored);
  const sdk = JSON.parse(await readFile(join(root, "Packages/PutioCore/Package.resolved"), "utf8"));
  const sentry = await readFile(join(root, "Packages/SentrySDK/Package.swift"), "utf8");
  const tuist = JSON.parse(await readFile(join(root, "Tuist/Package.resolved"), "utf8"));
  const pinned = (identity: string) => {
    const { state } = tuist.pins.find((pin: { identity: string }) => pin.identity === identity);
    return state.version ?? state.revision;
  };
  assert.deepEqual(
    manifest.packages
      .filter((notice) => notice.version !== undefined)
      .map((notice) => `${notice.name} ${notice.version}`)
      .sort(),
    [
      `AetherEngine ${/AetherEngine",\s*(?:exact|revision): "([^"]+)"/.exec(await readFile(join(root, "Tuist/Package.swift"), "utf8"))?.[1]}`,
      `FFmpeg ${pinned("ffmpegbuild-spm")}`,
      `Google Cast SDK ${/ios-(\d+\.\d+\.\d+)_/.exec(await readFile(join(root, "Packages/GoogleCastSDK/Package.swift"), "utf8"))?.[1]}`,
      `Intercom ${/intercom-ios-sp", (?:exact|revision): "([^"]+)"/.exec(await readFile(join(root, "Tuist/Package.swift"), "utf8"))?.[1]}`,
      `SMBClient ${pinned("smbclient")}`,
      `libdovi ${pinned("libdovi")}`,
      `Sentry ${/download\/([^/]+)\//.exec(sentry)?.[1]}`,
      `putio-sdk-swift ${sdk.pins[0].state.version ?? sdk.pins[0].state.revision}`,
    ].sort(),
  );
});

test("a resolved package with no notice stops generation", async () => {
  const resolved = await resolveRepository(root);
  resolved.set("swift-new-dependency", "1.0.0");
  assert.throws(
    () => buildManifest(config(), resolved, vendored),
    /swift-new-dependency is bundled but has no notice/,
  );
});

test("a notice for a package that is no longer resolved stops generation", async () => {
  const resolved = await resolveRepository(root);
  resolved.delete("intercom-ios-sp");
  assert.throws(
    () => buildManifest(config(), resolved, vendored),
    /intercom-ios-sp has a notice but is not resolved/,
  );
});

test("exact revisions link to commits even when release tags use a v prefix", async () => {
  const revision = "242fb1b527d044c71d677351d92e6531fdf310ac";
  const pins = ["aetherengine", "putio-sdk-swift"].map((identity) => ({ identity, state: { revision } }));
  const resolved = await resolveRepository(root);
  for (const [identity, ref] of resolvedPins([JSON.stringify({ pins })])) resolved.set(identity, ref);
  const { packages } = buildManifest(config(), resolved, vendored);
  for (const name of ["AetherEngine", "putio-sdk-swift"]) {
    const notice = packages.find((entry) => entry.name === name);
    assert.equal(notice?.version, revision);
    assert.ok(notice.source?.endsWith(`/tree/${revision}`));
    assert.ok(notice.licenseText.includes(`/blob/${revision}/`));
  }
});

test("branch pins, missing pins and malformed revisions stop generation", () => {
  const revision = "a".repeat(40);
  for (const state of [{ branch: "main", revision }, {}, { revision: "abc123" }, { revision: "z".repeat(40) }]) {
    const file = JSON.stringify({ pins: [{ identity: "example", state }] });
    assert.throws(() => resolvedPins([file]), /example is not pinned/);
  }
});

test("one package resolved to two versions stops generation", () => {
  const pin = (version: string) =>
    JSON.stringify({ pins: [{ identity: "swift-syntax", state: { version } }] });
  assert.throws(
    () => resolvedPins([pin("604.0.0"), pin("605.0.0")]),
    /swift-syntax resolves to both 604.0.0 and 605.0.0/,
  );
});

test("notices accept only https links", () => {
  const raw = JSON.parse(configText);
  raw.packages.SentrySDK.licenseText = "http://example.com/LICENSE";
  assert.throws(() => parseConfig(raw), /SentrySDK.licenseText must be an https URL/);
});

test("each package link names the resolved version", async () => {
  const manifest = buildManifest(config(), await resolveRepository(root), vendored);
  for (const notice of manifest.packages.filter((notice) => notice.version !== undefined)) {
    for (const url of [notice.source, notice.licenseText]) {
      if (url === undefined || new URL(url).hostname !== "github.com") continue;
      assert.match(url, new RegExp(`/(v)?${notice.version?.replaceAll(".", "\\.")}(/|$)`), url);
    }
  }
});

test("a link that names another version stops generation", async () => {
  const raw = JSON.parse(configText);
  raw.packages.aetherengine.source =
    "https://github.com/superuser404notfound/AetherEngine/tree/7.65.0";
  const resolved = await resolveRepository(root);
  assert.throws(
    () => buildManifest(parseConfig(raw), resolved, vendored),
    new RegExp(`aetherengine.source names 7.65.0, but ${resolved.get("aetherengine")} is resolved`),
  );
});

test("assets that are not packages get a notice", async () => {
  const manifest = buildManifest(config(), await resolveRepository(root), vendored);
  const phosphor = manifest.packages.find((notice) => notice.name === "Phosphor Icons");
  assert.equal(phosphor?.license, "MIT");
  assert.equal(phosphor?.version, undefined);
});

test("every notice bundles its vendored license text", async () => {
  const manifest = buildManifest(config(), await resolveRepository(root), vendored);
  for (const notice of [manifest.app, ...manifest.packages]) {
    assert.ok(notice.texts.length > 0, notice.name);
    for (const text of notice.texts) {
      const file = join(root, "Config", text);
      assert.ok((await readFile(file, "utf8")).trim().length > 0, file);
    }
  }
});

test("a notice whose vendored text is missing stops generation", async () => {
  const resolved = await resolveRepository(root);
  const missing = new Map(vendored);
  missing.set("SentrySDK", []);
  assert.throws(
    () => buildManifest(config(), resolved, missing),
    new RegExp(`SentrySDK has no ${licensesDirectory}/SentrySDK/LICENSE.md`),
  );
});

test("a vendored text no notice lists stops generation", async () => {
  const extra = new Map(vendored);
  extra.set("libdovi", [...(vendored.get("libdovi") ?? []), "NOTICE"]);
  const resolved = await resolveRepository(root);
  assert.throws(
    () => buildManifest(config(), resolved, extra),
    new RegExp(`${licensesDirectory}/libdovi/NOTICE is not listed in libdovi.licenseFiles`),
  );
});

test("the app notice bundles the repository license", async () => {
  assert.equal(
    await readFile(join(root, licensesDirectory, "app/LICENSE"), "utf8"),
    await readFile(join(root, "LICENSE"), "utf8"),
  );
});

const scratchLicenses = async (files: Record<string, string>): Promise<string> => {
  const scratch = await mkdtemp(join(tmpdir(), "licenses-"));
  for (const [path, contents] of Object.entries(files)) {
    await mkdir(dirname(join(scratch, licensesDirectory, path)), { recursive: true });
    await writeFile(join(scratch, licensesDirectory, path), contents);
  }
  return scratch;
};

test("dotfiles are not license texts and stay out of the bundle", async () => {
  const scratch = await scratchLicenses({
    ".DS_Store": "x",
    "libdovi/LICENSE": "MIT",
    "libdovi/.DS_Store": "x",
    "libdovi/._LICENSE": "x",
  });
  try {
    assert.deepEqual(await vendoredLicenses(scratch), new Map([["libdovi", ["LICENSE"]]]));
    const notice = { name: "libdovi", license: "MIT", copyright: "c", licenseText: "https://x" };
    await bundleTexts(scratch, {
      app: { ...notice, texts: ["Licenses/libdovi/LICENSE"] },
      packages: [],
    });
    assert.deepEqual(await readdir(join(scratch, bundledTextsPath, "libdovi")), ["LICENSE"]);
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
});

test("an empty vendored text stops generation", async () => {
  const scratch = await scratchLicenses({ "libdovi/LICENSE": " \n" });
  try {
    await assert.rejects(
      vendoredLicenses(scratch),
      new RegExp(`${licensesDirectory}/libdovi/LICENSE is empty`),
    );
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
});
