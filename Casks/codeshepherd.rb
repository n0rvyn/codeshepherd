cask "codeshepherd" do
  version "0.2.0"
  sha256 "6e444eea4e56bb00ee0bb684f1f3dbf97dc5a2305dd4a9eac8cf1e0cf694b3e7"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
