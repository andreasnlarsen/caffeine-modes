#!/bin/zsh
set -euo pipefail

fail() {
    print -ru2 -- "$1"
    exit 1
}

if [[ $# != 1 || ( "$1" != --local && "$1" != --published ) ]]; then
    print -u2 "Usage: Scripts/verify-live.sh --local | --published"
    exit 2
fi

project_root="${0:A:h:h}"
source "$project_root/Scripts/release-metadata.sh"

if [[ "$1" == --local ]]; then
    bundle="/Applications/Caffeine Modes.app"
    executable="$bundle/Contents/MacOS/CaffeineModes"
    "$project_root/Scripts/verify-app.sh" "$bundle" --developer-id
    pid="$(pgrep -x CaffeineModes)" || fail "Caffeine Modes is not running."
    [[ "$pid" == <-> ]] || fail "Expected one running Caffeine Modes process."
    inode="$(stat -f %i "$executable")"
    lsof -a -p "$pid" -d txt -Ffni | awk -v inode="i$inode" -v name="n$executable" '
        /^f/ { same_inode = same_name = 0 }
        $0 == inode { same_inode = 1 }
        $0 == name { same_name = 1 }
        same_inode && same_name { found = 1 }
        END { exit !found }
    ' || fail "Running executable does not match the installed app."
    printf 'PASS LOCAL %s (build %s) PID %s\n' "$version" "$build_number" "$pid"
    exit 0
fi

export GH_HOST=github.com
repo="andreasnlarsen/caffeine-modes"
tag="v$version"
asset="${dmg:t}"
url="https://github.com/$repo/releases/download/$tag/$asset"
latest="$(gh api "repos/$repo/releases/latest" --jq '
    select(.draft == false and .prerelease == false) |
    .tag_name as $tag | .assets[] |
    select(.state == "uploaded" and .size > 0 and (.name | endswith(".dmg"))) |
    [$tag, .name, .browser_download_url] | join(" ")')"
[[ "$latest" == "$tag $asset $url" ]] || fail "Expected latest stable release $tag with $asset."

head="$(git -C "$project_root" rev-parse HEAD)"
commit="$(gh api "repos/$repo/commits/refs/tags/$tag" --jq .sha)"
[[ "$commit" == "$head" ]] || fail "Published tag $tag does not point to HEAD."

digest="$(gh release download "$tag" --repo "$repo" --pattern "$asset" -O - | shasum -a 256)"
if [[ -e "$dmg" ]]; then
    local_digest="$(shasum -a 256 < "$dmg")"
    [[ "$digest" == "$local_digest" ]] || fail "Downloaded $asset differs from the local DMG."
fi
sha="${digest%% *}"
placeholder='#{version}'
url_template="${url//$version/$placeholder}"
cask="$(gh api repos/andreasnlarsen/homebrew-tap/contents/Casks/caffeine-modes.rb \
    -H 'Accept: application/vnd.github.raw+json' | awk '
        $1 == "cask" || $1 == "version" || $1 == "sha256" || ($1 == "url" && $2 != ":url") {
            sub(/^[[:space:]]+/, ""); print
        }')"
expected="$(printf 'cask "caffeine-modes" do\nversion "%s"\nsha256 "%s"\nurl "%s"' "$version" "$sha" "$url_template")"
[[ "$cask" == "$expected" ]] || fail "Homebrew cask does not match $tag, SHA-256 $sha and $url."

printf 'PASS PUBLISHED %s %s SHA-256 %s\n' "$tag" "$commit" "$sha"
