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
# Verification must not replace a developer's running app or leave package
# builds, test runners, or result bundles behind.
umask 077
scratch=$(mktemp -d "${TMPDIR:-/tmp}/stashed-check.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 130' HUP INT TERM
derived="$scratch/DerivedData"

suite=${1:-all}
case "$suite" in
  all|--ui|--app|--packages|--cloud) ;;
  *) exit 2 ;;
esac
echo "==> design check"
Scripts/design-check.sh

for package in Packages/*/; do
    case "$suite:$package" in
        --app:*) continue ;;
        --cloud:Packages/FinanceCloud/) ;;
        --cloud:*|--packages:Packages/FinanceCloud/) continue ;;
    esac
    echo "==> swift test $(basename "$package")"
    if [ "$suite" = --packages ] && [ "${GITHUB_ACTIONS:-}" = true ] && [ "$package" = Packages/FinanceIntegrations/ ]; then
        # These three tests run real Vision inference. Run them on the signing Mac
        # before staging a release. All parser and cancellation tests stay here.
        echo "==> Vision inference tests run on the release Mac"
        swift test --package-path "$package" --scratch-path "$scratch/package" \
            --skip 'readsADrawnReceipt|visionDocumentReadsHistoricSparseDebitAndCreditCellsFromAScan|aTextPDFIsCheckedAgainstItsPageImages'
    else
        swift test --package-path "$package" --scratch-path "$scratch/package"
    fi
    rm -rf -- "$scratch/package"
done

case "$suite" in --packages|--cloud) exit 0 ;; esac

only="-only-testing:StashedTests"
[ "${1:-}" = "--ui" ] && only=""
echo "==> xcodebuild test ${only:-(all targets)}"
# shellcheck disable=SC2086
xcodebuild -project Stashed.xcodeproj -scheme Stashed -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$derived" $only test

echo "==> workspace lock checks"
Scripts/verify-workspace-lock.sh "$derived"
if [ "${1:-}" = "--ui" ]; then
    echo "==> Ask approval layout"
    Scripts/check-ask-layout.sh "$derived"
    echo "==> compact navigation and investment charts"
    Scripts/benchmark-navigation.sh "$derived"
else
    echo "==> Insights chart rendering"
    Scripts/benchmark-navigation.sh "$derived" "" --trends
fi
echo "All checks passed."
