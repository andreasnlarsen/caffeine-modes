#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
source "$project_root/Scripts/release-metadata.sh"

security find-identity -v -p codesigning | rg -F "$developer_identity" >/dev/null
xcrun notarytool history --keychain-profile "$profile" --output-format json >/dev/null
printf 'PASS RELEASE PREREQUISITES\n'
