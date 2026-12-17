#!/bin/sh
# Runs on a logged-in Mac against an existing Debug build. No Xcode build.
set -eu
umask 077
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
derived=${1:?Pass the Xcode DerivedData directory containing the current Debug build}
products="$derived/Build/Products/Debug"
includes="${2:-$derived/SourcePackages}/checkouts/GRDB.swift/Sources/GRDBSQLCipher/include"
app="$products/Stashed.app/Contents"
scripts=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/stashed-ask-layout.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 130' HUP INT TERM
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path "$stage/modules" \
    -target "$(uname -m)-apple-macos27.0" -I "$products" -F "$products" -I "$includes" \
    -Xlinker -rpath -Xlinker "$app/MacOS" -Xlinker -rpath -Xlinker "$app/Frameworks" \
    "$scripts/AskLayoutProbe.swift" "$app/MacOS/Stashed.debug.dylib" -o "$stage/probe"
"$stage/probe" existing
"$stage/probe" blank
