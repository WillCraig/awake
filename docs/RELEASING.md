# Releasing awake

`WillCraig/awake` is a public repository. Whether `WillCraig/homebrew-tap` becomes public is pending [#15](https://github.com/WillCraig/awake/issues/15). This document does not record that decision. `scripts/release.sh` and `.github/workflows/release.yml` build a Developer ID signed, notarized app and attach it to a **draft** GitHub Release. A draft is not published. Nothing in this flow publishes the release or the tap.

The release workflow runs on a GitHub-hosted Mac (`macos-15`). No workflow in this repository uses a self-hosted runner, and `scripts/check-hosted-runners.sh` fails CI if one appears. The workflow is not triggered by `pull_request`. Test CI is `.github/workflows/ci.yml` on `ubuntu-latest` and `macos-latest`.

## What triggers it

- **A `v*` tag push** is the real release. It signs, notarizes, attaches a **draft** GitHub Release, and opens the Homebrew tap PR if `HOMEBREW_TAP_TOKEN` is set.
- **A manual run** (Actions > release > Run workflow) is a dry run by default (`dry_run: true`). It builds, and signs and notarizes when the secrets below exist, then uploads a workflow artifact. It never creates a GitHub Release or a tap PR. To publish from a manual run, start it from a `v*` tag with `dry_run` set to false.
- Without the signing secrets, a dry run still builds and assembles the unsigned app and says so. A real release fails and lists the missing secret names.

## 1. Repository secrets (one-time)

Add these under Settings > Secrets and actions > Actions. The workflow only references them by name.

| Secret | Holds |
| --- | --- |
| `DEVELOPER_ID_CERT_P12_BASE64` | The Developer ID Application certificate for team `R956U7L6NL` with its private key, exported as `.p12` and base64-encoded: `base64 -i DeveloperID.p12 \| pbcopy`. |
| `DEVELOPER_ID_CERT_PASSWORD` | The password you set when exporting that `.p12`. |
| `APPSTORE_CONNECT_API_KEY_P8` | The full text of the `AuthKey_XXXXXXXXXX.p8` file for an App Store Connect **Team** API key. |
| `APPSTORE_CONNECT_KEY_ID` | That API key's Key ID. |
| `APPSTORE_CONNECT_ISSUER_ID` | The Issuer ID shown on the App Store Connect Keys page. |
| `HOMEBREW_TAP_TOKEN` | Optional. A token that can push to `WillCraig/homebrew-tap` and open a PR there. Without it the tap step skips. |

To create the certificate: Xcode > Settings > Accounts > the paid Individual team **William Craig** (`R956U7L6NL`) > Manage Certificates > `+` > **Developer ID Application**. Then in Keychain Access, export the certificate with its private key as a `.p12`.

The job imports the `.p12` into a temporary keychain, writes the API key to a temporary file, and deletes both when it finishes.

## 2. Local release (optional)

`scripts/release.sh` still works on your Mac with the Developer ID certificate in the login keychain and a notarytool keychain profile named `awake-notary`:

```bash
xcrun notarytool store-credentials awake-notary \
  --apple-id "YOUR_APPLE_ID" \
  --team-id R956U7L6NL \
  --password "YOUR_APP_SPECIFIC_PASSWORD"
xcrun notarytool history --keychain-profile awake-notary
```

`AWAKE_DRY_RUN=1 scripts/release.sh v0.1.0` signs and notarizes but skips the GitHub Release.

## 3. Cut a draft release

```bash
git tag v0.1.0
git push origin v0.1.0
```

Or run locally:

```bash
scripts/release.sh v0.1.0
```

The tag push starts `.github/workflows/release.yml`. That workflow is not triggered by a pull request. The script refuses to publish without signing credentials, and it tells you which are missing. On success it uploads `Awake-<version>.dmg`, `Awake-<version>.zip`, and `Awake-<version>.sha256` to a draft release. Open the draft on GitHub and leave it unpublished until you decide otherwise.

`awake install` is still the command that registers the login item. Installing the app does not register it by itself. The first `awake install` can show the Login Items prompt.
