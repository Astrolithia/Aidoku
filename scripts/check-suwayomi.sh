#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -O -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -parse-as-library \
    ShioriShared/{PlatformBridge,LocalKeychainStore,CommunityPrivacyPolicy,ReadingServerClient,KavitaClient,SuwayomiClient,ReadingServerProgressWriter}.swift \
    Tests/SuwayomiChecks.swift -o "$tmp/check"
unset SHIORI_SUWAYOMI_FIXTURE
if [[ -n ${SUWAYOMI_TEST_JAR:-} ]]; then
    python3 -B Tests/SuwayomiFixture.py "$SUWAYOMI_TEST_JAR" "$tmp/check"
else
    "$tmp/check"
fi
