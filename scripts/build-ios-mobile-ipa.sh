#!/bin/bash
set -euo pipefail

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} == -h || ${1:-} == --help ]]; then
    printf 'Usage: %s [output-directory]\nBuild an unsigned Shiori iOS IPA (default: ~/Downloads).\n' "$0"
    exit 0
fi
[[ $# -le 1 ]] || fail "usage: $0 [output-directory]"
[[ $(uname -s) == Darwin ]] || fail 'Run on macOS with Xcode selected.'

output=${1:-"$HOME/Downloads"}
cache=${SHIORI_MOBILE_CACHE_DIR:-"${AIDOKU_MOBILE_CACHE_DIR:-"$HOME/Library/Caches/ShioriMobile-ipa"}"}
mkdir -p -- "$output" "$cache"
output=$(cd -- "$output" && pwd -P)
cache=$(cd -- "$cache" && pwd -P)
if [[ -n ${SHIORI_SOURCE_PACKAGES:-${AIDOKU_SOURCE_PACKAGES:-}} ]]; then
    packages=$(cd -- "${SHIORI_SOURCE_PACKAGES:-$AIDOKU_SOURCE_PACKAGES}" && pwd -P)
else
    packages="$cache/SourcePackages"
fi
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd -- "$repo"
revision=$(git rev-parse --short=8 HEAD)
if [[ -n $(git status --porcelain) ]]; then revision="$revision-dirty"; fi

work=$(mktemp -d "${TMPDIR:-/tmp}/shiori-mobile-ipa.XXXXXX")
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
if [[ ${SHIORI_CI_PACKAGING:-${AIDOKU_CI_PACKAGING:-0}} == 1 ]]; then
    xcode_options+=(-onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation)
fi

printf 'Building Shiori iOS Release (%s)…\nLog: %s\n' "$revision" "$log"
if ! xcodebuild \
    -project Shiori.xcodeproj -scheme ShioriMobile -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$cache/DerivedData" -clonedSourcePackagesDirPath "$packages" \
    "${xcode_options[@]}" \
    CODE_SIGN_IDENTITY= CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
    DEVELOPMENT_TEAM= build >"$log" 2>&1; then
    tail -n 80 "$log" >&2
    fail "Xcode build failed; see $log"
fi

app="$cache/DerivedData/Build/Products/Release-iphoneos/Shiori.app"
info="$app/Info.plist"
[[ -f $info ]] || fail "could not find $app"

source scripts/shiori-package.sh
check_shiori_bundle "$info" com.astrolithia.ShioriMobile
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")
archs=$(xcrun lipo -archs "$app/$executable")
[[ $archs == arm64 ]] || fail "unexpected architecture: $archs"

name="Shiori-$version-iOS.ipa"
stage="$work/Payload"
mkdir -p "$stage"
/usr/bin/ditto "$app" "$stage/Shiori.app"

archive="$work/$name"
printf 'Packaging %s…\n' "$name"
(cd "$work" && /usr/bin/zip -qry "$archive" Payload)

# Verify archive structure before publishing.
/usr/bin/unzip -tqq "$archive" || fail 'IPA zip integrity check failed'
# Check the exact entry directly: an early grep -q exit can give unzip SIGPIPE under pipefail.
/usr/bin/unzip -tqq "$archive" 'Payload/Shiori.app/Info.plist' || fail 'missing or invalid Info.plist inside IPA'

pending_output=$(mktemp "$output/.shiori-ipa.XXXXXX")
cp -- "$archive" "$pending_output"
chmod 0644 "$pending_output"
publish_shiori_package "$pending_output" "$output/$name"
printf 'IPA: %s\n' "$output/$name"
/usr/bin/shasum -a 256 "$output/$name"
