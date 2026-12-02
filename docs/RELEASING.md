# Releasing awake

`WillCraig/awake` is a public repository. Whether `WillCraig/homebrew-tap` becomes public is pending [#15](https://github.com/WillCraig/awake/issues/15). This document does not record that decision. `scripts/release.sh` and `.github/workflows/release.yml` build a Developer ID signed, notarized app and attach it to a **draft** GitHub Release. A draft is not published. Nothing in this flow publishes the release or the tap.

The release workflow runs on the self-hosted Mac (`runs-on: [self-hosted, macOS, ARM64]`) for a tag push or a manual run. It is not triggered by `pull_request`. Signing needs the Developer ID keychain on that Mac. Test CI is `.github/workflows/ci.yml` on `ubuntu-latest` and `macos-latest`.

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

```bash
git tag v0.1.0
git push origin v0.1.0
```

Or run locally:

```bash
scripts/release.sh v0.1.0
```

The tag push starts `.github/workflows/release.yml`. That workflow is not triggered by a pull request. The script refuses to run without the Developer ID certificate or the `awake-notary` profile, and it tells you which of the steps above is missing. On success it uploads `Awake-<version>.dmg`, `Awake-<version>.zip`, and `Awake-<version>.sha256` to a draft release. Open the draft on GitHub and leave it unpublished until you decide otherwise.

`awake install` is still the command that registers the login item. Installing the app does not register it by itself. The first `awake install` can show the Login Items prompt.
