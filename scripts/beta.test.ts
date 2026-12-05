import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

import {
  appProblems,
  type AppSnapshot,
  buildNumber,
  dispatchProblems,
  refProblems,
  exportOptions,
  fontProblems,
  lanes,
  releaseValues,
  xcodebuildArguments,
} from "./beta.ts";

const manifest = JSON.parse(await readFile(new URL("../Config/BrandFonts.json", import.meta.url), "utf8")) as Parameters<
  typeof fontProblems
>[0];
const fontDigests = Object.fromEntries(Object.entries(manifest.files).map(([name, font]) => [name, font.sha256]));

const UUID = "12345678-1234-1234-1234-123456789ABC";
const iosEnv = {
  PUTIO_DEVELOPMENT_TEAM: "TEAM123456",
  PUTIO_SENTRY_DSN: "https://canary-key@sentry.example/42",
  PUTIO_INTERCOM_API_KEY: "ios_sdk-canary",
  PUTIO_INTERCOM_APP_ID: "canaryapp",
  PUTIO_CHROMECAST_RECEIVER_APP_ID: "0A1B2C3D",
  PUTIO_APP_STORE_CONNECT_APP_ID: "6700000001",
  PUTIO_IOS_PROVISIONING_PROFILE: UUID,
};
const tvosEnv = {
  PUTIO_DEVELOPMENT_TEAM: "TEAM123456",
  PUTIO_SENTRY_DSN: "https://canary-key@sentry.example/42",
  PUTIO_APP_STORE_CONNECT_APP_ID: "6700000002",
  PUTIO_TVOS_PROVISIONING_PROFILE: UUID,
};

test("the build number is main's UTC yymmdd.HHMM without leading zeros", () => {
  assert.equal(buildNumber(new Date("2026-11-29T09:05:59Z")), "261129.905");
  assert.equal(buildNumber(new Date("2027-01-02T00:00:00Z")), "270102.0");
  assert.equal(buildNumber(new Date("2026-11-29T23:59:00+03:00")), "261129.2059");
});

test("each platform builds its production identity with its own OAuth client", () => {
  const ios = xcodebuildArguments("ios", "1.0.0", "261129.905", iosEnv);
  assert.deepEqual(ios.slice(0, 4), ["-scheme", "Putio", "-destination", "generic/platform=iOS"]);
  for (const setting of [
    "MARKETING_VERSION=1.0.0",
    "CURRENT_PROJECT_VERSION=261129.905",
    "PUTIO_IOS_BUNDLE_ID=io.put.putio",
    "PUTIO_OAUTH_CLIENT_ID=3001",
    "DEVELOPMENT_TEAM=TEAM123456",
    "PUTIO_SENTRY_DSN=https://canary-key@sentry.example/42",
    "PUTIO_INTERCOM_API_KEY=ios_sdk-canary",
    "PUTIO_INTERCOM_APP_ID=canaryapp",
    "PUTIO_CHROMECAST_RECEIVER_APP_ID=0A1B2C3D",
    "PUTIO_APP_STORE_ID=6700000001",
    "PUTIO_PRIMARY_APP_ICON=AppIconNightly",
    "CODE_SIGN_STYLE=Manual",
    "CODE_SIGN_IDENTITY=Apple Distribution",
    `PUTIO_IOS_PROVISIONING_PROFILE=${UUID}`,
  ]) {
    assert.ok(ios.includes(setting), setting);
  }
  assert.deepEqual(ios.filter((setting) => /WATCH/.test(setting)), [], "the iOS lane signs no Watch app");

  const tvos = xcodebuildArguments("tvos", "1.0.0", "261129.905", { ...tvosEnv, PUTIO_INTERCOM_API_KEY: "ios_sdk-canary" });
  assert.deepEqual(tvos.slice(0, 4), ["-scheme", "PutioTV", "-destination", "generic/platform=tvOS"]);
  assert.ok(tvos.includes("PUTIO_TVOS_BUNDLE_ID=io.put.putio"));
  assert.ok(tvos.includes("PUTIO_OAUTH_CLIENT_ID=2951"));
  assert.ok(tvos.includes("PUTIO_PRIMARY_APP_ICON=App Icon & Top Shelf Image Nightly"));
  assert.deepEqual(
    tvos.filter((setting) => /INTERCOM|CHROMECAST|APP_STORE_ID|PUTIO_IOS|WATCH/.test(setting)),
    [],
    "tvOS takes no iOS-only value",
  );
});

test("a legacy identity or OAuth client in the environment never reaches a build", () => {
  const legacy = { PUTIO_APP_IDENTIFIER: "com.legacy.app", PUTIO_OAUTH_CLIENT_ID: "999999" };
  for (const [platform, env] of [["ios", iosEnv], ["tvos", tvosEnv]] as const) {
    const built = xcodebuildArguments(platform, "1.0.0", "1", { ...env, ...legacy }).join("\n");
    assert.doesNotMatch(built, /com\.legacy\.app|999999|PUTIO_APP_IDENTIFIER/, platform);
  }
});

test("a missing, empty, or malformed release value stops the build without printing a value", () => {
  for (const [platform, env] of [["ios", iosEnv], ["tvos", tvosEnv]] as const) {
    for (const { env: name } of lanes[platform].values) {
      for (const value of [undefined, "", "two words"]) {
        assert.throws(
          () => xcodebuildArguments(platform, "1.0.0", "1", { ...env, [name]: value }),
          (error: Error) => error.message.includes(name) && !/canary|TEAM123456|6700000/.test(error.message),
          `${platform} ${name}=${JSON.stringify(value)}`,
        );
      }
    }
  }
  assert.deepEqual(releaseValues(lanes.tvos, {}).problems, [
    "PUTIO_DEVELOPMENT_TEAM is missing or empty",
    "PUTIO_SENTRY_DSN is missing or empty",
    "PUTIO_APP_STORE_CONNECT_APP_ID is missing or empty",
  ]);
  assert.match(releaseValues(lanes.ios, { ...iosEnv, PUTIO_SENTRY_DSN: "http://key@sentry.example/1" }).problems.join(), /PUTIO_SENTRY_DSN/);
});

test("a signed build needs a profile for every app, and an unsigned one signs nothing", () => {
  const { PUTIO_IOS_PROVISIONING_PROFILE: _, ...withoutProfile } = iosEnv;
  assert.throws(() => xcodebuildArguments("ios", "1.0.0", "1", withoutProfile), /PUTIO_IOS_PROVISIONING_PROFILE/);
  const unsigned = xcodebuildArguments("ios", "1.0.0", "1", { ...withoutProfile, PUTIO_BETA_UNSIGNED: "1" });
  assert.ok(unsigned.includes("CODE_SIGNING_ALLOWED=NO"));
  assert.deepEqual(unsigned.filter((setting) => /CODE_SIGN_STYLE|PROVISIONING_PROFILE/.test(setting)), []);
});

test("version and build number shapes are enforced", () => {
  assert.throws(() => xcodebuildArguments("ios", "1.0", "1", iosEnv), /marketing version/);
  assert.throws(() => xcodebuildArguments("ios", "1.0.0", "2611291.905", iosEnv), /build number/);
  assert.throws(() => xcodebuildArguments("watchos", "1.0.0", "1", iosEnv), /unknown platform/);
});

test("export options map every signed bundle ID to its profile", () => {
  const ios = exportOptions("ios", iosEnv);
  assert.match(ios, /<key>method<\/key>\s*<string>app-store-connect<\/string>/);
  assert.match(ios, /<key>teamID<\/key>\s*<string>TEAM123456<\/string>/);
  assert.match(ios, new RegExp(`<key>io\\.put\\.putio</key>\\s*<string>${UUID}</string>`));
  assert.doesNotMatch(ios, /watchkitapp/);
  const tvos = exportOptions("tvos", tvosEnv);
  assert.match(tvos, new RegExp(`<key>io\\.put\\.putio</key>\\s*<string>${UUID}</string>`));
  assert.doesNotMatch(tvos, /PUTIO_IOS|watchkitapp/);
});

const sha = "a".repeat(40);
const dispatch = {
  ref: "refs/heads/next",
  sha,
  expectedSha: sha,
  version: "1.0.0",
  timeoutMinutes: "30",
  groups: "",
  branch: { protected: true, commit: { sha } },
  runs: { workflow_runs: [{ head_sha: sha, event: "push", conclusion: "success" }] },
};

test("a dispatch from the verified head of protected next is accepted", () => {
  assert.deepEqual(dispatchProblems(dispatch), []);
});

test("any other dispatch is refused", () => {
  const other = "b".repeat(40);
  const refused: [string, Partial<typeof dispatch> | { branch: unknown } | { runs: unknown }, RegExp][] = [
    ["main", { ref: "refs/heads/main" }, /only from refs\/heads\/next/],
    ["a tag", { ref: "refs/tags/v1.0.0" }, /only from refs\/heads\/next/],
    ["no expected SHA", { expectedSha: "" }, /expected_sha/],
    ["a short SHA", { expectedSha: sha.slice(0, 7) }, /expected_sha/],
    ["a moved branch", { expectedSha: other }, /next moved/],
    ["an unprotected branch", { branch: { protected: false, commit: { sha } } }, /not a protected branch/],
    ["a stale head", { branch: { protected: true, commit: { sha: other } } }, /not the current head/],
    ["an unreadable branch", { branch: null }, /not a protected branch/],
    ["no CI run", { runs: { workflow_runs: [] } }, /Next CI has no successful push run/],
    ["a failed CI run", { runs: { workflow_runs: [{ head_sha: sha, event: "push", conclusion: "failure" }] } }, /Next CI/],
    ["another commit's CI run", { runs: { workflow_runs: [{ head_sha: other, event: "push", conclusion: "success" }] } }, /Next CI/],
    ["a dispatched CI run", { runs: { workflow_runs: [{ head_sha: sha, event: "workflow_dispatch", conclusion: "success" }] } }, /Next CI/],
    ["a two-part version", { version: "1.0" }, /marketing version/],
    ["a zero timeout", { timeoutMinutes: "0" }, /processing_timeout_minutes/],
    ["a long timeout", { timeoutMinutes: "121" }, /processing_timeout_minutes/],
    ["a multi-line group list", { groups: "Beta\nOther" }, /groups/],
  ];
  for (const [label, change, message] of refused) {
    assert.match(dispatchProblems({ ...dispatch, ...change }).join("\n"), message, label);
  }
});

test("the ref check accepts the verified head and ignores beta-only inputs", () => {
  const { version: _version, timeoutMinutes: _timeout, groups: _groups, ...ref } = dispatch;
  assert.deepEqual(refProblems(ref), []);
  assert.match(refProblems({ ...ref, ref: "refs/heads/main" }).join("\n"), /only from refs\/heads\/next/);
  assert.match(refProblems({ ...ref, runs: { workflow_runs: [] } }).join("\n"), /Next CI has no successful push run/);
});

test("every brand font must be present with its pinned checksum", () => {
  assert.deepEqual(fontProblems(manifest, (name) => fontDigests[name]), []);
  const [first] = Object.keys(manifest.files);
  assert.ok(first);
  assert.deepEqual(fontProblems(manifest, (name) => (name === first ? undefined : fontDigests[name])), [
    `brand font ${first} is missing`,
  ]);
  assert.deepEqual(fontProblems(manifest, (name) => (name === first ? "0".repeat(64) : fontDigests[name])), [
    `brand font ${first} does not match its pinned checksum`,
  ]);
});

const expected = (env: Record<string, string>, platform: "ios" | "tvos", signed = false) => ({
  version: "1.0.0",
  build: "261129.905",
  values: releaseValues(lanes[platform], env).values,
  signed,
});

const metadata = {
  CFBundleShortVersionString: "1.0.0",
  CFBundleVersion: "261129.905",
  ITSAppUsesNonExemptEncryption: false,
  CFBundleIcons: { CFBundlePrimaryIcon: { CFBundleIconFiles: ["AppIcon60x60"], CFBundleIconName: "AppIcon" } },
  UIAppFonts: Object.keys(manifest.files),
};
const telemetry = {
  PUTIO_SENTRY_DSN: iosEnv.PUTIO_SENTRY_DSN,
  PUTIO_SENTRY_ENABLED: "YES",
  PUTIO_SENTRY_ENVIRONMENT: "production",
};
const bundled = ["Info.plist", "PrivacyInfo.xcprivacy", ...Object.keys(manifest.files)];
const privacy = { "PrivacyInfo.xcprivacy": { NSPrivacyTracking: false } };

const phone: AppSnapshot = {
  info: {
    ...metadata,
    ...telemetry,
    CFBundleIdentifier: "io.put.putio",
    DTPlatformName: "iphoneos",
    CFBundleIcons: { CFBundlePrimaryIcon: { CFBundleIconFiles: ["AppIconNightly60x60"], CFBundleIconName: "AppIconNightly" } },
    PUTIO_OAUTH_CLIENT_ID: "3001",
    PUTIO_INTERCOM_API_KEY: iosEnv.PUTIO_INTERCOM_API_KEY,
    PUTIO_INTERCOM_APP_ID: iosEnv.PUTIO_INTERCOM_APP_ID,
    PUTIO_INTERCOM_ENABLED: "YES",
    PUTIO_CHROMECAST_RECEIVER_APP_ID: iosEnv.PUTIO_CHROMECAST_RECEIVER_APP_ID,
    PUTIO_APP_STORE_ID: iosEnv.PUTIO_APP_STORE_CONNECT_APP_ID,
    NSBonjourServices: ["_googlecast._tcp", "_0A1B2C3D._googlecast._tcp"],
  },
  files: [...bundled, "Frameworks/Sentry.framework/Sentry", "Frameworks/Sentry.framework/PrivacyInfo.xcprivacy"],
  linked: ["Sentry.framework/Sentry"],
  catalogIcons: ["AppIcon", "AppIconNightly"],
  fonts: fontDigests,
  privacy: { ...privacy, "Frameworks/Sentry.framework/PrivacyInfo.xcprivacy": { NSPrivacyTracking: false } },
};
const television: AppSnapshot = {
  info: {
    ...metadata,
    ...telemetry,
    CFBundleIdentifier: "io.put.putio",
    DTPlatformName: "appletvos",
    CFBundleIcons: { CFBundlePrimaryIcon: "App Icon Nightly" },
    TVTopShelfImage: { TVTopShelfPrimaryImageWide: "Top Shelf Image Nightly Wide" },
    PUTIO_OAUTH_CLIENT_ID: "2951",
  },
  files: bundled,
  linked: [],
  fonts: fontDigests,
  privacy,
};

const [phoneApp] = lanes.ios.apps;
const [televisionApp] = lanes.tvos.apps;
assert.ok(phoneApp && televisionApp);

const check = (app: typeof phoneApp, snapshot: AppSnapshot, platform: "ios" | "tvos", signed = false) =>
  appProblems(app, snapshot, expected(platform === "ios" ? iosEnv : tvosEnv, platform, signed), manifest);

const withInfo = (snapshot: AppSnapshot, change: Record<string, unknown>): AppSnapshot => ({
  ...snapshot,
  info: { ...(snapshot.info as Record<string, unknown>), ...change },
});

test("release archives of each app pass", () => {
  assert.deepEqual(check(phoneApp, phone, "ios"), []);
  assert.deepEqual(check(televisionApp, television, "tvos"), []);
});

test("an archive that would not ship is refused, one finding per defect", () => {
  const refused: [string, AppSnapshot, RegExp][] = [
    ["the development bundle ID", withInfo(phone, { CFBundleIdentifier: "io.put.dev.ios" }), /CFBundleIdentifier is "io.put.dev.ios"; expected io.put.putio/],
    ["the default version", withInfo(phone, { CFBundleShortVersionString: "9.9.9" }), /CFBundleShortVersionString/],
    ["the default build", withInfo(phone, { CFBundleVersion: "1" }), /CFBundleVersion/],
    ["a missing encryption answer", withInfo(phone, { ITSAppUsesNonExemptEncryption: undefined }), /ITSAppUsesNonExemptEncryption is missing/],
    ["a Simulator build", withInfo(phone, { DTPlatformName: "iphonesimulator" }), /DTPlatformName/],
    ["no icon keys", withInfo(phone, { CFBundleIcons: undefined }), /CFBundleIconName is missing/],
    ["no asset catalog", { ...phone, catalogIcons: undefined }, /Assets\.car is missing/],
    ["an icon the catalog lacks", { ...phone, catalogIcons: ["Other"] }, /Assets\.car holds no icon named "AppIconNightly"/],
    ["the production icon", withInfo(phone, { CFBundleIcons: { CFBundlePrimaryIcon: { CFBundleIconName: "AppIcon" } } }), /the primary icon is "AppIcon"; expected AppIconNightly/],
    ["a Debug build", withInfo(phone, { PUTIO_SENTRY_ENVIRONMENT: "development" }), /PUTIO_SENTRY_ENVIRONMENT does not carry its release value/],
    ["the open-source OAuth client", withInfo(phone, { PUTIO_OAUTH_CLIENT_ID: "" }), /PUTIO_OAUTH_CLIENT_ID does not carry/],
    ["another DSN", withInfo(phone, { PUTIO_SENTRY_DSN: "" }), /PUTIO_SENTRY_DSN does not carry/],
    ["no Intercom key", withInfo(phone, { PUTIO_INTERCOM_API_KEY: "" }), /PUTIO_INTERCOM_API_KEY does not carry/],
    ["the legacy App Store listing", withInfo(phone, { PUTIO_APP_STORE_ID: "" }), /PUTIO_APP_STORE_ID does not carry/],
    ["the default Cast receiver", withInfo(phone, { PUTIO_CHROMECAST_RECEIVER_APP_ID: "CC1AD845", NSBonjourServices: ["_CC1AD845._googlecast._tcp"] }), /NSBonjourServices does not list/],
    ["an undeclared font", withInfo(phone, { UIAppFonts: [] }), /UIAppFonts does not list every brand font/],
    ["a font left out of the bundle", { ...phone, fonts: {} }, /brand font .* is missing/],
    ["no app privacy manifest", { ...phone, files: phone.files.filter((file) => file !== "PrivacyInfo.xcprivacy") }, /^PrivacyInfo\.xcprivacy is missing$/m],
    ["an unreadable privacy manifest", { ...phone, privacy: { "Frameworks/Sentry.framework/PrivacyInfo.xcprivacy": undefined } }, /Sentry\.framework\/PrivacyInfo\.xcprivacy is not a readable/],
    ["a linked framework left out", { ...phone, linked: [...phone.linked, "GoogleCast.framework/GoogleCast"] }, /links @rpath\/GoogleCast\.framework\/GoogleCast but does not embed it/],
    ["harness media", { ...phone, files: [...phone.files, "HarnessMedia/runtime-proof.m3u8"] }, /bundles harness media/],
    ["a test bundle", { ...phone, files: [...phone.files, "PlugIns/PutioFeatureTests.xctest/PutioFeatureTests"] }, /bundles a test bundle/],
    ["a test framework", { ...phone, files: [...phone.files, "Frameworks/XCTest.framework/XCTest"] }, /embeds a test framework/],
    ["a debug dylib", { ...phone, files: [...phone.files, "Putio.debug.dylib"] }, /carries a debug dylib/],
    ["an embedded Watch app", { ...phone, files: [...phone.files, "Watch/PutioWatch.app/Info.plist"] }, /embeds an app this lane does not ship: Watch\/PutioWatch\.app\/Info\.plist/],
  ];
  for (const [label, snapshot, message] of refused) {
    const problems = check(phoneApp, snapshot, "ios");
    assert.match(problems.join("\n"), message, label);
    assert.doesNotMatch(problems.join("\n"), /canary/, `${label} prints no release value`);
  }

  assert.match(check(televisionApp, withInfo(television, { TVTopShelfImage: undefined }), "tvos").join(), /TVTopShelfImage/);
  assert.match(check(televisionApp, withInfo(television, { CFBundleIcons: undefined }), "tvos").join(), /names no app icon/);
  assert.match(
    check(televisionApp, withInfo(television, { CFBundleIcons: { CFBundlePrimaryIcon: "App Icon" } }), "tvos").join(),
    /the primary icon is "App Icon"; expected App Icon Nightly/,
  );
  assert.match(check(televisionApp, withInfo(television, { PUTIO_OAUTH_CLIENT_ID: "3001" }), "tvos").join(), /PUTIO_OAUTH_CLIENT_ID/);
  assert.deepEqual(check(phoneApp, { ...phone, info: [] }, "ios"), ["Info.plist is not a dictionary"]);
});

test("a signed archive must carry an App Store signature for its own bundle ID", () => {
  const signed: AppSnapshot = {
    ...phone,
    files: [...phone.files, "embedded.mobileprovision", "_CodeSignature/CodeResources"],
    entitlements: { "application-identifier": "TEAM123456.io.put.putio", "get-task-allow": false },
  };
  assert.deepEqual(check(phoneApp, signed, "ios", true), []);
  assert.match(check(phoneApp, phone, "ios", true).join("\n"), /embedded\.mobileprovision is missing\nthe app is not signed/);
  const debuggable = { ...signed, entitlements: { "application-identifier": "TEAM123456.io.put.dev.ios", "get-task-allow": true } };
  assert.deepEqual(check(phoneApp, debuggable, "ios", true), [
    "the signature's application-identifier is not for io.put.putio",
    "the signature allows debugging",
  ]);
});
