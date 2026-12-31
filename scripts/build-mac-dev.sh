#!/bin/bash
# Local macOS incremental build & install helper for Shiori.
# Supports:
#   --update-app   Rebuild and update /Applications/Shiori.app (preserves ad-hoc container compatibility).
#   --stable-dev   Build isolated /Applications/ShioriDev.app (com.astrolithia.ShioriMac.dev) signed with
#                  your local Apple Development certificate so rebuilds never re-prompt Keychain ACLs.
set -euo pipefail

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

mode="update-app"
launch=true
sign_identity=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --update-app) mode="update-app"; shift ;;
        --stable-dev) mode="stable-dev"; shift ;;
        --no-launch) launch=false; shift ;;
        --identity) sign_identity="${2:-}"; shift 2 ;;
        -h|--help)
            cat <<'USAGE'
Usage: scripts/build-mac-dev.sh [--update-app | --stable-dev] [--identity <SHA1-or-Name>] [--no-launch]

Modes:
  --update-app   Incremental Release build -> /Applications/Shiori.app (ad-hoc signed, matches DMG container).
  --stable-dev   Incremental Release build -> /Applications/ShioriDev.app (com.astrolithia.ShioriMac.dev),
                 signed with your local Apple Development certificate so Keychain only prompts ONCE ever.
USAGE
            exit 0
            ;;
        *) fail "unknown option: $1" ;;
    esac
done

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd -- "$repo"

if [[ $mode == "stable-dev" ]]; then
    if [[ -z $sign_identity ]]; then
        sign_identity=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2; exit}')
        [[ -n $sign_identity ]] || fail "No valid Apple Development certificate found. Pass --identity or use --update-app."
    fi
    cache="$HOME/Library/Caches/ShioriMac-dev"
    target="/Applications/ShioriDev.app"
    bundle_id="com.astrolithia.ShioriMac.dev"
    display_name="ShioriDev"
    packages="${SHIORI_SOURCE_PACKAGES:-$HOME/Library/Caches/ShioriMac-dmg/SourcePackages}"
else
    cache="${SHIORI_DMG_CACHE_DIR:-$HOME/Library/Caches/ShioriMac-dmg}"
    target="/Applications/Shiori.app"
    bundle_id=""
    display_name=""
    packages="${SHIORI_SOURCE_PACKAGES:-$cache/SourcePackages}"
fi

mkdir -p -- "$cache"
log="$cache/last-build.log"

extra_args=()
if [[ -n $bundle_id ]]; then
    extra_args+=(PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" INFOPLIST_KEY_CFBundleDisplayName="$display_name")
fi

printf 'Building ShioriMac (%s)…\nLog: %s\n' "$mode" "$log"
if ! xcodebuild \
    -project Shiori.xcodeproj -scheme ShioriMac -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$cache/DerivedData" \
    -clonedSourcePackagesDirPath "$packages" \
    -jobs 4 \
    ${extra_args[@]+"${extra_args[@]}"} \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO 'OTHER_CODE_SIGN_FLAGS=--timestamp=none' \
    build >"$log" 2>&1; then
    tail -n 50 "$log" >&2
    fail "Xcode build failed; see $log"
fi

built_app="$cache/DerivedData/Build/Products/Release/Shiori.app"
[[ -d $built_app ]] || fail "Built app not found at $built_app"

# Quit existing instance of the target bundle cleanly
osascript -e "tell application \"$target\" to quit" >/dev/null 2>&1 || true
for _ in 1 2 3 4 5; do
    pgrep -f "$target/Contents/MacOS/Shiori" >/dev/null || break
    sleep 0.5
done

rm -rf -- "$target"
/usr/bin/ditto "$built_app" "$target"

if [[ $mode == "stable-dev" ]]; then
    /usr/bin/codesign --force --sign "$sign_identity" \
        --preserve-metadata=entitlements --timestamp=none --generate-entitlement-der "$target"
fi

/usr/bin/codesign --verify --deep --strict "$target"
printf 'Installed: %s\n' "$target"
/usr/bin/codesign -dr - "$target" 2>&1 | sed 's/^/  /'

if $launch; then
    open -a "$target"
    sleep 1.5
    pgrep -fl "$target/Contents/MacOS/Shiori" || true
fi
