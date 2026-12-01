cask "awake" do
  version "0.0.0"
  # Replaced by scripts/bump-homebrew-tap.sh when a draft release exists.
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/WillCraig/awake/releases/download/v#{version}/Awake-#{version}.zip",
      verified: "github.com/WillCraig/awake/"
  name "Awake"
  desc "Named holds that prevent idle sleep"
  homepage "https://github.com/WillCraig/awake"

  depends_on macos: :sonoma

  app "Awake.app"
  binary "#{appdir}/Awake.app/Contents/MacOS/awake"

  zap trash: "~/Library/Application Support/awake"

  caveats <<~EOS
    This cask is a placeholder: version 0.0.0 and a zero sha256. It does
    not install a real app. WillCraig/awake is public. WillCraig/homebrew-tap
    is private. Export HOMEBREW_GITHUB_API_TOKEN with access to
    WillCraig/homebrew-tap before brew tap. Whether that tap becomes public
    is still open.

    Installing the cask does not register a login item. Run `awake install`
    when you want the background item, and approve the prompt.
  EOS
end
