import { copyFile, mkdir, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export type Notice = {
  name: string;
  license: string;
  copyright: string;
  source?: string;
  licenseText: string;
  licenseFiles: string[];
};

export type LicenseConfig = {
  app: Notice;
  packages: Record<string, Notice>;
  assets: Record<string, Notice>;
  testOnly: string[];
};

export type BundledNotice = Omit<Notice, "licenseFiles"> & { texts: string[] };

export type LicensedPackage = BundledNotice & { version?: string };

export type LicenseManifest = {
  app: BundledNotice;
  packages: LicensedPackage[];
};

type ResolvedFile = {
  pins: { identity: string; state: { version?: string; revision?: string; branch?: string } }[];
};

export const versionPlaceholder = "{version}";
const versionPattern = /\d+\.\d+\.\d+/g;
const commitPattern = /^[0-9a-f]{40}$/i;

export const configPath = "Config/OpenSourceLicenses.json";
export const outputPath = "Apps/iOS/Generated/OpenSourceLicenses.json";
export const licensesDirectory = "Config/Licenses";
const bundledLicensesDirectory = "Licenses";
export const bundledTextsPath = `Apps/iOS/Generated/${bundledLicensesDirectory}`;
export const appIdentity = "app";
const resolvedFiles = ["Packages/PutioCore/Package.resolved", "Tuist/Package.resolved"];
const appPackage = "PutioCore";

const httpsURL = (value: unknown, field: string): string => {
  if (typeof value !== "string" || !URL.canParse(value) || new URL(value).protocol !== "https:") {
    throw new Error(`${field} must be an https URL`);
  }
  return value;
};

const text = (value: unknown, field: string): string => {
  if (typeof value !== "string" || value.trim() === "") throw new Error(`${field} must be text`);
  return value;
};

const fileNames = (value: unknown, field: string): string[] => {
  if (
    !Array.isArray(value) ||
    value.length === 0 ||
    !value.every(
      (item) => typeof item === "string" && /^[\w.-]+$/.test(item) && !item.startsWith("."),
    )
  ) {
    throw new Error(`${field} must list the notice's file names under ${licensesDirectory}`);
  }
  return value;
};

export const parseNotice = (value: unknown, field: string): Notice => {
  if (typeof value !== "object" || value === null) throw new Error(`${field} must be an object`);
  const entry = value as Record<string, unknown>;
  const notice: Notice = {
    name: text(entry.name, `${field}.name`),
    license: text(entry.license, `${field}.license`),
    copyright: text(entry.copyright, `${field}.copyright`),
    licenseText: httpsURL(entry.licenseText, `${field}.licenseText`),
    licenseFiles: fileNames(entry.licenseFiles, `${field}.licenseFiles`),
  };
  if (entry.source !== undefined) notice.source = httpsURL(entry.source, `${field}.source`);
  return notice;
};

export const parseConfig = (value: unknown): LicenseConfig => {
  if (typeof value !== "object" || value === null)
    throw new Error(`${configPath} must be an object`);
  const config = value as Record<string, unknown>;
  const packages = config.packages;
  if (typeof packages !== "object" || packages === null)
    throw new Error("packages must be an object");
  const assets = config.assets;
  if (typeof assets !== "object" || assets === null) throw new Error("assets must be an object");
  const testOnly = config.testOnly;
  if (!Array.isArray(testOnly) || !testOnly.every((item) => typeof item === "string")) {
    throw new Error("testOnly must list package identities");
  }
  return {
    app: parseNotice(config.app, "app"),
    packages: Object.fromEntries(
      Object.entries(packages).map(([identity, notice]) => [
        identity,
        parseNotice(notice, identity),
      ]),
    ),
    assets: Object.fromEntries(
      Object.entries(assets).map(([identity, notice]) => [identity, parseNotice(notice, identity)]),
    ),
    testOnly,
  };
};

const versionedLinks = (
  identity: string,
  notice: Notice,
  version: string,
  problems: string[],
): Notice => {
  const link = (url: string, field: string): string => {
    const template = commitPattern.test(version) ? url.replaceAll("/v{version}", "/{version}") : url;
    const stamped = template.replaceAll(versionPlaceholder, version);
    const named = stamped.match(versionPattern) ?? [];
    if (new URL(url).hostname === "github.com" && !url.includes(versionPlaceholder)) {
      problems.push(`${identity}.${field} must name ${versionPlaceholder}`);
    }
    for (const other of named.filter((found) => found !== version)) {
      problems.push(`${identity}.${field} names ${other}, but ${version} is resolved`);
    }
    return stamped;
  };
  const stamped: Notice = { ...notice, licenseText: link(notice.licenseText, "licenseText") };
  if (notice.source !== undefined) stamped.source = link(notice.source, "source");
  return stamped;
};

const withTexts = (identity: string, notice: Notice): BundledNotice => {
  const { licenseFiles, ...rest } = notice;
  return {
    ...rest,
    texts: licenseFiles.map((file) => `${bundledLicensesDirectory}/${identity}/${file}`),
  };
};

export const noticeIdentities = (config: LicenseConfig): Map<string, Notice> =>
  new Map([
    [appIdentity, config.app],
    ...Object.entries(config.packages),
    ...Object.entries(config.assets),
  ]);

export const licenseTextProblems = (
  config: LicenseConfig,
  vendored: Map<string, string[]>,
): string[] => {
  const problems: string[] = [];
  const notices = noticeIdentities(config);
  for (const [identity, notice] of notices) {
    const files = vendored.get(identity) ?? [];
    for (const file of notice.licenseFiles.filter((file) => !files.includes(file))) {
      problems.push(`${identity} has no ${licensesDirectory}/${identity}/${file}`);
    }
    for (const file of files.filter((file) => !notice.licenseFiles.includes(file))) {
      problems.push(
        `${licensesDirectory}/${identity}/${file} is not listed in ${identity}.licenseFiles`,
      );
    }
  }
  for (const identity of [...vendored.keys()].filter((identity) => !notices.has(identity))) {
    problems.push(`${licensesDirectory}/${identity} belongs to no notice`);
  }
  return problems;
};

const visible = (name: string): boolean => !name.startsWith(".");

export const vendoredLicenses = async (root: string): Promise<Map<string, string[]>> => {
  const vendored = new Map<string, string[]>();
  const empty: string[] = [];
  const directory = join(root, licensesDirectory);
  for (const entry of await readdir(directory, { withFileTypes: true })) {
    if (!visible(entry.name)) continue;
    if (!entry.isDirectory()) {
      vendored.set(entry.name, []);
      continue;
    }
    const files = (await readdir(join(directory, entry.name), { withFileTypes: true })).filter(
      (file) => visible(file.name),
    );
    for (const file of files.filter((file) => file.isFile())) {
      const contents = await readFile(join(directory, entry.name, file.name), "utf8");
      if (contents.trim() === "") empty.push(`${licensesDirectory}/${entry.name}/${file.name}`);
    }
    vendored.set(
      entry.name,
      files.map((file) => (file.isFile() ? file.name : `${file.name}/`)),
    );
  }
  if (empty.length > 0) throw new Error(empty.map((file) => `${file} is empty`).join("\n"));
  return vendored;
};

export const resolvedPins = (files: string[]): Map<string, string> => {
  const versions = new Map<string, string>();
  for (const file of files) {
    const resolved = JSON.parse(file) as ResolvedFile;
    for (const { identity, state } of resolved.pins) {
      const ref = state.version ?? state.revision;
      if (state.branch !== undefined || typeof ref !== "string" || !ref.trim() ||
          (state.version === undefined && !commitPattern.test(ref))) {
        throw new Error(`${identity} is not pinned to a version or exact revision`);
      }
      const pinned = versions.get(identity);
      if (pinned !== undefined && pinned !== ref) {
        throw new Error(`${identity} resolves to both ${pinned} and ${ref}`);
      }
      versions.set(identity, ref);
    }
  }
  return versions;
};

export const binaryTargetVersion = (manifest: string, identity: string): string => {
  const url = /\burl:\s*"([^"]+)"/.exec(manifest)?.[1];
  const version = url === undefined ? undefined : /(\d+\.\d+\.\d+)/.exec(url)?.[1];
  if (version === undefined) throw new Error(`${identity} names no versioned binary target URL`);
  return version;
};

export const buildManifest = (
  config: LicenseConfig,
  resolved: Map<string, string>,
  vendored: Map<string, string[]>,
): LicenseManifest => {
  const problems: string[] = licenseTextProblems(config, vendored);
  for (const identity of config.testOnly) {
    if (!resolved.has(identity))
      problems.push(`${identity} is listed as test-only but is not resolved`);
    if (identity in config.packages) problems.push(`${identity} is both bundled and test-only`);
  }
  for (const identity of Object.keys(config.packages)) {
    if (!resolved.has(identity)) problems.push(`${identity} has a notice but is not resolved`);
  }
  const bundled = [...resolved.keys()].filter((identity) => !config.testOnly.includes(identity));
  for (const identity of bundled) {
    if (!(identity in config.packages)) problems.push(`${identity} is bundled but has no notice`);
  }
  for (const identity of Object.keys(config.assets)) {
    if (resolved.has(identity) || identity in config.packages) {
      problems.push(`${identity} is both an asset and a package`);
    }
  }
  const packages: LicensedPackage[] = bundled
    .filter((identity) => identity in config.packages)
    .map((identity) => {
      const version = resolved.get(identity) as string;
      return {
        ...withTexts(
          identity,
          versionedLinks(identity, config.packages[identity], version, problems),
        ),
        version,
      };
    });
  if (problems.length > 0) {
    throw new Error(
      `${configPath} does not match the resolved packages and ${licensesDirectory}\n${problems.join("\n")}`,
    );
  }
  const assets = Object.entries(config.assets).map(([identity, notice]) =>
    withTexts(identity, notice),
  );
  const notices = [...packages, ...assets].sort((a, b) =>
    a.name.localeCompare(b.name, "en", { sensitivity: "base" }),
  );
  return { app: withTexts(appIdentity, config.app), packages: notices };
};

export const resolveRepository = async (root: string): Promise<Map<string, string>> => {
  const resolved = resolvedPins(
    await Promise.all(resolvedFiles.map((file) => readFile(join(root, file), "utf8"))),
  );
  const local = await readdir(join(root, "Packages"), { withFileTypes: true });
  for (const entry of local) {
    if (!entry.isDirectory() || entry.name === appPackage) continue;
    const manifest = await readFile(join(root, "Packages", entry.name, "Package.swift"), "utf8");
    resolved.set(entry.name, binaryTargetVersion(manifest, entry.name));
  }
  return resolved;
};

export const bundleTexts = async (root: string, manifest: LicenseManifest): Promise<void> => {
  const bundled = join(root, bundledTextsPath);
  await rm(bundled, { recursive: true, force: true });
  for (const text of [manifest.app, ...manifest.packages].flatMap((notice) => notice.texts)) {
    const file = relative(bundledLicensesDirectory, text);
    await mkdir(dirname(join(bundled, file)), { recursive: true });
    await copyFile(join(root, licensesDirectory, file), join(bundled, file));
  }
};

export const generate = async (root: string): Promise<LicenseManifest> => {
  const config = parseConfig(JSON.parse(await readFile(join(root, configPath), "utf8")));
  const manifest = buildManifest(
    config,
    await resolveRepository(root),
    await vendoredLicenses(root),
  );
  await mkdir(dirname(join(root, outputPath)), { recursive: true });
  await writeFile(join(root, outputPath), `${JSON.stringify(manifest, null, 2)}\n`);
  await bundleTexts(root, manifest);
  return manifest;
};

if (process.argv[1] !== undefined && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const manifest = await generate(resolve(dirname(fileURLToPath(import.meta.url)), ".."));
    console.log(`${manifest.packages.length} notices written to ${outputPath}`);
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
