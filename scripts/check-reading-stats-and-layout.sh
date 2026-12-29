#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
check() {
    local test=$1
    shift
    xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
        "$@" "Tests/${test}Checks.swift" -o "$tmp/$test"
    "$tmp/$test"
}
check CommunityReadingLog ShioriShared/CommunityReadingLog.swift
check CommunityReadingMeter ShioriShared/CommunityReading{Meter,Log}.swift
"$tmp/CommunityReadingMeter" --corrupt
check MobilePaperFold ShioriMobile/MobilePaperFold.swift
check MobileSourceBookLayout ShioriMobile/MobileSourceBookLayout.swift
check MobileBannerLayout ShioriMobile/MobileBannerLayout.swift
check MobileNovelBookLayout ShioriShared/CommunityNovelBookLayout.swift ShioriMobile/MobileNovelBookLayout.swift
for test in CommunityNovelBookLayout CommunityNovelPageTurn; do
    check "$test" ShioriShared/Community{MangaTurnInput,MangaCurlGeometry,NovelBookLayout,NovelPageTurn}.swift
done
check CommunityNovelPageSlice ShioriShared/CommunityNovelPageSlice.swift
check CommunityNovelParagraphSpacing ShioriShared/CommunityNovelParagraphSpacing.swift
