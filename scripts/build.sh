#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

# Debug shells compile in the iOS and tvOS test lanes. Compile
# every shell's Release branches here; no app embeds the watch app, so it builds
# as its own scheme. This checks that non-Debug code compiles, so one architecture
# and no optimizer are enough; archives optimize. CI narrows PUTIO_BUILD_SCHEMES
# to the affected shells.
read -ra scheme_platforms <<<"${PUTIO_BUILD_SCHEMES:-Putio:iOS PutioWatch:watchOS PutioNightly:iOS PutioTV:tvOS}"
probe_version=9.9.9
probe_build=42
for scheme_platform in "${scheme_platforms[@]}"; do
  started=$SECONDS
  scheme="${scheme_platform%%:*}"
  case "${scheme_platform#*:}" in
    iOS) products=build/DerivedData/Build/Products/Release-iphonesimulator ;;
    tvOS) products=build/DerivedData/Build/Products/Release-appletvsimulator ;;
    watchOS) products=build/DerivedData/Build/Products/Release-watchsimulator ;;
    *)
      printf 'build: no products directory for %s\n' "$scheme_platform" >&2
      exit 64
      ;;
  esac
  apps=("$products/$scheme.app")
  [[ "$scheme" == PutioTV || "$scheme" == PutioWatch ]] && apps=(--no-icon "${apps[@]}")
  xcodebuild build -quiet \
    -workspace Putio.xcworkspace \
    -scheme "$scheme" \
    -configuration Release \
    -destination "generic/platform=${scheme_platform#*:} Simulator" \
    -derivedDataPath build/DerivedData \
    'ARCHS=$(NATIVE_ARCH_ACTUAL)' \
    SWIFT_OPTIMIZATION_LEVEL=-Onone \
    SWIFT_COMPILATION_MODE=singlefile \
    CODE_SIGNING_ALLOWED=NO \
    MARKETING_VERSION="$probe_version" \
    CURRENT_PROJECT_VERSION="$probe_build"
  node scripts/release-metadata.ts "$probe_version" "$probe_build" "${apps[@]}"
  printf 'build: %s Release took %ss\n' "$scheme" "$((SECONDS - started))"
done
