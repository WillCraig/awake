#!/usr/bin/env bash
# Stage the same Awake.app layout as scripts/release.sh, without signing.
# Signing and notarization stay in scripts/release.sh on the self-hosted Mac.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: assemble-unsigned-app.sh BIN_DIR APP_PATH" >&2
  exit 1
fi

bin_dir=$1
app=$2
root=$(cd "$(dirname "$0")/.." && pwd)

if [ "$(uname -s)" != "Darwin" ]; then
  echo "assemble-unsigned-app.sh is macOS-only (this host is $(uname -s))." >&2
  exit 1
fi

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/skills/awake" "$app/Contents/Library/LaunchAgents"

for name in awake awake-daemon awake-mcp AwakeMenuBar; do
  if [ ! -x "$bin_dir/$name" ]; then
    echo "missing $bin_dir/$name" >&2
    exit 1
  fi
  cp "$bin_dir/$name" "$app/Contents/MacOS/$name"
  chmod 755 "$app/Contents/MacOS/$name"
done

cp "$root/Sources/AwakeMenu/Info.plist" "$app/Contents/Info.plist"
# Stamp the bundle with the git-derived version and build number
# (AGENTS.md). The checked-in plist carries only 0.0.0/0 placeholders.
if ! command -v bun >/dev/null 2>&1; then
  echo "assemble-unsigned-app.sh needs bun to stamp CFBundleShortVersionString (AGENTS.md)" >&2
  exit 1
fi
stamp_version=$(bun "$root/scripts/version.ts" --print)
stamp_build=$(bun "$root/scripts/version.ts" --print-build-number)
plist_buddy=/usr/libexec/PlistBuddy
"$plist_buddy" -c "Delete :CFBundleShortVersionString" "$app/Contents/Info.plist" 2> /dev/null || true
"$plist_buddy" -c "Add :CFBundleShortVersionString string ${stamp_version}" "$app/Contents/Info.plist"
"$plist_buddy" -c "Delete :CFBundleVersion" "$app/Contents/Info.plist" 2> /dev/null || true
"$plist_buddy" -c "Add :CFBundleVersion string ${stamp_build}" "$app/Contents/Info.plist"
cp "$root/App/Awake/Library/LaunchAgents/com.willcraig.awake.daemon.plist" \
  "$app/Contents/Library/LaunchAgents/com.willcraig.awake.daemon.plist"
cp "$root/skills/awake/SKILL.md" "$app/Contents/Resources/skills/awake/SKILL.md"

plutil -lint "$app/Contents/Info.plist" >/dev/null
plutil -lint "$app/Contents/Library/LaunchAgents/com.willcraig.awake.daemon.plist" >/dev/null
plutil -lint "$root/packaging/Awake.entitlements" >/dev/null

executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")
if [ "$executable" != "AwakeMenuBar" ]; then
  echo "CFBundleExecutable is $executable" >&2
  exit 1
fi
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
if [ "$bundle_id" != "com.willcraig.awake" ]; then
  echo "CFBundleIdentifier is $bundle_id" >&2
  exit 1
fi
info_ver=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleInfoDictionaryVersion' "$app/Contents/Info.plist")
if [ "$info_ver" != "6.0" ]; then
  echo "CFBundleInfoDictionaryVersion is $info_ver" >&2
  exit 1
fi
lsui=$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$app/Contents/Info.plist")
if [ "$lsui" != "true" ]; then
  echo "LSUIElement is $lsui" >&2
  exit 1
fi
app_nap=$(/usr/libexec/PlistBuddy -c 'Print :NSAppSleepDisabled' "$app/Contents/Info.plist")
if [ "$app_nap" != "true" ]; then
  echo "NSAppSleepDisabled is $app_nap" >&2
  exit 1
fi
if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$root/packaging/Awake.entitlements" >/dev/null 2>&1; then
  echo "packaging/Awake.entitlements must not enable com.apple.security.app-sandbox" >&2
  exit 1
fi
label=$(/usr/libexec/PlistBuddy -c 'Print :Label' "$app/Contents/Library/LaunchAgents/com.willcraig.awake.daemon.plist")
if [ "$label" != "com.willcraig.awake.daemon" ]; then
  echo "LaunchAgent label is $label" >&2
  exit 1
fi
program=$(/usr/libexec/PlistBuddy -c 'Print :BundleProgram' "$app/Contents/Library/LaunchAgents/com.willcraig.awake.daemon.plist")
if [ "$program" != "Contents/MacOS/awake-daemon" ]; then
  echo "LaunchAgent BundleProgram is $program" >&2
  exit 1
fi
if [ ! -x "$app/$program" ]; then
  echo "LaunchAgent BundleProgram target is missing or not executable: $app/$program" >&2
  exit 1
fi
cmp -s "$root/skills/awake/SKILL.md" "$app/Contents/Resources/skills/awake/SKILL.md"

echo "unsigned app at $app"
