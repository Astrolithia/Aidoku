#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
    ShioriShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages,SourceLists}.swift \
    ShioriShared/Community{CustomIndexStore,MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation,PrivacyPolicy}.swift \
    ShioriShared/LocalComic{ShelfIndex,VolumeTitle}.swift Tests/CommunityPrivacyChecks.swift -o "$tmp/check"
"$tmp/check"
