#!/bin/bash
set -euo pipefail

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} == -h || ${1:-} == --help ]]; then
    printf 'Usage: %s [output-directory]\nBuild an unsigned AidokuMobile (Aidoku+) iOS IPA (default: ~/Downloads).\n' "$0"
    exit 0
fi
[[ $# -le 1 ]] || fail "usage: $0 [output-directory]"
[[ $(uname -s) == Darwin ]] || fail 'Run on macOS with Xcode selected.'

output=${1:-"$HOME/Downloads"}
cache=${AIDOKU_MOBILE_CACHE_DIR:-"$HOME/Library/Caches/AidokuMobile-ipa"}
mkdir -p -- "$output" "$cache"
output=$(cd -- "$output" && pwd -P)
cache=$(cd -- "$cache" && pwd -P)
if [[ -n ${AIDOKU_SOURCE_PACKAGES:-} ]]; then
    packages=$(cd -- "$AIDOKU_SOURCE_PACKAGES" && pwd -P)
else
    packages="$cache/SourcePackages"
fi
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd -- "$repo"
revision=$(git rev-parse --short=8 HEAD)
if [[ -n $(git status --porcelain) ]]; then revision="$revision-dirty"; fi

work=$(mktemp -d "${TMPDIR:-/tmp}/aidoku-mobile-ipa.XXXXXX")
pending_output=''
cleanup() {
    if [[ -n $pending_output ]]; then rm -f -- "$pending_output"; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

log="$cache/last-build.log"
xcode_options=(-jobs 2)
if [[ ${AIDOKU_CI_PACKAGING:-0} == 1 ]]; then
    xcode_options+=(-onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation)
fi

printf 'Building AidokuMobile Release (%s)…\nLog: %s\n' "$revision" "$log"
if ! xcodebuild \
    -project Aidoku.xcodeproj -scheme AidokuMobile -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$cache/DerivedData" -clonedSourcePackagesDirPath "$packages" \
    "${xcode_options[@]}" \
    CODE_SIGN_IDENTITY= CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
    DEVELOPMENT_TEAM= build >"$log" 2>&1; then
    tail -n 80 "$log" >&2
    fail "Xcode build failed; see $log"
fi

app="$cache/DerivedData/Build/Products/Release-iphoneos/AidokuMobile.app"
info="$app/Info.plist"
[[ -f $info ]] || fail "could not find $app"

bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")
[[ $bundle_id == com.astrolithia.AidokuMobile ]] || fail "unexpected bundle id: $bundle_id"
display_name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$info")
[[ $display_name == 'Aidoku+' ]] || fail "unexpected display name: $display_name"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")
archs=$(xcrun lipo -archs "$app/$executable")
[[ $archs == arm64 ]] || fail "unexpected architecture: $archs"

name="AidokuMobile-$version-$revision-$archs.ipa"
stage="$work/Payload"
mkdir -p "$stage"
/usr/bin/ditto "$app" "$stage/AidokuMobile.app"

archive="$work/$name"
printf 'Packaging %s…\n' "$name"
(cd "$work" && /usr/bin/zip -qry "$archive" Payload)

# Verify archive structure before publishing.
/usr/bin/unzip -tqq "$archive" || fail 'IPA zip integrity check failed'
# Check the exact entry directly: an early grep -q exit can give unzip SIGPIPE under pipefail.
/usr/bin/unzip -tqq "$archive" 'Payload/AidokuMobile.app/Info.plist' || fail 'missing or invalid Info.plist inside IPA'

pending_output=$(mktemp "$output/.aidoku-ipa.XXXXXX")
cp -- "$archive" "$pending_output"
chmod 0644 "$pending_output"
mv -f -- "$pending_output" "$output/$name"
pending_output=''
printf 'IPA: %s\n' "$output/$name"
/usr/bin/shasum -a 256 "$output/$name"
