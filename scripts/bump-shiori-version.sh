#!/bin/bash
# Bump both apps once, before committing a release. Never mutate during Xcode builds.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
file=Shiori.xcconfig
version=$(awk '$1 == "MARKETING_VERSION" { print $3 }' "$file")
build=$(awk '$1 == "CURRENT_PROJECT_VERSION" { print $3 }' "$file")
[[ $version =~ ^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$ && $build =~ ^[1-9][0-9]*$ ]] || {
    echo 'Invalid version in Shiori.xcconfig' >&2; exit 1;
}
IFS=. read -r major minor patch <<<"$version"
case "$*" in
    patch) next="$major.$minor.$((patch+1))" ;;
    minor) next="$major.$((minor+1)).0" ;;
    major) next="$((major+1)).0.0" ;;
    *) echo 'Usage: scripts/bump-shiori-version.sh patch|minor|major' >&2; exit 1 ;;
esac
next_build=$((build+1))
tmp=$(mktemp "$file.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
awk -v version="$next" -v build="$next_build" '
    $1 == "MARKETING_VERSION" { $3 = version }
    $1 == "CURRENT_PROJECT_VERSION" { $3 = build }
    { print }
' "$file" > "$tmp"
chmod 0644 "$tmp"
mv "$tmp" "$file"
printf 'Shiori %s (%s) -> %s (%s)\n' "$version" "$build" "$next" "$next_build"
