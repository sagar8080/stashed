#!/bin/bash
# Build on the maintainer Mac. Never export a signing identity or notary credential.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
[[ -z ${CI:-} && -z ${GITHUB_ACTIONS:-} && $(git branch --show-current) == main ]]
[[ -z $(git status --porcelain) ]] || { echo 'Commit or set aside changes before signing.'; exit 1; }
[[ $# == 2 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $2 =~ ^[1-9][0-9]*$ ]] || {
    echo 'Usage: Scripts/distribute.sh VERSION BUILD'; exit 2;
}
source_commit=$(git rev-parse HEAD)
export STASHED_VERSION="$1" STASHED_BUILD="$2"
NOTARY_PROFILE=${NOTARY_PROFILE:-Stashed}
out="$PWD/build/distribution/$1-$2"
[[ ! -e $out ]] || { echo 'This build already exists.'; exit 1; }
mkdir -p "$PWD/build/distribution"
export STASHED_DERIVED
STASHED_DERIVED=$(mktemp -d "$PWD/build/distribution/.stage.XXXXXXXX")
trap 'rm -rf -- "$STASHED_DERIVED"' EXIT
trap 'exit 130' HUP INT TERM
mkdir "$STASHED_DERIVED/ready"
Scripts/sign-local.py build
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
pack "$STASHED_DERIVED/ready/Stashed.zip" --stapled
ditto -x -k "$STASHED_DERIVED/ready/Stashed.zip" "$STASHED_DERIVED/expanded"
final="$STASHED_DERIVED/expanded/Stashed.app"
python3 Scripts/privacy-check.py --app "$final" --stapled
Scripts/sign-local.py verify "$final"
xcrun stapler validate "$final"
spctl --assess --type execute "$final"
[[ $(plutil -extract CFBundleVersion raw "$final/Contents/Info.plist") == "$STASHED_BUILD" ]]
(cd "$STASHED_DERIVED/ready" && shasum -a 256 Stashed.zip > Stashed.zip.sha256)
printf '%s\n' "$source_commit" > "$STASHED_DERIVED/ready/source.commit"
mv "$STASHED_DERIVED/ready" "$out"
echo "Verified release in build/distribution/$1-$2"
