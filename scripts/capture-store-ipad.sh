#!/bin/sh

set -eu

# shellcheck disable=SC1007
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

WORKSPACE=Putio.xcworkspace
SCHEME=PutioE2E
XCCONFIG=Config/Verify.xcconfig
BUNDLE=build/store-capture-ipad.xcresult
DEVICE=ipad-13
CAPTURES="PutioUITests/__Captures__/$DEVICE"
DEVICE_TYPE=com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB

TESTS="PutioUITests/ScreenshotWalkUITests/testMainScreensScreenshotWalk
PutioUITests/ScreenshotWalkUITests/testVideoPlayerScreenshotWalk"

fatal() {
    echo "capture-store-ipad: $*" >&2
    exit 1
}

node scripts/sync-brand-fonts.ts --check >/dev/null 2>&1 \
    || fatal "brand fonts are missing or do not match Config/BrandFonts.json. Run mise run fonts-setup first."

device_id="$(./scripts/simctl-ephemeral-device.sh --label store-ipad --device-type "$DEVICE_TYPE")" || exit 1
echo "Using ephemeral iPad: $device_id"

cleanup() {
    xcrun simctl shutdown "$device_id" >/dev/null 2>&1 || true
    xcrun simctl delete "$device_id" >/dev/null 2>&1 || true
}
trap cleanup EXIT

destination="platform=iOS Simulator,id=$device_id"

set --
for test in $TESTS; do
    set -- "$@" "-only-testing:$test"
done

echo "== building $SCHEME for iPad"
xcodebuild -workspace "$WORKSPACE" -scheme "$SCHEME" -configuration Debug \
    -xcconfig "$XCCONFIG" -destination "$destination" build-for-testing -quiet

echo "== capturing into $CAPTURES/"
rm -rf "$BUNDLE" "$CAPTURES"
mkdir -p "$CAPTURES"
TEST_RUNNER_PUTIO_RECORD_SNAPSHOTS=1 \
TEST_RUNNER_PUTIO_SNAPSHOT_DIR="$ROOT/$CAPTURES" \
    xcodebuild -workspace "$WORKSPACE" -scheme "$SCHEME" -configuration Debug \
    -xcconfig "$XCCONFIG" -destination "$destination" \
    test-without-building -resultBundlePath "$BUNDLE" "$@" -quiet || true

[ -d "$BUNDLE" ] || fatal "the run produced no result bundle; it failed before testing."

xcrun xcresulttool get test-results tests --path "$BUNDLE" | node scripts/verify-snapshot-recording.ts \
    || fatal "the walk had failures beyond record-mode snapshot assertions. See $BUNDLE."

[ -n "$(find "$CAPTURES" -name '*.png' 2>/dev/null | head -1)" ] \
    || fatal "no captures were written. Check the -only-testing: identifiers in this script."

node -e '
  const { readdirSync, readFileSync, unlinkSync } = require("node:fs");
  const { join } = require("node:path");
  const [dir, device] = process.argv.slice(1);
  const key = (object, name) => {
    if (!Object.hasOwn(object, name)) throw new Error(`key not found: ${JSON.stringify(name)}`);
    return object[name];
  };
  const config = JSON.parse(readFileSync("Config/StoreScreenshots.json", "utf8"));
  const wanted = key(key(key(config, "devices"), device), "screenshots").map((slot) => key(slot, "baseline"));
  for (const name of readdirSync(dir).filter((name) => name.endsWith(".png") && !name.startsWith(".")).sort()) {
    if (wanted.includes(name)) continue;
    console.log(`  dropping ${name} (captured by the walk, not in the ${device} store set)`);
    unlinkSync(join(dir, name));
  }
' "$CAPTURES" "$DEVICE"

node scripts/store-screenshots.ts --check

echo
echo "Captured $(find "$CAPTURES" -name '*.png' | wc -l | tr -d ' ') iPad screenshots under $CAPTURES/"
echo "Next: mise run store-images, then review the image diff and commit."
