import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

import { parse } from "yaml";

type Step = Readonly<{
  name?: string;
  id?: string;
  if?: string;
  uses?: string;
  run?: string;
  with?: Record<string, unknown>;
  env?: Record<string, string>;
  "continue-on-error"?: boolean;
}>;
type Job = Readonly<{
  needs?: string;
  environment?: string;
  "runs-on"?: string;
  permissions?: Record<string, string>;
  strategy?: { "fail-fast"?: boolean; matrix?: { include?: Record<string, string>[] } };
  env?: Record<string, string>;
  steps?: Step[];
}>;
type Workflow = Readonly<{
  name: string;
  on: Record<string, { inputs?: Record<string, { required?: boolean; default?: unknown; type?: string }> }>;
  permissions: Record<string, string>;
  concurrency: Record<string, unknown>;
  env: Record<string, string>;
  jobs: Record<string, Job>;
}>;

const read = (path: string): Promise<string> => readFile(new URL(`../${path}`, import.meta.url), "utf8");
const source = await read(".github/workflows/beta.yml");
const workflow = parse(source) as Workflow;
const validate = workflow.jobs.validate;
const archive = workflow.jobs.archive;
assert.ok(validate && archive);
const steps = archive.steps ?? [];
const at = (pattern: RegExp): number => steps.findIndex((step) => pattern.test(`${step.run ?? ""}${step.uses ?? ""}`));

test("the beta lane starts only by hand and defaults to a dry run", () => {
  assert.deepEqual(Object.keys(workflow.on), ["workflow_dispatch"]);
  const inputs = workflow.on.workflow_dispatch?.inputs ?? {};
  assert.equal(inputs.expected_sha?.required, true);
  assert.equal(inputs.version?.required, true);
  assert.equal(inputs.dry_run?.type, "boolean");
  assert.equal(inputs.dry_run?.default, true, "an upload is always asked for");
  assert.deepEqual(workflow.permissions, { contents: "read" });
  assert.equal(workflow.concurrency.group, "beta-next");
  assert.equal(workflow.concurrency["cancel-in-progress"], false);
  assert.equal(workflow.env.ASC_TELEMETRY_DISABLED, "1");
});

test("both apps archive in the release Environment from the one SHA the ref check recorded", () => {
  assert.equal(validate.environment, undefined, "the ref check holds no release secret");
  const check = validate.steps?.find((step) => step.id === "dispatch");
  assert.match(check?.run ?? "", /branches\/next/);
  assert.match(check?.run ?? "", /workflows\/ci-next\.yml\/runs\?head_sha=\$RUN_SHA&event=push&status=success/);
  assert.match(check?.run ?? "", /node scripts\/beta\.ts check-dispatch/);
  assert.equal(check?.env?.RUN_REF, "${{ github.ref }}");
  assert.equal(check?.env?.EXPECTED_SHA, "${{ inputs.expected_sha }}");

  assert.equal(archive.needs, "validate");
  assert.equal(archive.environment, "release");
  assert.equal(archive.strategy?.["fail-fast"], false);
  assert.deepEqual(
    archive.strategy?.matrix?.include?.map((leg) => [leg.platform, leg["asc-platform"], leg.dsyms, leg["app-record"]]),
    [
      ["ios", "IOS", "Putio PutioWatch", "PUTIO_IOS_APP_STORE_CONNECT_APP_ID"],
      ["tvos", "TV_OS", "PutioTV", "PUTIO_TVOS_APP_STORE_CONNECT_APP_ID"],
    ],
  );
  assert.equal(archive.env?.PUTIO_BETA_BUILD_NUMBER, "${{ needs.validate.outputs.build-number }}", "one build number for both apps");
  const checkout = steps[at(/actions\/checkout@/)];
  assert.equal(checkout?.with?.ref, "${{ needs.validate.outputs.sha }}");
  assert.equal(checkout?.with?.["persist-credentials"], false);
});

test("a missing app record stops a leg before it checks out, signs, or builds", () => {
  const [first] = steps;
  assert.match(first?.run ?? "", /PUTIO_APP_STORE_CONNECT_APP_ID" =~ \^\[0-9\]\+\$/);
  assert.match(first?.run ?? "", /exit 1/);
  assert.equal(
    archive.env?.PUTIO_APP_STORE_CONNECT_APP_ID,
    "${{ vars[matrix.app-record] }}",
    "an unset record never falls back to the other app's",
  );
});

test("the lane signs, archives, keeps symbols, uploads, and always deletes its keychain, in that order", () => {
  const order = [
    at(/scripts\/install-signing\.sh "\$PUTIO_BETA_PLATFORM"/),
    at(/scripts\/beta-archive\.sh "\$PUTIO_BETA_PLATFORM" "\$PUTIO_BETA_VERSION" "\$PUTIO_BETA_BUILD_NUMBER"/),
    at(/actions\/upload-artifact@/),
    at(/mise run upload-dsyms/),
    at(/asc publish testflight/),
    at(/asc signing keychain delete --keychain "\$PUTIO_SIGNING_KEYCHAIN"/),
  ];
  assert.ok(order.every((index) => index >= 0), `every step exists: ${order.join(",")}`);
  assert.deepEqual(order, [...order].sort((a, b) => a - b));
  assert.match(String(steps[order[5] ?? -1]?.if), /always\(\)/);

  const upload = steps[order[4] ?? -1];
  assert.equal(upload?.if, "${{ !inputs.dry_run }}", "a dry run does everything except the upload");
  assert.match(upload?.run ?? "", /--app "\$PUTIO_APP_STORE_CONNECT_APP_ID" --platform "\$ASC_PLATFORM"/);
  assert.equal(steps.filter((step) => /inputs\.dry_run/.test(step.if ?? "")).length, 1, "only the upload skips");
  for (const index of [order[0], order[4]]) {
    assert.match(steps[index ?? -1]?.run ?? "", /asc telemetry status --output json \| jq -e '\.enabled == false'/);
  }
});

test("release values reach only the step that needs them, and never a legacy one", () => {
  assert.doesNotMatch(source, /secrets\.PUTIO_APP_IDENTIFIER|secrets\.PUTIO_OAUTH_CLIENT_ID/, "legacy identity and OAuth client");
  assert.equal(Object.values(workflow.env).some((value) => /secrets\./.test(value)), false);
  assert.equal(Object.values(archive.env ?? {}).some((value) => /secrets\./.test(value)), false);

  const build = steps[at(/scripts\/beta-archive\.sh/)];
  for (const name of ["PUTIO_INTERCOM_API_KEY", "PUTIO_INTERCOM_APP_ID", "PUTIO_CHROMECAST_RECEIVER_APP_ID"]) {
    assert.equal(build?.env?.[name], `\${{ matrix.platform == 'ios' && secrets.${name} || '' }}`, `${name} is iOS only`);
  }
  assert.equal(build?.env?.PUTIO_SENTRY_DSN, "${{ secrets.PUTIO_SENTRY_DSN }}");
  assert.equal(build?.env?.PUTIO_DEVELOPMENT_TEAM, "${{ secrets.PUTIO_DEVELOPMENT_TEAM }}");
  assert.equal(Object.keys(build?.env ?? {}).some((name) => /P12|ASC_|SENTRY_AUTH/.test(name)), false);

  for (const step of steps.filter((candidate) => candidate.uses !== undefined)) {
    assert.equal(step.env, undefined, `${step.name} is an action and takes no secret`);
  }
  for (const step of [...steps, ...(validate.steps ?? [])]) {
    assert.doesNotMatch(step.run ?? "", /\$\{\{/, `${step.name} reads inputs and secrets through env`);
  }
});

test("the lane uses the action pins Next CI uses", async () => {
  const pinned = new Set(
    [await read(".github/workflows/ci-next.yml"), await read(".github/actions/setup-apple/action.yml")]
      .join("\n")
      .match(/uses: \S+/g),
  );
  const used = source.match(/uses: \S+/g) ?? [];
  assert.ok(used.length >= 4);
  for (const action of used) assert.ok(pinned.has(action), `${action} is not a pin Next CI uses`);
});
