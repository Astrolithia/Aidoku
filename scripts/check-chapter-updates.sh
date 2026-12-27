#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
check() {
    local test=$1
    shift
    xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
        AidokuShared/CommunityLibraryChapterSnapshot.swift "$@" "Tests/$test.swift" -o "$tmp/$test"
    "$tmp/$test"
}
check CommunityChapterScheduleChecks AidokuShared/CommunityChapterSchedule.swift
check CommunityLibraryChapterCheckChecks AidokuShared/CommunityLibraryChapterCheck.swift
check CommunityLibraryChapterSnapshotChecks \
    AidokuShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages}.swift \
    AidokuShared/Community{MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation}.swift
