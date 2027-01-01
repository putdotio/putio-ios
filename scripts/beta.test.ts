import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

import {
  appProblems,
  type AppSnapshot,
  exportOptions,
  fontProblems,
  lanes,
  releaseValues,
  xcodebuildArguments,
  validateExport,
} from "./beta.ts";

const manifest = JSON.parse(await readFile(new URL("../Config/BrandFonts.json", import.meta.url), "utf8")) as Parameters<
  typeof fontProblems
>[0];
const fontDigests = Object.fromEntries(Object.entries(manifest.files).map(([name, font]) => [name, font.sha256]));
const { appId } = JSON.parse(await readFile(new URL("../Config/AppStore.json", import.meta.url), "utf8")) as { appId: string };

const UUID = "12345678-1234-1234-1234-123456789ABC";
const iosEnv = {
  PUTIO_DEVELOPMENT_TEAM: "TEAM123456",
  PUTIO_SENTRY_DSN: "https://canary-key@sentry.example/42",
  PUTIO_INTERCOM_API_KEY: "ios_sdk-canary",
  PUTIO_INTERCOM_APP_ID: "canaryapp",
  PUTIO_CHROMECAST_RECEIVER_APP_ID: "0A1B2C3D",
  PUTIO_IOS_PROVISIONING_PROFILE: UUID,
};
const tvosEnv = {
  PUTIO_DEVELOPMENT_TEAM: "TEAM123456",
  PUTIO_SENTRY_DSN: "https://canary-key@sentry.example/42",
  PUTIO_TVOS_PROVISIONING_PROFILE: UUID,
};

test("each platform builds its production identity with its own OAuth client", () => {
  const ios = xcodebuildArguments("ios", "1.0.0", "261129.905", iosEnv);
  assert.deepEqual(ios.slice(0, 4), ["-scheme", "Putio", "-destination", "generic/platform=iOS"]);
  for (const setting of [
    "MARKETING_VERSION=1.0.0",
    "CURRENT_PROJECT_VERSION=261129.905",
    "PUTIO_IOS_BUNDLE_ID=io.put.putio",
    "PUTIO_IOS_URL_SCHEME=putio",
    "PUTIO_OAUTH_CLIENT_ID=3001",
    "DEVELOPMENT_TEAM=TEAM123456",
    "PUTIO_SENTRY_DSN=https://canary-key@sentry.example/42",
    "PUTIO_INTERCOM_API_KEY=ios_sdk-canary",
    "PUTIO_INTERCOM_APP_ID=canaryapp",
    "PUTIO_CHROMECAST_RECEIVER_APP_ID=0A1B2C3D",
    `PUTIO_APP_STORE_ID=${appId}`,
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
          (error: Error) => error.message.includes(name) && !/canary|TEAM123456/.test(error.message),
          `${platform} ${name}=${JSON.stringify(value)}`,
        );
      }
    }
  }
  assert.deepEqual(releaseValues(lanes.tvos, {}).problems, [
    "PUTIO_DEVELOPMENT_TEAM is missing or empty",
    "PUTIO_SENTRY_DSN is missing or empty",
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
  for (const [platform, env] of [["ios", iosEnv], ["tvos", tvosEnv]] as const) {
    assert.doesNotThrow(() => xcodebuildArguments(platform, "4.0.0", "301797.426494.9999", env));
    for (const build of ["301797.426494.10000", "301797.426494.868000"]) {
      assert.throws(() => xcodebuildArguments(platform, "4.0.0", build, env), /18 characters/);
    }
  }
  assert.throws(() => xcodebuildArguments("ios", "1.0", "1", iosEnv), /marketing version/);
  assert.throws(() => xcodebuildArguments("ios", "1.0.0", "2611291.905", iosEnv), /build number/);
  assert.throws(() => xcodebuildArguments("watchos", "1.0.0", "1", iosEnv), /unknown platform/);
});

test("the same production schemes export Starfield only for internal testing", () => {
  const settings = { method: "app-store-connect", destination: "export", manageAppVersionAndBuildNumber: false };
  for (const [platform, env] of [["ios", iosEnv], ["tvos", tvosEnv]] as const) {
    const nightly = { ...env, PUTIO_BETA_MODE: "nightly" };
    const args = xcodebuildArguments(platform, "4.0.0", "300001.1", nightly);
    assert.equal(args[1], platform === "ios" ? "Putio" : "PutioTV");
    assert.ok(args.includes("PUTIO_ARTWORK=Starfield"));
    assert.ok(args.includes(`${lanes[platform].bundleSetting}=io.put.putio`));
    assert.match(exportOptions(platform, nightly), /testFlightInternalTestingOnly<\/key>\s*<true\/>/);
    assert.match(exportOptions(platform, env), /testFlightInternalTestingOnly<\/key>\s*<false\/>/);
    for (const value of [undefined, false, "true"]) {
      assert.throws(() => validateExport({ ...settings, testFlightInternalTestingOnly: value }, nightly));
    }
    assert.throws(() => validateExport({ ...settings, testFlightInternalTestingOnly: true }, env));
    assert.throws(() => exportOptions(platform, { ...env, PUTIO_BETA_MODE: "unknown" }));
  }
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
    PUTIO_OAUTH_CLIENT_ID: "3001",
    PUTIO_INTERCOM_API_KEY: iosEnv.PUTIO_INTERCOM_API_KEY,
    PUTIO_INTERCOM_APP_ID: iosEnv.PUTIO_INTERCOM_APP_ID,
    PUTIO_INTERCOM_ENABLED: "YES",
    PUTIO_CHROMECAST_RECEIVER_APP_ID: iosEnv.PUTIO_CHROMECAST_RECEIVER_APP_ID,
    PUTIO_APP_STORE_ID: appId,
    NSBonjourServices: ["_googlecast._tcp", "_0A1B2C3D._googlecast._tcp"],
  },
  files: [...bundled, "Frameworks/Sentry.framework/Sentry", "Frameworks/Sentry.framework/PrivacyInfo.xcprivacy"],
  linked: ["Sentry.framework/Sentry"],
  catalogIcons: ["AppIcon"],
  fonts: fontDigests,
  privacy: { ...privacy, "Frameworks/Sentry.framework/PrivacyInfo.xcprivacy": { NSPrivacyTracking: false } },
};
const television: AppSnapshot = {
  info: {
    ...metadata,
    ...telemetry,
    CFBundleIdentifier: "io.put.putio",
    DTPlatformName: "appletvos",
    CFBundleIcons: { CFBundlePrimaryIcon: "App Icon" },
    TVTopShelfImage: { TVTopShelfPrimaryImageWide: "Top Shelf Image Wide" },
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
    ["an icon the catalog lacks", { ...phone, catalogIcons: ["Other"] }, /Assets\.car holds no icon named "AppIcon"/],
    ["the nightly icon", withInfo(phone, { CFBundleIcons: { CFBundlePrimaryIcon: { CFBundleIconName: "AppIconNightly" } } }), /the primary icon is "AppIconNightly"; expected AppIcon$/m],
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
    check(televisionApp, withInfo(television, { CFBundleIcons: { CFBundlePrimaryIcon: "App Icon Nightly" } }), "tvos").join(),
    /the primary icon is "App Icon Nightly"; expected App Icon$/,
  );
  assert.match(check(televisionApp, withInfo(television, { PUTIO_OAUTH_CLIENT_ID: "3001" }), "tvos").join(), /PUTIO_OAUTH_CLIENT_ID/);
  assert.deepEqual(check(phoneApp, { ...phone, info: [] }, "ios"), ["Info.plist is not a dictionary"]);
});

test("a signed archive must carry an App Store signature for its own bundle ID", () => {
  const entitlements = {
    "application-identifier": "TEAM123456.io.put.putio",
    "get-task-allow": false,
    "aps-environment": "production",
    "com.apple.developer.associated-domains": ["applinks:put.io", "applinks:*.put.io"],
  };
  const signed: AppSnapshot = {
    ...phone,
    files: [...phone.files, "embedded.mobileprovision", "_CodeSignature/CodeResources"],
    entitlements,
  };
  assert.deepEqual(check(phoneApp, signed, "ios", true), []);
  const signedTelevision: AppSnapshot = {
    ...television,
    files: [...television.files, "embedded.mobileprovision", "_CodeSignature/CodeResources"],
    entitlements: { "application-identifier": "TEAM123456.io.put.putio", "get-task-allow": false },
  };
  assert.deepEqual(check(televisionApp, signedTelevision, "tvos", true), []);
  const sandboxPush = { ...signed, entitlements: { ...entitlements, "aps-environment": "development" } };
  assert.deepEqual(check(phoneApp, sandboxPush, "ios", true), [`the signature's aps-environment entitlement is not "production"`]);
  const rootDomainOnly = {
    ...signed,
    entitlements: { ...entitlements, "com.apple.developer.associated-domains": ["applinks:put.io"] },
  };
  assert.deepEqual(check(phoneApp, rootDomainOnly, "ios", true), [
    `the signature's com.apple.developer.associated-domains entitlement is not ["applinks:put.io","applinks:*.put.io"]`,
  ]);
  assert.match(check(phoneApp, phone, "ios", true).join("\n"), /embedded\.mobileprovision is missing\nthe app is not signed/);
  const debuggable = {
    ...signed,
    entitlements: { ...entitlements, "application-identifier": "TEAM123456.io.put.dev.ios", "get-task-allow": true },
  };
  assert.deepEqual(check(phoneApp, debuggable, "ios", true), [
    "the signature's application-identifier is not for io.put.putio",
    "the signature allows debugging",
  ]);
});
