cask "codex-quota-pet" do
  version "0.2.9"
  sha256 "c7daca0a9f47194c2a743922fb2d8d20d159d4dba5175f8c678ad4504cb56dac"

  url "https://github.com/HZGuoo/codex-quota-pet/releases/download/v#{version}/CodexQuotaPet-#{version}-macos-universal.zip"
  name "Codex Quota Pet"
  desc "Privacy-first local usage and workflow monitor for Codex"
  homepage "https://github.com/HZGuoo/codex-quota-pet"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :ventura"

  app "Codex Quota Pet.app"

  zap trash: [
    "~/Library/Preferences/io.github.HZGuoo.CodexQuotaPet.plist",
  ]
end
