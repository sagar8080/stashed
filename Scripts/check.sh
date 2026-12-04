#!/bin/sh
# Run the same checks as CI. Pass --ui to include the interface tests, which need
# a logged-in desktop that allows Xcode UI automation.
# Usage: Scripts/check.sh [--ui]
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
derived="$root/build/DerivedData"

echo "==> design check"
Scripts/design-check.sh

for package in Packages/*/; do
    echo "==> swift test $(basename "$package")"
    swift test --package-path "$package"
done

only="-only-testing:StashedTests"
[ "${1:-}" = "--ui" ] && only=""
echo "==> xcodebuild test ${only:-(all targets)}"
# shellcheck disable=SC2086
xcodebuild -project Stashed.xcodeproj -scheme Stashed -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$derived" $only test

echo "==> workspace lock checks"
Scripts/verify-workspace-lock.sh "$derived"
echo "All checks passed."
