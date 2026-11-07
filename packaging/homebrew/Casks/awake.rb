cask "awake" do
  version "0.0.0"
  # Replaced by scripts/bump-homebrew-tap.sh when a draft release exists.
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/WillCraig/awake/releases/download/v#{version}/Awake-#{version}.zip",
      verified: "github.com/WillCraig/awake/"
  name "Awake"
  desc "Keep a Mac awake with a named, bounded hold"
  homepage "https://github.com/WillCraig/awake"

  depends_on macos: ">= :sonoma"

  app "Awake.app"
  binary "#{appdir}/Awake.app/Contents/MacOS/awake"

  caveats <<~EOS
    This tap and the awake repo are private. Until they are public, export
    HOMEBREW_GITHUB_API_TOKEN with access to WillCraig/awake and
    WillCraig/homebrew-tap before brew install.

    Installing the cask does not register a login item. Run `awake install`
    when you want the background item, and approve the prompt.
  EOS

  zap trash: [
    "~/Library/Application Support/awake",
  ]
end
