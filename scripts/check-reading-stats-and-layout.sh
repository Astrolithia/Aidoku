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
check CommunityReadingLog AidokuShared/CommunityReadingLog.swift
check CommunityReadingMeter AidokuShared/CommunityReading{Meter,Log}.swift
"$tmp/CommunityReadingMeter" --corrupt
check MobilePaperFold AidokuMobile/MobilePaperFold.swift
check MobileSourceBookLayout AidokuMobile/MobileSourceBookLayout.swift
check MobileBannerLayout AidokuMobile/MobileBannerLayout.swift
check MobileNovelBookLayout AidokuShared/CommunityNovelBookLayout.swift AidokuMobile/MobileNovelBookLayout.swift
for test in CommunityNovelBookLayout CommunityNovelPageTurn; do
    check "$test" AidokuShared/Community{MangaTurnInput,MangaCurlGeometry,NovelBookLayout,NovelPageTurn}.swift
done
check CommunityNovelPageSlice AidokuShared/CommunityNovelPageSlice.swift
check CommunityNovelParagraphSpacing AidokuShared/CommunityNovelParagraphSpacing.swift
