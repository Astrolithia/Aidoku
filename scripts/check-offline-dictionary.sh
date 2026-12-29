#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
products=${SHIORI_MAC_PRODUCTS:-"${SHIORI_DMG_CACHE_DIR:-$HOME/Library/Caches/ShioriMac-dmg}/DerivedData/Build/Products/Release"}
if [[ ! -f "$products/ZIPFoundation.o" ]]; then
    echo 'Build ShioriMac Release first, or set SHIORI_MAC_PRODUCTS to the directory containing ZIPFoundation.o.' >&2
    exit 1
fi
xcrun swiftc -O -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -parse-as-library \
    -I "$products" "$products/ZIPFoundation.o" \
    ShioriShared/{PlatformBridge,CommunityMacStorage,CommunityVocabulary,CommunityPageOCR,CommunityOfflineDictionary}.swift \
    Tests/CommunityOfflineDictionaryChecks.swift -o "$tmp/check"
"$tmp/check"
