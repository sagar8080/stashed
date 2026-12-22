#!/bin/sh
# Run against a local Xcode Debug build on a logged-in Mac.
set -eu
umask 077
derived=${1:?Pass the Xcode DerivedData directory containing the current Debug build}
products="$derived/Build/Products/Debug"
includes="${2:-$derived/SourcePackages}/checkouts/GRDB.swift/Sources/GRDBSQLCipher/include"
app="$products/Stashed.app/Contents"
scripts=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/stashed-navigation.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library -D NAVIGATION_PROBE \
    -target "$(uname -m)-apple-macos27.0" -I "$products" -F "$products" -I "$includes" \
    -Xlinker -rpath -Xlinker "$app/MacOS" -Xlinker -rpath -Xlinker "$app/Frameworks" \
    "$scripts/LedgerPreparationChecks.swift" "$scripts/NavigationProbe.swift" \
    "$app/MacOS/Stashed.debug.dylib" -o "$stage/probe"
case "${3:-}" in
    --planning|--trends) "$stage/probe" "$3" ;;
    *) "$stage/probe" ;;
esac
