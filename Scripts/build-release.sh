#!/bin/bash
# CI rehearses unsigned builds. Only the maintainer Mac uses Developer ID.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
case "${1:-rehearse}" in
  rehearse) ;;
  sign)
    : "${STASHED_TEAM_ID:?Missing signing team}"
    : "${STASHED_SIGNING_ID:?Missing Developer ID certificate fingerprint}"
    [[ "$STASHED_SIGNING_ID" =~ ^[a-fA-F0-9]{40}$ && "$STASHED_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || exit 2
    ;;
  *) exit 2 ;;
esac
# Check source and build settings before the compiler can embed anything.
python3 Scripts/privacy-check.py
derived="${STASHED_DERIVED:-$PWD/build/ReleaseDerived}"
mkdir -p "$derived"
derived=$(cd "$derived" && pwd -P)
version="${STASHED_VERSION:-1.0.0}"
number="${STASHED_BUILD:-1}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$number" =~ ^[1-9][0-9]*$ ]]
xcodebuild -project Stashed.xcodeproj -scheme Stashed -configuration Release \
    -destination generic/platform=macOS -derivedDataPath "$derived" \
    -onlyUsePackageVersionsFromResolvedFile ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES COPY_PHASE_STRIP=YES \
    "MARKETING_VERSION=$version" "CURRENT_PROJECT_VERSION=$number" \
    "OTHER_SWIFT_FLAGS=\$(inherited) -file-prefix-map $HOME=/builder" \
    "OTHER_CFLAGS=\$(inherited) -ffile-prefix-map=$HOME=/builder" \
    "OTHER_CPLUSPLUSFLAGS=\$(inherited) -ffile-prefix-map=$HOME=/builder" \
    CODE_SIGNING_ALLOWED=NO build
# Work on a private copy. Never change a cached Swift package or an Xcode build product.
stage=$(mktemp -d "$derived/stage.XXXXXXXX")
# On failure the last successful artifact remains available. Never follow a
# path from the pointer outside a stage created by this script.
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 130' HUP INT TERM
app="$stage/Stashed.app"
ditto --norsrc --noextattr --noacl "$derived/Build/Products/Release/Stashed.app" "$app"
install -m 644 LICENSE "$app/Contents/Resources/LICENSE.txt"
framework="$app/Contents/Frameworks/SQLCipher.framework"
binary="$framework/Versions/A/SQLCipher"
# The vendor supplies a universal library with object paths in its symbol table.
if [[ $(xcrun lipo -archs "$binary") != arm64 ]]; then
    xcrun lipo "$binary" -thin arm64 -output "$stage/SQLCipher"
    mv "$stage/SQLCipher" "$binary"
fi
xcrun strip -S "$binary"
python3 Scripts/privacy-check.py --app "$app"
if [[ ${1:-} == sign ]]; then
    sign_component() {
        codesign --force --sign "$STASHED_SIGNING_ID" --timestamp --options runtime "$@"
    }
    # The app and its widget share one folder for the figures a person puts on the desktop. A group that starts with
    # the signing team needs no provisioning profile, and macOS checks the team itself. The team isn't in the source,
    # so the group is added to copies of the two entitlement files here. No other component gets it.
    with_group() {
        local copy="$stage/$1.entitlements"
        cp "Config/$1.entitlements" "$copy"
        /usr/libexec/PlistBuddy -c 'Add :com.apple.security.application-groups array' \
            -c "Add :com.apple.security.application-groups:0 string $STASHED_TEAM_ID.com.stashed.personal.widget" "$copy" > /dev/null
    }
    with_group StashedWidget
    with_group Stashed
    sign_component "$framework"
    sign_component --entitlements Config/SafariWebExtension.entitlements "$app/Contents/PlugIns/SafariWebExtension.appex"
    sign_component --entitlements "$stage/StashedWidget.entitlements" "$app/Contents/PlugIns/StashedWidget.appex"
    sign_component --entitlements BankHelper/BankHelper.entitlements "$app/Contents/XPCServices/StashedBankHelper.xpc"
    sign_component --entitlements Config/ModelHelper.entitlements "$app/Contents/XPCServices/StashedModelHelper.xpc"
    sign_component --entitlements "$stage/Stashed.entitlements" "$app"
    rm -f -- "$stage/StashedWidget.entitlements" "$stage/Stashed.entitlements"
    xcrun swift Scripts/verify-release.swift "$app"
    python3 Scripts/privacy-check.py --app "$app"
fi
pointer="$derived/validated-app.txt"
previous=""
if [[ -f "$pointer" && ! -L "$pointer" ]]; then
    IFS= read -r previous < "$pointer" || previous=""
fi
printf '%s\n' "$app" > "$stage/validated-app.txt"
mv -f "$stage/validated-app.txt" "$pointer"
trap - EXIT
old_dir=${previous%/Stashed.app}
if [[ "${old_dir%/*}" == "$derived" && "$previous" == "$old_dir/Stashed.app" && "${old_dir##*/}" =~ ^stage\.[A-Za-z0-9]{8}$ &&
      "$previous" != "$app" && ! -L "$old_dir" && ! -L "$previous" && -d "$previous" ]]; then
    # Leave a running local rehearsal intact.
    if processes=$(ps -axww -o comm=) && ! grep -Fq "$previous/Contents/" <<< "$processes"; then
        rm -rf -- "$previous"
        rmdir "$old_dir" 2>/dev/null || true
    fi
fi
echo 'Release bundle checks passed.'
