import { execFileSync } from "node:child_process";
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

const readInfoPlist = (app: string): unknown =>
  JSON.parse(execFileSync("plutil", ["-convert", "json", "-o", "-", join(app, "Info.plist")], { encoding: "utf8" }));

const main = (): void => {
  const [version, build, ...apps] = process.argv.slice(2);
  if (!version || !build || apps.length === 0) {
    throw new Error("usage: release-metadata.ts <version> <build> <app>...");
  }
  const failures = apps.flatMap((app) =>
    metadataProblems(readInfoPlist(app), { version, build }).map((problem) => `${app}: ${problem}`),
  );
  if (failures.length > 0) throw new Error(`release metadata check failed\n${failures.join("\n")}`);
  for (const app of apps) console.log(`release metadata: ${app} carries ${version} (${build})`);
};

if (process.argv[1] === fileURLToPath(import.meta.url)) main();
