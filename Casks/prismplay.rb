cask "prismplay" do
  version "1.0.4"
  sha256 :no_check

  url "https://github.com/Spshulem/PrismPlay/releases/download/v#{version}/PrismPlay-#{version}-macOS.dmg"
  name "PrismPlay"
  desc "Open-source 5K/120Hz HDR10 cloud and remote game streaming client"
  homepage "https://github.com/Spshulem/PrismPlay"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sequoia"

  app "PrismPlay.app"

  zap trash: [
    "~/Library/Application Support/com.spencershulem.prismplay",
    "~/Library/Preferences/com.spencershulem.prismplay.plist"
  ]
end
