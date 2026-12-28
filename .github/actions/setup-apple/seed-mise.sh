#!/usr/bin/env bash
set -euo pipefail

[[ ${NPM_CONFIG_REGISTRY:-} =~ ^http://zci-cache:[0-9]+/npm/$ ]] || exit 0
bin="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/bin"
[[ ! -e "$bin/mise" ]] || exit 0

version=2026.12.18
archive=f150c7a0dd4ae3fe45515fc341afba7bd783990e71a72323e80db7bd8e481e33
binary=3ba40da0d135d35a5c32813a5cbea054ef42ff3b9b9051a93fa90bd541f75ac6
url="${NPM_CONFIG_REGISTRY%/npm/}/github/jdx/mise/releases/download/v$version/mise-v$version-macos-arm64.tar.gz"
work=$(mktemp -d "$RUNNER_TEMP/mise.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
if ! curl -fsS --connect-timeout 3 --max-time 90 "$url" > archive; then
  echo "Local download unavailable; mise-action will install mise."
  exit 0
fi
echo "$archive  archive" | shasum -a 256 -c -
tar -xOzf archive mise/bin/mise > candidate
echo "$binary  candidate" | shasum -a 256 -c -
mkdir -p "$bin"
install -m 755 candidate "$bin/mise"
