#!/usr/bin/env bash
# Installs the pinned asc CLI (https://asccli.sh) into ASC_INSTALL_DIR
# (default ~/.local/bin) after checking the release asset against the SHA-256
# below. Bump the version and every checksum together from the release's
# asc_<version>_checksums.txt.
set -euo pipefail

version="7.9.0"
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) asset="asc_${version}_macOS_arm64" sha256="d7bd97ba03667244e13f282a54a8330884032d58e450b5b3d93f400bd373e74c" ;;
  Darwin-x86_64) asset="asc_${version}_macOS_amd64" sha256="bb3a6079b3b4e7986c0560d0971e1d56059874f98fd604dbcaaf2fba55bb562b" ;;
  Linux-aarch64 | Linux-arm64) asset="asc_${version}_linux_arm64" sha256="13df814602fd45c71d17bd68bbf806ca108739c7a875a4b56997b6f53a3cb935" ;;
  Linux-x86_64) asset="asc_${version}_linux_amd64" sha256="a4a9d9951650785d134def05589fefd0d7313736ab655c9e1ead7574134c7d07" ;;
  *)
    echo "no pinned asc build for $(uname -s)-$(uname -m)" >&2
    exit 1
    ;;
esac

install_dir="${ASC_INSTALL_DIR:-$HOME/.local/bin}"
download="$(mktemp -d)"
trap 'rm -rf "$download"' EXIT

curl --fail --silent --show-error --location --retry 3 \
  --output "$download/asc" \
  "https://github.com/rorkai/App-Store-Connect-CLI/releases/download/${version}/${asset}"
echo "${sha256}  $download/asc" | shasum -a 256 --check --status || {
  echo "$asset does not match its pinned SHA-256" >&2
  exit 1
}

mkdir -p "$install_dir"
install -m 0755 "$download/asc" "$install_dir/asc"

# asc version is exempt from telemetry; the variable keeps it that way if it changes.
installed="$(ASC_TELEMETRY_DISABLED=1 "$install_dir/asc" version)"
if [[ "$installed" != "$version "* ]]; then
  echo "installed asc reports $installed, expected $version" >&2
  exit 1
fi
echo "asc $version installed at $install_dir/asc"
