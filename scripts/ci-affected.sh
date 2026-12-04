#!/bin/sh

set -eu

app=false
tooling=false

while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in
    *.md | LICENSE | docs/* | .github/ISSUE_TEMPLATE/* | .github/workflows/e2e-simulator.yml) ;;
    mise.toml | .github/workflows/ci.yml | .github/actions/* | scripts/ci-affected.sh | scripts/sync-*.ts | \
        PutioTests/__Snapshots__/* | PutioUITests/__Snapshots__/* | PutioUITests/__Captures__/*)
        app=true
        tooling=true
        ;;
    .github/workflows/beta.yml | .github/workflows/release.yml | .github/workflows/screenshots.yml | \
        .github/workflows/submit.yml | .github/workflows/delivery-ref.yml | .github/workflows/signing-check.yml | \
        scripts/*.ts | scripts/store-images/* | scripts/install-asc.sh | scripts/install-signing.sh | \
        scripts/archive-ios.sh | scripts/upload-dsyms.sh | scripts/build-number.sh | scripts/check-embedded-frameworks.sh | \
        package.json | pnpm-lock.yaml | pnpm-workspace.yaml | tsconfig.json | \
        Config/Store*.json | Config/AppStore.json | screenshots/* | metadata/*) tooling=true ;;
    *) app=true ;;
    esac
done

echo "app=$app"
echo "tooling=$tooling"
