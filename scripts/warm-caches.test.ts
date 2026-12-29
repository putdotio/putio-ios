import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { parse } from "yaml";

type Step = Readonly<{ name?: string; with?: Readonly<Record<string, unknown>> }>;

const load = async (path: string): Promise<unknown> => parse(await readFile(new URL(`../${path}`, import.meta.url), "utf8")) as unknown;

test("the warm-up saves dependency caches under the keys and paths that CI restores", async () => {
  const warm = (await load(".github/workflows/warm-caches.yml")) as { jobs: { warm: { steps: readonly Step[] } } };
  const setup = (await load(".github/actions/setup-apple/action.yml")) as { runs: { steps: readonly Step[] } };
  const cache = (steps: readonly Step[], name: string) => {
    const step = steps.find((candidate) => candidate.name === name);
    assert.ok(step?.with, `missing step: ${name}`);
    return step.with;
  };
  for (const name of ["SwiftPM repository cache", "Tuist dependency cache"]) {
    const saved = cache(warm.jobs.warm.steps, `Restore and save ${name}`);
    assert.deepEqual(saved, cache(setup.runs.steps, `Restore and save ${name}`), name);
    assert.deepEqual(saved, cache(setup.runs.steps, `Restore ${name}`), name);
  }
});
