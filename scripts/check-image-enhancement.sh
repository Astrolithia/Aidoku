#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -O -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -parse-as-library \
    ShioriShared/{PlatformBridge,CommunityReaderImageCache,CommunityMangaTurn,CommunityWebtoonBehavior}.swift \
    ShioriShared/{CommunityMangaPreferences,CommunityImageControls,CommunityImageEnhancement}.swift \
    Tests/CommunityImageEnhancementChecks.swift -o "$tmp/check"
"$tmp/check"
