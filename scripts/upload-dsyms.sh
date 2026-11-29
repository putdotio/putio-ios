#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: scripts/upload-dsyms.sh <dsym-dir> <app-name>..." >&2
  exit 64
fi
dsym_dir="$1"
shift

fail() {
  echo "::error title=Sentry dSYM upload::$1"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '### Sentry dSYM upload failed\n\n%s\n' "$1" >>"$GITHUB_STEP_SUMMARY"
  fi
  exit 1
}

[ -n "${SENTRY_AUTH_TOKEN:-}" ] || fail "SENTRY_AUTH_TOKEN is empty. Add it to the release Environment, then upload this run's dsyms artifact."
for app in "$@"; do
  [ -d "$dsym_dir/$app.app.dSYM" ] || fail "$dsym_dir has no $app.app.dSYM. Check DEBUG_INFORMATION_FORMAT for Release."
done

unset SENTRY_ORG SENTRY_PROJECT
sentry-cli debug-files upload --org putio --project ios --wait-for 600 "$dsym_dir" \
  || fail "sentry-cli could not upload $dsym_dir to Sentry putio/ios. Retry with this run's dsyms artifact."
