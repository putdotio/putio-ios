import { execFileSync } from "node:child_process";
import { existsSync } from "node:fs";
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

export type CatalogAsset = Readonly<{ type: string; name: string }>;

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
    const { AssetType, Name } = record(entry);
    return typeof AssetType === "string" && typeof Name === "string" ? [{ type: AssetType, name: Name }] : [];
  });
};

export const readCatalogIcons = (app: string): string[] | undefined =>
  readCatalog(app)
    ?.filter((asset) => asset.type === "Icon Image")
    .map((asset) => asset.name);

const main = (): void => {
  const [version, build, ...rest] = process.argv.slice(2);
  const split = rest.indexOf("--no-icon");
  const iconApps = split === -1 ? rest : rest.slice(0, split);
  const apps = rest.filter((arg) => arg !== "--no-icon");
  if (!version || !build || apps.length === 0) {
    throw new Error("usage: release-metadata.ts <version> <build> <app>... [--no-icon <app>...]");
  }
  const failures = apps.flatMap((app) => {
    const plist = readInfoPlist(app);
    const problems = metadataProblems(plist, { version, build });
    if (iconApps.includes(app)) {
      const tv = String(record(plist).DTPlatformName).startsWith("appletv");
      problems.push(...(tv ? tvIconProblems(plist, readCatalog(app)) : iconProblems(plist, readCatalogIcons(app))));
    }
    return problems.map((problem) => `${app}: ${problem}`);
  });
  if (failures.length > 0) throw new Error(`release metadata check failed\n${failures.join("\n")}`);
  for (const app of apps) console.log(`release metadata: ${app} carries ${version} (${build})`);
};

if (process.argv[1] === fileURLToPath(import.meta.url)) main();
