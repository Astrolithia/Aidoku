#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
sources=(AidokuShared/OPDS{Catalogue,Authentication,SavedServer,DirectoryIdentity,DownloadRoute}.swift AidokuShared/Shiori{ServerLibrary,LibraryUpdates}.swift)
for check in Catalogue DownloadRoute Authentication Library Updates; do
    swiftc -swift-version 6 -parse-as-library "${sources[@]}" "Tests/OPDS${check}Checks.swift" -o "$out/check"
    "$out/check"
done
swiftc -swift-version 6 -parse-as-library -DOPDS_SESSION_CHECKS "${sources[@]}" \
    AidokuShared/{LocalComicVolumeTitle,OPDSWindowSession}.swift Tests/OPDSWindowSessionChecks.swift -o "$out/session"
"$out/session"
