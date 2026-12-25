#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
cd "$project_root"
bundle="${1:-$project_root/build/Caffeine Modes.app}"
Scripts/verify-app.sh "$bundle"

fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/Resources"
cp -R Scripts "$fixture/"
cp Resources/Info.plist "$fixture/Resources/"

expect_failure() {
    local expected="$1" output
    shift
    if output="$("$@" 2>&1)" || [[ "$output" != *"$expected"* ]]; then
        print -u2 "Expected '$expected' from $1. Got: $output"
        exit 1
    fi
}

for key in CFBundleShortVersionString CFBundleVersion; do
    cp Resources/Info.plist "$fixture/Resources/"
    current="$(plutil -extract "$key" raw Resources/Info.plist)"
    plutil -replace "$key" -string "9$current" "$fixture/Resources/Info.plist"
    expect_failure "$key mismatch" "$fixture/Scripts/verify-app.sh" "$bundle"
done
expect_failure "Resources/Info.plist" env APP_VERSION=0.0.1 Scripts/verify-app.sh "$bundle"
details="$(codesign -dv "$bundle" 2>&1)"
[[ "$details" == *'Signature=adhoc'* ]] || { print -u2 "Run Scripts/verify-app.sh first to create the ad hoc test build."; exit 1; }
expect_failure "Developer ID" Scripts/verify-app.sh "$bundle" --developer-id
Scripts/verify-comments.sh
printf 'PASS DEPLOYMENT CHECKS\n'
