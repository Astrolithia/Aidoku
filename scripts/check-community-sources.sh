#!/bin/bash
# Run after the macOS Release build. Uses the pinned runner's bundled test module, not a live source.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
packages=${AIDOKU_SOURCE_PACKAGES:-$HOME/Developer/AidokuMacBuild/SourcePackages}
p=${SHIORI_MAC_RELEASE:-$HOME/Library/Caches/AidokuMac-dmg/DerivedData/Build/Products/Release}
m="$p/../../Intermediates.noindex/GeneratedModuleMaps"
swift=(xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library)
for test in Policy Catalog; do
    "${swift[@]}" "AidokuShared/CommunitySource$test.swift" "Tests/CommunitySource${test}Checks.swift" -o "$tmp/check$test"
    "$tmp/check$test"
done
"${swift[@]}" AidokuShared/CommunitySource{Loader,Policy,Catalog}.swift AidokuShared/CommunityLegacy{Module,Runner}.swift AidokuShared/CommunityLocalSourcePackage.swift AidokuShared/CommunityCustomIndex.swift \
    Tests/CommunitySource{Fixture,LoaderChecks}.swift \
    -I "$p" -Xcc -I"$packages/checkouts/Wasm3/Sources/wasm3-c/include" \
    -Xcc -fmodule-map-file="$m/wasm3-c.modulemap" -Xcc -fmodule-map-file="$m/wasm3-support.modulemap" \
    "$p"/{AidokuMacRunner,SwiftSoup,Wasm3,wasm3-c,wasm3-support,ZIPFoundation}.o -lz -o "$tmp/checkLoader"
wasm="$packages/checkouts/AidokuMacRunner/Tests/AidokuRunnerTests/Resources/Payload/main.wasm"
suite="test.shiori.indexes.$(uuidgen)"
"$tmp/checkLoader" "$wasm" save "$suite"
"$tmp/checkLoader" "$wasm" load "$suite"
python3 Tests/CommunityLegacyFixture.py "$tmp"
"$tmp/checkLoader" "$wasm" "$tmp"
