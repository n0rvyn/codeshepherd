cask "codeshepherd" do
  version "0.2.3"
  sha256 "f3a0d84abcefbfc0015d793fc53fed1a025999897094bc940ecb7f4ed2aa1d29"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
