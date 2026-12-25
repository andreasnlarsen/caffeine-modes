#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
source "$project_root/Scripts/release-metadata.sh"
if [[ -e "$dmg" ]]; then
    print -u2 "Refusing to overwrite $dmg. See docs/release-runbook.md for recovery."
    exit 1
fi
changes="$(git -C "$project_root" status --porcelain --untracked-files=normal)"
if [[ -n "$changes" ]]; then
    print -u2 "Build the release from a clean checkout of the reviewed commit."
    exit 1
fi

"$project_root/Scripts/check-release-prerequisites.sh"
CODE_SIGN_IDENTITY="$developer_identity" "$project_root/Scripts/build-app.sh"
"$project_root/Scripts/verify-app.sh" "$project_root/build/Caffeine Modes.app" --developer-id
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
stage="$work/dmg-root"
notary_zip="$work/app.zip"

ditto -c -k --keepParent "$project_root/build/Caffeine Modes.app" "$notary_zip"
xcrun notarytool submit "$notary_zip" \
    --keychain-profile "$profile" \
    --wait \
    --output-format json > "$project_root/dist/app-notarization-info.json"
rg -q '"status"[[:space:]]*:[[:space:]]*"Accepted"' "$project_root/dist/app-notarization-info.json"
xcrun stapler staple "$project_root/build/Caffeine Modes.app"
xcrun stapler validate "$project_root/build/Caffeine Modes.app"

mkdir "$stage"
ditto "$project_root/build/Caffeine Modes.app" "$stage/Caffeine Modes.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname "Caffeine Modes" -srcfolder "$stage" -format UDZO "$dmg"
codesign --force --timestamp --sign "$developer_identity" "$dmg"

xcrun notarytool submit "$dmg" \
    --keychain-profile "$profile" \
    --wait \
    --output-format json > "$project_root/dist/dmg-notarization-info.json"
rg -q '"status"[[:space:]]*:[[:space:]]*"Accepted"' "$project_root/dist/dmg-notarization-info.json"
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
"$project_root/Scripts/verify-release.sh" "$dmg"

printf 'PASS RELEASE %s\n' "$dmg"
