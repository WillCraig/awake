#!/usr/bin/env bash
# Public repo: nothing here may run on a self-hosted runner. A fork pull request
# runs pull_request workflows, and a release job holds signing secrets.
# Rules:
#   - No workflow file uses a self-hosted runner (runs-on or a runner label).
#   - ci.yml runs on pull_request, on ubuntu-latest and macos-latest.
#   - release.yml runs on a GitHub-hosted Mac and never on pull_request or
#     pull_request_target, so a fork cannot reach its secrets.
#   - release.yml still triggers on a v* tag push and on workflow_dispatch, and
#     a manual run is a dry run unless it says otherwise.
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

# Comments may mention the words; only look at non-comment lines.
code() {
  grep -vE '^[[:space:]]*#' "$1" || true
}

[ -f "$ci" ] || die "missing $ci"
[ -f "$release" ] || die "missing $release"

found=0
for file in "$root"/.github/workflows/*.yml "$root"/.github/workflows/*.yaml; do
  [ -f "$file" ] || continue
  if code "$file" | grep -nE 'self-hosted'; then
    printf '%s\n' "$file uses a self-hosted runner" >&2
    found=1
  fi
done
[ "$found" = 0 ] || die "No workflow may use a self-hosted runner. This repository is public."

code "$ci" | grep -E '^[[:space:]]*runs-on:[[:space:]]*ubuntu-latest[[:space:]]*$' >/dev/null \
  || die "ci.yml needs an ubuntu-latest job"
code "$ci" | grep -E '^[[:space:]]*runs-on:[[:space:]]*macos-latest[[:space:]]*$' >/dev/null \
  || die "ci.yml needs a macos-latest job"

ci_on=$(on_block "$ci")
printf '%s\n' "$ci_on" | grep -E '^[[:space:]]*pull_request:' >/dev/null \
  || die "ci.yml must run on pull_request"

code "$release" | grep -E '^[[:space:]]*runs-on:[[:space:]]*macos-(15|latest)[[:space:]]*$' >/dev/null \
  || die "release.yml needs a GitHub-hosted macos-15 (or macos-latest) job for signing"

release_on=$(on_block "$release")
if printf '%s\n' "$release_on" | grep -E '^[[:space:]]*pull_request(_target)?:' >/dev/null; then
  die "release.yml must not trigger on pull_request"
fi
printf '%s\n' "$release_on" | grep -E '^[[:space:]]*push:' >/dev/null \
  || die "release.yml should still trigger on a tag push"
printf '%s\n' "$release_on" | grep -E '^[[:space:]]*workflow_dispatch:' >/dev/null \
  || die "release.yml should still allow a manual run"
printf '%s\n' "$release_on" | grep -E '^[[:space:]]*-[[:space:]]*"?v\*"?[[:space:]]*$' >/dev/null \
  || die "release.yml must trigger only on v* tags"
printf '%s\n' "$release_on" | grep -E '^[[:space:]]*branches:' >/dev/null \
  && die "release.yml must not trigger on a branch push"
code "$release" | grep -E 'dry_run:' >/dev/null \
  || die "release.yml needs a dry_run input so a manual run does not publish"

echo "hosted runner policy ok"
