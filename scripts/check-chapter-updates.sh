#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
check() {
    local test=$1
    shift
    xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
        ShioriShared/CommunityLibraryChapterSnapshot.swift "$@" "Tests/$test.swift" -o "$tmp/$test"
    "$tmp/$test"
}
check CommunityChapterScheduleChecks ShioriShared/CommunityChapterSchedule.swift
check CommunityLibraryChapterCheckChecks ShioriShared/CommunityLibraryChapterCheck.swift
check CommunityLibraryChapterSnapshotChecks \
    ShioriShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages,SourceLists}.swift \
    ShioriShared/Community{CustomIndexStore,MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation}.swift
