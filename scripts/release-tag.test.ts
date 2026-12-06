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

const fakeGitHub = async (t: test.TestContext) => {
  const refs = new Map<string, GitObject>();
  const tags = new Map<string, TagObject>();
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

  const seedTag = (tag: TagObject): void => {
    const sha = "d".repeat(40);
    tags.set(sha, tag);
    refs.set(`refs/tags/${name}`, { type: "tag", sha });
  };

  const run = (overrides: Readonly<Record<string, string>> = {}, env: Readonly<Record<string, string | undefined>> = {}) => {
    const values = { version: "4.0.0", "build-number": "261205.2112", commit, ...overrides };
    return main(["build", ...Object.entries(values).flatMap(([key, value]) => [`--${key}`, value])], {
      GITHUB_API_URL: `http://127.0.0.1:${port}`,
      GITHUB_REPOSITORY: repository,
      GITHUB_TOKEN: "test-token",
      ...env,
    });
  };

  const writes = (): string[] => calls.filter((call) => call.startsWith("POST "));

  return { refs, tags, failures, calls, seedTag, run, writes };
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
