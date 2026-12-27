#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -O -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -parse-as-library \
    AidokuShared/{PlatformBridge,LocalKeychainStore,CommunityPrivacyPolicy,ReadingServerClient,KavitaClient,SuwayomiClient,ReadingServerProgressWriter}.swift \
    Tests/KomgaChecks.swift -o "$tmp/check"
unset SHIORI_KOMGA_FIXTURE
if [[ -n ${KOMGA_TEST_JAR:-} ]]; then
    python3 Tests/KomgaFixture.py "$KOMGA_TEST_JAR" "$tmp/check"
else
    "$tmp/check"
fi
