# Releasing awake

`WillCraig/awake` is a public repository. Whether `WillCraig/homebrew-tap` becomes public is pending [#15](https://github.com/WillCraig/awake/issues/15). This document does not record that decision. `scripts/release.sh` and `.github/workflows/release.yml` build a Developer ID signed, notarized app and attach it to a **draft** GitHub Release. A draft is not published. Nothing in this flow publishes the release or the tap.

The release workflow runs on the self-hosted Mac (`runs-on: [self-hosted, macOS, ARM64]`) when `ci.yml` calls it with the tag it just created on every push to `main`, on a tag push, or on a manual run. It is not triggered by `pull_request`. Signing needs the Developer ID keychain on that Mac. Test CI is `.github/workflows/ci.yml` on `ubuntu-latest` and `macos-latest`.

The version is git-derived; never hand-bump it (see `AGENTS.md`). `VERSION` records `MAJOR.MINOR` and the baseline commit, and `scripts/version.ts` computes `PATCH` and the build number from first-parent counts. CI stamps every build with `bun scripts/version.ts --write-swift`, checks the result, tags every commit on `main` as an annotated `vX.Y.Z`, and attaches a draft release for that tag. A `MINOR` or `MAJOR` bump is Will's to make by changing `VERSION` with a `version-bump` label or note in the PR body.

Today the keychain has an Apple Development certificate only. That certificate cannot sign for distribution outside your own machines, and it cannot be notarized. Do the one-time setup below once, on the Mac that will run the release.

## 1. Developer ID Application certificate

1. Open Xcode.
2. Settings > Accounts.
3. Select the Apple ID for the paid Individual team **William Craig** (`R956U7L6NL`).
4. Manage Certificates.
5. Click `+` and choose **Developer ID Application**.

Confirm it landed:

```bash
security find-identity -v -p codesigning | grep 'Developer ID Application'
```

The line must contain `R956U7L6NL`. If macOS asks whether `codesign` may use the key, allow it (Always Allow is appropriate on this Mac).

## 2. Notary credentials

Create an app-specific password at [appleid.apple.com](https://appleid.apple.com) (Sign-In and Security > App-Specific Passwords). Then store a notarytool profile named `awake-notary`:

```bash
xcrun notarytool store-credentials awake-notary \
  --apple-id "YOUR_APPLE_ID" \
  --team-id R956U7L6NL \
  --password "YOUR_APP_SPECIFIC_PASSWORD"
```

Check it:

```bash
xcrun notarytool history --keychain-profile awake-notary
```

## 3. Cut a draft release

Pushing to `main` does it: CI checks the build, tags the commit `vX.Y.Z` (the git-derived version), and calls `release.yml` with that tag. The draft release for that tag then appears on GitHub. Leave it unpublished until you decide otherwise. Do not tag by hand: a hand tag that is not the computed version fails the release script, which refuses to build on a mismatch.

Or run locally (same check, same draft):

```bash
scripts/release.sh
```

Passing a tag argument is allowed only when it equals the computed version (for example re-running a failed release for a tag CI already created). The script refuses to run without the Developer ID certificate or the `awake-notary` profile, and it tells you which of the steps above is missing. On success it uploads `Awake-<version>.dmg`, `Awake-<version>.zip`, and `Awake-<version>.sha256` to a draft release.

`awake install` is still the command that registers the login item. Installing the app does not register it by itself. The first `awake install` can show the Login Items prompt.
