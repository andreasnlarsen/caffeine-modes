#!/bin/zsh

if (( ${+APP_VERSION} || ${+BUILD_NUMBER} )); then
    print -u2 "Edit Resources/Info.plist and unset APP_VERSION and BUILD_NUMBER."
    exit 1
fi

plist="$project_root/Resources/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
build_number="$(plutil -extract CFBundleVersion raw "$plist")"
if [[ "$version" != <->.<->.<-> || "$build_number" != <1-> ]]; then
    print -u2 "Resources/Info.plist needs a three-part version and a positive integer build number."
    exit 1
fi

dmg="$project_root/dist/Caffeine-Modes-$version.dmg"
developer_identity="${DEVELOPER_ID_APPLICATION:-Developer ID Application: LEAD MEDIA AS (D79LWN85PJ)}"
profile="${NOTARY_PROFILE:-notchfocus-notary}"
developer_id='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = D79LWN85PJ'
