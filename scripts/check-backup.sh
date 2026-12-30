#!/bin/bash
# Standalone models only: temporary files and isolated UserDefaults suites, never the app library.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for check in CommunityBackupPreviewChecks CommunityBackupArchiveChecks CommunityLibraryCategoriesChecks CommunityBackupCoverChecks CommunityBackupSafetyChecks; do
    sources=("Tests/$check.swift")
    if [[ $check == CommunityBackupCoverChecks ]]; then sources+=(ShioriShared/CommunityCoverOverrides.swift); fi
    if [[ $check == CommunityBackupSafetyChecks ]]; then
        # The fixture supplies its own library entry and viewer, not the plugin runtime.
        xcrun swiftc -emit-module -module-name AidokuMacRunner -emit-module-path "$tmp/AidokuMacRunner.swiftmodule" - </dev/null
        sources+=(ShioriShared/Community{CoverOverrides,LocalBackups}.swift -I "$tmp")
    fi
    xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
        ShioriShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages,SourceLists}.swift \
        ShioriShared/Community{CustomIndexStore,MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation}.swift \
        "${sources[@]}" -o "$tmp/$check"
    "$tmp/$check"
done
