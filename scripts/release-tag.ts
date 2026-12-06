import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

type Environment = Readonly<Record<string, string | undefined>>;
type Dictionary = Readonly<Record<string, unknown>>;

export type Build = Readonly<{ version: string; buildNumber: string; commit: string }>;

export type TagState =
  | Readonly<{ kind: "missing" }>
  | Readonly<{ kind: "lightweight" }>
  | Readonly<{ kind: "annotated"; name: string; targetType: string; target: string; message: string }>;

export type Decision =
  | Readonly<{ action: "create"; name: string; message: string }>
  | Readonly<{ action: "keep"; name: string }>
  | Readonly<{ action: "refuse"; reason: string }>;

type Reply = Readonly<{ status: number; text: string }>;
export type Request = (method: "GET" | "POST", path: string, body?: Dictionary) => Promise<Reply>;

export const buildProblems = ({ version, buildNumber, commit }: Build): string[] => {
  const problems: string[] = [];
  if (!/^\d+\.\d+\.\d+$/.test(version)) problems.push(`version must look like 4.0.0, got ${version}`);
  if (!/^\d{6}\.(0|[1-9]\d{0,3})$/.test(buildNumber)) problems.push(`build number must look like 261205.2112, got ${buildNumber}`);
  if (!/^[0-9a-f]{40}$/.test(commit)) problems.push(`commit must be a full SHA, got ${commit}`);
  return problems;
};

export const buildTagName = ({ version, buildNumber }: Build): string => `v${version}-${buildNumber}`;

const trailer = (buildNumber: string): string => `Build-Number: ${buildNumber}`;

export const buildTagMessage = ({ version, buildNumber }: Build): string =>
  `put.io ${version} (${buildNumber})\n\n${trailer(buildNumber)}`;

export const decideBuildTag = (state: TagState, build: Build): Decision => {
  const name = buildTagName(build);
  switch (state.kind) {
    case "missing":
      return { action: "create", name, message: buildTagMessage(build) };
    case "lightweight":
      return { action: "refuse", reason: `${name} exists as a lightweight tag, so it names no build` };
    case "annotated":
      if (state.name !== name || state.targetType !== "commit") {
        return { action: "refuse", reason: `${name} exists and is not a build tag for a commit` };
      }
      if (state.target !== build.commit) {
        return { action: "refuse", reason: `${name} already points at ${state.target}, not ${build.commit}` };
      }
      if (!state.message.split("\n").includes(trailer(build.buildNumber))) {
        return { action: "refuse", reason: `${name} exists and does not name build ${build.buildNumber}` };
      }
      return { action: "keep", name };
  }
};

const isDictionary = (value: unknown): value is Dictionary =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const dictionary = (value: unknown, context: string): Dictionary => {
  if (!isDictionary(value)) throw new Error(`${context} is not an object`);
  return value;
};

const text = (source: Dictionary, key: string, context: string): string => {
  const value = source[key];
  if (typeof value !== "string") throw new Error(`${context} has no ${key}`);
  return value;
};

const parsed = (reply: Reply, context: string): Dictionary => {
  try {
    return dictionary(JSON.parse(reply.text), context);
  } catch (cause) {
    throw new Error(`${context} is not a JSON object`, { cause });
  }
};

const failed = (context: string, reply: Reply): Error => new Error(`${context} failed: ${reply.status} ${reply.text.trim()}`);

export const readTag = async (request: Request, name: string): Promise<TagState> => {
  const lookup = await request("GET", `/git/ref/tags/${name}`);
  if (lookup.status === 404) return { kind: "missing" };
  if (lookup.status !== 200) throw failed(`looking up ${name}`, lookup);
  const ref = parsed(lookup, `the ref of ${name}`);
  if (text(ref, "ref", `the ref of ${name}`) !== `refs/tags/${name}`) throw new Error(`GitHub answered ${name} with another ref`);
  const object = dictionary(ref.object, `the object of ${name}`);
  if (text(object, "type", `the object of ${name}`) !== "tag") return { kind: "lightweight" };

  const fetched = await request("GET", `/git/tags/${text(object, "sha", `the object of ${name}`)}`);
  if (fetched.status !== 200) throw failed(`reading the tag object of ${name}`, fetched);
  const tag = parsed(fetched, `the tag object of ${name}`);
  const target = dictionary(tag.object, `the target of ${name}`);
  return {
    kind: "annotated",
    name: text(tag, "tag", `the tag object of ${name}`),
    targetType: text(target, "type", `the target of ${name}`),
    target: text(target, "sha", `the target of ${name}`),
    message: text(tag, "message", `the tag object of ${name}`),
  };
};

const createTag = async (request: Request, name: string, message: string, commit: string): Promise<void> => {
  const created = await request("POST", "/git/tags", { tag: name, message, object: commit, type: "commit" });
  if (created.status !== 201) throw failed(`creating the tag object of ${name}`, created);
  const sha = text(parsed(created, `the new tag object of ${name}`), "sha", `the new tag object of ${name}`);
  const ref = await request("POST", "/git/refs", { ref: `refs/tags/${name}`, sha });
  if (ref.status !== 201) throw failed(`creating refs/tags/${name}`, ref);
};

export const tagBuild = async (request: Request, build: Build): Promise<string> => {
  const problems = buildProblems(build);
  if (problems.length > 0) throw new Error(problems.join("\n"));
  const decision = decideBuildTag(await readTag(request, buildTagName(build)), build);
  switch (decision.action) {
    case "refuse":
      throw new Error(decision.reason);
    case "keep":
      return `- \`${decision.name}\` already names build ${build.buildNumber} at \`${build.commit}\``;
    case "create":
      await createTag(request, decision.name, decision.message, build.commit);
      return `- Tagged \`${decision.name}\` at \`${build.commit}\``;
  }
};

const requiredEnv = (env: Environment, name: string): string => {
  const value = env[name];
  if (!value) throw new Error(`${name} is required`);
  return value;
};

export const githubRequest = (env: Environment): Request => {
  const repository = requiredEnv(env, "GITHUB_REPOSITORY");
  if (!/^[\w.-]+\/[\w.-]+$/.test(repository)) throw new Error(`GITHUB_REPOSITORY must look like owner/name, got ${repository}`);
  const base = `${env.GITHUB_API_URL || "https://api.github.com"}/repos/${repository}`;
  const headers = {
    accept: "application/vnd.github+json",
    authorization: `Bearer ${requiredEnv(env, "GITHUB_TOKEN")}`,
    "content-type": "application/json",
    "x-github-api-version": "2022-11-28",
  };
  return async (method, path, body) => {
    const response = await fetch(`${base}${path}`, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: AbortSignal.timeout(30_000),
    });
    return { status: response.status, text: await response.text() };
  };
};

export const main = async (argv: readonly string[], env: Environment): Promise<string> => {
  const { positionals, values } = parseArgs({
    args: [...argv],
    allowPositionals: true,
    options: {
      version: { type: "string" },
      "build-number": { type: "string" },
      commit: { type: "string" },
    },
  });
  const usage = "usage: node scripts/release-tag.ts build --version X.Y.Z --build-number 261205.2112 --commit <sha>";
  const [command] = positionals;
  const { version, "build-number": buildNumber, commit } = values;
  if (command !== "build" || positionals.length !== 1 || !version || !buildNumber || !commit) throw new Error(usage);
  return tagBuild(githubRequest(env), { version, buildNumber, commit });
};

export const describeFailure = (error: unknown): string => {
  if (!(error instanceof Error)) return String(error);
  return error.cause === undefined ? error.message : `${error.message}\ncause: ${describeFailure(error.cause)}`;
};

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  try {
    console.log(await main(process.argv.slice(2), process.env));
  } catch (error) {
    console.error(describeFailure(error));
    process.exitCode = 1;
  }
}
