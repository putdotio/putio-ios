import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

export type Expected = Readonly<{ version: string; build: string }>;

export const metadataProblems = (plist: unknown, expected: Expected): string[] => {
  if (typeof plist !== "object" || plist === null) return ["Info.plist is not a dictionary"];
  const info = plist as Record<string, unknown>;
  const problems: string[] = [];
  const keys = [
    ["CFBundleShortVersionString", "MARKETING_VERSION", expected.version],
    ["CFBundleVersion", "CURRENT_PROJECT_VERSION", expected.build],
  ] as const;
  for (const [key, setting, want] of keys) {
    if (info[key] !== want) {
      problems.push(`${key} is ${JSON.stringify(info[key])}; the build set ${setting}=${want}`);
    }
  }
  const encryption = info.ITSAppUsesNonExemptEncryption;
  if (encryption === undefined) problems.push("ITSAppUsesNonExemptEncryption is missing");
  else if (encryption !== false) {
    problems.push(`ITSAppUsesNonExemptEncryption is ${JSON.stringify(encryption)}; expected false`);
  }
  return problems;
};

const record = (value: unknown): Record<string, unknown> =>
  typeof value === "object" && value !== null ? (value as Record<string, unknown>) : {};

export const iconProblems = (plist: unknown, catalogIcons: readonly string[] | undefined): string[] => {
  const name = record(record(record(plist).CFBundleIcons).CFBundlePrimaryIcon).CFBundleIconName;
  const problems: string[] = [];
  if (typeof name !== "string" || name === "") problems.push("CFBundleIconName is missing");
  if (catalogIcons === undefined) problems.push("Assets.car is missing");
  else if (typeof name === "string" && name !== "" && !catalogIcons.includes(name)) {
    problems.push(`Assets.car holds no icon named ${JSON.stringify(name)}`);
  }
  return problems;
};

export type CatalogAsset = Readonly<{ type: string; name: string; digest?: string; width?: number }>;

export const tvIconProblems = (plist: unknown, catalog: readonly CatalogAsset[] | undefined): string[] => {
  const info = record(plist);
  const shelf = record(info.TVTopShelfImage);
  const wanted = [
    ["CFBundlePrimaryIcon", "ImageStack", record(info.CFBundleIcons).CFBundlePrimaryIcon],
    ["TVTopShelfPrimaryImage", "Image", shelf.TVTopShelfPrimaryImage],
    ["TVTopShelfPrimaryImageWide", "Image", shelf.TVTopShelfPrimaryImageWide],
  ] as const;
  const problems: string[] = [];
  for (const [key, type, name] of wanted) {
    if (typeof name !== "string" || name === "") problems.push(`${key} is missing`);
    else if (catalog !== undefined && !catalog.some((asset) => asset.type === type && asset.name === name)) {
      problems.push(`Assets.car holds no ${type} named ${JSON.stringify(name)}`);
    }
  }
  if (catalog === undefined) problems.push("Assets.car is missing");
  return problems;
};

const readInfoPlist = (app: string): unknown =>
  JSON.parse(execFileSync("plutil", ["-convert", "json", "-o", "-", join(app, "Info.plist")], { encoding: "utf8" }));

const readCatalog = (app: string): CatalogAsset[] | undefined => {
  const catalog = join(app, "Assets.car");
  if (!existsSync(catalog)) return undefined;
  const entries: unknown = JSON.parse(execFileSync("assetutil", ["--info", catalog], { encoding: "utf8" }));
  if (!Array.isArray(entries)) return [];
  return entries.flatMap((entry) => {
    const { AssetType, Name, PixelWidth, SHA1Digest } = record(entry);
    if (typeof AssetType !== "string" || typeof Name !== "string") return [];
    const width = typeof PixelWidth === "number" ? PixelWidth : undefined;
    const digest = typeof SHA1Digest === "string" ? SHA1Digest : undefined;
    return [{ type: AssetType, name: Name, width, digest }];
  });
};

export const readCatalogIcons = (app: string): string[] | undefined =>
  readCatalog(app)
    ?.filter((asset) => asset.type === "Icon Image")
    .map((asset) => asset.name);

export type Artwork = "Charcoal" | "Blueprint" | "Starfield";

export const artworkProblems = (built: CatalogAsset[], expected: CatalogAsset[], tv: boolean, artwork: Artwork): string[] => {
  const images = (assets: CatalogAsset[]) => assets.filter(({ name, type }) => tv
    ? type === "Image" && /^(App Icon( - App Store)?\/(Back|Scenery|Front)\/Content|Top Shelf Image( Wide)?)$/.test(name)
    : type === "Icon Image" && name === "AppIcon");
  const actual = images(built);
  const reference = images(expected);
  const key = (asset: CatalogAsset) => `${asset.name} ${asset.width}px`;
  const problems = new Set<string>();
  const count = tv ? (artwork === "Starfield" ? 13 : 10) : 1;
  if (new Set(reference.map(key)).size !== count) problems.add("incomplete reference artwork");
  for (const [from, to] of [[reference, actual], [actual, reference]]) {
    for (const image of from) {
      if (!image.digest || !to.some((other) => key(other) === key(image) && other.digest === image.digest)) {
        problems.add(`unexpected or missing compiled artwork: ${key(image)}`);
      }
    }
  }
  return [...problems];
};

export const validateArtwork = (app: string, plist: unknown, artwork: Artwork): string[] => {
  const platform = String(record(plist).DTPlatformName);
  if (!/^(iphoneos|iphonesimulator|watchos|watchsimulator|appletvos|appletvsimulator)$/.test(platform)) {
    return [`unknown artwork platform: ${platform}`];
  }
  const tv = platform.startsWith("appletv");
  const watch = platform.startsWith("watch");
  const folder = tv ? "tvOS" : watch ? "watchOS" : "iOS";
  const targets = tv ? ["tv"] : watch ? ["watch"] : ["iphone", "ipad"];
  const output = mkdtempSync(join(tmpdir(), "artwork-"));
  try {
    execFileSync("swift", ["scripts/artwork.swift", output, artwork, folder]);
    execFileSync("xcrun", ["actool", "--compile", output, "--platform", platform,
      ...targets.flatMap((device) => ["--target-device", device]),
      "--minimum-deployment-target", "26.0", "--app-icon", tv ? "App Icon & Top Shelf Image" : "AppIcon",
      "--output-partial-info-plist", join(output, "Info.plist"),
      join(output, folder, `${artwork}.xcassets`)]);
    const catalog = readCatalog(app);
    const problems = tv ? tvIconProblems(plist, catalog) : iconProblems(plist, readCatalogIcons(app));
    return [...problems, ...artworkProblems(catalog ?? [], readCatalog(output) ?? [], tv, artwork)];
  } finally {
    rmSync(output, { recursive: true, force: true });
  }
};

export const LOCAL_SERVER = "putio-local-server";
export const API_URL = "https://api.put.io/v2";

export const serverProblems = (plist: unknown, files: ReadonlyMap<string, Buffer>): string[] => {
  const problems = [...files].flatMap(([path, content]) =>
    content.includes(LOCAL_SERVER) ? [`${path} holds the debug setting ${LOCAL_SERVER}`] : []);
  if (![...files.values()].some((content) => content.includes(API_URL))) problems.push(`no file holds ${API_URL}`);
  if (record(plist).NSAppTransportSecurity !== undefined) problems.push("NSAppTransportSecurity is set; plain http must stay refused");
  return problems;
};

export const validateServer = (app: string, plist: unknown): string[] =>
  serverProblems(plist, new Map(readdirSync(app, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => join(entry.parentPath, entry.name))
    .map((path) => [path, readFileSync(path)])));

const main = (): void => {
  const [version, build, ...apps] = process.argv.slice(2);
  if (!version || !build || apps.length === 0) {
    throw new Error("usage: release-metadata.ts <version> <build> <app>...");
  }
  const failures = apps.flatMap((app) => {
    const plist = readInfoPlist(app);
    const problems = metadataProblems(plist, { version, build });
    problems.push(...validateArtwork(app, plist, "Charcoal"), ...validateServer(app, plist));
    return problems.map((problem) => `${app}: ${problem}`);
  });
  if (failures.length > 0) throw new Error(`release metadata check failed\n${failures.join("\n")}`);
  for (const app of apps) console.log(`release metadata: ${app} carries ${version} (${build})`);
};

if (process.argv[1] === fileURLToPath(import.meta.url)) main();
