import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { basename, join } from "node:path";
import { fileURLToPath } from "node:url";

import { iconProblems, metadataProblems, readCatalogIcons } from "./release-metadata.ts";

export type Platform = "ios" | "tvos";
type Environment = Readonly<Record<string, string | undefined>>;
type Dictionary = Readonly<Record<string, unknown>>;

type ReleaseValue = Readonly<{
  env: string;
  setting?: string;
  shape: (value: string) => boolean;
}>;

type App = Readonly<{
  path: string;
  bundleId: string;
  profileType: string;
  profileSetting: string;
  sdk: string;
  fonts: string;
  icon: "catalog" | "brand-assets";
  iconSet: string;
  iconName: string;
  plist: (values: ReadonlyMap<string, string>) => Dictionary;
  services: (values: ReadonlyMap<string, string>) => readonly string[];
}>;

type Lane = Readonly<{
  scheme: string;
  destination: string;
  bundleSetting: string;
  oauthClientId: string;
  values: readonly ReleaseValue[];
  apps: readonly App[];
}>;

const matches = (pattern: RegExp) => (value: string) => pattern.test(value);

const isHttpsUrl = (value: string): boolean => {
  if (!/^\S+$/.test(value)) return false;
  try {
    const url = new URL(value);
    return url.protocol === "https:" && url.username !== "" && url.pathname.length > 1;
  } catch {
    return false;
  }
};

const sentryDsn: ReleaseValue = { env: "PUTIO_SENTRY_DSN", setting: "PUTIO_SENTRY_DSN", shape: isHttpsUrl };
const developmentTeam: ReleaseValue = {
  env: "PUTIO_DEVELOPMENT_TEAM",
  setting: "DEVELOPMENT_TEAM",
  shape: matches(/^[A-Z0-9]{10}$/),
};
const appStoreConnectAppId = (setting?: string): ReleaseValue => ({
  env: "PUTIO_APP_STORE_CONNECT_APP_ID",
  ...(setting ? { setting } : {}),
  shape: matches(/^[0-9]+$/),
});
const token = (name: string): ReleaseValue => ({ env: name, setting: name, shape: matches(/^[\w.-]+$/) });

const required = (values: ReadonlyMap<string, string>, name: string): string => {
  const value = values.get(name);
  if (value === undefined) throw new Error(`${name} is not a release value of this lane`);
  return value;
};

const telemetry = (values: ReadonlyMap<string, string>, oauthClientId: string): Dictionary => ({
  PUTIO_OAUTH_CLIENT_ID: oauthClientId,
  PUTIO_SENTRY_DSN: required(values, "PUTIO_SENTRY_DSN"),
  PUTIO_SENTRY_ENABLED: "YES",
  PUTIO_SENTRY_ENVIRONMENT: "production",
});

const bundleId = "io.put.putio";

export const lanes: Readonly<Record<Platform, Lane>> = {
  ios: {
    scheme: "Putio",
    destination: "generic/platform=iOS",
    bundleSetting: "PUTIO_IOS_BUNDLE_ID",
    oauthClientId: "3001",
    values: [
      developmentTeam,
      sentryDsn,
      token("PUTIO_INTERCOM_API_KEY"),
      token("PUTIO_INTERCOM_APP_ID"),
      token("PUTIO_CHROMECAST_RECEIVER_APP_ID"),
      appStoreConnectAppId("PUTIO_APP_STORE_ID"),
    ],
    apps: [
      {
        path: "Putio.app",
        bundleId,
        profileType: "IOS_APP_STORE",
        profileSetting: "PUTIO_IOS_PROVISIONING_PROFILE",
        sdk: "iphoneos",
        fonts: "ios",
        icon: "catalog",
        iconSet: "AppIconNightly",
        iconName: "AppIconNightly",
        plist: (values) => ({
          ...telemetry(values, "3001"),
          PUTIO_INTERCOM_API_KEY: required(values, "PUTIO_INTERCOM_API_KEY"),
          PUTIO_INTERCOM_APP_ID: required(values, "PUTIO_INTERCOM_APP_ID"),
          PUTIO_INTERCOM_ENABLED: "YES",
          PUTIO_CHROMECAST_RECEIVER_APP_ID: required(values, "PUTIO_CHROMECAST_RECEIVER_APP_ID"),
          PUTIO_APP_STORE_ID: required(values, "PUTIO_APP_STORE_CONNECT_APP_ID"),
        }),
        services: (values) => [`_${required(values, "PUTIO_CHROMECAST_RECEIVER_APP_ID")}._googlecast._tcp`],
      },
    ],
  },
  tvos: {
    scheme: "PutioTV",
    destination: "generic/platform=tvOS",
    bundleSetting: "PUTIO_TVOS_BUNDLE_ID",
    oauthClientId: "2951",
    values: [developmentTeam, sentryDsn, appStoreConnectAppId()],
    apps: [
      {
        path: "PutioTV.app",
        bundleId,
        profileType: "TVOS_APP_STORE",
        profileSetting: "PUTIO_TVOS_PROVISIONING_PROFILE",
        sdk: "appletvos",
        fonts: "tvos",
        icon: "brand-assets",
        iconSet: "App Icon & Top Shelf Image Nightly",
        iconName: "App Icon Nightly",
        plist: (values) => telemetry(values, "2951"),
        services: () => [],
      },
    ],
  },
};

export const laneFor = (platform: string): Lane => {
  if (platform !== "ios" && platform !== "tvos") throw new Error(`unknown platform ${JSON.stringify(platform)}; expected ios or tvos`);
  return lanes[platform];
};

export const buildNumber = (now: Date): string => {
  const two = (value: number) => String(value).padStart(2, "0");
  const day = `${two(now.getUTCFullYear() % 100)}${two(now.getUTCMonth() + 1)}${two(now.getUTCDate())}`;
  return `${day}.${now.getUTCHours() * 100 + now.getUTCMinutes()}`;
};

export const versionProblems = (version: string, build: string): string[] => {
  const problems: string[] = [];
  if (!/^[0-9]+\.[0-9]+\.[0-9]+$/.test(version)) problems.push("the marketing version must look like 1.0.0");
  if (!/^[0-9]{1,6}(\.[0-9]{1,6}){0,2}$/.test(build)) {
    problems.push("the build number must be up to three dotted parts of at most 6 digits, or Google Cast aborts at launch");
  }
  return problems;
};

type Release = Readonly<{ values: ReadonlyMap<string, string>; problems: readonly string[] }>;

export const releaseValues = (lane: Lane, env: Environment): Release => {
  const values = new Map<string, string>();
  const problems: string[] = [];
  for (const { env: name, shape } of lane.values) {
    const value = env[name] ?? "";
    if (value === "") problems.push(`${name} is missing or empty`);
    else if (!shape(value)) problems.push(`${name} does not have the expected shape`);
    else values.set(name, value);
  }
  return { values, problems };
};

const unsigned = (env: Environment): boolean => env.PUTIO_BETA_UNSIGNED === "1";

const profileUuid = (app: App, env: Environment): string => {
  const uuid = env[app.profileSetting] ?? "";
  if (!/^[0-9A-Fa-f-]{36}$/.test(uuid)) {
    throw new Error(`${app.profileSetting} is not a profile UUID; run scripts/install-signing.sh first`);
  }
  return uuid;
};

const settled = (problems: readonly string[], context: string): void => {
  if (problems.length > 0) throw new Error(`${context}\n${problems.join("\n")}`);
};

export const xcodebuildArguments = (platform: string, version: string, build: string, env: Environment): string[] => {
  const lane = laneFor(platform);
  const release = releaseValues(lane, env);
  settled([...versionProblems(version, build), ...release.problems], `the ${platform} beta lane cannot build`);
  const settings = [
    `MARKETING_VERSION=${version}`,
    `CURRENT_PROJECT_VERSION=${build}`,
    `${lane.bundleSetting}=${lane.apps[0]?.bundleId}`,
    `PUTIO_OAUTH_CLIENT_ID=${lane.oauthClientId}`,
    ...lane.apps.map((app) => `PUTIO_PRIMARY_APP_ICON=${app.iconSet}`),
    ...lane.values.flatMap(({ env: name, setting }) => (setting ? [`${setting}=${required(release.values, name)}`] : [])),
    ...(unsigned(env)
      ? ["CODE_SIGNING_ALLOWED=NO"]
      : [
          "CODE_SIGN_STYLE=Manual",
          "CODE_SIGN_IDENTITY=Apple Distribution",
          ...lane.apps.map((app) => `${app.profileSetting}=${profileUuid(app, env)}`),
        ]),
  ];
  return ["-scheme", lane.scheme, "-destination", lane.destination, ...settings];
};

export const exportOptions = (platform: string, env: Environment): string => {
  const lane = laneFor(platform);
  const release = releaseValues(lane, env);
  settled(release.problems, `the ${platform} beta lane cannot export`);
  const profiles = lane.apps
    .map((app) => `    <key>${app.bundleId}</key>\n    <string>${profileUuid(app, env)}</string>`)
    .join("\n");
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>app-store-connect</string>
  <key>destination</key>
  <string>export</string>
  <key>signingStyle</key>
  <string>manual</string>
  <key>manageAppVersionAndBuildNumber</key>
  <false/>
  <key>teamID</key>
  <string>${required(release.values, "PUTIO_DEVELOPMENT_TEAM")}</string>
  <key>provisioningProfiles</key>
  <dict>
${profiles}
  </dict>
</dict>
</plist>
`;
};

type RefDispatch = Readonly<{
  ref: string;
  sha: string;
  expectedSha: string;
  branch: unknown;
  runs: unknown;
}>;

type Dispatch = RefDispatch &
  Readonly<{
    version: string;
    timeoutMinutes: string;
    groups: string;
  }>;

const isDictionary = (value: unknown): value is Dictionary =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export const refProblems = (dispatch: RefDispatch): string[] => {
  const problems: string[] = [];
  const { sha } = dispatch;
  if (dispatch.ref !== "refs/heads/next") problems.push(`next delivery runs only from refs/heads/next, not ${dispatch.ref}`);
  if (!/^[0-9a-f]{40}$/.test(sha)) problems.push("GitHub supplied an invalid workflow SHA");
  if (!/^[0-9a-f]{40}$/.test(dispatch.expectedSha)) problems.push("expected_sha must be an exact 40-character commit SHA");
  else if (dispatch.expectedSha !== sha) problems.push(`next moved: expected ${dispatch.expectedSha}, the workflow resolved ${sha}`);

  const branch = isDictionary(dispatch.branch) ? dispatch.branch : {};
  const head = isDictionary(branch.commit) ? branch.commit.sha : undefined;
  if (branch.protected !== true) problems.push("next is not a protected branch");
  if (head !== sha) problems.push("the workflow SHA is not the current head of next");

  const runs = isDictionary(dispatch.runs) && Array.isArray(dispatch.runs.workflow_runs) ? dispatch.runs.workflow_runs : [];
  const verified = runs.some(
    (run) => isDictionary(run) && run.head_sha === sha && run.event === "push" && run.conclusion === "success",
  );
  if (!verified) problems.push(`Next CI has no successful push run on ${sha}; wait for it to pass`);
  return problems;
};

export const dispatchProblems = (dispatch: Dispatch): string[] => {
  const problems = refProblems(dispatch);
  problems.push(...versionProblems(dispatch.version, "1"));
  if (!/^[0-9]+$/.test(dispatch.timeoutMinutes) || Number(dispatch.timeoutMinutes) < 1 || Number(dispatch.timeoutMinutes) > 120) {
    problems.push("processing_timeout_minutes must be a whole number from 1 to 120");
  }
  if (/[\r\n]/.test(dispatch.groups)) problems.push("groups must be a single-line comma-separated value");
  return problems;
};

type FontManifest = Readonly<{ directory: string; files: Readonly<Record<string, { sha256: string; platforms: readonly string[] }>> }>;

const repositoryRoot = fileURLToPath(new URL("..", import.meta.url));

const loadFontManifest = (): FontManifest =>
  JSON.parse(readFileSync(join(repositoryRoot, "Config/BrandFonts.json"), "utf8")) as FontManifest;

const sha256 = (path: string): string | undefined =>
  existsSync(path) ? createHash("sha256").update(readFileSync(path)).digest("hex") : undefined;

export const fontProblems = (manifest: FontManifest, digest: (name: string) => string | undefined, platform?: string): string[] =>
  Object.entries(manifest.files)
    .filter(([, font]) => platform === undefined || font.platforms.includes(platform))
    .flatMap(([name, font]) => {
      const actual = digest(name);
      if (actual === undefined) return [`brand font ${name} is missing`];
      return actual === font.sha256 ? [] : [`brand font ${name} does not match its pinned checksum`];
    });

export type AppSnapshot = Readonly<{
  info: unknown;
  files: readonly string[];
  linked: readonly string[];
  catalogIcons?: readonly string[] | undefined;
  fonts: Readonly<Record<string, string | undefined>>;
  privacy: Readonly<Record<string, unknown>>;
  entitlements?: unknown;
}>;

type Expected = Readonly<{ version: string; build: string; values: ReadonlyMap<string, string>; signed: boolean }>;

const debugArtifacts: readonly [RegExp, string][] = [
  [/(^|\/)HarnessMedia\//, "bundles harness media"],
  [/\.xctest\//, "bundles a test bundle"],
  [/(^|\/)Frameworks\/(XCTest|XCUIAutomation|XCTestCore|XCUnit|Testing)\.framework\//, "embeds a test framework"],
  [/(^|\/)Frameworks\/libXCTest[^/]*\.dylib$/, "embeds a test library"],
  [/\.debug\.dylib$/, "carries a debug dylib"],
  [/__preview\.dylib$/, "carries a preview dylib"],
];

const brandAssetProblems = (info: Dictionary): string[] => {
  const icon = isDictionary(info.CFBundleIcons) ? info.CFBundleIcons.CFBundlePrimaryIcon : undefined;
  const topShelf = info.TVTopShelfImage;
  return [
    ...(typeof icon === "string" && icon !== "" ? [] : ["CFBundleIcons.CFBundlePrimaryIcon names no app icon"]),
    ...(isDictionary(topShelf) && Object.keys(topShelf).length > 0 ? [] : ["TVTopShelfImage names no Top Shelf image"]),
  ];
};

export const appProblems = (app: App, snapshot: AppSnapshot, expected: Expected, manifest: FontManifest): string[] => {
  if (!isDictionary(snapshot.info)) return ["Info.plist is not a dictionary"];
  const info = snapshot.info;
  const files = new Set(snapshot.files);
  const problems: string[] = [];

  if (info.CFBundleIdentifier !== app.bundleId) {
    problems.push(`CFBundleIdentifier is ${JSON.stringify(info.CFBundleIdentifier)}; expected ${app.bundleId}`);
  }
  problems.push(...metadataProblems(info, expected));
  if (info.DTPlatformName !== app.sdk) {
    problems.push(`DTPlatformName is ${JSON.stringify(info.DTPlatformName)}; expected ${app.sdk}`);
  }

  problems.push(...(app.icon === "catalog" ? iconProblems(info, snapshot.catalogIcons) : brandAssetProblems(info)));
  const primary = isDictionary(info.CFBundleIcons) ? info.CFBundleIcons.CFBundlePrimaryIcon : undefined;
  const iconName = isDictionary(primary) ? primary.CFBundleIconName : primary;
  if (iconName !== app.iconName) {
    problems.push(`the primary icon is ${JSON.stringify(iconName)}; expected ${app.iconName}`);
  }

  for (const [key, want] of Object.entries(app.plist(expected.values))) {
    if (info[key] !== want) problems.push(`${key} does not carry its release value`);
  }
  const services = Array.isArray(info.NSBonjourServices) ? info.NSBonjourServices : [];
  if (!app.services(expected.values).every((service) => services.includes(service))) {
    problems.push("NSBonjourServices does not list the release Chromecast receiver");
  }

  const fonts = Object.entries(manifest.files)
    .filter(([, font]) => font.platforms.includes(app.fonts))
    .map(([name]) => name)
    .sort();
  const declared = Array.isArray(info.UIAppFonts) ? [...info.UIAppFonts].sort() : [];
  if (JSON.stringify(declared) !== JSON.stringify(fonts)) problems.push("UIAppFonts does not list every brand font");
  problems.push(...fontProblems(manifest, (name) => snapshot.fonts[name], app.fonts));

  if (!files.has("PrivacyInfo.xcprivacy")) problems.push("PrivacyInfo.xcprivacy is missing");
  for (const [path, manifestValue] of Object.entries(snapshot.privacy)) {
    if (!isDictionary(manifestValue)) problems.push(`${path} is not a readable privacy manifest`);
  }

  for (const library of snapshot.linked) {
    if (!files.has(`Frameworks/${library}`)) problems.push(`links @rpath/${library} but does not embed it`);
  }

  for (const [pattern, finding] of debugArtifacts) {
    const found = snapshot.files.find((file) => pattern.test(file));
    if (found) problems.push(`${finding}: ${found}`);
  }
  const embedded = snapshot.files.find((file) => /(^|\/)[^/]+\.app\//.test(file));
  if (embedded) problems.push(`embeds an app this lane does not ship: ${embedded}`);

  if (expected.signed) {
    if (!files.has("embedded.mobileprovision")) problems.push("embedded.mobileprovision is missing");
    if (!files.has("_CodeSignature/CodeResources")) problems.push("the app is not signed");
    const entitlements = isDictionary(snapshot.entitlements) ? snapshot.entitlements : {};
    const application = entitlements["application-identifier"];
    if (typeof application !== "string" || !application.endsWith(`.${app.bundleId}`)) {
      problems.push(`the signature's application-identifier is not for ${app.bundleId}`);
    }
    if (entitlements["get-task-allow"] === true) problems.push("the signature allows debugging");
  }
  return problems;
};

const readPlist = (path: string): unknown => {
  try {
    return JSON.parse(execFileSync("plutil", ["-convert", "json", "-o", "-", path], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }));
  } catch {
    return undefined;
  }
};

const listFiles = (root: string, prefix = ""): string[] =>
  readdirSync(join(root, prefix), { withFileTypes: true }).flatMap((entry) => {
    const path = prefix ? `${prefix}/${entry.name}` : entry.name;
    return entry.isDirectory() ? listFiles(root, path) : [path];
  });

const readEntitlements = (app: string): unknown => {
  const directory = execFileSync("mktemp", ["-d"], { encoding: "utf8" }).trim();
  const path = join(directory, "entitlements.plist");
  try {
    execFileSync("codesign", ["-d", "--entitlements", path, "--xml", app], { stdio: "ignore" });
    return readPlist(path);
  } catch {
    return undefined;
  } finally {
    execFileSync("rm", ["-rf", directory]);
  }
};

const snapshotApp = (path: string, manifest: FontManifest, signed: boolean): AppSnapshot => {
  const info = readPlist(join(path, "Info.plist"));
  const executable = isDictionary(info) && typeof info.CFBundleExecutable === "string" ? info.CFBundleExecutable : basename(path, ".app");
  const files = listFiles(path);
  const linked = execFileSync("otool", ["-L", join(path, executable)], { encoding: "utf8" })
    .split("\n")
    .map((line) => /^\s+@rpath\/(\S+)/.exec(line)?.[1])
    .filter((name): name is string => name !== undefined);
  return {
    info,
    files,
    linked: [...new Set(linked)],
    catalogIcons: readCatalogIcons(path),
    fonts: Object.fromEntries(Object.keys(manifest.files).map((name) => [name, sha256(join(path, name))])),
    privacy: Object.fromEntries(
      files.filter((file) => basename(file) === "PrivacyInfo.xcprivacy").map((file) => [file, readPlist(join(path, file))]),
    ),
    ...(signed ? { entitlements: readEntitlements(path) } : {}),
  };
};

const validateArchive = (platform: string, version: string, build: string, archive: string, env: Environment): void => {
  const lane = laneFor(platform);
  const release = releaseValues(lane, env);
  settled([...versionProblems(version, build), ...release.problems], `the ${platform} beta lane cannot validate`);
  const manifest = loadFontManifest();
  const signed = !unsigned(env);
  const problems: string[] = [];
  for (const app of lane.apps) {
    const path = join(archive, "Products/Applications", app.path);
    if (!existsSync(join(path, "Info.plist"))) {
      problems.push(`${app.path}: the archive does not contain this app`);
      continue;
    }
    const snapshot = snapshotApp(path, manifest, signed);
    const found = appProblems(app, snapshot, { version, build, values: release.values, signed }, manifest);
    problems.push(...found.map((problem) => `${app.path}: ${problem}`));
    for (const file of Object.keys(snapshot.privacy)) console.log(`beta: privacy manifest ${app.path}/${file}`);
    const symbols = `${basename(app.path)}.dSYM`;
    if (!existsSync(join(archive, "dSYMs", symbols))) problems.push(`${app.path}: the archive has no ${symbols}`);
  }
  settled(problems, `the ${platform} archive failed validation`);
  console.log(`beta: ${platform} archive carries ${version} (${build}) for ${lane.apps.map((app) => app.bundleId).join(", ")}`);
};

const readJson = (path: string): unknown => JSON.parse(readFileSync(path, "utf8"));

const main = (argv: readonly string[], env: Environment): void => {
  const [command, ...rest] = argv;
  const argument = (index: number, name: string): string => {
    const value = rest[index];
    if (value === undefined) throw new Error(`beta.ts ${command}: missing <${name}>`);
    return value;
  };
  switch (command) {
    case "build-number":
      console.log(buildNumber(new Date()));
      return;
    case "check-dispatch":
      settled(
        dispatchProblems({
          ref: env.RUN_REF ?? "",
          sha: env.RUN_SHA ?? "",
          expectedSha: env.EXPECTED_SHA ?? "",
          version: env.BETA_VERSION ?? "",
          timeoutMinutes: env.PROCESSING_TIMEOUT_MINUTES ?? "",
          groups: env.BETA_GROUPS ?? "",
          branch: readJson(argument(0, "branch.json")),
          runs: readJson(argument(1, "runs.json")),
        }),
        "the beta dispatch was refused",
      );
      return;
    case "check-ref":
      settled(
        refProblems({
          ref: env.RUN_REF ?? "",
          sha: env.RUN_SHA ?? "",
          expectedSha: env.EXPECTED_SHA ?? "",
          branch: readJson(argument(0, "branch.json")),
          runs: readJson(argument(1, "runs.json")),
        }),
        "the dispatch was refused",
      );
      return;
    case "check-fonts": {
      const manifest = loadFontManifest();
      settled(
        fontProblems(manifest, (name) => sha256(join(repositoryRoot, manifest.directory, name))),
        "a beta archive needs every brand font; run mise run fonts-setup",
      );
      return;
    }
    case "profiles":
      for (const app of laneFor(argument(0, "platform")).apps) console.log(`${app.bundleId} ${app.profileType} ${app.profileSetting}`);
      return;
    case "xcodebuild-arguments":
      console.log(xcodebuildArguments(argument(0, "platform"), argument(1, "version"), argument(2, "build"), env).join("\n"));
      return;
    case "export-options":
      process.stdout.write(exportOptions(argument(0, "platform"), env));
      return;
    case "validate":
      validateArchive(argument(0, "platform"), argument(1, "version"), argument(2, "build"), argument(3, "archive"), env);
      return;
    default:
      throw new Error("usage: beta.ts <build-number|check-dispatch|check-ref|check-fonts|profiles|xcodebuild-arguments|export-options|validate>");
  }
};

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  try {
    main(process.argv.slice(2), process.env);
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
