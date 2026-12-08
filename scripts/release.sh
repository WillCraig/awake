#!/usr/bin/env bash
# Build, Developer ID sign, notarize, staple, and attach a draft GitHub Release.
# See docs/RELEASING.md. This never publishes the release and never makes the repo public.
#
# Credentials come from one of two places:
#   - Local Mac: the Developer ID Application certificate in the login keychain
#     and the notarytool keychain profile "awake-notary".
#   - GitHub-hosted runner: .github/workflows/release.yml imports the certificate
#     into a temporary keychain (AWAKE_KEYCHAIN) and writes an App Store Connect
#     API key to disk (AWAKE_NOTARY_KEY_PATH, AWAKE_NOTARY_KEY_ID,
#     AWAKE_NOTARY_ISSUER_ID).
# AWAKE_DRY_RUN=1 builds and signs but never creates or uploads to a GitHub Release.
# Without signing credentials a dry run stops after assembling the unsigned app.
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

tag="${1:-${RELEASE_TAG:-}}"
if [[ -z "$tag" && "${GITHUB_REF:-}" == refs/tags/v* ]]; then
  tag="${GITHUB_REF#refs/tags/}"
fi
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  die "Usage: scripts/release.sh vX.Y.Z (or push a v* tag, or pass the tag to the release workflow)."
fi
version="${tag#v}"

if [[ ! -f "$entitlements" ]]; then
  die "Missing $entitlements"
fi
if grep -q 'com.apple.security.app-sandbox' "$entitlements"; then
  die "packaging/Awake.entitlements must not enable the app sandbox."
fi

dry_run="${AWAKE_DRY_RUN:-}"
keychain_args=()
if [[ -n "${AWAKE_KEYCHAIN:-}" ]]; then
  keychain_args=("${AWAKE_KEYCHAIN}")
fi
identity=$(security find-identity -v -p codesigning ${keychain_args[@]+"${keychain_args[@]}"} | sed -n "s/.*\"\\(Developer ID Application:.*(${team_id})\\)\"/\\1/p" | sed -n '1p')

notary_auth=(--keychain-profile "$notary_profile")
if [[ -n "${AWAKE_NOTARY_KEY_PATH:-}" ]]; then
  if [[ -z "${AWAKE_NOTARY_KEY_ID:-}" || -z "${AWAKE_NOTARY_ISSUER_ID:-}" ]]; then
    die "AWAKE_NOTARY_KEY_PATH needs AWAKE_NOTARY_KEY_ID and AWAKE_NOTARY_ISSUER_ID too."
  fi
  notary_auth=(--key "$AWAKE_NOTARY_KEY_PATH" --key-id "$AWAKE_NOTARY_KEY_ID" --issuer "$AWAKE_NOTARY_ISSUER_ID")
fi

can_sign=1
if [[ -z "$identity" ]]; then
  if [[ -n "$dry_run" ]]; then
    echo "Dry run: no Developer ID Application certificate for team ${team_id}. Signing and notarizing will be skipped."
    can_sign=0
  else
    cat >&2 <<EOF
No "Developer ID Application" certificate for team ${team_id} is in the keychain.
An "Apple Development" certificate cannot be notarized.

On a GitHub-hosted runner, add the DEVELOPER_ID_CERT_P12_BASE64 and DEVELOPER_ID_CERT_PASSWORD
repository secrets. See docs/RELEASING.md.

On your Mac: Xcode > Settings > Accounts > Manage Certificates > + > Developer ID Application.
The team is William Craig (${team_id}). If macOS asks, allow codesign to use the key.

Then re-run: scripts/release.sh ${tag}
Details: docs/RELEASING.md
EOF
    exit 1
  fi
fi

if [[ "$can_sign" == 1 ]]; then
  notary_err=$(mktemp)
  if ! xcrun notarytool history "${notary_auth[@]}" > /dev/null 2>"$notary_err"; then
    if grep -Eiq 'profile|keychain|credential|not found|unauthorized|401|key' "$notary_err"; then
      cat "$notary_err" >&2
      if [[ -n "$dry_run" ]]; then
        echo "Dry run: notarytool credentials are missing or rejected. Signing and notarizing will be skipped." >&2
        can_sign=0
      else
        cat >&2 <<EOF
The notarytool credentials are missing or were rejected.

On a GitHub-hosted runner, add the APPSTORE_CONNECT_API_KEY_P8, APPSTORE_CONNECT_KEY_ID, and
APPSTORE_CONNECT_ISSUER_ID repository secrets (a Team API key). See docs/RELEASING.md.

On your Mac, store the keychain profile "${notary_profile}":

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
    else
      cat "$notary_err" >&2
      rm -f "$notary_err"
      die "notarytool history failed. The credentials may be fine, but Apple could not be reached."
    fi
  fi
  rm -f "$notary_err"
fi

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
"$plist_buddy" -c "Add :CFBundleVersion string ${version}" "$app/Contents/Info.plist"
"$plist_buddy" -c "Delete :CFBundleInfoDictionaryVersion" "$app/Contents/Info.plist" 2> /dev/null || true
"$plist_buddy" -c "Add :CFBundleInfoDictionaryVersion string 6.0" "$app/Contents/Info.plist"

cp "$root/App/Awake/Library/LaunchAgents/com.willcraig.awake.daemon.plist" \
  "$app/Contents/Library/LaunchAgents/com.willcraig.awake.daemon.plist"
cp "$root/skills/awake/SKILL.md" "$app/Contents/Resources/skills/awake/SKILL.md"

if [[ "$can_sign" == 0 ]]; then
  echo "Dry run: built and assembled the unsigned app at $app. Not signed, not notarized, nothing uploaded."
  exit 0
fi

echo "Signing with: $identity"
for bin in awake awake-daemon awake-mcp AwakeMenuBar; do
  codesign --force --options runtime --timestamp \
    --entitlements "$entitlements" \
    --sign "$identity" \
    ${keychain_args[@]+--keychain "${keychain_args[@]}"} \
    "$app/Contents/MacOS/$bin"
done
codesign --force --options runtime --timestamp \
  --entitlements "$entitlements" \
  --sign "$identity" \
  ${keychain_args[@]+--keychain "${keychain_args[@]}"} \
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
xcrun notarytool submit "$notarize_zip" "${notary_auth[@]}" --wait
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

if [[ -n "$dry_run" ]]; then
  echo "Dry run: signed and notarized artifacts are in $dist. No GitHub Release was created or changed."
  exit 0
fi

if ! command -v gh > /dev/null 2>&1; then
  die "gh is not on PATH. The signed artifacts are in $dist. Install GitHub CLI to attach the draft release."
fi
if [[ -z "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ]]; then
  die "GH_TOKEN is not set. The signed artifacts are in $dist. Export a token that can create releases in this repo."
fi
export GH_TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"

notes=$(
  cat <<EOF
Draft release of Awake ${version}. This release is not published.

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
