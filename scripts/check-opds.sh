#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
sources=(AidokuShared/LocalComic{VolumeTitle,ShelfIndex}.swift AidokuShared/OPDS{Catalogue,Authentication,SavedServer,DirectoryIdentity,DownloadRoute}.swift AidokuShared/Shiori{ServerLibrary,LibraryUpdates,ReadingProgress}.swift)
for check in Catalogue DownloadRoute Authentication Library Updates Progress; do
    swiftc -swift-version 6 -parse-as-library "${sources[@]}" "Tests/OPDS${check}Checks.swift" -o "$out/check"
    "$out/check"
done
swiftc -swift-version 6 -parse-as-library -DOPDS_SESSION_CHECKS "${sources[@]}" \
    AidokuShared/OPDSWindowSession.swift Tests/OPDSWindowSessionChecks.swift -o "$out/session"
"$out/session"
