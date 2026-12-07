#!/bin/sh

set -eu

# shellcheck disable=SC1007
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

WORKSPACE=Putio.xcworkspace
XCCONFIG=Config/Verify.xcconfig

scheme=""
bundle=""
label=""
workers=""
filters=""
skip_build=0

fatal() {
    echo "xcodebuild-test: $*" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --scheme)
            [ $# -ge 2 ] || fatal "--scheme needs a value"
            scheme="$2"
            shift 2
            ;;
        --result-bundle)
            [ $# -ge 2 ] || fatal "--result-bundle needs a value"
            bundle="$2"
            shift 2
            ;;
        --label)
            [ $# -ge 2 ] || fatal "--label needs a value"
            label="$2"
            shift 2
            ;;
        --parallel-workers)
            [ $# -ge 2 ] || fatal "--parallel-workers needs a value"
            workers="$2"
            shift 2
            ;;
        --only-testing)
            [ $# -ge 2 ] || fatal "--only-testing needs a value"
            filters="$filters
-only-testing:$2"
            shift 2
            ;;
        --skip-testing)
            [ $# -ge 2 ] || fatal "--skip-testing needs a value"
            filters="$filters
-skip-testing:$2"
            shift 2
            ;;
        --skip-build)
            skip_build=1
            shift
            ;;
        -h|--help)
            cat <<'USAGE'
Builds one test scheme and runs it on an ephemeral iPhone simulator.

  scripts/xcodebuild-test.sh --scheme <scheme> --result-bundle <path.xcresult> --label <label>
      [--parallel-workers N] [--only-testing <id>]... [--skip-testing <id>]... [--skip-build]

PUTIO_SIMULATOR_ID targets an existing device, which is never deleted.
USAGE
            exit 0
            ;;
        *)
            echo "xcodebuild-test: unknown argument '$1'" >&2
            exit 2
            ;;
    esac
done

[ -n "$scheme" ] || fatal "--scheme is required"
[ -n "$bundle" ] || fatal "--result-bundle is required"
[ -n "$label" ] || fatal "--label is required"
case "$workers" in
    "") ;;
    0* | *[!0-9]*) fatal "--parallel-workers must be a positive integer; got '$workers'" ;;
    1) workers="" ;;
    *)
        min_parallel_ram_bytes=12884901888
        mem_bytes="$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null || echo 0)"
        case "$mem_bytes" in
            *[!0-9]*|"") mem_bytes=0 ;;
        esac
        if [ "$mem_bytes" -lt "$min_parallel_ram_bytes" ]; then
            echo "xcodebuild-test: capping --parallel-workers $workers to serial on <12 GiB host (hw.memsize=$mem_bytes)" >&2
            workers=""
        fi
        ;;
esac

case "$bundle" in
    *.xcresult) ;;
    *) fatal "--result-bundle must name a .xcresult path; got '$bundle'" ;;
esac
case "$bundle" in
    /*|~*) fatal "--result-bundle must be relative to the repo; got '$bundle'" ;;
    *..*) fatal "--result-bundle must not traverse upward; got '$bundle'" ;;
esac

if [ "$skip_build" = 1 ]; then
    if ! ls "$HOME"/Library/Developer/Xcode/DerivedData/Putio-*/Build/Products/"${scheme}"_*.xctestrun >/dev/null 2>&1; then
        fatal "--skip-build requires existing build-for-testing products for scheme '$scheme'"
    fi
fi

ephemeral_id=""
boot_pid=""
cleanup() {
    status=$?
    trap - EXIT INT TERM
    if [ -n "$boot_pid" ]; then
        kill "$boot_pid" 2>/dev/null || true
        wait "$boot_pid" 2>/dev/null || true
    fi
    if [ -n "$ephemeral_id" ]; then
        xcrun simctl shutdown "$ephemeral_id" >/dev/null 2>&1 || true
        xcrun simctl delete "$ephemeral_id" >/dev/null 2>&1 || true
    fi
    exit "$status"
}
trap cleanup EXIT INT TERM

if [ -n "${PUTIO_SIMULATOR_ID:-}" ]; then
    device_id="$PUTIO_SIMULATOR_ID"
    echo "Using simulator from PUTIO_SIMULATOR_ID: $device_id"
else
    device_id="$(./scripts/simctl-ephemeral-device.sh --label "$label" --no-boot)" || exit 1
    ephemeral_id="$device_id"
    echo "Using ephemeral simulator: $device_id"
    if [ -z "$workers" ]; then
        ./scripts/simctl-ephemeral-device.sh --boot "$device_id" &
        boot_pid=$!
    fi
fi

destination="platform=iOS Simulator,id=$device_id"
echo "Using iPhone simulator destination: $destination"

rm -rf "$bundle"
if [ "$skip_build" = 0 ]; then
    set -- -workspace "$WORKSPACE" -scheme "$scheme" -configuration Debug \
        -xcconfig "$XCCONFIG" -destination "$destination" -onlyUsePackageVersionsFromResolvedFile
    if [ "${PUTIO_PACKAGES_CACHED:-0}" = "1" ]; then
        set -- "$@" -disableAutomaticPackageResolution -skipPackageUpdates
    fi
    if [ "${PUTIO_SKIP_SWIFTLINT:-0}" = "1" ]; then
        set -- "$@" PUTIO_SKIP_SWIFTLINT=1
    fi
    xcodebuild "$@" build-for-testing -quiet
fi

if [ -n "$boot_pid" ]; then
    wait "$boot_pid" || fatal "booting $device_id failed"
    boot_pid=""
fi

set -- -collect-test-diagnostics never -enableCodeCoverage NO \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 120 \
    -maximum-test-execution-time-allowance 300
if [ -n "$workers" ]; then
    set -- "$@" -parallel-testing-enabled YES -parallel-testing-worker-count "$workers"
else
    set -- "$@" -parallel-testing-enabled NO
fi
if [ "${PUTIO_PACKAGES_CACHED:-0}" = "1" ]; then
    set -- "$@" -disableAutomaticPackageResolution -skipPackageUpdates
fi
set -f
old_ifs=$IFS
IFS='
'
for filter in $filters; do
    set -- "$@" "$filter"
done
IFS=$old_ifs
set +f

echo "Test results will be written to $bundle"
TEST_RUNNER_PUTIO_RECORD_SNAPSHOTS="${PUTIO_RECORD_SNAPSHOTS:-0}" \
    xcodebuild -workspace "$WORKSPACE" -scheme "$scheme" -configuration Debug \
    -xcconfig "$XCCONFIG" -destination "$destination" test-without-building \
    -resultBundlePath "$bundle" "$@" -quiet
