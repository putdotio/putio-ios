#!/bin/sh

set -eu

mise install swiftlint node

if [ "${PUTIO_PACKAGES_CACHED:-0}" = "1" ] && ls -d "$HOME"/Library/Developer/Xcode/DerivedData/Putio-*/SourcePackages/checkouts >/dev/null 2>&1; then
  exit 0
fi

xcodebuild -resolvePackageDependencies -workspace Putio.xcworkspace -scheme Putio \
  -onlyUsePackageVersionsFromResolvedFile -quiet
