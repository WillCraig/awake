#!/usr/bin/env bash
# Public repo: a fork pull request runs pull_request workflows. Those jobs
# must not use a self-hosted runner. Release signing stays on the self-hosted
# Mac and must not trigger on pull_request.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
ci="$root/.github/workflows/ci.yml"
release="$root/.github/workflows/release.yml"

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

on_block() {
  awk '
    /^on:/ { on = 1; next }
    on && /^[^ #[:space:]]/ { on = 0 }
    on { print }
  ' "$1"
}

[ -f "$ci" ] || die "missing $ci"
[ -f "$release" ] || die "missing $release"

if grep -E '^[[:space:]]*runs-on:.*self-hosted' "$ci"; then
  die "ci.yml must not run jobs on a self-hosted runner"
fi
grep -E '^[[:space:]]*runs-on:[[:space:]]*ubuntu-latest[[:space:]]*$' "$ci" >/dev/null \
  || die "ci.yml needs an ubuntu-latest job"
grep -E '^[[:space:]]*runs-on:[[:space:]]*macos-latest[[:space:]]*$' "$ci" >/dev/null \
  || die "ci.yml needs a macos-latest job"

ci_on=$(on_block "$ci")
printf '%s\n' "$ci_on" | grep -E '^[[:space:]]*pull_request:' >/dev/null \
  || die "ci.yml must run on pull_request"

if grep -E '^[[:space:]]*runs-on:.*(ubuntu-latest|macos-latest)' "$release"; then
  die "release.yml must not use a GitHub-hosted runner"
fi
grep -E '^[[:space:]]*runs-on:.*self-hosted' "$release" >/dev/null \
  || die "release.yml must keep signing on the self-hosted Mac"

release_on=$(on_block "$release")
if printf '%s\n' "$release_on" | grep -E '^[[:space:]]*pull_request(_target)?:' >/dev/null; then
  die "release.yml must not trigger on pull_request"
fi
printf '%s\n' "$release_on" | grep -E '^[[:space:]]*push:' >/dev/null \
  || die "release.yml should still trigger on a tag push"
printf '%s\n' "$release_on" | grep -E '^[[:space:]]*workflow_dispatch:' >/dev/null \
  || die "release.yml should still allow a manual run"

for file in "$root"/.github/workflows/*.yml "$root"/.github/workflows/*.yaml; do
  [ -f "$file" ] || continue
  block=$(on_block "$file")
  if printf '%s\n' "$block" | grep -E '^[[:space:]]*pull_request(_target)?:' >/dev/null; then
    if grep -E '^[[:space:]]*runs-on:.*self-hosted' "$file"; then
      die "$file triggers on pull_request and uses a self-hosted runner"
    fi
  fi
done

echo "hosted runner policy ok"
