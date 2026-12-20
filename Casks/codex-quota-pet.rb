cask "codex-quota-pet" do
  version "0.3.2"
  sha256 "2467c0eac866c79e359742915f34809c6962372f6ec5b3b95f2977a59a63ab07"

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
