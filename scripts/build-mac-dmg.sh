#!/bin/bash
set -euo pipefail

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} == -h || ${1:-} == --help ]]; then
    printf 'Usage: %s [output-directory]\nBuild an ad-hoc signed Apple silicon DMG (default: ~/Downloads).\n' "$0"
    exit 0
fi
[[ $# -le 1 ]] || fail "usage: $0 [output-directory]"
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || fail 'Run on an Apple silicon Mac with Xcode selected.'

output=${1:-"$HOME/Downloads"}
cache=${SHIORI_DMG_CACHE_DIR:-"${AIDOKU_DMG_CACHE_DIR:-"$HOME/Library/Caches/ShioriMac-dmg"}"}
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

work=$(mktemp -d "${TMPDIR:-/tmp}/shiori-mac-dmg.XXXXXX")
mountpoint="$work/mount"
mounted=false
pending_output=''
cleanup() {
    if [[ -n $pending_output ]]; then rm -f -- "$pending_output"; fi
    if $mounted && ! /usr/bin/hdiutil detach "$mountpoint" >/dev/null 2>&1; then
        printf 'Could not detach %s; keeping the temporary directory.\n' "$mountpoint" >&2
        return
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

log="$cache/last-build.log"
xcode_options=(-jobs 2)
if [[ ${SHIORI_CI_PACKAGING:-${AIDOKU_CI_PACKAGING:-0}} == 1 ]]; then
    # On the disposable hosted runner, trust the reviewed plugin revisions pinned in Package.resolved.
    xcode_options+=(-onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation)
fi
printf 'Building Shiori macOS Release (%s)…\nLog: %s\n' "$revision" "$log"
if ! xcodebuild \
    -project Shiori.xcodeproj -scheme ShioriMac -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$cache/DerivedData" -clonedSourcePackagesDirPath "$packages" \
    "${xcode_options[@]}" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO 'OTHER_CODE_SIGN_FLAGS=--timestamp=none' build >"$log" 2>&1; then
    tail -n 60 "$log" >&2
    fail "Xcode build failed; see $log"
fi

app="$cache/DerivedData/Build/Products/Release/Shiori.app"
info="$app/Contents/Info.plist"
[[ -f $info ]] || fail "could not find $app"
source scripts/shiori-package.sh
check_shiori_bundle "$info" com.astrolithia.ShioriMac
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")
archs=$(xcrun lipo -archs "$app/Contents/MacOS/$executable")
[[ $archs == arm64 ]] || fail "unexpected architecture: $archs"

name="Shiori-$version-macOS.dmg"
image="$work/$name"
stage="$work/stage"
mkdir "$stage" "$mountpoint"
/usr/bin/ditto "$app" "$stage/Shiori.app"
ln -s /Applications "$stage/Applications"
printf 'Creating and verifying %s…\n' "$name"
/usr/bin/hdiutil create -quiet -volname Shiori -srcfolder "$stage" -format UDZO "$image"
/usr/bin/hdiutil verify -quiet "$image"
/usr/bin/hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mountpoint" "$image"
mounted=true

packaged_app="$mountpoint/Shiori.app"
[[ $(readlink "$mountpoint/Applications") == /Applications ]] || fail 'missing Applications link'
/usr/bin/codesign --verify --deep --strict "$packaged_app"
/usr/bin/codesign -d --entitlements - --xml "$packaged_app" >"$work/entitlements.plist" 2>"$work/codesign.log" \
    || fail "could not inspect app entitlements: $(cat "$work/codesign.log")"
for entitlement in com.apple.security.app-sandbox com.apple.security.network.client \
    com.apple.security.files.bookmarks.app-scope com.apple.security.files.user-selected.read-write; do
    value=$(/usr/libexec/PlistBuddy -c "Print :$entitlement" "$work/entitlements.plist" 2>/dev/null || true)
    [[ $value == true ]] || fail "missing entitlement $entitlement"
done
debug_entitlement=$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.get-task-allow' "$work/entitlements.plist" 2>/dev/null || true)
[[ $debug_entitlement != true ]] || fail 'Release app contains the get-task-allow debug entitlement'
/usr/bin/hdiutil detach -quiet "$mountpoint"
mounted=false

# Publish only after verifying the mounted copy. Rename on the destination filesystem.
pending_output=$(mktemp "$output/.shiori-dmg.XXXXXX")
cp -- "$image" "$pending_output"
chmod 0644 "$pending_output"
publish_shiori_package "$pending_output" "$output/$name"
printf 'DMG: %s\n' "$output/$name"
/usr/bin/shasum -a 256 "$output/$name"
