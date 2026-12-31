#!/bin/bash
# Run after the macOS Release build. Uses the pinned runner's bundled test module, not a live source.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
packages=${SHIORI_SOURCE_PACKAGES:-${AIDOKU_SOURCE_PACKAGES:-$HOME/Library/Caches/ShioriMac-dmg/SourcePackages}}
p=${SHIORI_MAC_RELEASE:-$HOME/Library/Caches/ShioriMac-dmg/DerivedData/Build/Products/Release}
m="$p/../../Intermediates.noindex/GeneratedModuleMaps"
swift=(xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library)
runner_flags=(
    -I "$p"
    -Xcc -I"$packages/checkouts/Wasm3/Sources/wasm3-c/include"
    -Xcc -fmodule-map-file="$m/wasm3-c.modulemap"
    -Xcc -fmodule-map-file="$m/wasm3-support.modulemap"
    "$p"/{AidokuMacRunner,SwiftSoup,Wasm3,wasm3-c,wasm3-support,ZIPFoundation}.o
    -lz
)
for test in Policy Catalog; do
    "${swift[@]}" "ShioriShared/CommunitySource$test.swift" "Tests/CommunitySource${test}Checks.swift" -o "$tmp/check$test"
    "$tmp/check$test"
done
"${swift[@]}" -enable-upcoming-feature MemberImportVisibility \
    ShioriShared/CommunityWenkuLogin.swift Tests/CommunityWenkuLoginChecks.swift -o "$tmp/checkWenkuLogin"
"$tmp/checkWenkuLogin"
"${swift[@]}" -enable-upcoming-feature MemberImportVisibility \
    ShioriShared/CommunityZaimanhuaLogin.swift Tests/CommunityZaimanhuaLoginChecks.swift -o "$tmp/checkZaimanhuaLogin"
"$tmp/checkZaimanhuaLogin"
"${swift[@]}" -enable-upcoming-feature MemberImportVisibility \
    ShioriShared/CommunitySourcePreferences.swift Tests/CommunitySourcePreferencesChecks.swift \
    "${runner_flags[@]}" -o "$tmp/checkSourcePrefs"
"$tmp/checkSourcePrefs"
"${swift[@]}" -enable-upcoming-feature MemberImportVisibility \
    ShioriShared/{PlatformBridge,LocalKeychainStore,CommunitySourcePreferences,CommunityTokenLogin,CommunityPicacomicLogin,CommunityNoyAcgLogin}.swift \
    Tests/CommunityThirdPartyLoginChecks.swift \
    "${runner_flags[@]}" -o "$tmp/checkThirdPartyLogin"
"$tmp/checkThirdPartyLogin"
"${swift[@]}" -enable-upcoming-feature MemberImportVisibility \
    ShioriShared/{PlatformBridge,LocalKeychainStore,CommunityPrivacyPolicy,ReadingServerClient,KavitaClient,SuwayomiClient,MihonExtensionClient,SuwayomiConnections,MihonSourceBridge}.swift \
    ShioriShared/CommunitySource{Loader,Policy,Catalog}.swift ShioriShared/CommunityLegacy{Module,Runner}.swift ShioriShared/CommunityLocalSourcePackage.swift ShioriShared/CommunityCustomIndexStore.swift ShioriShared/CommunityCustomIndex.swift \
    Tests/CommunitySource{Fixture,LoaderChecks}.swift \
    "${runner_flags[@]}" -o "$tmp/checkLoader"
wasm="$packages/checkouts/AidokuMacRunner/Tests/AidokuRunnerTests/Resources/Payload/main.wasm"
suite="test.shiori.indexes.$(uuidgen)"
"$tmp/checkLoader" "$wasm" save "$suite"
"$tmp/checkLoader" "$wasm" load "$suite"
python3 Tests/CommunityLegacyFixture.py "$tmp"
"$tmp/checkLoader" "$wasm" "$tmp"
