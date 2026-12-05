import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { chmod, mkdir, mkdtemp, readdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { crc32, deflateSync } from "node:zlib";

import type { AppStoreConfig, RemoteVersion } from "./app-store.ts";
import {
  ageRatingChanges,
  ageRatingFlags,
  assignScreenshots,
  blockersBesidesBuild,
  parseConfig,
  parseRemoteVersion,
  requireBuild,
  submissionIds,
  versionActions,
} from "./app-store.ts";

const validConfig = {
  appId: "1260479699",
  platform: "IOS",
  primaryLocale: "en-US",
  metadataDir: "metadata",
  version: { releaseType: "MANUAL", phasedRelease: true, copyright: "2026 put.io" },
  ageRating: { datingAndRelationships: false, sharedLocation: false, socialMedia: false, socialMediaAgeRestricted: false },
  screenshots: {
    dir: "screenshots",
    sets: [
      { deviceType: "IPHONE_69", prefix: "iphone-6.9-" },
      { deviceType: "IPAD_PRO_3GEN_129", prefix: "ipad-13-" },
    ],
  },
};

const config = parseConfig(validConfig);
const screenshotSets = (() => {
  assert.ok(config.screenshots);
  return config.screenshots.sets;
})();

test("config rejects what App Store Connect would not accept", () => {
  assert.throws(() => parseConfig({ ...validConfig, appId: "com.putio.tvOS" }), /numeric/);
  assert.throws(() => parseConfig({ ...validConfig, version: { releaseType: "SCHEDULED", phasedRelease: true } }), /MANUAL or AFTER_APPROVAL/);
  assert.throws(() => parseConfig({ ...validConfig, version: { releaseType: "MANUAL", phasedRelease: true, copyright: " " } }), /version\.copyright must be a non-empty string/);
  assert.throws(() => parseConfig({ ...validConfig, ageRating: { socialMedia: "false" } }), /must be a boolean/);
  assert.throws(() => parseConfig({ ...validConfig, ageRating: { violenceRealistic: "SOME" } }), /one of NONE/);
  assert.equal(parseConfig({ ...validConfig, ageRating: { violenceRealistic: "INFREQUENT" } }).ageRating.violenceRealistic, "INFREQUENT");
  assert.throws(() => parseConfig({ ...validConfig, ageRating: { seventeenPlus: true } }), /not a supported/);
  assert.throws(() => parseConfig({ ...validConfig, releaseType: "MANUAL" }), /unknown key releaseType/);
  assert.throws(() => parseConfig({ ...validConfig, primaryLocale: "en_US" }), /en_US is not an App Store locale/);
  assert.throws(
    () => parseConfig({ ...validConfig, screenshots: { dir: "s", sets: [{ deviceType: "A", prefix: "ip" }, { deviceType: "B", prefix: "ipad-" }] } }),
    /prefix ip also matches ipad-/,
  );
});

test("a first release has no phased release and may manage no screenshots", () => {
  const { screenshots: _, ...unscreened } = validConfig;
  const first = parseConfig({ ...unscreened, initialVersion: "4.0.0", version: { releaseType: "AFTER_APPROVAL", phasedRelease: false, copyright: "2026 put.io" } });
  assert.equal(first.initialVersion, "4.0.0");
  assert.equal(first.screenshots, undefined);
  assert.throws(() => parseConfig({ ...validConfig, initialVersion: "4.0.0" }), /phases only updates/);
  assert.throws(
    () => parseConfig({ ...validConfig, initialVersion: "v4", version: { releaseType: "MANUAL", phasedRelease: false, copyright: "2026 put.io" } }),
    /initialVersion must look like/,
  );
});

test("only drifted age-rating answers become asc flags, under asc's flag names", () => {
  const desired = { datingAndRelationships: false, sharedLocation: false, socialMedia: false, socialMediaAgeRestricted: false, horrorOrFearThemes: "NONE" };
  const changes = ageRatingChanges(desired, { socialMedia: null, socialMediaAgeRestricted: false, horrorOrFearThemes: "INFREQUENT_OR_MILD" });
  assert.deepEqual(ageRatingFlags(changes), ["--dating-and-relationships", "false", "--shared-location", "false", "--social-media", "false", "--horror-fear", "NONE"]);
  assert.deepEqual(ageRatingChanges(desired, { datingAndRelationships: false, sharedLocation: false, socialMedia: false, socialMediaAgeRestricted: false, horrorOrFearThemes: "NONE" }), []);
});

const remote = (overrides: Partial<RemoteVersion> = {}): RemoteVersion => ({
  id: "v1",
  state: "PREPARE_FOR_SUBMISSION",
  releaseType: "MANUAL",
  copyright: "2026 put.io",
  phasedRelease: { id: "p1", state: "INACTIVE" },
  ...overrides,
});

test("version settings converge on the config and stop at a no-op", () => {
  assert.deepEqual(versionActions(config.version, undefined), [
    { kind: "create", releaseType: "MANUAL", copyright: "2026 put.io" },
    { kind: "create-phased-release" },
  ]);
  assert.deepEqual(versionActions(config.version, remote({ releaseType: "AFTER_APPROVAL", copyright: undefined, phasedRelease: undefined })), [
    { kind: "set-release-type", from: "AFTER_APPROVAL", to: "MANUAL" },
    { kind: "set-copyright", from: undefined, to: "2026 put.io" },
    { kind: "create-phased-release" },
  ]);
  assert.deepEqual(versionActions(config.version, remote({ copyright: "2025 put.io" })), [{ kind: "set-copyright", from: "2025 put.io", to: "2026 put.io" }]);
  assert.deepEqual(versionActions(config.version, remote()), []);

  const off: AppStoreConfig["version"] = { releaseType: "MANUAL", phasedRelease: false, copyright: "2026 put.io" };
  assert.deepEqual(versionActions(off, remote()), [{ kind: "delete-phased-release", id: "p1" }]);
  assert.throws(() => versionActions(off, remote({ phasedRelease: { id: "p1", state: "ACTIVE" } })), /ACTIVE/);
});

const linked = (phased: unknown) => ({ appStoreVersionPhasedRelease: { data: phased } });

test("remote version listings parse with and without a phased release", () => {
  assert.equal(parseRemoteVersion({ data: [] }), undefined);
  assert.deepEqual(
    parseRemoteVersion({
      data: [{
        id: "v1",
        attributes: { appVersionState: "PREPARE_FOR_SUBMISSION", releaseType: "MANUAL", copyright: "2026 put.io" },
        relationships: linked({ type: "appStoreVersionPhasedReleases", id: "p1" }),
      }],
      included: [{ type: "appStoreVersionPhasedReleases", id: "p1", attributes: { phasedReleaseState: "INACTIVE" } }],
    }),
    remote(),
  );
  assert.equal(
    parseRemoteVersion({ data: [{ id: "v1", attributes: { appStoreState: "READY_FOR_SALE" }, relationships: linked(null) }] })?.phasedRelease,
    undefined,
  );
  assert.throws(() => parseRemoteVersion({ data: [{ id: "a", attributes: {} }, { id: "b", attributes: {} }] }), /more than one/);
});

test("a malformed phased-release response is rejected, never read as absent", () => {
  const version = (relationships: unknown) => ({ id: "v1", attributes: { releaseType: "MANUAL" }, relationships });
  const link = { type: "appStoreVersionPhasedReleases", id: "p1" };
  assert.throws(() => parseRemoteVersion({ data: [version(undefined)] }), /did not report the phased-release relationship/);
  assert.throws(() => parseRemoteVersion({ data: [version(linked({ id: 7 }))] }), /malformed phased-release linkage/);
  assert.throws(() => parseRemoteVersion({ data: [version(linked(link))], included: "nope" }), /included none/);
  assert.throws(() => parseRemoteVersion({ data: [version(linked(link))], included: [] }), /without a known state/);
  assert.throws(
    () => parseRemoteVersion({ data: [version(linked(link))], included: [{ type: link.type, id: "p1", attributes: { phasedReleaseState: 3 } }] }),
    /without a known state/,
  );
});

test("every screenshot lands in exactly one set within Apple's limit", () => {
  const assigned = assignScreenshots(screenshotSets, ["ipad-13-01.jpg", "iphone-6.9-02.jpg", "iphone-6.9-01.jpg", ".DS_Store"]);
  assert.deepEqual([...assigned.values()], [["iphone-6.9-01.jpg", "iphone-6.9-02.jpg"], ["ipad-13-01.jpg"]]);
  assert.throws(() => assignScreenshots(screenshotSets, ["watch-01.png"]), /match no configured set: watch-01.png/);
  assert.throws(() => assignScreenshots(screenshotSets, ["iphone-6.9-01.jpg"]), /IPAD_PRO_3GEN_129 has no screenshots/);
  const eleven = ["iphone-6.9-01.jpg", ...Array.from({ length: 11 }, (_, index) => `ipad-13-${String(index).padStart(2, "0")}.png`)];
  assert.throws(() => assignScreenshots(screenshotSets, eleven), /11 screenshots/);
});

// A solid-colour RGB PNG; the colour keeps asc's duplicate-pixel check quiet.
const png = (width: number, height: number, shade: number): Buffer => {
  const chunk = (type: string, data: Buffer): Buffer => {
    const body = Buffer.concat([Buffer.from(type, "ascii"), data]);
    const length = Buffer.alloc(4);
    length.writeUInt32BE(data.length);
    const crc = Buffer.alloc(4);
    crc.writeUInt32BE(crc32(body));
    return Buffer.concat([length, body, crc]);
  };
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header.set([8, 2, 0, 0, 0], 8);
  const row = Buffer.alloc(1 + width * 3, shade);
  row[0] = 0;
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", header),
    chunk("IDAT", deflateSync(Buffer.concat(Array.from({ length: height }, () => row)))),
    chunk("IEND", Buffer.alloc(0)),
  ]);
};

const run = promisify(execFile);
const script = fileURLToPath(new URL("./app-store.ts", import.meta.url));
const ascAvailable = await run(process.env.ASC_BIN ?? "asc", ["version"], { env: { ...process.env, ASC_TELEMETRY_DISABLED: "1" } }).then(
  () => true,
  () => false,
);
// CI sets PUTIO_REQUIRE_ASC so a missing binary fails instead of skipping.
const requireAsc = process.env.PUTIO_REQUIRE_ASC === "1";

test("check runs the pinned asc against the listing offline", { skip: !ascAvailable && !requireAsc && "asc is not installed" }, async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "putio-app-store-test-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const fixture = { ...validConfig, metadataDir: join(dir, "metadata"), screenshots: { ...validConfig.screenshots, dir: join(dir, "screenshots") } };
  await writeFile(join(dir, "AppStore.json"), JSON.stringify(fixture));
  await mkdir(join(dir, "metadata/app-info"), { recursive: true });
  await mkdir(join(dir, "metadata/version/3.0.0"), { recursive: true });
  await mkdir(join(dir, "screenshots/en-US"), { recursive: true });
  await writeFile(join(dir, "metadata/app-info/en-US.json"), JSON.stringify({ name: "put.io" }));
  await writeFile(join(dir, "screenshots/en-US/iphone-6.9-01.png"), png(1320, 2868, 40));
  await writeFile(join(dir, "screenshots/en-US/ipad-13-01.png"), png(2064, 2752, 80));

  const check = (version: string) => run(process.execPath, [script, "check", "--config", join(dir, "AppStore.json"), "--version", version], { env: { ...process.env, GITHUB_STEP_SUMMARY: "" } });
  const version = (whatsNew: string) => writeFile(join(dir, "metadata/version/3.0.0/en-US.json"), JSON.stringify({ description: "Your put.io files, on your iPhone and iPad.", whatsNew }));

  await version("Faster folders.");
  const { stdout } = await check("3.0.0");
  assert.match(stdout, /en-US IPHONE_69: 1 screenshots pass/);
  assert.match(stdout, /en-US IPAD_PRO_3GEN_129: 1 screenshots pass/);

  await assert.rejects(check("3.1.0"), /version\/3\.1\.0\/en-US\.json is missing/);
  await assert.rejects(
    run(process.execPath, [script, "apply", "--config", join(dir, "AppStore.json"), "--version", "3.0.0", "--confirm", "--dry-run"]),
    /without --dry-run/,
  );
  await version("x".repeat(4001));
  await assert.rejects(check("3.0.0"), /asc metadata validate exited/);
  await version("Faster folders.");
  await writeFile(join(dir, "screenshots/en-US/ipad-13-02.png"), png(1320, 2868, 120));
  await assert.rejects(check("3.0.0"), /asc screenshots validate exited/);
});

// A stand-in asc that records every invocation and answers with canned JSON,
// so the tests can see exactly which App Store Connect calls each command makes.
const fakeAsc = `#!/bin/sh
printf '%s\\n' "$*" >> "$ASC_LOG"
case "$1 $2" in
  "versions list") printf '%s\\n' "$FAKE_VERSIONS" ;;
  "builds list") printf '%s\\n' "$FAKE_BUILDS" ;;
  "review submissions-list") printf '%s\\n' "$FAKE_SUBMISSIONS" ;;
  "validate --app") case "$*" in *"--output json"*) printf '%s\\n' "$FAKE_VALIDATE_JSON" ;; *) echo "| Blockers | $FAKE_VALIDATE_STATUS |" ;; esac; exit "$FAKE_VALIDATE_STATUS" ;;
  "metadata pull") [ -z "$FAKE_PULL_FAILS" ] || exit 1; echo '{}' ;;
  "age-rating view") [ -z "$FAKE_AGE_RATING_FAILS" ] || exit 1; echo '{"data":{"id":"a1","attributes":{"socialMedia":true,"socialMediaAgeRestricted":false}}}' ;;
  "metadata push") case "$*" in *--dry-run*) echo "no changes" ;; *) echo '{}' ;; esac ;;
  *) echo '{}' ;;
esac
`;

const listing = (state: string, phasedRelease: unknown = null) =>
  JSON.stringify({
    data: [{ id: "v1", attributes: { appVersionState: state, releaseType: "AFTER_APPROVAL" }, relationships: { appStoreVersionPhasedRelease: { data: phasedRelease } } }],
    ...(phasedRelease ? { included: [{ type: "appStoreVersionPhasedReleases", id: "p1", attributes: { phasedReleaseState: "INACTIVE" } }] } : {}),
  });

const MUTATING = /^(versions (create|update|attach-build|phased-release (create|delete))|age-rating edit|screenshots upload|review (submit|details-create)|publish )/;

const REVIEW_ACCOUNT = { APP_REVIEW_DEMO_ACCOUNT_NAME: "reviewer@example.com", APP_REVIEW_DEMO_ACCOUNT_PASSWORD: "fixture-password" };

const BUILD = "261205.2112";

const validation = (...checks: [string, string][]) =>
  JSON.stringify({ checks: checks.map(([id, severity]) => ({ id, severity, message: `${id} message` })) });

const builds = (attributes: Record<string, unknown> = {}) =>
  JSON.stringify({ data: [{ type: "builds", id: "b1", attributes: { version: BUILD, processingState: "VALID", expired: false, ...attributes } }] });

const recordingFixture = async (t: test.TestContext, env: Record<string, string> = {}, configOverrides: Record<string, unknown> = {}) => {
  const dir = await mkdtemp(join(tmpdir(), "putio-app-store-fake-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await writeFile(join(dir, "asc"), fakeAsc);
  await chmod(join(dir, "asc"), 0o755);
  await mkdir(join(dir, "metadata/version/3.0.0"), { recursive: true });
  await mkdir(join(dir, "screenshots/en-US"), { recursive: true });
  await writeFile(join(dir, "metadata/version/3.0.0/en-US.json"), JSON.stringify({ whatsNew: "Faster folders." }));
  await writeFile(join(dir, "screenshots/en-US/iphone-6.9-01.png"), "");
  await writeFile(join(dir, "screenshots/en-US/ipad-13-01.png"), "");
  const configPath = join(dir, "AppStore.json");
  await writeFile(configPath, JSON.stringify({ ...validConfig, ...configOverrides, metadataDir: join(dir, "metadata"), screenshots: { ...validConfig.screenshots, dir: join(dir, "screenshots") } }));
  const log = join(dir, "asc.log");
  await writeFile(log, "");
  const invoke = (...args: string[]) =>
    run(process.execPath, [script, ...args, "--config", configPath, "--version", "3.0.0"], {
      env: {
        ...process.env,
        ...REVIEW_ACCOUNT,
        ASC_BIN: join(dir, "asc"),
        ASC_LOG: log,
        GITHUB_STEP_SUMMARY: "",
        FAKE_VERSIONS: listing("PREPARE_FOR_SUBMISSION"),
        FAKE_BUILDS: builds(),
        FAKE_SUBMISSIONS: JSON.stringify({ data: [] }),
        FAKE_VALIDATE_STATUS: "0",
        FAKE_VALIDATE_JSON: validation(["build.required.missing", "error"]),
        ...env,
      },
    });
  const calls = async () => (await readFile(log, "utf8")).split("\n").filter(Boolean);
  return { dir, invoke, calls };
};

test("apply without --confirm calls asc not once", async (t) => {
  const { invoke, calls } = await recordingFixture(t);
  await assert.rejects(invoke("apply"), /pass --confirm/);
  assert.deepEqual(await calls(), []);
});

test("check and plan only read from App Store Connect", async (t) => {
  const { invoke, calls } = await recordingFixture(t);
  await invoke("check");
  await invoke("plan");
  const made = await calls();
  assert.ok(made.some((call) => call.startsWith("versions list")), "plan reads the version");
  assert.deepEqual(made.filter((call) => MUTATING.test(call)), []);
  for (const push of made.filter((call) => call.startsWith("metadata push"))) assert.match(push, /--dry-run/);
});

test("apply confirms the metadata push and only changes what drifted", async (t) => {
  const { invoke, calls } = await recordingFixture(t);
  await invoke("apply", "--confirm");
  const made = (await calls()).filter((call) => MUTATING.test(call) || call.startsWith("metadata push"));
  assert.deepEqual(made.map((call) => call.split(" --")[0]), [
    "versions update",
    "versions update",
    "versions phased-release create",
    "metadata push",
    "review details-create",
    "age-rating edit",
  ]);
  assert.match(made[0] ?? "", /--release-type MANUAL/);
  assert.match(made[1] ?? "", /--version-id v1 --copyright 2026 put\.io /);
  assert.match(made[3] ?? "", /--confirm/);
  assert.doesNotMatch(made[3] ?? "", /--dry-run/);
  assert.match(made[5] ?? "", /--dating-and-relationships false/);
  assert.match(made[5] ?? "", /--shared-location false/);
  assert.match(made[5] ?? "", /--social-media false/);
  assert.doesNotMatch(made[5] ?? "", /social-media-age-restricted/);
});

test("apply sets App Review's demo account by reference, never by value", async (t) => {
  const { invoke, calls } = await recordingFixture(t);
  const { stdout } = await invoke("apply", "--confirm");
  const made = await calls();
  const review = made.find((call) => call.startsWith("review details-create"));
  assert.match(review ?? "", / --demo-account-name @env:APP_REVIEW_DEMO_ACCOUNT_NAME /);
  assert.match(review ?? "", / --demo-account-password @env:APP_REVIEW_DEMO_ACCOUNT_PASSWORD /);
  for (const value of Object.values(REVIEW_ACCOUNT)) {
    assert.doesNotMatch(made.join("\n"), new RegExp(value), "asc never receives the value");
    assert.doesNotMatch(stdout, new RegExp(value), "the report never prints it");
  }
});

test("apply without the demo account changes nothing", async (t) => {
  for (const missing of Object.keys(REVIEW_ACCOUNT)) {
    const { invoke, calls } = await recordingFixture(t, { [missing]: "" });
    await assert.rejects(invoke("apply", "--confirm"), new RegExp(`apply needs ${missing} for App Review's sign-in`));
    assert.deepEqual(await calls(), [], missing);
  }
});

test("plan shows the copyright change and where the demo account comes from", async (t) => {
  const { invoke } = await recordingFixture(t);
  const { stdout } = await invoke("plan");
  assert.match(stdout, /- copyright unset → "2026 put\.io"/);
  assert.match(stdout, /Demo account: set on apply from APP_REVIEW_DEMO_ACCOUNT_NAME and APP_REVIEW_DEMO_ACCOUNT_PASSWORD in the release Environment/);
  const created = await recordingFixture(t, { FAKE_VERSIONS: JSON.stringify({ data: [] }) });
  assert.match((await created.invoke("plan")).stdout, /create the version with release type MANUAL and copyright "2026 put\.io"/);
});

test("check rejects a screenshot locale App Store Connect doesn't know", async (t) => {
  const { dir, invoke } = await recordingFixture(t);
  await rename(join(dir, "screenshots/en-US"), join(dir, "screenshots/en_US"));
  const staging = async () => (await readdir(tmpdir())).filter((name) => name.startsWith("putio-app-store-screenshots-")).sort();
  const before = await staging();
  await assert.rejects(invoke("check"), /screenshots\/en_US: en_US is not an App Store locale/);
  assert.deepEqual(await staging(), before, "a rejected locale leaves no staging directory");
});

test("check fails when the configured screenshot directory is missing", async (t) => {
  const { dir, invoke, calls } = await recordingFixture(t);
  await rm(join(dir, "screenshots"), { recursive: true });
  await assert.rejects(invoke("check"), /screenshots\/ is missing/);
  assert.equal((await calls()).some((call) => call.startsWith("screenshots validate")), false);
});

test("age rating is read and written through the version once it exists", async (t) => {
  for (const state of ["PREPARE_FOR_SUBMISSION", "REJECTED"]) {
    const { invoke, calls } = await recordingFixture(t, { FAKE_VERSIONS: listing(state) });
    await invoke("plan");
    await invoke("apply", "--confirm");
    const ageRating = (await calls()).filter((call) => call.startsWith("age-rating"));
    assert.deepEqual(ageRating.map((call) => call.split(" ").slice(0, 4).join(" ")), [
      "age-rating view --version-id v1",
      "age-rating view --version-id v1",
      "age-rating edit --version-id v1",
    ], state);
  }
  const { invoke, calls } = await recordingFixture(t, { FAKE_VERSIONS: JSON.stringify({ data: [] }) });
  await invoke("plan");
  assert.ok((await calls()).includes("age-rating view --app 1260479699 --output json"), "a version that doesn't exist yet falls back to the app");
});

test("plan exports the listing, then stops on a version App Store Connect won't edit", async (t) => {
  const { dir, invoke, calls } = await recordingFixture(t, { FAKE_VERSIONS: listing("WAITING_FOR_REVIEW") });
  await assert.rejects(invoke("plan", "--export", join(dir, "export")), /version 3\.0\.0 is WAITING_FOR_REVIEW/);
  assert.match(await readFile(join(dir, "export/age-rating.json"), "utf8"), /socialMedia/);
  const made = await calls();
  assert.ok(made.some((call) => call.startsWith("metadata pull")), "the export still pulls the live metadata");
  assert.equal(made.some((call) => call.startsWith("metadata push")), false);
});

test("a failed export leaves no age-rating.json, which marks a complete one", async (t) => {
  for (const [env, error] of [[{ FAKE_PULL_FAILS: "1" }, /asc metadata pull exited/], [{ FAKE_AGE_RATING_FAILS: "1" }, /asc age-rating view exited/]] as const) {
    const { dir, invoke } = await recordingFixture(t, env);
    await mkdir(join(dir, "export"));
    await writeFile(join(dir, "export/age-rating.json"), "{}");
    await assert.rejects(invoke("plan", "--export", join(dir, "export")), error);
    await assert.rejects(readFile(join(dir, "export/age-rating.json")), /ENOENT/, Object.keys(env).join());
  }
});

test("screenshots stop on a version App Store Connect won't edit, before uploading", async (t) => {
  for (const mode of ["--dry-run", "--confirm"]) {
    const { invoke, calls } = await recordingFixture(t, { FAKE_VERSIONS: listing("IN_REVIEW") });
    await assert.rejects(invoke("screenshots", mode), /version 3\.0\.0 is IN_REVIEW/);
    assert.equal((await calls()).some((call) => call.startsWith("screenshots upload")), false, mode);
  }
});

test("screenshots replace each set rather than add to it", async (t) => {
  for (const mode of ["--dry-run", "--confirm"]) {
    const { invoke, calls } = await recordingFixture(t);
    await invoke("screenshots", mode);
    const uploads = (await calls()).filter((call) => call.startsWith("screenshots upload"));
    assert.equal(uploads.length, 2, mode);
    for (const upload of uploads) {
      assert.match(upload, / --replace /, mode);
      assert.match(upload, new RegExp(` ${mode} `));
    }
  }
});

const CREATED_VERSION_MISSING = /version 3\.0\.0 is still missing after asc versions create/;

// The fake accepts any flag, so the pinned binary's own help is what proves a flag exists.
test("every asc flag the store tool passes exists in the pinned asc", { skip: !ascAvailable && !requireAsc && "asc is not installed" }, async (t) => {
  const made = new Set<string>();
  // The fourth entry is the one error a scenario may stop with; any other
  // failure would drop the commands after it from this check.
  const scenarios: [Record<string, string>, Record<string, unknown>, string[], RegExp?][] = [
    [{}, {}, ["check"]],
    [{}, {}, ["plan", "--export", "export"]],
    [{}, {}, ["apply", "--confirm"]],
    [{}, {}, ["validate", "--strict"]],
    [{}, {}, ["screenshots", "--dry-run"]],
    [{}, {}, ["screenshots", "--confirm"]],
    [{ FAKE_VERSIONS: JSON.stringify({ data: [] }) }, {}, ["plan"]],
    // Creating a version re-reads it, which the fake still reports missing.
    [{ FAKE_VERSIONS: JSON.stringify({ data: [] }) }, {}, ["apply", "--confirm"], CREATED_VERSION_MISSING],
    [
      { FAKE_VERSIONS: listing("PREPARE_FOR_SUBMISSION", { type: "appStoreVersionPhasedReleases", id: "p1" }) },
      { version: { releaseType: "MANUAL", phasedRelease: false, copyright: "2026 put.io" } },
      ["apply", "--confirm"],
    ],
    [{}, {}, ["attach", "--build-number", BUILD, "--dry-run"]],
    [{}, {}, ["attach", "--build-number", BUILD, "--confirm"]],
    [{}, {}, ["submit", "--build-number", BUILD, "--confirm"]],
  ];
  for (const [env, configOverrides, args, expectedError] of scenarios) {
    const { dir, invoke, calls } = await recordingFixture(t, env, configOverrides);
    const resolved = args.map((arg) => (arg === "export" ? join(dir, "export") : arg));
    if (expectedError) await assert.rejects(invoke(...resolved), expectedError, args.join(" "));
    else await invoke(...resolved);
    for (const call of await calls()) made.add(call);
  }
  const flagsByCommand = new Map<string, Set<string>>();
  for (const call of made) {
    const words = call.split(" ");
    const firstFlag = words.findIndex((word) => word.startsWith("--"));
    const command = words.slice(0, firstFlag === -1 ? undefined : firstFlag).join(" ");
    const flags = flagsByCommand.get(command) ?? new Set<string>();
    for (const word of words) if (/^--[a-z]/.test(word)) flags.add(word);
    flagsByCommand.set(command, flags);
  }
  for (const expected of [
    "age-rating view", "age-rating edit", "versions create", "versions update", "versions phased-release create",
    "versions phased-release delete", "screenshots upload", "metadata pull", "metadata push", "review details-create", "validate",
    "review submissions-list", "builds list", "versions attach-build", "review submit",
  ]) {
    assert.ok(flagsByCommand.has(expected), `the scenarios reach asc ${expected}`);
  }
  for (const [command, flags] of flagsByCommand) {
    const { stdout, stderr } = await run(process.env.ASC_BIN ?? "asc", [...command.split(" "), "--help"], {
      env: { ...process.env, ASC_TELEMETRY_DISABLED: "1" },
    }).catch((error: { stdout?: string; stderr?: string }) => ({ stdout: error.stdout ?? "", stderr: error.stderr ?? "" }));
    const help = `${stdout}${stderr}`;
    const known = new Set([...help.matchAll(/^\s+(--[a-z][a-z0-9-]*)/gm)].map(([, flag]) => flag));
    assert.ok(known.size > 0, `asc ${command} --help lists flags`);
    for (const flag of flags) assert.ok(known.has(flag), `asc ${command} has no ${flag}`);
  }
});

test("a first release without screenshots checks no What's New and uploads nothing", async (t) => {
  const { dir, invoke, calls } = await recordingFixture(t);
  const { screenshots: _, ...unscreened } = validConfig;
  await writeFile(
    join(dir, "AppStore.json"),
    JSON.stringify({
      ...unscreened,
      metadataDir: join(dir, "metadata"),
      initialVersion: "3.0.0",
      version: { releaseType: "AFTER_APPROVAL", phasedRelease: false, copyright: "2026 put.io" },
    }),
  );
  await assert.rejects(invoke("check"), /has whatsNew; App Store Connect takes none for the first release/);
  await writeFile(join(dir, "metadata/version/3.0.0/en-US.json"), JSON.stringify({ description: "Your put.io files." }));
  const { stdout } = await invoke("check");
  assert.match(stdout, /3\.0\.0 is the first release, so it has no What's New/);
  assert.match(stdout, /Screenshots are not managed/);
  await assert.rejects(invoke("screenshots", "--dry-run"), /manages no screenshots/);
  assert.equal((await calls()).some((call) => call.startsWith("screenshots")), false);
});

test("metadata push manages categories only when the listing has categories.json", async (t) => {
  const { dir, invoke, calls } = await recordingFixture(t);
  await invoke("plan");
  await writeFile(join(dir, "metadata/categories.json"), JSON.stringify({ primaryCategory: "ENTERTAINMENT" }));
  await invoke("plan");
  const pushes = (await calls()).filter((call) => call.startsWith("metadata push"));
  assert.match(pushes[0] ?? "", /--include localizations( |$)/);
  assert.match(pushes[1] ?? "", /--include localizations,categories( |$)/);
});

test("a build Beta has not finished, or that expired, is never attached", () => {
  const context = `IOS build ${BUILD} for 3.0.0`;
  const listed = (attributes: Record<string, unknown>) => JSON.parse(builds(attributes)) as unknown;
  assert.equal(requireBuild(listed({}), context), "b1");
  assert.throws(() => requireBuild({ data: [] }, context), /IOS build 261205\.2112 for 3\.0\.0 is not in App Store Connect; Beta uploads it/);
  assert.throws(() => requireBuild(listed({ processingState: "PROCESSING" }), context), /is "PROCESSING"; App Store Connect attaches only a VALID build/);
  assert.throws(() => requireBuild(listed({ processingState: undefined }), context), /is unset/);
  assert.throws(() => requireBuild(listed({ expired: true }), context), /expired; upload a new one with Beta/);
  assert.throws(() => requireBuild({}, context), /no data array/);
  assert.deepEqual(submissionIds({ data: [{ type: "reviewSubmissions", id: "s1" }] }), ["s1"]);
  assert.throws(() => submissionIds({ data: [{ type: "reviewSubmissions" }] }), /malformed submission/);
});

test("a submit dry run reads App Store Connect, changes nothing, and says what it can't prove", async (t) => {
  const { invoke, calls } = await recordingFixture(t, { FAKE_VALIDATE_STATUS: "1" });
  const { stdout } = await invoke("attach", "--build-number", BUILD, "--dry-run");
  await assert.rejects(invoke("submit", "--build-number", BUILD, "--dry-run"), /pass --confirm without --dry-run/);
  await assert.rejects(invoke("submit", "--build-number", BUILD), /pass --confirm/);
  const made = await calls();
  assert.deepEqual(made.filter((call) => MUTATING.test(call)), []);
  for (const read of ["review submissions-list", "versions list", "builds list", "validate --app"]) {
    assert.ok(made.some((call) => call.startsWith(read)), `a dry run still runs asc ${read}`);
  }
  assert.match(stdout, /No blocker outside the build checks/);
  assert.match(stdout, /cannot prove that the attach succeeds, that strict validation passes with the build attached, or that App Review accepts the submission/);
});

test("a submit dry run fails on any strict blocker a missing build doesn't explain", async (t) => {
  const blocked: [string, string][] = [["review_details.missing", "error"], ["metadata.other_platform_wording", "warning"]];
  for (const check of blocked) {
    const { invoke, calls } = await recordingFixture(t, { FAKE_VALIDATE_STATUS: "1", FAKE_VALIDATE_JSON: validation(["build.required.missing", "error"], check) });
    await assert.rejects(invoke("attach", "--build-number", BUILD, "--dry-run"), /asc validate --strict blocks 3\.0\.0 on IOS outside the build checks/, check[0]);
    assert.ok((await calls()).includes("validate --app 1260479699 --version 3.0.0 --platform IOS --strict --output json"), check[0]);
  }
  assert.deepEqual(blockersBesidesBuild(JSON.parse(validation(["build.encryption.missing", "error"], ["copyright.year", "info"], ["review_details.missing", "error"]))), [
    "review_details.missing: review_details.missing message",
  ]);
  assert.throws(() => blockersBesidesBuild({}), /no checks array/);
  assert.throws(() => blockersBesidesBuild({ checks: [{ severity: "error" }] }), /malformed check/);
});

test("attach attaches the build Beta uploaded, then validates with warnings as blockers", async (t) => {
  const { invoke, calls } = await recordingFixture(t);
  await invoke("attach", "--build-number", BUILD, "--confirm");
  const made = await calls();
  assert.ok(made.includes(`builds list --app 1260479699 --platform IOS --version 3.0.0 --build-number ${BUILD} --processing-state all --output json`));
  assert.deepEqual(made.filter((call) => MUTATING.test(call)), ["versions attach-build --version-id v1 --build-id b1 --output json"]);
  const attached = made.findIndex((call) => call.startsWith("versions attach-build"));
  const validated = made.findIndex((call) => call.startsWith("validate --app"));
  assert.ok(validated > attached, "validation sees the attached build");
  assert.match(made[validated] ?? "", / --strict$/);
});

test("a failed strict validation fails attach, so Submit submits nothing", async (t) => {
  const { invoke, calls } = await recordingFixture(t, { FAKE_VALIDATE_STATUS: "1" });
  await assert.rejects(invoke("attach", "--build-number", BUILD, "--confirm"), /asc validate --strict blocks 3\.0\.0 on IOS, so Submit stops before submitting/);
  assert.equal((await calls()).some((call) => call.startsWith("review submit")), false);
});

test("a rejected version stops Submit with its submission ID before any write", async (t) => {
  const rejected = JSON.stringify({ data: [{ type: "reviewSubmissions", id: "s1", attributes: { platform: "IOS", state: "UNRESOLVED_ISSUES" } }] });
  const { invoke, calls } = await recordingFixture(t, { FAKE_SUBMISSIONS: rejected });
  for (const mode of ["--dry-run", "--confirm"]) {
    await assert.rejects(
      invoke("attach", "--build-number", BUILD, mode),
      /IOS review submission s1 is UNRESOLVED_ISSUES: answer App Review in App Store Connect, then run Submit again/,
      mode,
    );
  }
  const made = await calls();
  assert.ok(made.includes("review submissions-list --app 1260479699 --platform IOS --state UNRESOLVED_ISSUES --output json"));
  assert.deepEqual(made.filter((call) => MUTATING.test(call)), []);
});

test("attach stops before any write when the version or build isn't ready", async (t) => {
  const cases: [Record<string, string>, RegExp][] = [
    [{ FAKE_VERSIONS: JSON.stringify({ data: [] }) }, /version 3\.0\.0 does not exist on IOS; Store listing creates it/],
    [{ FAKE_VERSIONS: listing("WAITING_FOR_REVIEW") }, /version 3\.0\.0 is WAITING_FOR_REVIEW/],
    [{ FAKE_BUILDS: builds({ processingState: "PROCESSING" }) }, /is "PROCESSING"/],
  ];
  for (const [env, error] of cases) {
    const { invoke, calls } = await recordingFixture(t, env);
    await assert.rejects(invoke("attach", "--build-number", BUILD, "--confirm"), error);
    assert.deepEqual((await calls()).filter((call) => MUTATING.test(call) || call.startsWith("validate")), [], String(error));
  }
});

test("submit sends Beta's build for the config's app and platform", async (t) => {
  const { invoke, calls } = await recordingFixture(t, {}, { platform: "TV_OS" });
  await invoke("submit", "--build-number", BUILD, "--confirm");
  assert.deepEqual(await calls(), [`review submit --app 1260479699 --platform TV_OS --version 3.0.0 --build-number ${BUILD} --confirm --output markdown`]);
  await assert.rejects(invoke("submit", "--confirm"), /submit needs --build-number/);
  assert.equal((await calls()).length, 1);
});
