#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

if [ "$#" -ne 4 ]; then
  echo "usage: scripts/beta-archive.sh <ios|tvos> <marketing-version> <build-number> <output-dir>" >&2
  exit 64
fi
platform="$1"
version="$2"
build_number="$3"
output="$4"

settings="$(node scripts/beta.ts xcodebuild-arguments "$platform" "$version" "$build_number")"
arguments=()
while IFS= read -r argument; do
  arguments+=("$argument")
done <<<"$settings"
node scripts/beta.ts check-fonts

if [[ "${PUTIO_BETA_PREPARED:-}" != 1 ]]; then
  pnpm install --frozen-lockfile
  ./scripts/generate.sh
fi

rm -rf "$output"
mkdir -p "$output"
archive="$output/Putio.xcarchive"
env -u XCODE_XCCONFIG_FILE xcodebuild archive -quiet \
  -workspace Putio.xcworkspace \
  -configuration Release \
  -archivePath "$archive" \
  -derivedDataPath "$output/DerivedData" \
  "${arguments[@]}"
node scripts/beta.ts validate "$platform" "$version" "$build_number" "$archive"
cp -R "$archive/dSYMs" "$output/dSYMs"

if [[ "${PUTIO_BETA_UNSIGNED:-}" == 1 ]]; then
  echo "beta: unsigned $platform archive validated at $archive; nothing exported"
  exit 0
fi

node scripts/beta.ts export-options "$platform" >"$output/ExportOptions.plist"
plutil -lint "$output/ExportOptions.plist" >/dev/null
node scripts/beta.ts validate-export "$output/ExportOptions.plist"
xcodebuild -exportArchive -quiet \
  -archivePath "$archive" \
  -exportOptionsPlist "$output/ExportOptions.plist" \
  -exportPath "$output/export"

shopt -s nullglob
ipas=("$output"/export/*.ipa)
[ "${#ipas[@]}" -eq 1 ] || {
  echo "expected one exported IPA, found ${#ipas[@]}" >&2
  exit 1
}
cp "${ipas[0]}" "$output/$platform.ipa"
echo "beta: archived $platform $version ($build_number) to $output/$platform.ipa"
