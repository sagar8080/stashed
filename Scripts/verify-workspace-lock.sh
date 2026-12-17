#!/bin/sh
# Verify the current Xcode Debug build without launching its app or accessing Keychain.
# Usage: Scripts/verify-workspace-lock.sh DERIVED_DATA [CLONED_SOURCE_PACKAGES]
set -eu
derived=${1:?Pass the DerivedData directory containing the current Debug build of Stashed.}
products="$derived/Build/Products/Debug"
includes="${2:-$derived/SourcePackages}/checkouts/GRDB.swift/Sources/GRDBSQLCipher/include"
app="$products/Stashed.app/Contents"
scripts=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/stashed-lock-check.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT

xcrun swiftc -swift-version 6 -parse-as-library \
    -target "$(uname -m)-apple-macos27.0" -I "$products" -F "$products" -I "$includes" \
    -Xlinker -rpath -Xlinker "$app/MacOS" -Xlinker -rpath -Xlinker "$app/Frameworks" \
    "$scripts/WorkspaceLockChecks.swift" "$scripts/LedgerPreparationChecks.swift" \
    "$scripts/StatementBatchChecks.swift" "$scripts/ReviewChecks.swift" "$scripts/ForesightChecks.swift" \
    "$scripts/../Tests/ArchiveStatementFixture.swift" "$app/MacOS/Stashed.debug.dylib" -o "$stage/check"
"$stage/check"
