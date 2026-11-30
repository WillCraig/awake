# Helpers for the hosted macOS smoke test. Sourced, not executed.
# Bash 3.2 (macOS /bin/bash). A keep-awake assertion is one pmset still
# attributes to an awake product process, or one whose name is "awake".

ci_power_dump() {
  /usr/bin/pmset -g assertions 2>/dev/null || true
}

ci_power_dirty() {
  local dump
  dump=$(ci_power_dump)
  if printf '%s\n' "$dump" | grep -E 'pid [0-9]+\((awake|awake-daemon|awake-mcp|AwakeMenuBar)\)' >/dev/null; then
    return 0
  fi
  if printf '%s\n' "$dump" | grep -E 'named: "awake"|named: awake([^[:alnum:]_]|$)' >/dev/null; then
    return 0
  fi
  if printf '%s\n' "$dump" | grep -F 'ci-smoke' >/dev/null; then
    return 0
  fi
  return 1
}

ci_power_wait_clear() {
  local i=0
  while [ "$i" -lt 40 ]; do
    if ! ci_power_dirty; then
      return 0
    fi
    sleep 0.2
    i=$((i + 1))
  done
  return 1
}

# Product binaries this checkout built, or copies staged under /tmp/awake-smoke-*.
# Match argv[0] only, so a Python driver that merely names the binary is left alone.
ci_power_matching_pids() {
  local root=$1
  local line pid command first
  ps -ax -o pid=,command= | sed 's/^ *//' | while IFS= read -r line; do
    [ -n "$line" ] || continue
    pid=${line%% *}
    command=${line#* }
    case "$pid" in
      ''|*[!0-9]*) continue ;;
    esac
    first=${command%% *}
    case "$first" in
      "$root"/.build/*/awake|"$root"/.build/*/awake-daemon|"$root"/.build/*/awake-mcp|"$root"/.build/*/AwakeMenuBar)
        printf '%s\n' "$pid"
        ;;
      /tmp/awake-smoke-*/Awake.app/Contents/MacOS/awake|/tmp/awake-smoke-*/Awake.app/Contents/MacOS/awake-daemon|/tmp/awake-smoke-*/Awake.app/Contents/MacOS/awake-mcp|/tmp/awake-smoke-*/Awake.app/Contents/MacOS/AwakeMenuBar)
        printf '%s\n' "$pid"
        ;;
    esac
  done
}

ci_power_kill_products() {
  local root=$1
  local signal=$2
  local pid
  for pid in $(ci_power_matching_pids "$root"); do
    if [ "$pid" = "$$" ] || [ "$pid" = "$PPID" ]; then
      continue
    fi
    kill "-$signal" "$pid" 2>/dev/null || true
  done
}
