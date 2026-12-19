cask "codex-quota-pet" do
  version "0.2.10"
  sha256 "3c1d666cc05757475b7f5cc04035c599a9f0b9829b6601cad6047c0f9d24576c"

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
