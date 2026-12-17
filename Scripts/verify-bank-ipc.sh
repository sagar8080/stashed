#!/bin/sh
# Exercise the real XPC transport in a temporary app. The only bank implementation
# linked into this fixture is a counter. No Xcode project or signing keys required.
set -eu
umask 077
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/bank-ipc-check.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT

host="$stage/TransportCheck.app"
service="$host/Contents/XPCServices/StashedBankHelper.xpc"
mkdir -p "$host/Contents/MacOS" "$service/Contents/MacOS"
cat > "$host/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>com.stashed.personal</string>
    <key>CFBundleExecutable</key><string>TransportCheck</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
cp "$root/BankHelper/Info.plist" "$service/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string com.stashed.personal.BankHelper "$service/Contents/Info.plist"
plutil -insert CFBundleExecutable -string StashedBankHelper "$service/Contents/Info.plist"
plutil -insert CFBundlePackageType -string 'XPC!' "$service/Contents/Info.plist"
plutil -insert CFBundleVersion -string 1 "$service/Contents/Info.plist"

compile_transport() {
    xcrun swiftc -swift-version 6 -strict-concurrency=complete -module-cache-path "$stage/modules" \
        "$@" "$root/Scripts/BankIPCChecks.swift"
}

compile_transport -DBANK_COUNTER -DDEBUG "$root/BankHelper/main.swift" -o "$service/Contents/MacOS/StashedBankHelper"
codesign --force --sign - "$service"

# The same ad-hoc host must reject an unsigned-by-team helper under the Release
# policy. In Debug, both sides must match the exact embedded code hashes.
for policy in release debug; do
    set --
    if [ "$policy" = debug ]; then set -- -DDEBUG; fi
    compile_transport "$@" -parse-as-library "$root/App/BankHelperClient.swift" -o "$host/Contents/MacOS/TransportCheck"
    codesign --force --sign - "$host"
    "$host/Contents/MacOS/TransportCheck"
done
