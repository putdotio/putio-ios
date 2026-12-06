import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

type Environment = Readonly<Record<string, string | undefined>>;
type Dictionary = Readonly<Record<string, unknown>>;

export type Upload = Readonly<{ version: string; buildNumber: string }>;
export type Build = Upload & Readonly<{ commit: string }>;

export type TagState =
  | Readonly<{ kind: "missing" }>
  | Readonly<{ kind: "lightweight" }>
  | Readonly<{ kind: "annotated"; name: string; targetType: string; target: string; message: string }>;

export type Decision =
  | Readonly<{ action: "create"; name: string; message: string }>
  | Readonly<{ action: "keep"; name: string }>
  | Readonly<{ action: "refuse"; reason: string }>;

export type VersionDecision =
  | Decision
  | Readonly<{ action: "move"; name: string; message: string; from: string; fromBuild: string }>;

type Reply = Readonly<{ status: number; text: string }>;
export type Request = (method: "GET" | "POST" | "PATCH", path: string, body?: Dictionary) => Promise<Reply>;

const buildNumberPattern = /^\d{6}\.(0|[1-9]\d{0,3})$/;

export const uploadProblems = ({ version, buildNumber }: Upload): string[] => {
  const problems: string[] = [];
  if (!/^\d+\.\d+\.\d+$/.test(version)) problems.push(`version must look like 4.0.0, got ${version}`);
  if (!buildNumberPattern.test(buildNumber)) problems.push(`build number must look like 261205.2112, got ${buildNumber}`);
  return problems;
};

export const buildProblems = (build: Build): string[] => {
  const problems = uploadProblems(build);
  if (!/^[0-9a-f]{40}$/.test(build.commit)) problems.push(`commit must be a full SHA, got ${build.commit}`);
  return problems;
};

export const buildTagName = ({ version, buildNumber }: Upload): string => `v${version}-${buildNumber}`;
export const versionTagName = ({ version }: Upload): string => `v${version}`;

const trailerKey = "Build-Number: ";
const trailer = (buildNumber: string): string => `${trailerKey}${buildNumber}`;

export const buildTagMessage = ({ version, buildNumber }: Upload): string =>
  `put.io ${version} (${buildNumber})\n\n${trailer(buildNumber)}`;

const versionTagTitle = ({ version }: Upload): string => `put.io ${version}`;

export const versionTagMessage = (upload: Upload): string => `${versionTagTitle(upload)}\n\n${trailer(upload.buildNumber)}`;

const isBuildTagMessage = (message: string, upload: Upload): boolean => message.trimEnd() === buildTagMessage(upload);

const versionTagBuild = (message: string, upload: Upload): string | undefined => {
  const [title, blank, last, ...rest] = message.trimEnd().split("\n");
  if (title !== versionTagTitle(upload) || blank !== "" || last === undefined || rest.length > 0) return undefined;
  if (!last.startsWith(trailerKey)) return undefined;
  const buildNumber = last.slice(trailerKey.length);
  return buildNumberPattern.test(buildNumber) ? buildNumber : undefined;
};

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
      if (!isBuildTagMessage(state.message, build)) {
        return { action: "refuse", reason: `${name} exists and does not name build ${build.buildNumber}` };
      }
      return { action: "keep", name };
  }
};

export const buildTagCommit = (state: TagState, upload: Upload): string => {
  const name = buildTagName(upload);
  switch (state.kind) {
    case "missing":
      throw new Error(`${name} does not exist; Beta creates it after both apps upload`);
    case "lightweight":
      throw new Error(`${name} is a lightweight tag, so it names no build`);
    case "annotated":
      if (state.name !== name || state.targetType !== "commit" || !/^[0-9a-f]{40}$/.test(state.target)) {
        throw new Error(`${name} is not the tag Beta creates for a commit`);
      }
      if (!isBuildTagMessage(state.message, upload)) throw new Error(`${name} does not name build ${upload.buildNumber}`);
      return state.target;
  }
};

export const decideVersionTag = (state: TagState, build: Build): VersionDecision => {
  const name = versionTagName(build);
  const message = versionTagMessage(build);
  switch (state.kind) {
    case "missing":
      return { action: "create", name, message };
    case "lightweight":
      return { action: "refuse", reason: `${name} exists as a lightweight tag, so Submit did not make it` };
    case "annotated": {
      const fromBuild = versionTagBuild(state.message, build);
      if (state.name !== name || state.targetType !== "commit" || fromBuild === undefined) {
        return { action: "refuse", reason: `${name} exists and is not the tag Submit creates for a commit` };
      }
      if (state.target === build.commit && fromBuild === build.buildNumber) return { action: "keep", name };
      return { action: "move", name, message, from: state.target, fromBuild };
    }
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

const createTagObject = async (request: Request, name: string, message: string, commit: string): Promise<string> => {
  const created = await request("POST", "/git/tags", { tag: name, message, object: commit, type: "commit" });
  if (created.status !== 201) throw failed(`creating the tag object of ${name}`, created);
  return text(parsed(created, `the new tag object of ${name}`), "sha", `the new tag object of ${name}`);
};

const createTag = async (request: Request, name: string, message: string, commit: string): Promise<void> => {
  const sha = await createTagObject(request, name, message, commit);
  const ref = await request("POST", "/git/refs", { ref: `refs/tags/${name}`, sha });
  if (ref.status !== 201) throw failed(`creating refs/tags/${name}`, ref);
};

const moveTag = async (request: Request, name: string, message: string, commit: string): Promise<void> => {
  const sha = await createTagObject(request, name, message, commit);
  const ref = await request("PATCH", `/git/refs/tags/${name}`, { sha, force: true });
  if (ref.status !== 200) throw failed(`moving refs/tags/${name}`, ref);
};

const requireOnProtectedBranch = async (request: Request, commit: string, branch: string, name: string): Promise<void> => {
  if (!/^[\w.-]+$/.test(branch)) throw new Error(`branch must be a plain branch name, got ${branch}`);
  const fetched = await request("GET", `/branches/${branch}`);
  if (fetched.status !== 200) throw failed(`reading the branch ${branch}`, fetched);
  const details = parsed(fetched, `the branch ${branch}`);
  if (details.protected !== true) throw new Error(`${branch} is not protected, so it vouches for no commit`);
  const head = text(dictionary(details.commit, `the head of ${branch}`), "sha", `the head of ${branch}`);
  if (!/^[0-9a-f]{40}$/.test(head)) throw new Error(`the head of ${branch} is not a full SHA`);
  const compared = await request("GET", `/compare/${commit}...${head}?per_page=1`);
  if (compared.status !== 200) throw failed(`comparing ${commit} with ${branch}`, compared);
  const status = text(parsed(compared, `the comparison with ${branch}`), "status", `the comparison with ${branch}`);
  if (status !== "ahead" && status !== "identical") {
    throw new Error(`${name} points at ${commit}, which is not on protected ${branch} (${status} from ${head})`);
  }
};

export const requireBuildTag = async (request: Request, upload: Upload, branch: string): Promise<string> => {
  const problems = uploadProblems(upload);
  if (problems.length > 0) throw new Error(problems.join("\n"));
  const name = buildTagName(upload);
  const commit = buildTagCommit(await readTag(request, name), upload);
  await requireOnProtectedBranch(request, commit, branch, name);
  return commit;
};

export const tagVersion = async (request: Request, upload: Upload, branch: string): Promise<string> => {
  const commit = await requireBuildTag(request, upload, branch);
  const build = { ...upload, commit };
  const decision = decideVersionTag(await readTag(request, versionTagName(upload)), build);
  switch (decision.action) {
    case "refuse":
      throw new Error(decision.reason);
    case "keep":
      return `- \`${decision.name}\` already names build ${upload.buildNumber} at \`${commit}\``;
    case "create":
      await createTag(request, decision.name, decision.message, commit);
      return `- Tagged \`${decision.name}\` at \`${commit}\` (build ${upload.buildNumber})`;
    case "move":
      await moveTag(request, decision.name, decision.message, commit);
      return `- Moved \`${decision.name}\` from build ${decision.fromBuild} at \`${decision.from}\` to build ${upload.buildNumber} at \`${commit}\``;
  }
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
      branch: { type: "string" },
    },
  });
  const usage = [
    "usage: node scripts/release-tag.ts build --version X.Y.Z --build-number 261205.2112 --commit <sha>",
    "       node scripts/release-tag.ts <require-build|version> --version X.Y.Z --build-number 261205.2112 --branch main",
  ].join("\n");
  const [command] = positionals;
  const { version, "build-number": buildNumber, commit, branch } = values;
  if (positionals.length !== 1 || !version || !buildNumber) throw new Error(usage);
  switch (command) {
    case "build":
      if (!commit || branch !== undefined) throw new Error(usage);
      return tagBuild(githubRequest(env), { version, buildNumber, commit });
    case "require-build": {
      if (!branch || commit !== undefined) throw new Error(usage);
      const found = await requireBuildTag(githubRequest(env), { version, buildNumber }, branch);
      return `- \`${buildTagName({ version, buildNumber })}\` names build ${buildNumber} at \`${found}\` on protected \`${branch}\``;
    }
    case "version":
      if (!branch || commit !== undefined) throw new Error(usage);
      return tagVersion(githubRequest(env), { version, buildNumber }, branch);
    default:
      throw new Error(usage);
  }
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
