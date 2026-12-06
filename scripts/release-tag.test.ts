import assert from "node:assert/strict";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import test from "node:test";

import { describeFailure, main } from "./release-tag.ts";

type GitObject = Readonly<{ type: string; sha: string }>;
type TagObject = Readonly<{ tag: string; message: string; object: GitObject }>;
type Failure = Readonly<{ status: number; body: string }>;

const repository = "putdotio/putio-ios";
const commit = "a".repeat(40);
const otherCommit = "b".repeat(40);
const name = "v4.0.0-261205.2112";
const message = "put.io 4.0.0 (261205.2112)\n\nBuild-Number: 261205.2112";

const laterCommit = "e".repeat(40);
const laterName = "v4.0.0-261207.930";

const fakeGitHub = async (t: test.TestContext) => {
  const refs = new Map<string, GitObject>();
  const tags = new Map<string, TagObject>();
  const branch = { protected: true, history: [commit, laterCommit, "f".repeat(40)] };
  const failures = new Map<string, Failure>();
  const calls: string[] = [];
  let created = 0;

  const answer = (method: string, path: string, body: string): Failure => {
    const forced = failures.get(`${method} ${path}`);
    if (forced) return forced;
    const json = (status: number, value: unknown): Failure => ({ status, body: JSON.stringify(value) });
    const ref = /^\/git\/ref\/(tags\/.+)$/.exec(path)?.[1];
    if (method === "GET" && ref !== undefined) {
      const object = refs.get(`refs/${ref}`);
      return object ? json(200, { ref: `refs/${ref}`, object }) : json(404, { message: "Not Found" });
    }
    const tagSha = /^\/git\/tags\/([0-9a-f]{40})$/.exec(path)?.[1];
    if (method === "GET" && tagSha !== undefined) {
      const tag = tags.get(tagSha);
      return tag ? json(200, { sha: tagSha, ...tag }) : json(404, { message: "Not Found" });
    }
    if (method === "POST" && path === "/git/tags") {
      const request = JSON.parse(body) as { tag: string; message: string; object: string; type: string };
      created += 1;
      const sha = created.toString(16).padStart(40, "c");
      tags.set(sha, { tag: request.tag, message: request.message, object: { type: request.type, sha: request.object } });
      return json(201, { sha, tag: request.tag });
    }
    if (method === "POST" && path === "/git/refs") {
      const request = JSON.parse(body) as { ref: string; sha: string };
      if (refs.has(request.ref)) return json(422, { message: "Reference already exists" });
      if (!tags.has(request.sha)) return json(422, { message: "Object does not exist" });
      refs.set(request.ref, { type: "tag", sha: request.sha });
      return json(201, { ref: request.ref });
    }
    const updated = /^\/git\/refs\/(tags\/.+)$/.exec(path)?.[1];
    if (method === "PATCH" && updated !== undefined) {
      const request = JSON.parse(body) as { sha: string; force?: boolean };
      if (!refs.has(`refs/${updated}`)) return json(422, { message: "Reference does not exist" });
      if (!tags.has(request.sha)) return json(422, { message: "Object does not exist" });
      if (request.force !== true) return json(422, { message: "Update is not a fast forward" });
      refs.set(`refs/${updated}`, { type: "tag", sha: request.sha });
      return json(200, { ref: `refs/${updated}` });
    }
    if (method === "GET" && path === "/branches/main") {
      return json(200, { name: "main", protected: branch.protected, commit: { sha: branch.history.at(-1) } });
    }
    const compared = /^\/compare\/([0-9a-f]{40})\.\.\.([0-9a-f]{40})\?per_page=1$/.exec(path);
    if (method === "GET" && compared) {
      const [base, head] = [branch.history.indexOf(compared[1] ?? ""), branch.history.indexOf(compared[2] ?? "")];
      const status = base < 0 || head < 0 ? "diverged" : base === head ? "identical" : base < head ? "ahead" : "behind";
      return json(200, { status });
    }
    return json(404, { message: "Not Found" });
  };

  const server = createServer((request, response) => {
    const chunks: Buffer[] = [];
    request.on("data", (chunk: Buffer) => chunks.push(chunk));
    request.on("end", () => {
      const prefix = `/repos/${repository}`;
      const url = request.url ?? "";
      const method = request.method ?? "";
      let reply: Failure = { status: 404, body: JSON.stringify({ message: "Not Found" }) };
      if (request.headers.authorization !== "Bearer test-token") {
        reply = { status: 401, body: JSON.stringify({ message: "Bad credentials" }) };
      } else if (url.startsWith(prefix)) {
        const path = url.slice(prefix.length);
        calls.push(`${method} ${path}`);
        reply = answer(method, path, Buffer.concat(chunks).toString("utf8"));
      }
      response.writeHead(reply.status, { "content-type": "application/json" }).end(reply.body);
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => new Promise<void>((resolve) => server.close(() => resolve())));
  const { port } = server.address() as AddressInfo;

  let seeded = 0;
  const seedTag = (tag: TagObject, ref = name): void => {
    seeded += 1;
    const sha = seeded.toString(16).padStart(40, "d");
    tags.set(sha, tag);
    refs.set(`refs/tags/${ref}`, { type: "tag", sha });
  };

  const run = (
    overrides: Readonly<Record<string, string>> = {},
    env: Readonly<Record<string, string | undefined>> = {},
    command = "build",
  ) => {
    const target: Record<string, string> = command === "build" ? { commit } : { branch: "main" };
    const values = { version: "4.0.0", "build-number": "261205.2112", ...target, ...overrides };
    return main([command, ...Object.entries(values).flatMap(([key, value]) => [`--${key}`, value])], {
      GITHUB_API_URL: `http://127.0.0.1:${port}`,
      GITHUB_REPOSITORY: repository,
      GITHUB_TOKEN: "test-token",
      ...env,
    });
  };
  const requireBuild = (overrides: Readonly<Record<string, string>> = {}) => run(overrides, {}, "require-build");
  const tagVersion = (overrides: Readonly<Record<string, string>> = {}) => run(overrides, {}, "version");
  const tagObject = (ref: string): TagObject | undefined => tags.get(refs.get(`refs/tags/${ref}`)?.sha ?? "");

  const writes = (): string[] => calls.filter((call) => !call.startsWith("GET "));

  return { refs, tags, branch, failures, calls, seedTag, run, requireBuild, tagVersion, tagObject, writes };
};

test("a first run creates an annotated tag at the built commit that names the build", async (t) => {
  const github = await fakeGitHub(t);
  assert.equal(await github.run(), `- Tagged \`${name}\` at \`${commit}\``);
  const ref = github.refs.get(`refs/tags/${name}`);
  assert.equal(ref?.type, "tag");
  assert.deepEqual(github.tags.get(ref?.sha ?? ""), { tag: name, message, object: { type: "commit", sha: commit } });
  assert.deepEqual(github.calls, [`GET /git/ref/tags/${name}`, "POST /git/tags", "POST /git/refs"]);
});

test("a rerun for the same commit and build keeps the tag and writes nothing", async (t) => {
  const github = await fakeGitHub(t);
  await github.run();
  const before = [...github.refs];
  assert.equal(await github.run(), `- \`${name}\` already names build 261205.2112 at \`${commit}\``);
  assert.deepEqual([...github.refs], before);
  assert.equal(github.writes().length, 2);
});

test("a tag that exists for another commit stops the run", async (t) => {
  const github = await fakeGitHub(t);
  github.seedTag({ tag: name, message, object: { type: "commit", sha: otherCommit } });
  await assert.rejects(github.run(), { message: `${name} already points at ${otherCommit}, not ${commit}` });
  assert.deepEqual(github.writes(), []);
});

test("a tag that names another build, another name, or no commit stops the run", async (t) => {
  const cases: [TagObject, RegExp][] = [
    [{ tag: name, message: "put.io 4.0.0 (261205.2112)\n\nBuild-Number: 261205.2113", object: { type: "commit", sha: commit } }, /does not name build 261205\.2112$/],
    [{ tag: name, message: "Build-Number: 261205.21120", object: { type: "commit", sha: commit } }, /does not name build 261205\.2112$/],
    [{ tag: name, message: "Release\n\nBuild-Number: 261205.2112", object: { type: "commit", sha: commit } }, /does not name build 261205\.2112$/],
    [{ tag: "v4.0.0", message, object: { type: "commit", sha: commit } }, /is not a build tag for a commit$/],
    [{ tag: name, message, object: { type: "tree", sha: commit } }, /is not a build tag for a commit$/],
  ];
  for (const [tag, reason] of cases) {
    const github = await fakeGitHub(t);
    github.seedTag(tag);
    await assert.rejects(github.run(), { message: reason });
    assert.deepEqual(github.writes(), []);
  }
});

test("a lightweight tag stops the run", async (t) => {
  const github = await fakeGitHub(t);
  github.refs.set(`refs/tags/${name}`, { type: "commit", sha: commit });
  await assert.rejects(github.run(), { message: `${name} exists as a lightweight tag, so it names no build` });
  assert.deepEqual(github.writes(), []);
});

test("a malformed version, build number, or commit asks GitHub nothing", async (t) => {
  const github = await fakeGitHub(t);
  const cases: [Record<string, string>, RegExp][] = [
    [{ version: "4.0" }, /^version must look like 4\.0\.0, got 4\.0$/],
    [{ version: "v4.0.0" }, /^version must look like/],
    [{ version: "4.0.0/../../x" }, /^version must look like/],
    [{ "build-number": "2612052112" }, /^build number must look like 261205\.2112/],
    [{ "build-number": "261205.0912" }, /^build number must look like/],
    [{ "build-number": "261205.2112\n" }, /^build number must look like/],
    [{ commit: commit.slice(0, 12) }, /^commit must be a full SHA/],
    [{ commit: "main" }, /^commit must be a full SHA/],
  ];
  for (const [overrides, reason] of cases) await assert.rejects(github.run(overrides), { message: reason });
  assert.deepEqual(github.calls, []);
});

test("a missing token, repository, or argument stops before any request", async (t) => {
  const github = await fakeGitHub(t);
  await assert.rejects(github.run({}, { GITHUB_TOKEN: undefined }), { message: "GITHUB_TOKEN is required" });
  await assert.rejects(github.run({}, { GITHUB_REPOSITORY: "" }), { message: "GITHUB_REPOSITORY is required" });
  await assert.rejects(github.run({}, { GITHUB_REPOSITORY: "putio-ios" }), { message: /^GITHUB_REPOSITORY must look like owner\/name/ });
  await assert.rejects(main(["build", "--version", "4.0.0"], {}), { message: /^usage: / });
  await assert.rejects(main(["version", "--version", "4.0.0", "--build-number", "261205.2112", "--commit", commit], {}), { message: /^usage: / });
  assert.deepEqual(github.calls, []);
});

test("a GitHub failure stops the run with its status and body", async (t) => {
  const github = await fakeGitHub(t);
  await assert.rejects(github.run({}, { GITHUB_TOKEN: "wrong" }), { message: `looking up ${name} failed: 401 {"message":"Bad credentials"}` });

  github.failures.set(`GET /git/ref/tags/${name}`, { status: 500, body: "upstream timeout\n" });
  await assert.rejects(github.run(), { message: `looking up ${name} failed: 500 upstream timeout` });
  assert.deepEqual(github.writes(), []);

  github.failures.clear();
  github.failures.set("POST /git/refs", { status: 422, body: '{"message":"Reference update failed"}' });
  await assert.rejects(github.run(), { message: `creating refs/tags/${name} failed: 422 {"message":"Reference update failed"}` });
  assert.equal(github.refs.size, 0);

  github.failures.clear();
  assert.equal(await github.run(), `- Tagged \`${name}\` at \`${commit}\``);
});

test("a reply that is not the asked ref stops the run", async (t) => {
  const github = await fakeGitHub(t);
  const replies = [
    ["[]", /the ref of v4\.0\.0-261205\.2112 is not a JSON object/],
    ["not json", /the ref of v4\.0\.0-261205\.2112 is not a JSON object/],
    [JSON.stringify({ ref: `refs/tags/${name}0`, object: { type: "tag", sha: commit } }), /answered v4\.0\.0-261205\.2112 with another ref/],
    [JSON.stringify({ ref: `refs/tags/${name}` }), /the object of v4\.0\.0-261205\.2112 is not an object/],
  ] as const;
  for (const [body, reason] of replies) {
    github.failures.set(`GET /git/ref/tags/${name}`, { status: 200, body });
    await assert.rejects(github.run(), { message: reason });
  }
  assert.deepEqual(github.writes(), []);
});

test("a failure report keeps its cause", () => {
  const cause = new SyntaxError("Unexpected token");
  assert.equal(describeFailure(new Error("the ref is not a JSON object", { cause })), "the ref is not a JSON object\ncause: Unexpected token");
  assert.equal(describeFailure("plain"), "plain");
});

const versionMessage = (build: string): string => `put.io 4.0.0\n\nBuild-Number: ${build}`;

test("Submit accepts a build Beta tagged on protected main, and writes nothing", async (t) => {
  const github = await fakeGitHub(t);
  await github.run();
  const before = github.writes().length;
  assert.equal(await github.requireBuild(), `- \`${name}\` names build 261205.2112 at \`${commit}\` on protected \`main\``);
  github.branch.history = [commit];
  assert.match(await github.requireBuild(), /on protected `main`$/);
  assert.equal(github.writes().length, before);
});

test("Submit refuses a build with no Beta tag", async (t) => {
  const github = await fakeGitHub(t);
  await assert.rejects(github.requireBuild(), { message: `${name} does not exist; Beta creates it after both apps upload` });
  github.refs.set(`refs/tags/${name}`, { type: "commit", sha: commit });
  await assert.rejects(github.requireBuild(), { message: `${name} is a lightweight tag, so it names no build` });
  const cases: [TagObject, RegExp][] = [
    [{ tag: name, message: "put.io 4.0.0 (261205.2112)\n\nBuild-Number: 261205.2113", object: { type: "commit", sha: commit } }, /does not name build 261205\.2112$/],
    [{ tag: name, message: "Release\n\nBuild-Number: 261205.2112", object: { type: "commit", sha: commit } }, /does not name build 261205\.2112$/],
    [{ tag: "v4.0.0", message, object: { type: "commit", sha: commit } }, /is not the tag Beta creates for a commit$/],
    [{ tag: name, message, object: { type: "tree", sha: commit } }, /is not the tag Beta creates for a commit$/],
    [{ tag: name, message, object: { type: "commit", sha: "main" } }, /is not the tag Beta creates for a commit$/],
  ];
  for (const [tag, reason] of cases) {
    github.seedTag(tag);
    await assert.rejects(github.requireBuild(), { message: reason });
  }
  assert.deepEqual(github.writes(), []);
});

test("Submit refuses a build tag whose commit protected main does not hold", async (t) => {
  const github = await fakeGitHub(t);
  await github.run();
  github.branch.protected = false;
  await assert.rejects(github.requireBuild(), { message: "main is not protected, so it vouches for no commit" });
  github.branch.protected = true;
  const head = "9".repeat(40);
  github.branch.history = [head];
  await assert.rejects(github.requireBuild(), { message: `${name} points at ${commit}, which is not on protected main (diverged from ${head})` });
  github.branch.history = [commit, head];
  await github.requireBuild();
  github.failures.set(`GET /compare/${commit}...${head}?per_page=1`, { status: 200, body: JSON.stringify({ status: "behind" }) });
  await assert.rejects(github.requireBuild(), { message: /which is not on protected main \(behind from 9{40}\)$/ });
  github.failures.set(`GET /compare/${commit}...${head}?per_page=1`, { status: 502, body: "bad gateway" });
  await assert.rejects(github.requireBuild(), { message: `comparing ${commit} with main failed: 502 bad gateway` });
  github.failures.clear();
  github.failures.set("GET /branches/main", { status: 404, body: '{"message":"Branch not found"}' });
  await assert.rejects(github.requireBuild(), { message: 'reading the branch main failed: 404 {"message":"Branch not found"}' });
});

test("a malformed version, build number, or branch asks GitHub nothing about a submission", async (t) => {
  const github = await fakeGitHub(t);
  for (const command of [github.requireBuild, github.tagVersion]) {
    await assert.rejects(command({ version: "4.0" }), { message: /^version must look like/ });
    await assert.rejects(command({ "build-number": "261205.0912" }), { message: /^build number must look like/ });
    await assert.rejects(command({ commit }), { message: /^usage: / });
  }
  await assert.rejects(github.run({ branch: "main" }), { message: /^usage: / });
  assert.deepEqual(github.calls, []);
  await github.run();
  await assert.rejects(github.requireBuild({ branch: "main/../../x" }), { message: "branch must be a plain branch name, got main/../../x" });
  assert.deepEqual(github.calls.filter((call) => /branches|compare/.test(call)), []);
});

test("Submit tags the version at the build's commit, and a rerun writes nothing", async (t) => {
  const github = await fakeGitHub(t);
  await github.run();
  assert.equal(await github.tagVersion(), `- Tagged \`v4.0.0\` at \`${commit}\` (build 261205.2112)`);
  assert.deepEqual(github.tagObject("v4.0.0"), { tag: "v4.0.0", message: versionMessage("261205.2112"), object: { type: "commit", sha: commit } });
  const before = github.writes().length;
  assert.equal(await github.tagVersion(), `- \`v4.0.0\` already names build 261205.2112 at \`${commit}\``);
  assert.equal(github.writes().length, before);
});

test("a later build of the same version moves the version tag and leaves build tags alone", async (t) => {
  const github = await fakeGitHub(t);
  await github.run();
  await github.tagVersion();
  await github.run({ "build-number": "261207.930", commit: laterCommit });
  const firstBuildTag = github.refs.get(`refs/tags/${name}`);
  assert.equal(
    await github.tagVersion({ "build-number": "261207.930" }),
    `- Moved \`v4.0.0\` from build 261205.2112 at \`${commit}\` to build 261207.930 at \`${laterCommit}\``,
  );
  assert.deepEqual(github.tagObject("v4.0.0"), { tag: "v4.0.0", message: versionMessage("261207.930"), object: { type: "commit", sha: laterCommit } });
  assert.deepEqual(github.refs.get(`refs/tags/${name}`), firstBuildTag);
  assert.equal(github.tagObject(laterName)?.object.sha, laterCommit);
  assert.deepEqual(github.calls.filter((call) => call.startsWith("PATCH ")), ["PATCH /git/refs/tags/v4.0.0"]);
});

test("a second build of the same commit moves the version tag to name it", async (t) => {
  const github = await fakeGitHub(t);
  await github.run();
  await github.tagVersion();
  await github.run({ "build-number": "261207.930" });
  assert.match(await github.tagVersion({ "build-number": "261207.930" }), /^- Moved `v4\.0\.0` from build 261205\.2112 /);
  assert.equal(github.tagObject("v4.0.0")?.message, versionMessage("261207.930"));
});

test("Submit never replaces a version tag it did not make", async (t) => {
  const cases: [TagObject | undefined, RegExp][] = [
    [undefined, /^v4\.0\.0 exists as a lightweight tag, so Submit did not make it$/],
    [{ tag: "v4.0.0", message: "Release 4.0.0\n\nBuild-Number: 261205.2112", object: { type: "commit", sha: commit } }, /is not the tag Submit creates for a commit$/],
    [{ tag: "v4.0.0", message: "put.io 4.0.0", object: { type: "commit", sha: otherCommit } }, /is not the tag Submit creates for a commit$/],
    [{ tag: "v4.0.0", message: "put.io 4.0.0\n\nBuild-Number: latest", object: { type: "commit", sha: otherCommit } }, /is not the tag Submit creates for a commit$/],
    [{ tag: "v4.0.0", message: "put.io 4.0.0\n\nShipped by hand\n\nBuild-Number: 261101.900", object: { type: "commit", sha: otherCommit } }, /is not the tag Submit creates for a commit$/],
    [{ tag: "v4.0.0", message: "put.io 4.0.0\nBuild-Number: 261101.900", object: { type: "commit", sha: otherCommit } }, /is not the tag Submit creates for a commit$/],
    [{ tag: "v4.0.1", message: versionMessage("261205.2112"), object: { type: "commit", sha: commit } }, /is not the tag Submit creates for a commit$/],
    [{ tag: "v4.0.0", message: versionMessage("261205.2112"), object: { type: "tree", sha: commit } }, /is not the tag Submit creates for a commit$/],
  ];
  for (const [tag, reason] of cases) {
    const github = await fakeGitHub(t);
    await github.run();
    if (tag) github.seedTag(tag, "v4.0.0");
    else github.refs.set("refs/tags/v4.0.0", { type: "commit", sha: otherCommit });
    const before = [...github.refs];
    const writes = github.writes().length;
    await assert.rejects(github.tagVersion(), { message: reason });
    assert.deepEqual([...github.refs], before);
    assert.equal(github.writes().length, writes);
  }
});

test("no version tag is written for a build that fails the Beta tag check", async (t) => {
  const github = await fakeGitHub(t);
  await assert.rejects(github.tagVersion(), { message: /does not exist; Beta creates it/ });
  await github.run();
  github.branch.history = ["9".repeat(40)];
  await assert.rejects(github.tagVersion(), { message: /which is not on protected main/ });
  assert.equal(github.refs.has("refs/tags/v4.0.0"), false);
  assert.deepEqual(github.writes(), ["POST /git/tags", "POST /git/refs"]);
});

test("a failed move leaves the version tag where it was", async (t) => {
  const github = await fakeGitHub(t);
  await github.run();
  await github.tagVersion();
  await github.run({ "build-number": "261207.930", commit: laterCommit });
  const before = github.refs.get("refs/tags/v4.0.0");
  github.failures.set("PATCH /git/refs/tags/v4.0.0", { status: 422, body: '{"message":"Repository rule violations found"}' });
  await assert.rejects(github.tagVersion({ "build-number": "261207.930" }), {
    message: 'moving refs/tags/v4.0.0 failed: 422 {"message":"Repository rule violations found"}',
  });
  assert.deepEqual(github.refs.get("refs/tags/v4.0.0"), before);
  github.failures.clear();
  assert.match(await github.tagVersion({ "build-number": "261207.930" }), /^- Moved /);
});

test("a tag message that git ended with a newline still names its build", async (t) => {
  const github = await fakeGitHub(t);
  github.seedTag({ tag: name, message: `${message}\n`, object: { type: "commit", sha: commit } });
  github.seedTag({ tag: "v4.0.0", message: `${versionMessage("261205.2112")}\n`, object: { type: "commit", sha: commit } }, "v4.0.0");
  assert.match(await github.run(), /already names build 261205\.2112/);
  assert.match(await github.tagVersion(), /already names build 261205\.2112/);
  assert.deepEqual(github.writes(), []);
});
