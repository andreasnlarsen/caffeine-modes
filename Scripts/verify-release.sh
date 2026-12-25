#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
source "$project_root/Scripts/release-metadata.sh"
image="${1:-$dmg}"
test -f "$image" || { print -u2 "DMG missing at $image"; exit 1; }
codesign --verify --strict --verbose=2 -R="$developer_id" "$image"
xcrun stapler validate "$image"
spctl --assess --type open --context context:primary-signature --verbose=2 "$image"

mount_point="$(mktemp -d)"
cleanup() {
    hdiutil detach -quiet "$mount_point" || return 1
    rmdir "$mount_point"
}
if ! hdiutil attach -readonly -nobrowse -quiet -mountpoint "$mount_point" "$image"; then
    rmdir "$mount_point"
    exit 1
fi
trap cleanup EXIT
bundle="$mount_point/Caffeine Modes.app"
"$project_root/Scripts/verify-app.sh" "$bundle" --developer-id
xcrun stapler validate "$bundle"
spctl --assess --type execute --verbose=2 "$bundle"

printf 'PASS RELEASE VERIFIED %s (%s)\n' "$version" "$build_number"
