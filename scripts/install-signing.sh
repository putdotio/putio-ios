#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: scripts/install-signing.sh <ios|tvos|both>" >&2
  exit 64
fi
platform="$1"
: "${APPLE_DISTRIBUTION_P12:?}" "${APPLE_DISTRIBUTION_P12_PASSWORD:?}"
: "${PUTIO_DEVELOPMENT_TEAM:?}" "${RUNNER_TEMP:?}" "${GITHUB_ENV:?}"

fail() {
  echo "install-signing: $*" >&2
  exit 1
}

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "$platform" == both ]]; then
  profiles="$(node "$scripts/beta.ts" profiles ios && node "$scripts/beta.ts" profiles tvos)"
else
  profiles="$(node "$scripts/beta.ts" profiles "$platform")"
fi

umask 077
work="$(mktemp -d "$RUNNER_TEMP/signing.XXXXXX")"
trap 'rm -rf "$work"' EXIT

printf '%s' "$APPLE_DISTRIBUTION_P12" | base64 --decode >"$work/identity.p12" \
  || fail "APPLE_DISTRIBUTION_P12 is not base64"
printf '%s' "$APPLE_DISTRIBUTION_P12_PASSWORD" >"$work/identity-password"
openssl rand -hex 32 >"$work/keychain-password"

keychain="$RUNNER_TEMP/putio-signing-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}-$platform.keychain-db"
echo "PUTIO_SIGNING_KEYCHAIN=$keychain" >>"$GITHUB_ENV"
identity="$(asc signing keychain install --identity "$work/identity.p12" \
  --identity-password-file "$work/identity-password" --keychain "$keychain" \
  --keychain-password-file "$work/keychain-password" --add-to-search-list \
  --add-apple-intermediates --confirm --output json)"
certificate_sha256="$(jq -er '.certificateSha256' <<<"$identity")"
team_id="$(jq -er '.teamId' <<<"$identity")"
[ "$team_id" = "$PUTIO_DEVELOPMENT_TEAM" ] \
  || fail "the identity belongs to team $team_id, not PUTIO_DEVELOPMENT_TEAM"

exports=()
while read -r bundle_id profile_type setting; do
  listing="$work/$profile_type.json"
  [ -e "$listing" ] || asc profiles list --profile-type "$profile_type" --profile-state ACTIVE \
    --fields name,profileContent,uuid --paginate --output json >"$listing"
  profile="$work/$setting.mobileprovision"
  uuid="$(node "$scripts/check-signing-profile.ts" "$listing" "$certificate_sha256" \
    "$bundle_id" "$profile")"
  asc profiles local install --path "$profile" --output json >/dev/null
  exports+=("$setting=$uuid")
  echo "installed profile $uuid for $bundle_id"
done <<<"$profiles"

printf '%s\n' "${exports[@]}" >>"$GITHUB_ENV"
echo "installed certificate $certificate_sha256 from team $team_id"
