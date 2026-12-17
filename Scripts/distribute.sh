#!/bin/bash
# Only the protected signing runner may send a verified app to Apple.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
[[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_EVENT_NAME:-} == workflow_dispatch ]]
[[ ${GITHUB_REF_PROTECTED:-} == true && ${GITHUB_REF_TYPE:-} == tag ]]
[[ "$GITHUB_REF_NAME" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ $(git rev-parse HEAD) == "$GITHUB_SHA" ]]
[[ -z $(git status --porcelain) ]]
: "${NOTARY_PROFILE:?Missing local notary profile}"
export STASHED_VERSION="${GITHUB_REF_NAME#v}" STASHED_BUILD="$GITHUB_RUN_NUMBER"
export STASHED_DERIVED="$RUNNER_TEMP/signing-build"
out="$RUNNER_TEMP/distribution"
mkdir "$out" "$STASHED_DERIVED"
python3 Scripts/privacy-check.py
Scripts/build-release.sh sign
app=$(cat "$STASHED_DERIVED/validated-app.txt")
[[ $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") == "$STASHED_VERSION" ]]
pack() {
    ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$1"
    python3 Scripts/privacy-check.py --app "$app" --archive "$1" "${@:2}"
}
pack "$STASHED_DERIVED/submission.zip"
xcrun notarytool submit "$STASHED_DERIVED/submission.zip" --keychain-profile "$NOTARY_PROFILE" \
    --wait --timeout 30m --output-format json > "$STASHED_DERIVED/notary.json"
[[ $(plutil -extract status raw "$STASHED_DERIVED/notary.json") == Accepted ]]
xcrun stapler staple "$app"
pack "$out/Stashed.zip" --stapled
ditto -x -k "$out/Stashed.zip" "$STASHED_DERIVED/expanded"
final="$STASHED_DERIVED/expanded/Stashed.app"
python3 Scripts/privacy-check.py --app "$final" --stapled
xcrun swift Scripts/verify-release.swift "$final"
xcrun stapler validate "$final"
spctl --assess --type execute "$final"
cd "$out"
shasum -a 256 Stashed.zip > Stashed.zip.sha256
