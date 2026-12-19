cask "codex-quota-pet" do
  version "0.3.1"
  sha256 "e46102b618d6a976c02cce3ab98aab0ffca704b23601badf8d41d6283d5b684e"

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
