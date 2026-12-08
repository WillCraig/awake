#!/usr/bin/env bash
# Smoke-test the unsigned app, the CLI, and both MCP entry points on a Mac.
#
# Holds last at most 45s, so powerd releases a stranded assertion on its own.
# The EXIT trap also runs `awake off --all`, kills the processes this script
# started, and refuses to finish while pmset still lists one of them.
# This does not call `awake install`, does not load the LaunchAgent, and does
# not click the menu bar. AwakeMenuBar is launched with an isolated socket,
# state dir, and defaults suite so it verifies startup with no session and no
# sleep assertion without touching real user preferences.
#
# The daemon opens AwakeMenuBar from this run's bundle with NSWorkspace, so
# that copy is not a child of this script. The trap tracks every PID the
# script forks plus any AwakeMenuBar running out of an isolated
# /tmp/awake-smoke-* bundle, and reaps both. A real installed Awake.app and a
# user's own AwakeMenuBar match neither and are left alone.
#
# Pass --isolated (or set AWAKE_SMOKE_ISOLATED=1) on a developer Mac where
# /Applications/Awake.app is already installed or the LaunchAgent is loaded.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "smoke-hosted-macos.sh is macOS-only (this host is $(uname -s))." >&2
  exit 1
fi

isolated=${AWAKE_SMOKE_ISOLATED:-0}
while [ "$#" -gt 0 ]; do
  case "$1" in
    --isolated)
      isolated=1
      ;;
    -h|--help)
      echo "usage: smoke-hosted-macos.sh [--isolated]"
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      echo "usage: smoke-hosted-macos.sh [--isolated]" >&2
      exit 1
      ;;
  esac
  shift
done

hold_for=45s
work=
state=
socket=
app=
awake=
serve_pid=
menu_pid=
tracked_pids=
defaults_suite=
support=
support_before=absent
cursor_mcp=
cursor_before=absent
prefs=
prefs_before=absent
agent_loaded_before=0

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

track_pid() {
  [ -n "$1" ] || return 0
  tracked_pids="$tracked_pids $1"
}

# True when argv[0] is a product this run could have started: this run's
# isolated bundle, this checkout's build output, or an orphaned bundle under
# /tmp/awake-smoke-*. A signal can land after the PID is recycled, so callers
# re-check this before every kill. A /tmp/awake-smoke-* bundle whose directory
# still exists belongs to a concurrent run and is not ours to signal, and
# /Applications/Awake.app or a user's own copy never matches either way.
pid_is_ours() {
  local first dir
  first=$(ps -p "$1" -o command= 2>/dev/null) || return 1
  first=${first%% *}
  case "$first" in
    "$work"/Awake.app/Contents/MacOS/*)
      return 0
      ;;
    "$root"/.build/*/awake*|"$root"/.build/*/AwakeMenuBar)
      return 0
      ;;
    /tmp/awake-smoke-*/Awake.app/Contents/MacOS/*)
      dir=${first%%/Awake.app/*}
      [ -d "$dir" ] || return 0
      ;;
  esac
  return 1
}

# The daemon opens AwakeMenuBar with NSWorkspace, so that copy is not a child of
# this script and has no recorded PID. Find it by the isolated bundle it runs
# from: this run's $work, or — when the caller passes "all" — a /tmp/awake-smoke-*
# bundle whose directory is already gone, which is a stray from an earlier run
# that exited or was killed before its trap could reap it. A concurrent run's
# directory still exists, so its menu bar is never touched. That is the set
# scripts/ci-power.sh also treats as ours.
menu_stray_pids() {
  local line pid first dir
  ps -ax -o pid=,command= | sed 's/^ *//' | while IFS= read -r line; do
    [ -n "$line" ] || continue
    pid=${line%% *}
    first=${line#* }
    first=${first%% *}
    case "$pid" in
      ''|*[!0-9]*) continue ;;
    esac
    case "$first" in
      "$work"/Awake.app/Contents/MacOS/AwakeMenuBar)
        printf '%s\n' "$pid"
        ;;
      /tmp/awake-smoke-*/Awake.app/Contents/MacOS/AwakeMenuBar)
        if [ "${1:-run}" = "all" ]; then
          dir=${first%%/Awake.app/*}
          [ -d "$dir" ] || printf '%s\n' "$pid"
        fi
        ;;
    esac
  done
}

# A hold is what makes the daemon open the menu bar, so sweep after each one
# instead of waiting for the trap. Tracked here, they are already dead when it
# runs, but they stay listed so the final wait still proves they are gone.
sweep_menu_strays() {
  local pid
  for pid in $(menu_stray_pids); do
    track_pid "$pid"
    pid_is_ours "$pid" || continue
    kill -TERM "$pid" 2>/dev/null
  done
}

cleanup() {
  local status=$? pid ours
  trap - EXIT INT TERM
  set +e
  if [ -n "$awake" ] && [ -x "$awake" ] && [ -n "$socket" ]; then
    AWAKE_SOCKET="$socket" AWAKE_STATE_DIR="$state" AWAKE_OWNER=ci AWAKE_NO_KICKSTART=1 \
      "$awake" off --all >/dev/null 2>&1
  fi
  # Scan after the last daemon activity, since a hold can open the menu bar.
  for pid in $(menu_stray_pids all); do
    track_pid "$pid"
  done
  # Re-check argv[0] each time: a recorded PID can be recycled while the trap
  # waits, and the replacement is not ours to kill.
  ours=
  for pid in $tracked_pids; do
    if pid_is_ours "$pid"; then
      ours="$ours $pid"
      kill -TERM "$pid" 2>/dev/null
    fi
  done
  sleep 0.3
  for pid in $ours; do
    pid_is_ours "$pid" || continue
    kill -KILL "$pid" 2>/dev/null
  done
  for pid in $ours; do
    # A child this shell started stays a zombie until reaped, and kill -0
    # still succeeds on one, so wait on those before probing the live table.
    wait "$pid" 2>/dev/null
    wait_process_gone "$pid" || status=1
    wait_pid_clear "$pid" || status=1
  done
  if [ "$isolated" != "1" ]; then
    bash "$root/scripts/drop-ci-power-assertions.sh" || status=1
  fi
  if [ -n "$defaults_suite" ]; then
    defaults delete "$defaults_suite" >/dev/null 2>&1 || true
  fi
  case "$support" in
    */Library/Application\ Support/awake)
      if [ "$support_before" = "absent" ] && [ -d "$support" ]; then
        rm -rf "$support"
      fi
      ;;
  esac
  case "$work" in
    /tmp/awake-smoke-*)
      rm -rf "$work"
      ;;
  esac
  exit "$status"
}

trap cleanup EXIT
trap 'exit 1' INT TERM

agent_loaded() {
  launchctl print "gui/$(id -u)/com.willcraig.awake.daemon" >/dev/null 2>&1
}

run_text() {
  local expected=$1
  shift
  local output status
  set +e
  output=$("$@" 2>&1)
  status=$?
  set -e
  if [ "$status" -ne "$expected" ]; then
    printf 'exit %s, expected %s:\n%s\n%s\n' "$status" "$expected" "$*" "$output" >&2
    exit 1
  fi
  printf '%s' "$output"
}

run_json() {
  local dest=$1
  shift
  local status
  set +e
  "$@" >"$dest" 2>"$work/cmd.err"
  status=$?
  set -e
  if [ "$status" -ne 0 ]; then
    echo "command failed ($status): $*" >&2
    cat "$work/cmd.err" >&2 || true
    cat "$dest" >&2 || true
    exit 1
  fi
}

expect_status() {
  local system=$1
  local display=$2
  local reason=$3
  run_json "$work/status.json" "$awake" status --json
  python3 -c '
import json, sys
doc = json.load(open(sys.argv[1]))
want_system = sys.argv[2] == "true"
want_display = sys.argv[3] == "true"
reason = sys.argv[4]
eff = doc["effective"]
problems = []
if eff["keepingSystemAwake"] != want_system:
    problems.append("keepingSystemAwake=%s want %s" % (eff["keepingSystemAwake"], want_system))
if eff["keepingDisplayAwake"] != want_display:
    problems.append("keepingDisplayAwake=%s want %s" % (eff["keepingDisplayAwake"], want_display))
holds = doc.get("holds") or []
if reason:
    reasons = [hold.get("reason") for hold in holds]
    if reason not in reasons:
        problems.append("missing reason %s in %s" % (reason, reasons))
    if eff["holdCount"] != 1:
        problems.append("holdCount=%s want 1" % eff["holdCount"])
elif not want_system and not want_display and eff["holdCount"] != 0:
    problems.append("holdCount=%s want 0" % eff["holdCount"])
if problems:
    sys.stderr.write("\n".join(problems) + "\n")
    sys.stderr.write(json.dumps(doc) + "\n")
    raise SystemExit(1)
open(sys.argv[5], "w").write(str(doc["daemon"]["pid"]))
' "$work/status.json" "$system" "$display" "$reason" "$work/daemon.pid"
}

pid_assertion_text() {
  local pid=$1
  /usr/bin/pmset -g assertions 2>/dev/null | awk -v pid="$pid" '
    $0 ~ ("pid " pid "\\(") { capture = 1 }
    capture && $0 ~ /pid [0-9]+\(/ && $0 !~ ("pid " pid "\\(") { capture = 0 }
    capture { print }
  '
}

wait_for_type() {
  local pid=$1
  local type=$2
  local i=0
  local block
  while [ "$i" -lt 40 ]; do
    block=$(pid_assertion_text "$pid" || true)
    if printf '%s\n' "$block" | grep -F "$type" >/dev/null; then
      return 0
    fi
    sleep 0.2
    i=$((i + 1))
  done
  echo "pid $pid never showed $type in pmset" >&2
  printf '%s\n' "$block" >&2
  /usr/bin/pmset -g assertions >&2 || true
  return 1
}

wait_pid_clear() {
  local pid=$1
  local i=0
  while [ "$i" -lt 40 ]; do
    if ! /usr/bin/pmset -g assertions 2>/dev/null | grep -E "pid ${pid}\\(" >/dev/null; then
      return 0
    fi
    sleep 0.2
    i=$((i + 1))
  done
  echo "pid $pid still listed by pmset" >&2
  /usr/bin/pmset -g assertions >&2 || true
  return 1
}

wait_process_gone() {
  local pid=$1
  local i=0
  while [ "$i" -lt 30 ]; do
    if ! kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  echo "pid $pid survived SIGKILL" >&2
  ps -p "$pid" -o pid=,command= >&2 || true
  return 1
}

require_daemon_pid() {
  local daemon_pid
  daemon_pid=$(cat "$work/daemon.pid")
  if [ "$daemon_pid" != "$serve_pid" ]; then
    die "status is talking to pid $daemon_pid, not the server this script started ($serve_pid)"
  fi
  printf '%s' "$daemon_pid"
}

start_server() {
  local bin=$1
  shift
  : >"$work/server.out"
  : >"$work/server.err"
  "$bin" "$@" >"$work/server.out" 2>"$work/server.err" &
  serve_pid=$!
  track_pid "$serve_pid"
  local i=0
  while [ ! -S "$socket" ]; do
    if ! kill -0 "$serve_pid" 2>/dev/null; then
      echo "server exited before binding $socket" >&2
      cat "$work/server.err" >&2 || true
      exit 1
    fi
    i=$((i + 1))
    if [ "$i" -gt 50 ]; then
      echo "socket did not appear: $socket" >&2
      cat "$work/server.err" >&2 || true
      exit 1
    fi
    sleep 0.1
  done
  if ! grep -F "listening on $socket" "$work/server.err" >/dev/null; then
    echo "server did not log its socket" >&2
    cat "$work/server.err" >&2 || true
    exit 1
  fi
}

stop_server() {
  if [ -z "$serve_pid" ]; then
    return 0
  fi
  if kill -0 "$serve_pid" 2>/dev/null; then
    "$awake" off --all >/dev/null 2>&1 || true
    kill -TERM "$serve_pid" 2>/dev/null || true
    local i=0
    while kill -0 "$serve_pid" 2>/dev/null; do
      i=$((i + 1))
      if [ "$i" -gt 30 ]; then
        kill -KILL "$serve_pid" 2>/dev/null || true
        break
      fi
      sleep 0.1
    done
  fi
  wait "$serve_pid" 2>/dev/null || true
  local stopped=$serve_pid
  serve_pid=
  local i=0
  while [ -S "$socket" ]; do
    i=$((i + 1))
    if [ "$i" -gt 30 ]; then
      rm -f "$socket"
      break
    fi
    sleep 0.1
  done
  wait_pid_clear "$stopped"
}

take_hold() {
  local reason=$1
  local display_flag=$2
  local want_display=$3
  local with_lease=$4
  local -a args
  args=(on --json --owner ci --reason "$reason" --for "$hold_for" "$display_flag")
  if [ "$with_lease" = "lease" ]; then
    args+=(--lease 30s)
  fi
  run_json "$work/create.json" "$awake" "${args[@]}"
  local id daemon_pid renewed
  id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hold"]["id"])' "$work/create.json")
  expect_status true "$want_display" "$reason"
  daemon_pid=$(require_daemon_pid)
  wait_for_type "$daemon_pid" PreventUserIdleSystemSleep
  if [ "$want_display" = "true" ]; then
    wait_for_type "$daemon_pid" PreventUserIdleDisplaySleep
  else
    local block
    block=$(pid_assertion_text "$daemon_pid" || true)
    if printf '%s\n' "$block" | grep -F PreventUserIdleDisplaySleep >/dev/null; then
      echo "no-display hold still shows PreventUserIdleDisplaySleep" >&2
      printf '%s\n' "$block" >&2
      exit 1
    fi
  fi
  if [ "$with_lease" = "lease" ]; then
    renewed=$(run_text 0 "$awake" heartbeat --id "$id")
    case "$renewed" in
      *"renewed $id"*) ;;
      *) die "unexpected heartbeat output: $renewed" ;;
    esac
  fi
  run_text 0 "$awake" off --all >/dev/null
  expect_status false false ""
  wait_pid_clear "$daemon_pid"
  sweep_menu_strays
}

run_mcp() {
  local reason=$1
  shift
  python3 "$root/scripts/mcp_smoke.py" --reason "$reason" --owner ci "$@"
  expect_status false false ""
  local daemon_pid
  daemon_pid=$(require_daemon_pid)
  wait_pid_clear "$daemon_pid"
  sweep_menu_strays
}

launch_menu() {
  : >"$work/menu.out"
  : >"$work/menu.err"
  "$app/Contents/MacOS/AwakeMenuBar" \
    --socket "$socket" \
    --state-dir "$state" \
    --defaults-suite "$defaults_suite" \
    --reset-preferences \
    --disable-animations \
    --uitesting \
    >"$work/menu.out" 2>"$work/menu.err" &
  menu_pid=$!
  track_pid "$menu_pid"

  # Poll process liveness across startup (10 checks x 0.1s = 1s window) rather
  # than blind multi-second sleeps, and confirm it never claims a sleep assertion.
  local i=0
  while [ "$i" -lt 10 ]; do
    if ! kill -0 "$menu_pid" 2>/dev/null; then
      echo "AwakeMenuBar exited during startup (check $i)" >&2
      cat "$work/menu.out" >&2 || true
      cat "$work/menu.err" >&2 || true
      wait "$menu_pid" 2>/dev/null || true
      menu_pid=
      exit 1
    fi
    sleep 0.1
    i=$((i + 1))
  done

  local block
  block=$(pid_assertion_text "$menu_pid" || true)
  if printf '%s\n' "$block" | grep -E 'PreventUserIdleSystemSleep|PreventUserIdleDisplaySleep|PreventSystemSleep' >/dev/null; then
    echo "AwakeMenuBar took a sleep assertion without a menu session" >&2
    printf '%s\n' "$block" >&2
    exit 1
  fi
  echo "AwakeMenuBar stayed up cleanly with isolated state and no session."
  kill -TERM "$menu_pid" 2>/dev/null || true
  i=0
  while kill -0 "$menu_pid" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -gt 30 ]; then
      kill -KILL "$menu_pid" 2>/dev/null || true
      break
    fi
    sleep 0.1
  done
  wait "$menu_pid" 2>/dev/null || true
  local stopped=$menu_pid
  menu_pid=
  wait_pid_clear "$stopped"
}

snapshot() {
  local path=$1
  if [ -f "$path" ]; then
    shasum "$path" | awk '{print $1}'
  elif [ -e "$path" ]; then
    printf 'dir'
  else
    printf 'absent'
  fi
}

support_marker() {
  local now
  now=$(snapshot "$support/state.json")
  if [ "$now" = "absent" ] && [ -e "$support" ]; then
    printf 'dir'
    return
  fi
  printf '%s' "$now"
}

assert_unchanged() {
  local label=$1
  local path=$2
  local before=$3
  local now
  now=$(snapshot "$path")
  if [ "$now" != "$before" ]; then
    die "$label changed ($before -> $now)"
  fi
}

command -v python3 >/dev/null || die "python3 is required"
command -v swift >/dev/null || die "swift is required"

if agent_loaded; then
  agent_loaded_before=1
  if [ "$isolated" != "1" ]; then
    die "com.willcraig.awake.daemon is already loaded. Re-run with --isolated on a developer Mac."
  fi
fi
if [ "$isolated" != "1" ] && [ -x /Applications/Awake.app/Contents/MacOS/awake ]; then
  die "/Applications/Awake.app is already installed. Re-run with --isolated on a developer Mac."
fi

if [ "$isolated" != "1" ]; then
  bash "$root/scripts/drop-ci-power-assertions.sh" --check
else
  echo "running in --isolated local mode (existing install / LaunchAgent will not be touched)"
fi

real_home=$(python3 -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)')
support="$real_home/Library/Application Support/awake"
cursor_mcp="$real_home/.cursor/mcp.json"
prefs="$real_home/Library/Preferences/com.willcraig.awake.plist"
support_before=$(support_marker)
cursor_before=$(snapshot "$cursor_mcp")
prefs_before=$(snapshot "$prefs")

work=$(mktemp -d /tmp/awake-smoke-XXXXXX)
state="$work/state"
socket="$state/awake.sock"
app="$work/Awake.app"
defaults_suite="com.willcraig.awake.smoke.$(basename "$work" | tr -cd 'A-Za-z0-9')"
mkdir -p "$state" "$work/home"
export AWAKE_STATE_DIR="$state"
export AWAKE_SOCKET="$socket"
export AWAKE_OWNER=ci
export AWAKE_NO_KICKSTART=1
export AWAKE_DEFAULTS_SUITE="$defaults_suite"

# sun_path is 104 bytes. Keep the socket path well under that.
if [ "${#socket}" -gt 100 ]; then
  die "socket path is too long: $socket"
fi

echo "stamping git-derived version"
if ! command -v bun >/dev/null 2>&1; then
  die "smoke-hosted-macos.sh needs bun to stamp the git-derived version (AGENTS.md)"
fi
expected_version=$(bun "$root/scripts/version.ts" --print)
expected_build=$(bun "$root/scripts/version.ts" --print-build-number)
echo "expected version $expected_version (build $expected_build)"
bun "$root/scripts/version.ts" --write-swift >/dev/null

echo "building SwiftPM products"
bin_dir=$(swift build --show-bin-path | tail -n 1)
bash "$root/scripts/assemble-unsigned-app.sh" "$bin_dir" "$app"
awake="$app/Contents/MacOS/awake"

echo "CLI without a server"
version=$(run_text 0 "$awake" --version)
version_token=$(printf '%s' "$version" | awk '{print $NF}')
if [ "$version_token" != "$expected_version" ]; then
  die "unexpected version: $version (want $expected_version)"
fi
bundle_short=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
if [ "$bundle_short" != "$expected_version" ]; then
  die "bundle CFBundleShortVersionString is $bundle_short (want $expected_version)"
fi
bundle_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")
if [ "$bundle_version" != "$expected_build" ]; then
  die "bundle CFBundleVersion is $bundle_version (want $expected_build)"
fi
help_text=$(run_text 0 "$awake" --help)
case "$help_text" in
  *serve*) ;;
  *) die "help did not mention serve" ;;
esac
case "$help_text" in
  *mcp*) ;;
  *) die "help did not mention mcp" ;;
esac
run_text 2 "$awake" status >/dev/null

echo "setup dry-run"
setup_home="$work/home"
setup_out=$(run_text 0 "$awake" setup --dry-run --home "$setup_home" --client cursor)
case "$setup_out" in
  *"$setup_home/.cursor/mcp.json"*) ;;
  *) die "setup dry-run did not name the temp Cursor config: $setup_out" ;;
esac
if [ -e "$setup_home/.cursor/mcp.json" ]; then
  die "setup --dry-run wrote $setup_home/.cursor/mcp.json"
fi
case "$setup_out" in
  *"$awake"*) ;;
  *) die "setup dry-run did not use the bundled awake binary: $setup_out" ;;
esac

echo "awake serve"
start_server "$awake" serve
take_hold ci-smoke-system --no-display false lease
take_hold ci-smoke-display --display true no
run_mcp ci-smoke-mcp-cli --binary "$awake" --extra-arg mcp
run_mcp ci-smoke-mcp-bin --binary "$app/Contents/MacOS/awake-mcp"
stop_server

echo "awake-daemon"
start_server "$app/Contents/MacOS/awake-daemon"
take_hold ci-smoke-daemon --no-display false no
stop_server

echo "menu process"
launch_menu

now_support=$(support_marker)
if [ "$now_support" != "$support_before" ]; then
  die "Application Support state changed ($support_before -> $now_support)"
fi
assert_unchanged "Cursor mcp.json" "$cursor_mcp" "$cursor_before"
assert_unchanged "UserDefaults plist" "$prefs" "$prefs_before"
if [ "$agent_loaded_before" -eq 0 ] && agent_loaded; then
  die "smoke loaded com.willcraig.awake.daemon"
fi

echo "hosted macOS smoke passed"
