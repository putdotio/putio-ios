#!/usr/bin/env node

import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import process from "node:process";

export type Plist = Record<string, unknown>;
export type Identity = { certificateSha256: string; bundleId: string; teamId: string };

const isPlist = (value: unknown): value is Plist => typeof value === "object" && value !== null && !Array.isArray(value);

const strings = (value: unknown): string[] => (Array.isArray(value) ? value.filter((item) => typeof item === "string") : []);

const sha256 = (base64: string) => createHash("sha256").update(Buffer.from(base64, "base64")).digest("hex");

const expiry = (profile: Plist) => Date.parse(String(profile.ExpirationDate));

export const refusal = (profile: Plist, identity: Identity, now: number): string | undefined => {
  const entitlements = isPlist(profile.Entitlements) ? profile.Entitlements : {};
  const application = entitlements["application-identifier"];
  const applications = strings(profile.ApplicationIdentifierPrefix).map((prefix) => `${prefix}.${identity.bundleId}`);
  if (typeof application !== "string" || !applications.includes(application)) return `is for ${String(application)}`;
  if (!strings(profile.TeamIdentifier).includes(identity.teamId)) return "belongs to another team";
  if ("ProvisionedDevices" in profile) return "lists devices, so it is not an App Store profile";
  if (entitlements["get-task-allow"] === true) return "allows debugging, so it is not an App Store profile";
  if (!(expiry(profile) > now)) return `expired at ${String(profile.ExpirationDate)}`;
  if (!strings(profile.DeveloperCertificates).some((der) => sha256(der) === identity.certificateSha256)) {
    return `does not include certificate ${identity.certificateSha256}`;
  }
  if (!/^[0-9A-F-]{36}$/i.test(String(profile.UUID))) return "has no UUID";
  return undefined;
};

const decode = (der: Buffer): Plist => {
  const xml = execFileSync("security", ["cms", "-D"], { input: der, stdio: "pipe" }).toString("utf8");
  const json = execFileSync("plutil", ["-convert", "json", "-o", "-", "-"], {
    input: xml.replace(/<(\/?)(?:data|date)>/g, "<$1string>"),
    stdio: "pipe",
  });
  const profile: unknown = JSON.parse(json.toString("utf8"));
  if (!isPlist(profile)) throw new Error("not a property list dictionary");
  return profile;
};

const fail = (message: string): never => {
  process.stderr.write(`check-signing-profile: ${message}\n`);
  process.exit(1);
};

const main = (argv: string[]) => {
  if (argv.length !== 5) fail("usage: check-signing-profile.ts <profiles.json> <certificate-sha256> <bundle-id> <team-id> <output>");
  const [listing, sha256, bundleId, teamId, output] = argv as [string, string, string, string, string];
  const identity = { certificateSha256: sha256.toLowerCase(), bundleId, teamId };
  const listed: unknown = JSON.parse(readFileSync(listing, "utf8"));
  const resources = isPlist(listed) && Array.isArray(listed.data) ? listed.data.filter(isPlist) : fail(`${listing} has no data array`);

  const refusals: string[] = [];
  const matches: { der: Buffer; profile: Plist }[] = [];
  for (const resource of resources) {
    const attributes = isPlist(resource.attributes) ? resource.attributes : {};
    const label = String(attributes.name ?? resource.id);
    const der = Buffer.from(String(attributes.profileContent), "base64");
    let profile: Plist;
    try {
      profile = decode(der);
    } catch (error) {
      refusals.push(`${label}: unreadable (${error instanceof Error ? error.message.trim() : String(error)})`);
      continue;
    }
    const reason = refusal(profile, identity, Date.now());
    if (reason) refusals.push(`${label}: ${reason}`);
    else matches.push({ der, profile });
  }

  const [picked] = matches.toSorted((a, b) => expiry(b.profile) - expiry(a.profile));
  if (!picked) {
    for (const line of refusals) process.stderr.write(`  ${line}\n`);
    return fail(`no active App Store profile signs ${bundleId} with certificate ${identity.certificateSha256}`);
  }
  writeFileSync(output, picked.der);
  process.stdout.write(`${String(picked.profile.UUID)}\n`);
};

if (import.meta.main) main(process.argv.slice(2));
