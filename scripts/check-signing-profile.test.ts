import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { type Plist, refusal } from "./check-signing-profile.ts";

const TEAM = "TEAM123456";
const BUNDLE = "com.example.app";
const UUID = "12345678-1234-1234-1234-123456789ABC";
const CERTIFICATE = Buffer.from("identity certificate");
const identity = { certificateSha256: createHash("sha256").update(CERTIFICATE).digest("hex"), bundleId: BUNDLE, teamId: TEAM };
const NOW = Date.parse("2026-12-05T00:00:00Z");

const profile = (fields: Plist = {}, entitlements: Plist = {}): Plist => ({
  ApplicationIdentifierPrefix: [TEAM],
  DeveloperCertificates: [CERTIFICATE.toString("base64")],
  Entitlements: { "application-identifier": `${TEAM}.${BUNDLE}`, "get-task-allow": false, ...entitlements },
  ExpirationDate: "2026-12-05T00:00:01Z",
  TeamIdentifier: [TEAM],
  UUID,
  ...fields,
});

test("an unexpired App Store profile for this app, team, and certificate passes", () => {
  assert.equal(refusal(profile(), identity, NOW), undefined);
  const prefixed = profile({ ApplicationIdentifierPrefix: ["PREFIX0001"] }, { "application-identifier": `PREFIX0001.${BUNDLE}` });
  assert.equal(refusal(prefixed, identity, NOW), undefined, "an App ID prefix other than the team ID");
});

test("a profile for another app, team, certificate, or profile type, or past its expiry, is refused", () => {
  const refused: [string, RegExp, Plist][] = [
    ["another app", /^is for /, profile({}, { "application-identifier": `${TEAM}.com.example.other` })],
    ["a wildcard", /^is for /, profile({}, { "application-identifier": `${TEAM}.*` })],
    ["another prefix's app", /^is for /, profile({}, { "application-identifier": `PREFIX0001.${BUNDLE}` })],
    ["another team", /team/, profile({ TeamIdentifier: ["OTHER12345"] })],
    ["another certificate", /certificate/, profile({ DeveloperCertificates: [Buffer.from("other").toString("base64")] })],
    ["an expired profile", /^expired/, profile({ ExpirationDate: "2026-12-05T00:00:00Z" })],
    ["an ad hoc profile", /devices/, profile({ ProvisionedDevices: ["00008110-000000000000001E"] })],
    ["a development profile", /debugging/, profile({}, { "get-task-allow": true })],
    ["a profile without a UUID", /UUID/, profile({ UUID: undefined })],
  ];
  for (const [label, reason, fields] of refused) assert.match(refusal(fields, identity, NOW) ?? "accepted", reason, label);
});

test("the CLI reads signed profiles with security and plutil and writes the latest match", {
  skip: process.platform !== "darwin" && "security and plutil ship with macOS",
}, async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "putio-signing-profile-test-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const openssl = (...args: string[]) => {
    const result = spawnSync("openssl", args);
    assert.equal(result.status, 0, String(result.stderr));
    return result.stdout;
  };
  openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=signer",
    "-keyout", join(dir, "signer.key"), "-out", join(dir, "signer.pem"));
  const signed = async (uuid: string, expires: string) => {
    await writeFile(join(dir, "profile.plist"), `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>ApplicationIdentifierPrefix</key>
	<array><string>${TEAM}</string></array>
	<key>DeveloperCertificates</key>
	<array><data>${CERTIFICATE.toString("base64")}</data></array>
	<key>Entitlements</key>
	<dict><key>application-identifier</key><string>${TEAM}.${BUNDLE}</string></dict>
	<key>ExpirationDate</key>
	<date>${expires}</date>
	<key>TeamIdentifier</key>
	<array><string>${TEAM}</string></array>
	<key>UUID</key>
	<string>${uuid}</string>
</dict>
</plist>
`);
    return openssl("cms", "-sign", "-nodetach", "-binary", "-outform", "DER", "-in", join(dir, "profile.plist"),
      "-signer", join(dir, "signer.pem"), "-inkey", join(dir, "signer.key"));
  };
  const LATER = "22222222-2222-2222-2222-222222222222";
  const later = await signed(LATER, "2099-01-01T00:00:00Z");
  const profiles: [string, Buffer][] = [
    ["expired", await signed("11111111-1111-1111-1111-111111111111", "2001-01-01T00:00:00Z")],
    ["sooner", await signed(UUID, "2098-01-01T00:00:00Z")],
    ["later", later],
    ["garbage", Buffer.from("not a profile")],
  ];
  const listing = join(dir, "profiles.json");
  await writeFile(listing, JSON.stringify({ data: profiles.map(([name, der]) => ({ id: name, attributes: { name, profileContent: der.toString("base64") } })) }));
  const output = join(dir, "picked.mobileprovision");
  const check = (sha256: string) => spawnSync("node", [fileURLToPath(new URL("./check-signing-profile.ts", import.meta.url)), listing, sha256, BUNDLE, TEAM, output], { encoding: "utf8" });

  const picked = check(identity.certificateSha256.toUpperCase());
  assert.equal(picked.status, 0, picked.stderr);
  assert.equal(picked.stdout, `${LATER}\n`);
  assert.deepEqual(await readFile(output), later);

  await rm(output);
  const refused = check("0".repeat(64));
  assert.equal(refused.status, 1);
  assert.equal(refused.stdout, "");
  assert.match(refused.stderr, /expired: expired at 2001-01-01T00:00:00Z/);
  assert.match(refused.stderr, /later: does not include certificate 0{64}/);
  assert.match(refused.stderr, /garbage: unreadable/);
  await assert.rejects(readFile(output), { code: "ENOENT" });
});
