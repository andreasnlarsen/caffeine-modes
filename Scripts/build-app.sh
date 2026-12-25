#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
app_name="Caffeine Modes"
bundle="$project_root/build/$app_name.app"
contents="$bundle/Contents"
identity="${CODE_SIGN_IDENTITY:--}"
source "$project_root/Scripts/release-metadata.sh"

mkdir -p "$project_root/build" "$project_root/dist"
if [[ -e "$bundle" ]]; then
    rm -rf "$bundle"
fi

typeset -a binaries=()
for architecture in arm64 x86_64; do
    build_args=(
        --disable-sandbox
        --package-path "$project_root"
        --configuration release
        --product CaffeineModes
        --arch "$architecture"
        --scratch-path "$project_root/.build-$architecture"
    )
    swift build "${build_args[@]}"
    bin_dir="$(swift build "${build_args[@]}" --show-bin-path)"
    test -x "$bin_dir/CaffeineModes"
    binaries+=("$bin_dir/CaffeineModes")
done

mkdir -p "$contents/MacOS" "$contents/Resources"
lipo -create "${binaries[@]}" -output "$contents/MacOS/CaffeineModes"
cp "$project_root/Resources/Info.plist" "$contents/Info.plist"

"$project_root/Scripts/generate-icon.sh" >/dev/null
cp "$project_root/dist/AppIcon.icns" "$contents/Resources/AppIcon.icns"
cp "$project_root/dist/AppIcon.compiled/Assets.car" "$contents/Resources/Assets.car"
plutil -replace CFBundleIconName -string AppIcon "$contents/Info.plist"

sign_arguments=(--force --deep --options runtime --entitlements "$project_root/Resources/CaffeineModes.entitlements" --sign "$identity")
if [[ "$identity" != "-" ]]; then
    sign_arguments+=(--timestamp)
fi
codesign "${sign_arguments[@]}" "$bundle"
codesign --verify --deep --strict --verbose=2 "$bundle"

printf 'PASS APP BUILD\n'
