#!/usr/bin/env bash
# Build an isolated unsigned Awake.app and run the macOS XCUITest suite.
#
# Does not touch /Applications/Awake.app, ~/Library/Preferences/com.willcraig.awake.plist,
# or the LaunchAgent. Safe to run on a Mac that already has Awake installed.
#
# Usage:
#   bash scripts/test-ui.sh [--repeat N] [--only-testing TestName]
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "test-ui.sh is macOS-only (this host is $(uname -s))." >&2
  exit 1
fi

repeat=1
extra_xcode_args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repeat)
      shift
      repeat=${1:-}
      case "$repeat" in
        ''|*[!0-9]*|0)
          echo "--repeat requires a positive integer" >&2
          exit 1
          ;;
      esac
      ;;
    -h|--help)
      echo "usage: test-ui.sh [--repeat N] [xcodebuild test args...]"
      exit 0
      ;;
    *)
      extra_xcode_args+=("$1")
      ;;
  esac
  shift
done

command -v swift >/dev/null || { echo "swift is required" >&2; exit 1; }
command -v xcodebuild >/dev/null || { echo "xcodebuild is required" >&2; exit 1; }

echo "building SwiftPM products for UI tests"
swift build
bin_dir=$(swift build --show-bin-path | tail -n 1)

ui_stage="$root/.build/ui-test"
app="$ui_stage/Awake.app"
derived="$ui_stage/DerivedData"
mkdir -p "$ui_stage"

bash "$root/scripts/assemble-unsigned-app.sh" "$bin_dir" "$app"

# Give the staged UI-test bundle a dedicated bundle identifier so LaunchServices
# never reuses or interferes with an already-running /Applications/Awake.app.
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.willcraig.awake.uitest-target' "$app/Contents/Info.plist"
codesign --force --deep --sign - "$app" >/dev/null 2>&1
codesign --verify --deep --strict "$app"

run_index=1
while [ "$run_index" -le "$repeat" ]; do
  if [ "$repeat" -gt 1 ]; then
    echo "=== UI test run $run_index/$repeat ==="
  fi
  xcodebuild test \
    -project "$root/UITests/AwakeUITests.xcodeproj" \
    -scheme AwakeUITests \
    -destination 'platform=macOS' \
    -derivedDataPath "$derived" \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGN_STYLE=Manual \
    AD_HOC_CODE_SIGNING_ALLOWED=YES \
    DEVELOPMENT_TEAM="" \
    TEST_RUNNER_AWAKE_UI_TEST_APP="$app" \
    ${extra_xcode_args[@]+"${extra_xcode_args[@]}"}
  run_index=$((run_index + 1))
done

echo "UI tests passed ($repeat/$repeat)"
