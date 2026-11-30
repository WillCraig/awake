#!/usr/bin/env bash
# Kill awake product processes started from this checkout or from /tmp/awake-smoke-*,
# then require pmset to show no keep-awake assertion of ours.
# --check only looks. It does not kill. The default mode always kills first.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=ci-power.sh
. "$root/scripts/ci-power.sh"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "drop-ci-power-assertions.sh is macOS-only (this host is $(uname -s))." >&2
  exit 1
fi

mode=${1:-kill}
if [ "$mode" = "--check" ]; then
  if ci_power_wait_clear; then
    echo "no product keep-awake assertion"
    exit 0
  fi
  echo "a keep-awake assertion is already present:" >&2
  ci_power_dump >&2
  exit 1
fi
if [ "$mode" != "kill" ]; then
  echo "usage: drop-ci-power-assertions.sh [--check]" >&2
  exit 1
fi

ci_power_kill_products "$root" TERM
sleep 0.4
ci_power_kill_products "$root" KILL
if ci_power_wait_clear; then
  echo "product keep-awake assertions are clear"
  exit 0
fi
echo "keep-awake assertion still present after killing product processes:" >&2
ci_power_dump >&2
exit 1
