#!/usr/bin/env bash
set -euo pipefail

tag="v$VERSION"
message="$(printf 'put.io %s\n\nBuild-Number: %s\nArtwork: Charcoal\nSource: %s' "$VERSION" "$BUILD_NUMBER" "$SHA")"
if ref="$(gh api "repos/$GITHUB_REPOSITORY/git/ref/tags/$tag" 2>/dev/null)"; then
  if [ "$(jq -r .object.type <<< "$ref")" != tag ]; then
    echo "$tag already exists without a build number" >&2
    exit 1
  fi
  existing="$(gh api "repos/$GITHUB_REPOSITORY/git/tags/$(jq -er .object.sha <<< "$ref")")"
  if [ "$(jq -r .object.type <<< "$existing")" != commit ] \
    || [ "$(jq -r .object.sha <<< "$existing")" != "$SHA" ] \
    || [ "$(jq -r .message <<< "$existing")" != "$message" ]; then
    echo "$tag already exists for another commit or build" >&2
    exit 1
  fi
elif [ "$(jq -r .status <<< "$ref" 2>/dev/null)" = 404 ]; then
  object="$(gh api --method POST "repos/$GITHUB_REPOSITORY/git/tags" -f tag="$tag" -f object="$SHA" -f type=commit \
    -f message="$message" | jq -er .sha)"
  gh api --method POST "repos/$GITHUB_REPOSITORY/git/refs" -f ref="refs/tags/$tag" -f sha="$object" > /dev/null
else
  echo "could not look up $tag" >&2
  exit 1
fi
echo "- Tagged \`$tag\` at \`$SHA\` (build $BUILD_NUMBER)" >> "$GITHUB_STEP_SUMMARY"
