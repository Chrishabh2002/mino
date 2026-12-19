# Homebrew cask template, filled at release: the Release workflow sets `version`
# and `sha256` (the SHA-256 of Mino-macOS.dmg as listed in SHA256SUMS) and
# attaches the filled mino.rb to the release. The zero placeholder below
# never matches a real download, so an unfilled cask fails closed.
cask "mino" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/Chrishabh2002/mino/releases/download/v#{version}/Mino-macOS.dmg",
      verified: "github.com/Chrishabh2002/mino/"
  name "Mino"
  desc "Open-source voice and screen agent that clicks and types in your apps"
  homepage "https://github.com/Chrishabh2002/mino"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "Mino.app"

  zap trash: [
    "~/.config/mino",
    "~/.mino",
    "~/Library/Application Support/Mino",
    "~/Library/Logs/Mino",
    "~/Library/Preferences/ai.mino.app.plist",
  ]

  caveats <<~EOS
    Mino is not notarized yet. The first time you open it, macOS blocks it:
    open System Settings > Privacy & Security and click Open Anyway.
  EOS
end
