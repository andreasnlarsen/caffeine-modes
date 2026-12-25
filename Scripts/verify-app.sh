#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
source "$project_root/Scripts/release-metadata.sh"
bundle="${1:-$project_root/build/Caffeine Modes.app}"
if (( $# > 2 )) || [[ $# == 2 && "$2" != --developer-id ]]; then
    print -u2 "Usage: Scripts/verify-app.sh [bundle [--developer-id]]"
    exit 2
fi

if [[ $# -eq 0 ]]; then
    CODE_SIGN_IDENTITY=- "$project_root/Scripts/build-app.sh" >/dev/null
fi
test -d "$bundle" || { print -u2 "App missing at $bundle"; exit 1; }
for key in CFBundleShortVersionString CFBundleVersion; do
    expected="$(plutil -extract "$key" raw "$plist")"
    actual="$(plutil -extract "$key" raw "$bundle/Contents/Info.plist")"
    if [[ "$expected" != "$actual" ]]; then
        print -u2 "$key mismatch in $bundle. Expected $expected from Resources/Info.plist, found $actual."
        exit 1
    fi
done

test -f "$bundle/Contents/Resources/Assets.car"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$bundle/Contents/Info.plist")" = "AppIcon"
asset_metadata="$(/usr/bin/assetutil -I "$bundle/Contents/Resources/Assets.car")"
[[ "$asset_metadata" == *'"PixelHeight" : 1024'* ]]

test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist")" = "com.andreaslar.caffeinemodes"
test "$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$bundle/Contents/Info.plist")" = "true"
test -n "$(/usr/libexec/PlistBuddy -c 'Print :NSAppleEventsUsageDescription' "$bundle/Contents/Info.plist")"

architectures="$(lipo -archs "$bundle/Contents/MacOS/CaffeineModes")"
[[ "$architectures" == *arm64* ]]
[[ "$architectures" == *x86_64* ]]

codesign --verify --all-architectures --deep --strict "$bundle"
if [[ "${2:-}" == --developer-id ]]; then
    codesign --verify --all-architectures -R="identifier \"com.andreaslar.caffeinemodes\" and $developer_id" "$bundle" || {
        print -u2 "Expected the Caffeine Modes Developer ID signature on $bundle."
        exit 1
    }
fi
for arch in arm64 x86_64; do
    details="$(codesign -d --arch "$arch" --verbose=4 "$bundle" 2>&1)"
    [[ "$details" == *'flags='*'(runtime)'* || "$details" == *'flags='*',runtime)'* ]] || {
        print -u2 "Missing hardened runtime on $arch."
        exit 1
    }
    entitlements="$(codesign -d --arch "$arch" --entitlements :- "$bundle" 2>/dev/null | tr -d '[:space:]')"
    [[ "$entitlements" == *'<key>com.apple.security.automation.apple-events</key><true/>'* ]]
done

printf 'PASS APP %s (%s)\n' "$version" "$build_number"
