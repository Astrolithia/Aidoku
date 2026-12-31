#!/bin/bash
# Run after the macOS Release build so AidokuMacRunner.o and generated module maps are available.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

packages=${SHIORI_SOURCE_PACKAGES:-${AIDOKU_SOURCE_PACKAGES:-$HOME/Library/Caches/ShioriMac-dmg/SourcePackages}}
p=${SHIORI_MAC_RELEASE:-$HOME/Library/Caches/ShioriMac-dmg/DerivedData/Build/Products/Release}
m="$p/../../Intermediates.noindex/GeneratedModuleMaps"

xcrun swiftc -O -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -parse-as-library \
    ShioriShared/{PlatformBridge,LocalKeychainStore,CommunityPrivacyPolicy,ReadingServerClient,KavitaClient,SuwayomiClient}.swift \
    ShioriShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages,SourceLists}.swift \
    ShioriShared/Community{CustomIndexStore,MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation}.swift \
    ShioriShared/CommunitySource{Policy,Catalog,Loader}.swift \
    ShioriShared/CommunityLegacy{Module,Runner}.swift \
    ShioriShared/CommunityLocalSourcePackage.swift \
    ShioriShared/CommunityCustomIndex.swift \
    ShioriShared/{MihonExtensionClient,SuwayomiConnections,MihonExtensionMarket,MihonSourceBridge,MihonBackupImporter}.swift \
    ShioriMac/MihonManagedRuntime.swift \
    Tests/MihonChecks.swift \
    -I "$p" -Xcc -I"$packages/checkouts/Wasm3/Sources/wasm3-c/include" \
    -Xcc -fmodule-map-file="$m/wasm3-c.modulemap" -Xcc -fmodule-map-file="$m/wasm3-support.modulemap" \
    "$p"/{AidokuMacRunner,SwiftSoup,Wasm3,wasm3-c,wasm3-support,ZIPFoundation}.o -lz -lsqlite3 -o "$tmp/checkMihon"

python3 -B Tests/MihonMockServer.py "$tmp/checkMihon"
