# Caffeine Modes deployment

Use the repository root in zsh. A local install updates one Mac. A public release updates [GitHub Releases](https://github.com/andreasnlarsen/caffeine-modes/releases) and the [Homebrew cask](https://github.com/andreasnlarsen/homebrew-tap/blob/main/Casks/caffeine-modes.rb). Neither process upgrades Amphetamine.

| Goal | Evidence |
| --- | --- |
| Check the running app on this Mac | `Scripts/verify-live.sh --local` verifies the installed version, build, signature and running executable. |
| Check the public release | From the release commit, `Scripts/verify-live.sh --published` checks the latest stable tag, commit, downloaded DMG and cask. It also compares the local DMG when present. |

## Prepare a version

1. Set `CFBundleShortVersionString` and `CFBundleVersion` in [Resources/Info.plist](../Resources/Info.plist). Use three version components and increase the integer build number. Leave `APP_VERSION` and `BUILD_NUMBER` unset.
2. Use macOS, Xcode with Swift 6.2 or later, ripgrep and an authenticated GitHub CLI. Use a separate checkout for release builds. The build step replaces `build/Caffeine Modes.app`.
3. Run the following checks. The app check builds an ad hoc universal app. The deployment checks exercise the failure cases on that test build.

```sh
Scripts/verify-spec.sh
Scripts/verify-safety.sh
Scripts/verify-coverage.sh
Scripts/verify-app.sh
Scripts/verify-deployment.sh
```

## Install on one Mac

Only do this when a local update was requested. Use the notarized DMG when available. For an unreleased build, use the same Developer ID as the installed app so macOS can recognize its Automation identity.

```sh
export CODE_SIGN_IDENTITY='Developer ID Application: LEAD MEDIA AS (D79LWN85PJ)'
Scripts/build-app.sh
unset CODE_SIGN_IDENTITY
Scripts/verify-app.sh "build/Caffeine Modes.app" --developer-id
```

Check that the mode is Off. If a session is active, let the owner decide when to stop it. Quit Caffeine Modes normally and wait for it to exit. Keep a copy of the existing app outside Applications. Use Finder to replace only `/Applications/Caffeine Modes.app`, then open that copy. Keep existing preferences and Amphetamine 5.3.2 with its matching Power Protect.

Run `Scripts/verify-live.sh --local`. Check Settings → Setup. The [hardware checks](../README.md#live-acceptance-check) lock the Mac and need a suitable time. A local replacement leaves Homebrew’s receipt unchanged.

## Publish a reviewed commit

Publication needs explicit approval, write access to both repositories, and the signing identity and Apple notary profile in Keychain. The defaults are in [release-metadata.sh](../Scripts/release-metadata.sh). If the profile is missing, use `xcrun notarytool store-credentials` interactively. Keep credentials out of this repository.

1. Merge the reviewed app PR after its checks pass. Use a clean checkout of the merged commit. Confirm that the intended tag and release are unused. Run the following in order, stopping at any failure. Apple receives the signed app and DMG for notarization.

```sh
git status --short --branch
commit=$(git rev-parse HEAD)
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
tag="v$version"
dmg="dist/Caffeine-Modes-$version.dmg"
Scripts/check-release-prerequisites.sh
Scripts/release.sh
Scripts/verify-requirement.sh REQ-009
shasum -a 256 "$dmg"
```

2. Review the release notes. The following commands create a tag at the exact build commit and attach the verified DMG. Use the app repository as `origin`.

```sh
git tag "$tag" "$commit"
git push origin "refs/tags/$tag"
gh release create "$tag" "$dmg" --verify-tag --title "Caffeine Modes $version" --generate-notes --latest
gh release download "$tag" --pattern "${dmg##*/}" -O - | shasum -a 256
```

3. Compare the downloaded checksum with the local checksum. When they match, update `version` and `sha256` in `andreasnlarsen/homebrew-tap` at `Casks/caffeine-modes.rb`. Keep the versioned URL. Check the cask syntax, review and merge the tap PR.
4. From the app release commit, run `Scripts/verify-live.sh --published`. Report the tag, commit, release link and checksum. A successful upload alone leaves the Homebrew update unverified.

## Recovery

- Local failure. Quit the replacement, restore the saved signed bundle, and launch it. Check it from its matching source revision. Leave preferences intact.
- Interrupted release. Inspect the notarization results in `dist/` and the existing GitHub tag, release and assets. Reuse an existing DMG only after `Scripts/verify-release.sh` passes and you confirm the build commit. The release script refuses to overwrite it. Preserve an incomplete image elsewhere before rebuilding an unpublished version.
- Partial publication. Verify any existing tag points to the intended commit and reuse the original published bytes. Resume at the missing step. If only the tap failed, correct the cask and rerun the public check.
- Faulty public release. With approval, restore the last known good cask version and checksum together. Publish the repair under a new version and build. Keep existing tags and published bytes immutable.
