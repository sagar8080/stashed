#!/bin/bash
# Run Scripts/build-release.sh first. Reuse only optimized object files and modules.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
stage=$(mktemp -d "${TMPDIR:-/tmp}/stashed-intake.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
derived="${STASHED_DERIVED:-$PWD/build/ReleaseDerived}"
p="$derived/Build/Products/Release"
xcrun swiftc -swift-version 6 -O -parse-as-library -target arm64-apple-macos27.0 -I "$p" -F "$p" \
    -I "$derived/SourcePackages/checkouts/GRDB.swift/Sources/GRDBSQLCipher/include" \
    -Xlinker -rpath -Xlinker "$p" -framework SQLCipher \
    Scripts/MeasureIntake.swift Scripts/CrashCheck.swift App/Features/Overview/OverviewReport.swift \
    "$p"/{FinanceCore,FinanceIntegrations,FinanceStorage,GRDB,GRDBSQLCipher}.o -o "$stage/check"
(
    cd "$stage"
    result=0
    ./check interrupt || result=$?
    [[ $result == 79 ]]
    ./check recover
)
if [[ ${1:-} == --recovery-only ]]; then exit 0; fi
for count in 1 12; do
    for ((i=0; i<30; i++)); do "$stage/check" "$count" 1; done > "$stage/cold"
    "$stage/check" "$count" 31 > "$stage/warm"
    for mode in cold warm; do
        LC_ALL=C sort -n "$stage/$mode" | awk -v n="$count" -v mode="$mode" \
            'NR==29 {p=$1} END {if (NR!=30) exit 1; printf "%s, %d file(s), 30 runs, p95 %.1f ms\n", mode, n, p}'
    done
done
