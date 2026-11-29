import assert from "node:assert/strict";
import test from "node:test";

import { metadataProblems } from "./release-metadata.ts";

const expected = { version: "9.9.9", build: "42" };
const built = {
  CFBundleShortVersionString: "9.9.9",
  CFBundleVersion: "42",
  ITSAppUsesNonExemptEncryption: false,
};

test("a plist that follows the build's version and declares exempt encryption passes", () => {
  assert.deepEqual(metadataProblems(built, expected), []);
});

test("literal versions that ignore the build's override fail", () => {
  assert.deepEqual(metadataProblems({ ...built, CFBundleShortVersionString: "1.0", CFBundleVersion: "1" }, expected), [
    'CFBundleShortVersionString is "1.0"; the build set MARKETING_VERSION=9.9.9',
    'CFBundleVersion is "1"; the build set CURRENT_PROJECT_VERSION=42',
  ]);
});

test("a missing or non-false encryption key fails", () => {
  const { ITSAppUsesNonExemptEncryption: _, ...withoutKey } = built;
  assert.deepEqual(metadataProblems(withoutKey, expected), ["ITSAppUsesNonExemptEncryption is missing"]);
  assert.deepEqual(metadataProblems({ ...built, ITSAppUsesNonExemptEncryption: true }, expected), [
    "ITSAppUsesNonExemptEncryption is true; expected false",
  ]);
});

test("a plist that is not a dictionary fails", () => {
  assert.deepEqual(metadataProblems(null, expected), ["Info.plist is not a dictionary"]);
});
