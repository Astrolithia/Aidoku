#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
sources=(
    ShioriShared/LocalComic{VolumeTitle,ShelfIndex,Export}.swift ShioriShared/OpenListUpload.swift
    ShioriShared/OPDS{Catalogue,Authentication,SavedServer,DirectoryIdentity,DownloadRoute}.swift
    ShioriShared/Shiori{MissingVolumes,Bookmarks,ServerLibrary,LibraryUpdates,ReadingProgress,Ingest,IngestNaming}.swift
)
swiftc -swift-version 6 -parse-as-library "${sources[@]}" Tests/LocalComicShelfChecks.swift -o "$out/shelf"
"$out/shelf"
for check in Catalogue DownloadRoute Authentication Library Updates Progress Ingest M5; do
    swiftc -swift-version 6 -parse-as-library "${sources[@]}" "Tests/OPDS${check}Checks.swift" -o "$out/check"
    "$out/check"
done
swiftc -swift-version 6 -parse-as-library -DOPDS_SESSION_CHECKS "${sources[@]}" \
    ShioriShared/OPDSWindowSession.swift ShioriShared/OPDSWorkspace.swift Tests/OPDSWindowSessionChecks.swift -o "$out/session"
"$out/session"
