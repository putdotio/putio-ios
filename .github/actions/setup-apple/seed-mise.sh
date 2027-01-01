#!/usr/bin/env bash
set -euo pipefail

[[ ${NPM_CONFIG_REGISTRY:-} =~ ^http://zci-cache:[0-9]+/npm/$ ]] || exit 0
bin="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/bin"
[[ ! -e "$bin/mise" ]] || exit 0

action="${BASH_SOURCE[0]%/*}/toolchain/action.yml"
version="$(sed -n 's/^[[:space:]]*version: "\([^"]*\)"$/\1/p' "$action" | head -1)"
[[ -n "$version" ]] || { echo "no mise version in the Apple toolchain action" >&2; exit 1; }
archive=05b0019c653bd3b1581c964a002a3c9719c8010d4b0d478df74658aad9e59d2c
binary=69a8f8d4fa69a53dfda560532c09bc9247bbbdcd2a866ab174ba3438bd33994b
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
