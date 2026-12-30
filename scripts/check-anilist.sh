#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -parse-as-library \
    ShioriShared/{CommunityLibraryCategories,CommunityPrivacyPolicy,LocalKeychainStore,ReadingTrackerCore,AniListClient,AniListTracker}.swift \
    Tests/AniListChecks.swift -o "$tmp/check"
"$tmp/check"
