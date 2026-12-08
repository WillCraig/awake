#!/usr/bin/env bash
# Build, Developer ID sign, notarize, staple, and attach a draft GitHub Release.
# See docs/RELEASING.md. This never publishes the release and never makes the repo public.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

team_id="R956U7L6NL"
notary_profile="awake-notary"
entitlements="$root/packaging/Awake.entitlements"

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

if [[ "$(uname -s)" != "Darwin" ]]; then
  die "scripts/release.sh signs and notarizes on macOS. This machine is $(uname -s)."
fi

# The version is git-derived (AGENTS.md): VERSION holds MAJOR.MINOR and
# the baseline, scripts/version.ts computes PATCH and the build number.
# Never hand-bump; the tag is created by CI on every push to main and
# must equal the computed version.
if ! command -v bun >/dev/null 2>&1; then
  die "scripts/release.sh needs bun to compute the git-derived version (AGENTS.md)."
fi
version=$(bun "$root/scripts/version.ts" --print)
build_number=$(bun "$root/scripts/version.ts" --print-build-number)
echo "Releasing Awake ${version} (build ${build_number})"
bun "$root/scripts/version.ts" --write-swift >/dev/null

tag="${1:-${RELEASE_TAG:-}}"
if [[ -z "$tag" && "${GITHUB_REF:-}" == refs/tags/v* ]]; then
  tag="${GITHUB_REF#refs/tags/}"
fi
if [[ -z "$tag" ]]; then
  tag="v${version}"
fi
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  die "Usage: scripts/release.sh [vX.Y.Z] (tag must equal the git-derived version, or push to main and let CI tag)."
fi
if [[ "$tag" != "v${version}" ]]; then
  die "Tag ${tag} does not match the git-derived version v${version}. Never hand-bump; let CI tag main."
fi

if [[ ! -f "$entitlements" ]]; then
  die "Missing $entitlements"
fi
if grep -q 'com.apple.security.app-sandbox' "$entitlements"; then
  die "packaging/Awake.entitlements must not enable the app sandbox."
fi

identity=$(security find-identity -v -p codesigning | sed -n "s/.*\"\\(Developer ID Application:.*(${team_id})\\)\"/\\1/p" | sed -n '1p')
if [[ -z "$identity" ]]; then
  cat >&2 <<EOF
No "Developer ID Application" certificate for team ${team_id} is in this keychain.
An "Apple Development" certificate cannot be notarized.

Create one in Xcode: Settings > Accounts > Manage Certificates > + > Developer ID Application.
The team is William Craig (${team_id}). If macOS asks, allow codesign to use the key.

Then re-run: scripts/release.sh ${tag}
Details: docs/RELEASING.md
EOF
  exit 1
fi

notary_err=$(mktemp)
if ! xcrun notarytool history --keychain-profile "$notary_profile" > /dev/null 2>"$notary_err"; then
  if grep -Eiq 'profile|keychain|credential|not found' "$notary_err"; then
    cat >&2 <<EOF
The notarytool keychain profile "${notary_profile}" is missing.

Create an app-specific password at https://appleid.apple.com and store it:

  xcrun notarytool store-credentials ${notary_profile} \\
    --apple-id "YOUR_APPLE_ID" \\
    --team-id ${team_id} \\
    --password "YOUR_APP_SPECIFIC_PASSWORD"

Then re-run: scripts/release.sh ${tag}
Details: docs/RELEASING.md
EOF
    rm -f "$notary_err"
    exit 1
  fi
  cat "$notary_err" >&2
  rm -f "$notary_err"
  die "notarytool history failed. The profile may be present, but Apple could not be reached."
fi
rm -f "$notary_err"

echo "Building release binaries with SwiftPM"
# One `swift build` invocation. Repeating --product keeps only the last
# product, which drops awake, awake-daemon, and awake-mcp.
swift build -c release

build_dir="$root/.build/release"
for bin in awake awake-daemon awake-mcp AwakeMenuBar; do
  if [[ ! -x "$build_dir/$bin" ]]; then
    die "Missing $build_dir/$bin. swift build -c release did not produce it."
  fi
done

dist="$root/.build/release-dist"
rm -rf "$dist"
app="$dist/Awake.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/skills/awake" "$app/Contents/Library/LaunchAgents"

cp "$build_dir/AwakeMenuBar" "$app/Contents/MacOS/AwakeMenuBar"
cp "$build_dir/awake" "$app/Contents/MacOS/awake"
cp "$build_dir/awake-daemon" "$app/Contents/MacOS/awake-daemon"
cp "$build_dir/awake-mcp" "$app/Contents/MacOS/awake-mcp"
chmod 755 "$app/Contents/MacOS/"*

cp "$root/Sources/AwakeMenu/Info.plist" "$app/Contents/Info.plist"
plist_buddy=/usr/libexec/PlistBuddy
"$plist_buddy" -c "Delete :CFBundleShortVersionString" "$app/Contents/Info.plist" 2> /dev/null || true
"$plist_buddy" -c "Add :CFBundleShortVersionString string ${version}" "$app/Contents/Info.plist"
"$plist_buddy" -c "Delete :CFBundleVersion" "$app/Contents/Info.plist" 2> /dev/null || true
"$plist_buddy" -c "Add :CFBundleVersion string ${build_number}" "$app/Contents/Info.plist"
"$plist_buddy" -c "Delete :CFBundleInfoDictionaryVersion" "$app/Contents/Info.plist" 2> /dev/null || true
"$plist_buddy" -c "Add :CFBundleInfoDictionaryVersion string 6.0" "$app/Contents/Info.plist"

cp "$root/App/Awake/Library/LaunchAgents/com.willcraig.awake.daemon.plist" \
  "$app/Contents/Library/LaunchAgents/com.willcraig.awake.daemon.plist"
cp "$root/skills/awake/SKILL.md" "$app/Contents/Resources/skills/awake/SKILL.md"

echo "Signing with: $identity"
for bin in awake awake-daemon awake-mcp AwakeMenuBar; do
  codesign --force --options runtime --timestamp \
    --entitlements "$entitlements" \
    --sign "$identity" \
    "$app/Contents/MacOS/$bin"
done
codesign --force --options runtime --timestamp \
  --entitlements "$entitlements" \
  --sign "$identity" \
  "$app"

codesign --verify --strict --verbose=2 "$app"
entitlement_dump=$(codesign -d --entitlements :- "$app" 2> /dev/null || true)
if printf '%s' "$entitlement_dump" | grep -q 'com.apple.security.app-sandbox'; then
  die "codesign entitlements include the app sandbox. Refusing to notarize."
fi

work="$dist/notarize"
mkdir -p "$work"
notarize_zip="$work/Awake-notarize.zip"
ditto -c -k --keepParent "$app" "$notarize_zip"

echo "Notarizing (this waits for Apple)"
xcrun notarytool submit "$notarize_zip" --keychain-profile "$notary_profile" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"

dmg="$dist/Awake-${version}.dmg"
zip="$dist/Awake-${version}.zip"
sums="$dist/Awake-${version}.sha256"
rm -f "$dmg" "$zip" "$sums"
hdiutil create -volname "Awake" -srcfolder "$app" -ov -format UDZO "$dmg" > /dev/null
ditto -c -k --keepParent "$app" "$zip"
(
  cd "$dist"
  shasum -a 256 "Awake-${version}.dmg" "Awake-${version}.zip" > "Awake-${version}.sha256"
)

if ! command -v gh > /dev/null 2>&1; then
  die "gh is not on PATH. The signed artifacts are in $dist. Install GitHub CLI to attach the draft release."
fi
if [[ -z "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ]]; then
  die "GH_TOKEN is not set. The signed artifacts are in $dist. Export a token that can create releases in this private repo."
fi
export GH_TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"

notes=$(
  cat <<EOF
Draft release of Awake ${version}. The repository stays private and this release is not published.

The disk image and zip contain the stapled Awake.app. \`awake\`, \`awake-mcp\`, and \`awake-daemon\` are inside \`Contents/MacOS\`.

\`awake install\` is what registers the login item. Installing the app does not do that by itself.
EOF
)

if gh release view "$tag" > /dev/null 2>&1; then
  gh release upload "$tag" --clobber "$dmg" "$zip" "$sums"
else
  gh release create "$tag" --draft --title "Awake ${version}" --notes "$notes" "$dmg" "$zip" "$sums"
fi

echo "Draft release ${tag} is ready. It is not published."
