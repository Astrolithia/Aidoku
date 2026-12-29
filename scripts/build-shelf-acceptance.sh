#!/bin/bash
set -euo pipefail

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
[[ $# -le 1 ]] || fail "usage: $0 [output-directory]"
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || fail 'Run on an Apple silicon Mac with Xcode selected.'

bundle_id=com.astrolithia.ShioriMac.Acceptance
output=${1:-"$HOME/Downloads"}
cache="$HOME/Library/Caches/ShioriMacAcceptance"
mkdir -p -- "$output" "$cache"
output=$(cd -- "$output" && pwd -P)
cache=$(cd -- "$cache" && pwd -P)
packages=${SHIORI_SOURCE_PACKAGES:-${AIDOKU_SOURCE_PACKAGES:-"$cache/SourcePackages"}}
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd -- "$repo"

work=$(mktemp -d "$output/.shiori-acceptance.XXXXXX")
target="$output/ShioriMacAcceptance.app"
cleanup() {
    if [[ -d $work/previous.app && ! -e $target && ! -L $target ]]; then
        mv -- "$work/previous.app" "$target" || return
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Reject files, symlinks, and unrelated apps rather than replacing them.
if [[ -e $target || -L $target ]]; then
    [[ -d $target && ! -L $target ]] || fail "not an acceptance app: $target"
    current_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist" 2>/dev/null || true)
    [[ $current_id == "$bundle_id" ]] || fail "refusing to replace an unrelated bundle: $target"
fi

cat >"$work/Offline.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PLIST

log="$cache/last-build.log"
printf 'Building isolated shelf acceptance app…\nLog: %s\n' "$log"
if ! xcodebuild \
    -project Shiori.xcodeproj -scheme ShioriMac -configuration Debug \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$cache/DerivedData" -clonedSourcePackagesDirPath "$packages" \
    -jobs 2 PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" INFOPLIST_KEY_CFBundleDisplayName=ShioriMacAcceptance \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
    CODE_SIGN_ENTITLEMENTS="$work/Offline.entitlements" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    ENABLE_APP_SANDBOX=YES ENABLE_OUTGOING_NETWORK_CONNECTIONS=NO ENABLE_INCOMING_NETWORK_CONNECTIONS=NO \
    ENABLE_USER_SELECTED_FILES=none REGISTER_APP_GROUPS=NO 'OTHER_CODE_SIGN_FLAGS=--timestamp=none' build >"$log" 2>&1; then
    tail -n 60 "$log" >&2
    fail "Xcode build failed; see $log"
fi

# The project product names also apply to Swift packages, so rename only the enclosing app copy.
app="$cache/DerivedData/Build/Products/Debug/Shiori.app"
staged="$work/ShioriMacAcceptance.app"
/usr/bin/ditto "$app" "$staged"
/usr/bin/codesign --verify --deep --strict "$staged"
actual=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$staged/Contents/Info.plist")
[[ $actual == "$bundle_id" ]] || fail 'incorrect bundle identity; refusing to publish'
/usr/bin/codesign -d --entitlements - --xml "$staged" >"$work/entitlements.plist" 2>"$work/codesign.log"
[[ $(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$work/entitlements.plist") == true ]] || fail 'not sandboxed'
for entitlement in com.apple.security.network.client com.apple.security.network.server com.apple.security.application-groups; do
    if /usr/libexec/PlistBuddy -c "Print :$entitlement" "$work/entitlements.plist" >/dev/null 2>&1; then
        fail "unexpected entitlement: $entitlement"
    fi
done

if [[ -d $target ]]; then mv -- "$target" "$work/previous.app"; fi
mv -- "$staged" "$target"
printf 'Acceptance app: %s\n' "$target"
printf 'The normal app and library were not opened or changed.\n'
