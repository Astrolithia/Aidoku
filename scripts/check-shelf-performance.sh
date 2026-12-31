#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
check() {
    local name=$1
    shift
    xcrun swiftc -O -swift-version 5 -default-isolation MainActor -parse-as-library \
        "$@" "Tests/$name.swift" -o "$tmp/$name"
    "$tmp/$name"
}
check CommunityShelfPerformanceChecks ShioriShared/Community{LibraryChapterSnapshot,LibraryQuery,ShelfIndex,UnreadCache}.swift
check CommunityLibraryQueryChecks ShioriShared/Community{LibraryChapterSnapshot,LibraryQuery}.swift
check CommunityHistoryListChecks ShioriShared/CommunityHistoryList.swift
check CommunityCoverLoadingChecks ShioriShared/CommunityCoverLoading.swift
