#!/bin/sh

set -eu

# shellcheck disable=SC1007
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

WORKSPACE=Putio.xcworkspace
XCCONFIG=Config/Verify.xcconfig

expected_components=""
expected_screens=""

fatal() {
    echo "record-snapshots: $*" >&2
    exit 1
}

tiers="components screens"
tier_explicit=""
scoped=""
only=""

while [ $# -gt 0 ]; do
    case "$1" in
        --tier)
            [ $# -ge 2 ] || fatal "--tier needs a value (components or screens)"
            tiers="$2"
            tier_explicit=1
            shift 2
            ;;
        --only)
            [ $# -ge 2 ] || fatal "--only needs a value"
            only="$2"
            shift 2
            ;;
        --expect-components)
            [ $# -ge 2 ] || fatal "--expect-components needs a value"
            expected_components="$2"
            shift 2
            ;;
        --expect-screens)
            [ $# -ge 2 ] || fatal "--expect-screens needs a value"
            expected_screens="$2"
            shift 2
            ;;
        -h|--help)
            cat <<'USAGE'
Records snapshot baselines, then asserts against what it wrote.

  scripts/record-snapshots.sh --expect-components N --expect-screens N
  scripts/record-snapshots.sh --tier components|screens --expect-<tier> N
  scripts/record-snapshots.sh --only <xcodebuild -only-testing identifier>

Prefer `mise run screenshots-record`, which supplies the expected counts.
USAGE
            exit 0
            ;;
        *)
            echo "record-snapshots: unknown argument '$1'" >&2
            exit 2
            ;;
    esac
done

[ -n "$tiers" ] || fatal "--tier needs a value (components or screens)"

for tier in $tiers; do
    case "$tier" in
        components|screens) ;;
        *) fatal "unknown tier '$tier' (expected components or screens)" ;;
    esac
done

if [ -n "$only" ]; then
    case "$only" in
        PutioTests/*|PutioTests) derived=components ;;
        PutioUITests/*|PutioUITests) derived=screens ;;
        *) fatal "--only must start with PutioTests or PutioUITests; got '$only'" ;;
    esac

    if [ -n "$tier_explicit" ] && [ "$tiers" != "$derived" ]; then
        fatal "--tier $tiers and --only $only disagree: that filter belongs to the $derived tier."
    fi

    tiers="$derived"

    case "$only" in
        */*) scoped=1 ;;
    esac
fi

if [ -z "$scoped" ]; then
    for tier in $tiers; do
        case "$tier" in
            components) [ -n "$expected_components" ] || fatal "an unscoped components run needs --expect-components (mise run screenshots-record supplies it)." ;;
            screens) [ -n "$expected_screens" ] || fatal "an unscoped screens run needs --expect-screens (mise run screenshots-record supplies it)." ;;
        esac
    done
fi

node scripts/sync-brand-fonts.ts --check >/dev/null 2>&1 \
    || fatal "brand fonts are missing or do not match Config/BrandFonts.json. Run mise run fonts-setup before recording."

ephemeral_id=""
if [ -n "${PUTIO_SIMULATOR_ID:-}" ]; then
    device_id="$PUTIO_SIMULATOR_ID"
    echo "Using simulator from PUTIO_SIMULATOR_ID: $device_id"
else
    device_id="$(./scripts/simctl-ephemeral-device.sh --label record)" || exit 1
    ephemeral_id="$device_id"
    echo "Using ephemeral simulator: $device_id"
fi

run_marker=""

cleanup() {
    [ -z "$run_marker" ] || rm -f "$run_marker"

    if [ -n "$ephemeral_id" ]; then
        xcrun simctl shutdown "$ephemeral_id" >/dev/null 2>&1 || true
        xcrun simctl delete "$ephemeral_id" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

destination="platform=iOS Simulator,id=$device_id"

run_tier() {
    tier="$1"

    case "$tier" in
        components)
            scheme=Putio
            bundle=build/verify.xcresult
            snapshots=PutioTests/__Snapshots__
            expected=$expected_components
            ;;
        screens)
            scheme=PutioE2E
            bundle=build/e2e-simulator.xcresult
            snapshots=PutioUITests/__Snapshots__
            expected=$expected_screens
            ;;
    esac

    set --
    if [ -n "$only" ]; then
        set -- "-only-testing:$only"
    fi

    echo
    echo "== $tier: building $scheme"
    xcodebuild -workspace "$WORKSPACE" -scheme "$scheme" -configuration Debug \
        -xcconfig "$XCCONFIG" -destination "$destination" build-for-testing -quiet

    echo "== $tier: recording${only:+ ($only)}"
    run_marker="$(mktemp)"
    rm -rf "$bundle"
    TEST_RUNNER_PUTIO_RECORD_SNAPSHOTS=1 xcodebuild -workspace "$WORKSPACE" -scheme "$scheme" \
        -configuration Debug -xcconfig "$XCCONFIG" -destination "$destination" \
        test-without-building -resultBundlePath "$bundle" "$@" -quiet || true

    [ -d "$bundle" ] || fatal "$tier produced no result bundle; the run failed before testing."

    results="$(mktemp)"
    xcrun xcresulttool get test-results tests --path "$bundle" > "$results" \
        || fatal "$tier result bundle could not be read."
    node scripts/verify-snapshot-recording.ts < "$results" \
        || fatal "$tier had failures beyond record-mode snapshot assertions; baselines may be incomplete."

    written="$(find "$snapshots" -name '*.png' -newer "$run_marker" 2>/dev/null | head -1)"
    [ -n "$written" ] || fatal "$tier recorded no baselines${only:+ for --only $only}. The filter matched no snapshot test; check the identifier."

    if [ -z "$scoped" ]; then
        stale="$(find "$snapshots" -name '*.png' ! -newer "$run_marker" 2>/dev/null)"
        if [ -n "$stale" ]; then
            echo "record-snapshots: $tier left baselines this run did not write:" >&2
            echo "$stale" >&2
            fatal "A snapshot test was renamed or deleted. Remove the orphans and update the expected counts in mise.toml."
        fi

        count="$(find "$snapshots" -name '*.png' 2>/dev/null | wc -l | tr -d ' ')"
        if [ "$count" -ne "$expected" ]; then
            echo "record-snapshots: $tier wrote $count baselines, expected $expected." >&2
            fatal "If you intentionally added or removed snapshot tests, update the expected counts in mise.toml."
        fi
        echo "== $tier: recorded $count baselines under $snapshots/"
    else
        echo "== $tier: recorded a scoped subset under $snapshots/ (count and orphan checks skipped; run the full target before committing)"
    fi

    echo "== $tier: asserting"
    rm -rf "$bundle"
    TEST_RUNNER_PUTIO_RECORD_SNAPSHOTS=0 xcodebuild -workspace "$WORKSPACE" -scheme "$scheme" \
        -configuration Debug -xcconfig "$XCCONFIG" -destination "$destination" \
        test-without-building -resultBundlePath "$bundle" "$@" -quiet \
        || fatal "$tier failed to assert against the baselines it just recorded. See $bundle."
}

for tier in $tiers; do
    run_tier "$tier"
done

echo
echo "Recorded and asserted: $tiers${only:+ ($only)}"
echo "Review the image diff and commit deliberately."
