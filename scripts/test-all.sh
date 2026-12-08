#!/usr/bin/env bash
# One-command local runner for Awake's static checks, SwiftPM test targets,
# isolated macOS smoke test, and macOS XCUITest suite.
#
# Usage:
#   bash scripts/test-all.sh [suite]
#
# Suites:
#   checks  Static checks (case collisions, runner policy, script syntax, plists)
#   unit    Core, Assertions, and App model/preferences/sandbox tests
#   daemon  Daemon socket, persistence, and LaunchAgent guard tests
#   cli     CLI parsing, exit codes, end-to-end commands, and agent setup tests
#   mcp     MCP server stdio end-to-end and edge-case tests
#   version Git-derived version calculation (bun test scripts/version.test.ts)
#   swift   All SwiftPM test targets (runs on Linux and macOS)
#   smoke   Isolated macOS smoke test (safe with installed Awake / LaunchAgent)
#   ui      macOS XCUITest suite for the menu bar app
#   all     checks + version + swift (and smoke + ui on macOS)
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

suite=${1:-all}

run_checks() {
  echo "==> static checks"
  bash "$root/scripts/check-case-collisions.sh"
  bash "$root/scripts/check-hosted-runners.sh"
  for script in \
    scripts/assemble-unsigned-app.sh \
    scripts/check-case-collisions.sh \
    scripts/check-hosted-runners.sh \
    scripts/ci-power.sh \
    scripts/drop-ci-power-assertions.sh \
    scripts/smoke-hosted-macos.sh \
    scripts/test-all.sh \
    scripts/test-ui.sh; do
    bash -n "$root/$script"
  done
  python3 -m py_compile "$root/scripts/mcp_smoke.py"
  python3 -c '
import plistlib, pathlib, sys
files = [
    "Sources/AwakeMenu/Info.plist",
    "packaging/Awake.entitlements",
    "App/Awake/Library/LaunchAgents/com.willcraig.awake.daemon.plist",
    "UITests/AwakeUITestHost/Info.plist",
    "UITests/AwakeUITests/Info.plist",
    "UITests/AwakeUITests/AwakeUITests.entitlements",
]
root = pathlib.Path(sys.argv[1])
for rel in files:
    path = root / rel
    with path.open("rb") as fh:
        data = plistlib.load(fh)
    if not isinstance(data, dict):
        raise SystemExit(f"{rel}: root plist object is not a dict")
print(f"validated {len(files)} plist files")
' "$root"
}

run_swift_filter() {
  local target=$1
  echo "==> swift test --filter $target"
  swift test --filter "$target"
}

run_unit() {
  echo "==> unit tests (AwakeCoreTests, AwakeAssertionsTests, AwakeAppTests)"
  swift test --filter AwakeCoreTests
  swift test --filter AwakeAssertionsTests
  swift test --filter AwakeAppTests
}

run_swift() {
  echo "==> full SwiftPM build and test suite"
  swift build
  swift test
}

run_version() {
  echo "==> version calculation (bun test)"
  if ! command -v bun >/dev/null 2>&1; then
    echo "version suite needs bun" >&2
    exit 1
  fi
  bun test "$root/scripts/version.test.ts"
}

run_smoke() {
  if [ "$(uname -s)" != "Darwin" ]; then
    echo "smoke suite is macOS-only (this host is $(uname -s))." >&2
    exit 1
  fi
  echo "==> isolated macOS smoke test"
  bash "$root/scripts/smoke-hosted-macos.sh" --isolated
}

run_ui() {
  if [ "$(uname -s)" != "Darwin" ]; then
    echo "ui suite is macOS-only (this host is $(uname -s))." >&2
    exit 1
  fi
  echo "==> macOS XCUITest suite"
  bash "$root/scripts/test-ui.sh"
}

case "$suite" in
  checks)
    run_checks
    ;;
  unit)
    run_unit
    ;;
  daemon)
    run_swift_filter AwakeDaemonTests
    ;;
  cli)
    run_swift_filter AwakeCLITests
    ;;
  mcp)
    run_swift_filter AwakeMCPTests
    ;;
  version)
    run_version
    ;;
  swift)
    run_swift
    ;;
  smoke)
    run_smoke
    ;;
  ui)
    run_ui
    ;;
  all)
    run_checks
    run_version
    run_swift
    if [ "$(uname -s)" = "Darwin" ]; then
      run_smoke
      run_ui
    else
      echo "note: skipping macOS-only smoke and ui suites on $(uname -s)"
    fi
    ;;
  -h|--help)
    sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'
    ;;
  *)
    echo "unknown suite: $suite" >&2
    echo "valid suites: checks, unit, daemon, cli, mcp, version, swift, smoke, ui, all" >&2
    exit 1
    ;;
esac
