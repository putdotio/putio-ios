import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

import { API_URL, artworkProblems, iconProblems, LOCAL_SERVER, metadataProblems, serverProblems, tvIconProblems } from "./release-metadata.ts";

test("matching icon names cannot hide a different rendition, even beside the right one", () => {
  const icon = { type: "Icon Image", name: "AppIcon", width: 1024, digest: "charcoal" };
  const wrong = { ...icon, digest: "starfield" };
  assert.deepEqual(artworkProblems([icon], [icon], false, "Charcoal"), []);
  for (const catalog of [[wrong], [icon, wrong], [], [{ ...icon, digest: undefined }]]) {
    assert.match(artworkProblems(catalog, [icon], false, "Charcoal").join(), /AppIcon 1024px/);
  }
});

test("Starfield requires matching scenery in both TV stacks and at each scale", () => {
  const image = (name: string, width: number) => ({ type: "Image", name, width, digest: `${name}-${width}` });
  const expected = [
    ...["Front", "Scenery", "Back"].flatMap((layer) => [
      image(`App Icon/${layer}/Content`, 400), image(`App Icon/${layer}/Content`, 800),
      image(`App Icon - App Store/${layer}/Content`, 1280),
    ]),
    ...[1, 2].flatMap((scale) => [image("Top Shelf Image", 1920 * scale), image("Top Shelf Image Wide", 2320 * scale)]),
  ];
  assert.deepEqual(artworkProblems(expected, expected, true, "Starfield"), []);
  for (const layer of expected.filter((item) => item.name.includes("/Scenery/"))) {
    const wrong = expected.map((item) => item === layer ? { ...item, digest: "inverted" } : item);
    assert.match(artworkProblems(wrong, expected, true, "Starfield").join(), /Scenery/);
  }
  const missing = expected.filter((item) => !item.name.includes("/Scenery/"));
  assert.match(artworkProblems(missing, missing, true, "Starfield").join(), /incomplete/);
});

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

const withIcon = { ...built, CFBundleIcons: { CFBundlePrimaryIcon: { CFBundleIconName: "AppIcon" } } };

test("a plist that names an icon the compiled catalog holds passes", () => {
  assert.deepEqual(iconProblems(withIcon, ["AppIcon"]), []);
});

test("an app with no icon name or no compiled catalog fails", () => {
  assert.deepEqual(iconProblems(built, undefined), ["CFBundleIconName is missing", "Assets.car is missing"]);
  assert.deepEqual(iconProblems(built, ["AppIcon"]), ["CFBundleIconName is missing"]);
  assert.deepEqual(iconProblems(withIcon, undefined), ["Assets.car is missing"]);
});

test("an icon name the compiled catalog lacks fails", () => {
  assert.deepEqual(iconProblems(withIcon, ["Other"]), ['Assets.car holds no icon named "AppIcon"']);
});

const tv = {
  ...built,
  CFBundleIcons: { CFBundlePrimaryIcon: "App Icon" },
  TVTopShelfImage: { TVTopShelfPrimaryImage: "Top Shelf Image", TVTopShelfPrimaryImageWide: "Top Shelf Image Wide" },
};
const tvCatalog = [
  { type: "ImageStack", name: "App Icon" },
  { type: "Image", name: "Top Shelf Image" },
  { type: "Image", name: "Top Shelf Image Wide" },
];

test("a tvOS plist whose layered icon and Top Shelf images are compiled passes", () => {
  assert.deepEqual(tvIconProblems(tv, tvCatalog), []);
});

test("a tvOS app with no icon, no Top Shelf image, or a flat icon fails", () => {
  assert.deepEqual(tvIconProblems(built, undefined), [
    "CFBundlePrimaryIcon is missing",
    "TVTopShelfPrimaryImage is missing",
    "TVTopShelfPrimaryImageWide is missing",
    "Assets.car is missing",
  ]);
  assert.deepEqual(tvIconProblems(tv, [{ type: "Image", name: "App Icon" }, { type: "Image", name: "Top Shelf Image" }]), [
    'Assets.car holds no ImageStack named "App Icon"',
    'Assets.car holds no Image named "Top Shelf Image Wide"',
  ]);
});

test("a release talks to put.io over https and holds no local server setting", () => {
  const app = Buffer.from(`\0${API_URL}\0`);
  assert.deepEqual(serverProblems(built, new Map([["Putio", app]])), []);
  assert.deepEqual(serverProblems(built, new Map([["Putio", Buffer.from(`${API_URL}\0--${LOCAL_SERVER}`)]])), [
    "Putio holds the debug setting putio-local-server",
  ]);
  assert.deepEqual(serverProblems(built, new Map([["Putio", Buffer.from("http://api.put.io/v2")]])), [
    "no file holds https://api.put.io/v2",
  ]);
  assert.match(serverProblems({ ...built, NSAppTransportSecurity: {} }, new Map([["Putio", app]])).join(), /plain http/);
});

test("the setting still has the name that the release check looks for", () => {
  const source = readFileSync("Apps/Shared/Sources/Harness/LocalServer.swift", "utf8");
  assert.ok(source.includes(`"--${LOCAL_SERVER}"`) && source.includes(`"--${LOCAL_SERVER}-token"`));
  assert.ok(source.startsWith("#if DEBUG\n") && source.endsWith("#endif\n"));
});
