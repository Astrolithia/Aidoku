#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
products=${SHIORI_MAC_PRODUCTS:-"${SHIORI_DMG_CACHE_DIR:-$HOME/Library/Caches/ShioriMac-dmg}/DerivedData/Build/Products/Release"}
if [[ ! -f "$products/ZIPFoundation.o" || ! -f "$products/SwiftSoup.o" ]]; then
    echo 'Build ShioriMac Release first or set SHIORI_MAC_PRODUCTS to the built products directory.' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -parse-as-library -I "$products" "$products"/{ZIPFoundation,SwiftSoup}.o -lz \
    ShioriShared/Local{ComicDocument,ComicVolumeTitle,ComicShelfIndex,EPUB}.swift \
    ShioriShared/OPDS{Catalogue,Authentication,SavedServer,DirectoryIdentity,DownloadRoute}.swift \
    ShioriShared/Shiori{MissingVolumes,Bookmarks,ServerLibrary,LibraryUpdates,ReadingProgress,Ingest,IngestNaming}.swift \
    ShioriShared/ValidatedOPDSArchive.swift ShioriMac/ShioriCBZInspector.swift \
    Tests/ShioriArchiveInspectorChecks.swift -o "$tmp/check"
"$tmp/check"
