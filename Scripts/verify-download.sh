#!/bin/bash
# Inspect the exact approved ZIP without launching the downloaded app.
set -euo pipefail
umask 077
[[ $# == 3 && $2 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $3 =~ ^[a-f0-9]{64}$ ]]
archive="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
work=$(mktemp -d "${TMPDIR:-/tmp}/stashed-verify.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 130' HUP INT TERM
[[ -f "$archive" && ! -L "$archive" ]]
cp "$archive" "$work/Stashed.zip"
(cd "$work" && printf '%s  Stashed.zip\n' "$3" | shasum -a 256 -c -)
python3 Scripts/privacy-check.py --preflight "$work/Stashed.zip"
ditto -x -k "$work/Stashed.zip" "$work/unpacked"
app="$work/unpacked/Stashed.app"
python3 Scripts/privacy-check.py --app "$app" --archive "$work/Stashed.zip" --stapled
[[ $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") == "$2" ]]
if [[ -n ${STASHED_EXPECTED_BUILD:-} ]]; then
    [[ $(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist") == "$STASHED_EXPECTED_BUILD" ]]
fi
if [[ ${GITHUB_ACTIONS:-} == true ]]; then
    xcrun swift Scripts/verify-release.swift "$app"
else
    Scripts/sign-local.py verify "$app"
fi
spctl --assess --type execute "$app"
echo 'Signed app, version, ticket and bundle contents verified.'
