#!/usr/bin/env node

import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import process from "node:process";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const SCREENSHOTS_CONFIG = join(ROOT, "Config/StoreScreenshots.json");
const CAPTIONS_CONFIG = join(ROOT, "Config/StoreCaptions.json");
const TEMPLATE = join(ROOT, "scripts/store-images/template.html");
const RENDERER = join(ROOT, "scripts/store-images.ts");
const DESIGN_TOKENS = join(ROOT, "node_modules/@putdotio/design/dist/css/tokens.css");

export const LOCK_PATH = join(ROOT, "Config/StoreImages.lock.json");
const OUTPUT_DIR = join(ROOT, "screenshots");

export const LOCALE = "en-US";

interface LockInputs {
  storeScreenshots: string;
  storeCaptions: string;
  template: string;
  renderer: string;
  designTokens: string;
}

interface Lock {
  $comment: string;
  inputs: LockInputs;
  images: Record<string, { capture: string; sha256: string }>;
}

export function storeImagePath(platform: string, deviceId: string, slot: number, id: string): string {
  return `${platform}/${LOCALE}/${deviceId}-${String(slot).padStart(2, "0")}-${id}.jpg`;
}

function sha256(data: Buffer | string): string {
  return createHash("sha256").update(data).digest("hex");
}

function semanticHash(source: string): string {
  const stripped = JSON.parse(source, (key, value) => (key.startsWith("$") ? undefined : value));
  return sha256(JSON.stringify(stripped));
}

export async function computeLock(): Promise<Lock> {
  const screenshotsSource = await readFile(SCREENSHOTS_CONFIG, "utf8");
  const captionsSource = await readFile(CAPTIONS_CONFIG, "utf8");
  const config = JSON.parse(screenshotsSource);
  const captions = JSON.parse(captionsSource);

  if (!existsSync(DESIGN_TOKENS)) {
    throw new Error(
      "@putdotio/design is not installed, so the design tokens cannot be hashed. Run pnpm install.",
    );
  }

  const images: Lock["images"] = {};

  for (const [deviceId, device] of Object.entries(config.devices) as [string, {
    platform: string;
    source: string;
    screenshots: { slot: number; id: string; capture: string }[];
  }][]) {
    for (const entry of [...device.screenshots].sort((a, b) => a.slot - b.slot)) {
      const capture = `${device.source}/${entry.capture}`;
      const absolute = join(ROOT, capture);

      if (!existsSync(absolute)) {
        throw new Error(
          `${deviceId} slot ${entry.slot}: capture not found at ${capture}. ` +
            "Update Config/StoreScreenshots.json, or run mise run store-capture.",
        );
      }

      images[storeImagePath(device.platform, deviceId, entry.slot, entry.id)] = {
        capture,
        sha256: sha256(await readFile(absolute)),
      };
    }
  }

  return {
    $comment:
      "Written by mise run store-images. Ties each committed marketing image to the capture it was rendered from, so a capture change without a re-render fails mise run verify-store-images instead of shipping stale artwork. Do not hand-edit.",
    inputs: {
      storeScreenshots: semanticHash(screenshotsSource),
      storeCaptions: semanticHash(captionsSource),
      template: sha256(await readFile(TEMPLATE)),
      renderer: sha256(await readFile(RENDERER)),
      designTokens: sha256(await readFile(DESIGN_TOKENS)),
    },
    images,
  };
}

async function verify(): Promise<void> {
  if (!existsSync(LOCK_PATH)) {
    console.error(
      "verify-store-images: Config/StoreImages.lock.json is missing.\n" +
        "  fix: Run mise run store-images and commit the result.",
    );
    process.exit(1);
  }

  const committed: Lock = JSON.parse(await readFile(LOCK_PATH, "utf8"));
  const current = await computeLock();
  const problems: string[] = [];

  for (const [name, hash] of Object.entries(current.inputs)) {
    if (committed.inputs?.[name as keyof LockInputs] !== hash) {
      problems.push(`${name} changed since the images were rendered — every image is stale`);
    }
  }

  for (const [image, entry] of Object.entries(current.images)) {
    if (!existsSync(join(OUTPUT_DIR, image))) {
      problems.push(`${image} is missing from screenshots/`);
    }

    const was = committed.images?.[image];
    if (!was) {
      problems.push(`${image} is declared by the config but absent from the lock`);
      continue;
    }
    if (was.capture !== entry.capture) {
      problems.push(`${image} now comes from ${entry.capture}, was ${was.capture}`);
      continue;
    }
    if (was.sha256 !== entry.sha256) {
      problems.push(`${image} is stale: ${entry.capture} changed since it was rendered`);
    }
  }

  for (const image of Object.keys(committed.images ?? {})) {
    if (!current.images[image]) {
      problems.push(`${image} is in the lock but no longer declared by the config`);
    }
  }

  if (problems.length > 0) {
    console.error("verify-store-images: the committed marketing images no longer match their inputs:");
    for (const problem of problems) {
      console.error(`  ${problem}`);
    }
    console.error("  fix: Run mise run store-images, review the image diff, and commit both.");
    process.exit(1);
  }

  console.log(`verify-store-images: ${Object.keys(current.images).length} images match their inputs`);
}

if (import.meta.main) {
  const command = process.argv[2];

  if (command === "verify") {
    await verify();
  } else {
    console.error(`store-images-lock: expected the 'verify' command, got '${command ?? "nothing"}'`);
    process.exit(2);
  }
}
