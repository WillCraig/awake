#!/usr/bin/env bash
# Copy packaging/homebrew/Casks/awake.rb into WillCraig/homebrew-tap and open a PR.
# Skips when HOMEBREW_TAP_TOKEN is unset. Never prints the token.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if [[ -z "${HOMEBREW_TAP_TOKEN:-}" ]]; then
  echo "HOMEBREW_TAP_TOKEN is not set. Skipping the Homebrew tap bump."
  echo "The cask source of truth remains packaging/homebrew/Casks/awake.rb."
  exit 0
fi

tag="${1:-${RELEASE_TAG:-}}"
if [[ -z "$tag" && "${GITHUB_REF:-}" == refs/tags/v* ]]; then
  tag="${GITHUB_REF#refs/tags/}"
fi
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: HOMEBREW_TAP_TOKEN=... scripts/bump-homebrew-tap.sh vX.Y.Z" >&2
  exit 1
fi
version="${tag#v}"

sums="${AWAKE_SHA256_FILE:-}"
if [[ -z "$sums" ]]; then
  sums=$(find "$root/.build/release-dist" "$root/dist" -name "Awake-${version}.sha256" -print 2> /dev/null | sed -n '1p' || true)
fi
if [[ -z "$sums" || ! -f "$sums" ]]; then
  echo "Could not find Awake-${version}.sha256. Set AWAKE_SHA256_FILE or run scripts/release.sh first." >&2
  exit 1
fi
sha=$(awk -v name="Awake-${version}.zip" '$2 == name { print $1; exit }' "$sums")
if [[ ! "$sha" =~ ^[0-9a-fA-F]{64}$ ]]; then
  echo "No sha256 for Awake-${version}.zip in $sums" >&2
  exit 1
fi

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

GIT_CONFIG_COUNT=1 \
  GIT_CONFIG_KEY_0="http.extraheader" \
  GIT_CONFIG_VALUE_0="AUTHORIZATION: bearer ${HOMEBREW_TAP_TOKEN}" \
  git clone --depth 1 "https://github.com/WillCraig/homebrew-tap.git" "$work/tap"

cask="$work/tap/Casks/awake.rb"
mkdir -p "$work/tap/Casks"
awk -v version="$version" -v sha="$sha" '
  /^[[:space:]]*version[[:space:]]+"/ && !done_version {
    sub(/"[^"]*"/, "\"" version "\"")
    done_version = 1
  }
  /^[[:space:]]*sha256[[:space:]]+"/ && !done_sha {
    sub(/"[^"]*"/, "\"" sha "\"")
    done_sha = 1
  }
  { print }
  END {
    if (!done_version || !done_sha) {
      exit 2
    }
  }
' "$root/packaging/homebrew/Casks/awake.rb" > "$cask"

readme="$work/tap/README.md"
if [[ ! -f "$readme" ]] || ! grep -q "HOMEBREW_GITHUB_API_TOKEN" "$readme"; then
  cat >> "$readme" <<'EOF'

## Private tap

awake and this tap are private. Until they are public, export `HOMEBREW_GITHUB_API_TOKEN` with access to `WillCraig/awake` and `WillCraig/homebrew-tap` before `brew tap` and `brew install --cask awake`.
EOF
fi

branch="awake-${tag}"
git -C "$work/tap" checkout -b "$branch"
git -C "$work/tap" add Casks/awake.rb README.md
if git -C "$work/tap" diff --cached --quiet; then
  echo "Homebrew tap already has Awake ${version}. No pull request opened."
  exit 0
fi
git -C "$work/tap" -c user.name="Will Craig" -c user.email="24501963+WillCraig@users.noreply.github.com" \
  commit -m "Update the awake cask to ${version}."

GIT_CONFIG_COUNT=1 \
  GIT_CONFIG_KEY_0="http.extraheader" \
  GIT_CONFIG_VALUE_0="AUTHORIZATION: bearer ${HOMEBREW_TAP_TOKEN}" \
  git -C "$work/tap" push --set-upstream origin "$branch"

GH_TOKEN="$HOMEBREW_TAP_TOKEN" gh pr create \
  --repo WillCraig/homebrew-tap \
  --base main \
  --head "$branch" \
  --title "Update the awake cask to ${version}" \
  --body "Bumps the private awake cask to ${version}. The repository stays private. Install still needs HOMEBREW_GITHUB_API_TOKEN until the tap is public."
