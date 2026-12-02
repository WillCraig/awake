# Homebrew cask

`Casks/awake.rb` is the cask source of truth. Once its version and sha256 point at a real zip, it installs `Awake.app` into `/Applications` and links `awake` from `Awake.app/Contents/MacOS/awake`.

`WillCraig/awake` is public. `WillCraig/homebrew-tap` is a private repository. This checkout cannot push to it. `scripts/bump-homebrew-tap.sh` updates `Casks/awake.rb` there when `HOMEBREW_TAP_TOKEN` is set, and skips with a message when it is not.

The cask in this repo is a placeholder: version `0.0.0` and a zero sha256. It does not install a real app. Installing from the tap still needs a token that can read `WillCraig/homebrew-tap`. Whether the tap becomes public is pending [#15](https://github.com/WillCraig/awake/issues/15). These are the current private-tap install steps, not a public-release path:

```bash
export HOMEBREW_GITHUB_API_TOKEN="a token that can read WillCraig/homebrew-tap"
brew tap WillCraig/tap
brew install --cask awake
```

`brew tap WillCraig/tap` uses `WillCraig/homebrew-tap`. The token is a GitHub personal access token with access to that tap. Do not commit it.
