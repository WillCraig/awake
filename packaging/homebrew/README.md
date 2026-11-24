# Homebrew cask

`Casks/awake.rb` is the cask source of truth. It installs `Awake.app` into `/Applications` and links `awake` from `Awake.app/Contents/MacOS/awake`.

WillCraig/homebrew-tap is a private repository. This checkout cannot push to it. `scripts/bump-homebrew-tap.sh` updates `Casks/awake.rb` there when `HOMEBREW_TAP_TOKEN` is set, and skips with a message when it is not.

The tap and awake are private today. Installing needs a token that can read both private repos. Whether they stay private is pending the distribution decision in [#15](https://github.com/WillCraig/awake/issues/15). These are the current private install steps, not a public-release path:

```bash
export HOMEBREW_GITHUB_API_TOKEN="a token that can read both private repos"
brew tap WillCraig/tap
brew install --cask awake
```

`brew tap WillCraig/tap` uses `WillCraig/homebrew-tap`. The token is a GitHub personal access token with access to those repositories. Do not commit it.
