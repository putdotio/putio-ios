#!/bin/sh

set -eu

# shellcheck disable=SC1007
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

if git ls-files | grep -iE '\.(otf|ttf|ttc)$'; then
    echo "verify-fast: licensed font binaries must never be committed (see CONTRIBUTING.md)." >&2
    exit 1
fi

if git grep -nE '^[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*import[[:space:]]+([a-z]+[[:space:]]+)?Sentry([.[:space:]]|$)' -- 'Putio/*.swift' ':(exclude)Putio/Common/Telemetry/*'; then
    echo "verify-fast: import Sentry only in Putio/Common/Telemetry; report through SentryTelemetry." >&2
    exit 1
fi

if git grep -nE '^[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*import[[:space:]]+([a-z]+[[:space:]]+)?PostHog([.[:space:]]|$)' -- 'Putio/*.swift' ':(exclude)Putio/Common/Analytics/*'; then
    echo "verify-fast: import PostHog only in Putio/Common/Analytics; capture through ProductAnalytics." >&2
    exit 1
fi

if ! grep -qE '^PUTIO_POSTHOG_TOKEN = phc_[A-Za-z0-9]{20,64}( //.*)?$' Config/Release.xcconfig; then
    echo "verify-fast: Config/Release.xcconfig needs PostHog's public project token (phc_...)." >&2
    exit 1
fi

plutil -lint Putio/PrivacyInfo.xcprivacy
plutil -lint Putio/en.lproj/*.strings

if grep -nE '\$[({]' Putio/en.lproj/*.strings; then
    echo "verify-fast: .strings files are not build-setting expanded; write the literal text." >&2
    exit 1
fi

xcodebuild -list -workspace Putio.xcworkspace -disableAutomaticPackageResolution
