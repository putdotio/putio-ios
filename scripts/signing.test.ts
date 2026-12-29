import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { chmod, mkdir, mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const script = (name: string) => fileURLToPath(new URL(`./${name}`, import.meta.url));

const tempDir = async (t: test.TestContext): Promise<string> => {
  const dir = await mkdtemp(join(tmpdir(), "putio-signing-test-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  return dir;
};

const run = (command: string, args: string[], options: { cwd?: string; env?: NodeJS.ProcessEnv } = {}) => {
  const result = spawnSync(command, args, { encoding: "utf8", ...options });
  assert.equal(result.error, undefined, `${command} must be installed`);
  return result;
};

const TEAM = "TEAM123456";

const certificate = (name: string) => {
  const bytes = Buffer.from(`${name} certificate`);
  return { base64: bytes.toString("base64"), sha256: createHash("sha256").update(bytes).digest("hex") };
};

const profile = (fields: { bundle: string; certificate: string; uuid: string }) => {
  const decoded = {
    ApplicationIdentifierPrefix: [TEAM],
    DeveloperCertificates: [fields.certificate],
    Entitlements: { "application-identifier": `${TEAM}.${fields.bundle}` },
    ExpirationDate: "2099-01-01T00:00:00Z",
    UUID: fields.uuid,
  };
  return { id: fields.uuid, type: "profiles", attributes: { name: `profile ${fields.uuid}`, profileContent: Buffer.from(JSON.stringify(decoded)).toString("base64") } };
};

const listing = async (dir: string, profiles: unknown[], name = "profiles") => {
  const path = join(dir, `${name}.json`);
  await writeFile(path, JSON.stringify({ data: profiles }));
  return path;
};

const fakeAsc = `#!/bin/bash
echo "$*" >> "$ASC_LOG"
case "$1 $2" in
  "signing keychain")
    [ -z "$FAKE_INSTALL_FAILS" ] || exit 1
    for file in identity identity-password keychain-password; do
      path="$(sed -E "s/.*--$file(-file)? ([^ ]+).*/\\2/" <<< "$*")"
      ls -l "$path" | cut -c1-10 >> "$MODE_LOG"
    done
    printf '{"keychainPath":"x","certificateSha256":"%s","certificateSha1":"ABCDEF","teamId":"%s"}\\n' "$FAKE_SHA256" "$FAKE_TEAM" ;;
  "profiles list")
    type="$(sed -E 's/.*--profile-type ([^ ]+).*/\\1/' <<< "$*")"
    listing="FAKE_LISTING_$type"
    cat "\${!listing}" ;;
  "profiles local") echo '{}' ;;
  *) exit 1 ;;
esac
`;

const PHONE = "11111111-1111-1111-1111-111111111111";
const WATCH = "22222222-2222-2222-2222-222222222222";
const TELEVISION = "33333333-3333-3333-3333-333333333333";
const OTHER_PHONE = "44444444-4444-4444-4444-444444444444";

test("install-signing exports a profile per app, keeps its secrets private, and refuses another team's identity", async (t) => {
  const dir = await tempDir(t);
  const identity = certificate("identity");
  const every = [
    profile({ certificate: certificate("other").base64, bundle: "io.put.putio", uuid: OTHER_PHONE }),
    profile({ certificate: identity.base64, bundle: "io.put.putio.watchkitapp", uuid: WATCH }),
    profile({ certificate: identity.base64, bundle: "io.put.putio", uuid: PHONE }),
  ];
  const televisionListing = await listing(dir, [profile({ certificate: identity.base64, bundle: "io.put.putio", uuid: TELEVISION })], "tvos");
  const runnerTemp = join(dir, "runner");
  await mkdir(runnerTemp);
  for (const [name, body] of [["asc", fakeAsc], ["security", "#!/bin/sh\nexec cat\n"], ["plutil", "#!/bin/sh\nexec cat\n"]]) {
    await writeFile(join(dir, name), body);
    await chmod(join(dir, name), 0o755);
  }

  const install = async (platform: string, team: string, sha256: string, options: { fails?: string; profiles?: unknown[] } = {}) => {
    for (const file of ["env", "asc.log", "modes.log"]) await writeFile(join(dir, file), "");
    const result = run("bash", [script("install-signing.sh"), platform], {
      env: {
        PATH: `${dir}:${process.env.PATH}`, ASC_LOG: join(dir, "asc.log"), MODE_LOG: join(dir, "modes.log"),
        FAKE_TEAM: team, FAKE_SHA256: sha256, FAKE_LISTING_IOS_APP_STORE: await listing(dir, options.profiles ?? every), FAKE_LISTING_TVOS_APP_STORE: televisionListing, FAKE_INSTALL_FAILS: options.fails ?? "",
        APPLE_DISTRIBUTION_P12: Buffer.from("synthetic p12").toString("base64"), APPLE_DISTRIBUTION_P12_PASSWORD: "canary-password",
        PUTIO_APP_IDENTIFIER: "com.legacy.app", PUTIO_DEVELOPMENT_TEAM: TEAM, RUNNER_TEMP: runnerTemp, GITHUB_ENV: join(dir, "env"),
      },
    });
    const read = (file: string) => readFile(join(dir, file), "utf8");
    return { ...result, env: await read("env"), calls: await read("asc.log"), modes: await read("modes.log"), left: await readdir(runnerTemp) };
  };

  const phone = await install("ios", TEAM, identity.sha256);
  assert.equal(phone.status, 0, phone.stderr);
  assert.match(phone.env, new RegExp(`^PUTIO_IOS_PROVISIONING_PROFILE=${PHONE}$`, "m"));
  assert.doesNotMatch(phone.env, /TVOS|WATCH/);
  assert.match(phone.calls, /^signing keychain install .*--add-to-search-list/m, "codesign finds the identity only through the search list");
  assert.equal(phone.calls.match(/profiles list --profile-type IOS_APP_STORE --profile-state ACTIVE .*--paginate/g)?.length, 1, "one listing serves the iOS profile");
  assert.equal(phone.calls.match(/profiles local install --path /g)?.length, 1, "the Watch profile stays uninstalled");
  assert.doesNotMatch(phone.calls, /--create-missing|--delete-stale-profiles|profiles (create|delete)|certificates/, "never changes App Store Connect");
  assert.doesNotMatch(phone.stdout + phone.stderr + phone.calls + phone.env, /canary-password|com\.legacy\.app/);
  assert.deepEqual(phone.modes.trim().split("\n"), ["-rw-------", "-rw-------", "-rw-------"], "the p12 and both passwords are owner-only");
  assert.deepEqual(phone.left, [], "the decoded p12 and passwords are gone after the run");

  const television = await install("tvos", TEAM, identity.sha256);
  assert.equal(television.status, 0, television.stderr);
  assert.match(television.env, new RegExp(`^PUTIO_TVOS_PROVISIONING_PROFILE=${TELEVISION}$`, "m"));
  assert.match(television.calls, /profiles list --profile-type TVOS_APP_STORE --profile-state ACTIVE /);
  assert.doesNotMatch(television.env, /IOS|WATCH/);

  const both = await install("both", TEAM, identity.sha256);
  assert.equal(both.status, 0, both.stderr);
  assert.match(both.env, new RegExp(`^PUTIO_IOS_PROVISIONING_PROFILE=${PHONE}$`, "m"));
  assert.match(both.env, new RegExp(`^PUTIO_TVOS_PROVISIONING_PROFILE=${TELEVISION}$`, "m"));
  assert.equal(both.calls.match(/signing keychain install/g)?.length, 1);

  const otherTeam = await install("ios", "OTHER12345", identity.sha256);
  assert.equal(otherTeam.status, 1);
  assert.doesNotMatch(otherTeam.calls, /profiles list/);
  assert.match(otherTeam.env, /^PUTIO_SIGNING_KEYCHAIN=/m, "cleanup still finds the keychain");
  assert.deepEqual(otherTeam.left, [], "a failed run leaves no secret files either");

  const installFails = await install("ios", TEAM, identity.sha256, { fails: "1" });
  assert.equal(installFails.status, 1);
  assert.match(installFails.env, /^PUTIO_SIGNING_KEYCHAIN=/m, "cleanup finds a keychain asc left behind when it failed");

  const unmatched = await install("ios", TEAM, "0".repeat(64));
  assert.equal(unmatched.status, 1, "a profile without the identity's certificate is not installed");
  assert.doesNotMatch(unmatched.calls, /profiles local install/);
  assert.doesNotMatch(unmatched.env, /PROVISIONING_PROFILE/);

  const noPhone = await install("ios", TEAM, identity.sha256, { profiles: every.slice(0, 2) });
  assert.equal(noPhone.status, 1, "a missing iOS profile stops the lane");
  assert.match(noPhone.stderr, /no active App Store profile signs io\.put\.putio with/);
  assert.doesNotMatch(noPhone.env, /PROVISIONING_PROFILE/, "no profile reaches the archive");

  const unknown = await install("watchos", TEAM, identity.sha256);
  assert.equal(unknown.status, 1, "an unknown platform");
  assert.doesNotMatch(unknown.calls, /signing keychain install/);
});
