# Shared checks for the two Bash packaging entry points. Run from the repo root.
check_shiori_bundle() {
    local plist=$1 expected_id=$2 key build
    for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
        [[ $(/usr/libexec/PlistBuddy -c "Print :$key" "$plist") == Shiori ]] || fail "unexpected $key"
    done
    [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist") == "$expected_id" ]] || fail 'bundle identifier changed'
    version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
    build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
    [[ $version =~ ^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$ ]] || fail 'expected major.minor.patch'
    [[ $build =~ ^[1-9][0-9]*$ ]] || fail 'invalid build number'
    grep -Fxq "MARKETING_VERSION = $version" Shiori.xcconfig &&
        grep -Fxq "CURRENT_PROJECT_VERSION = $build" Shiori.xcconfig || fail 'version differs from Shiori.xcconfig'
    printf 'Shiori %s (%s)\n' "$version" "$build"
}

# The temporary copy lives on the destination filesystem. Never replace a previous build.
publish_shiori_package() {
    local pending=$1 destination=$2
    if [[ -e $destination || -L $destination ]]; then
        [[ -f $destination && ! -L $destination ]] && cmp -s "$pending" "$destination" ||
            fail "refusing to overwrite $destination; use a new output directory or bump the version"
    else
        ln "$pending" "$destination" || fail "could not publish $destination"
    fi
}
