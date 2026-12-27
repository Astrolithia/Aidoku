#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -O -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -parse-as-library \
    AidokuShared/{PlatformBridge,LocalKeychainStore,CommunityPrivacyPolicy,ReadingServerClient,KavitaClient,SuwayomiClient,ReadingServerProgressWriter}.swift \
    Tests/KavitaChecks.swift -o "$tmp/check"
unset SHIORI_KAVITA_FIXTURE
if [[ -n ${KAVITA_TEST_ARCHIVE:-} ]]; then
    python3 -B Tests/KavitaFixture.py "$KAVITA_TEST_ARCHIVE" "$tmp/check"
else
    "$tmp/check"
fi
