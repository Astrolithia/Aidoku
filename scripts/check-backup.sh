#!/bin/bash
# Standalone models only: temporary files and isolated UserDefaults suites, never the app library.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for check in CommunityBackupPreviewChecks CommunityBackupArchiveChecks CommunityLibraryCategoriesChecks CommunityBackupCoverChecks; do
    sources=("Tests/$check.swift")
    if [[ $check == CommunityBackupCoverChecks ]]; then sources+=(AidokuShared/CommunityCoverOverrides.swift); fi
    xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
        AidokuShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages}.swift \
        AidokuShared/Community{MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation}.swift \
        "${sources[@]}" -o "$tmp/$check"
    "$tmp/$check"
done
