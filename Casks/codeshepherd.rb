cask "codeshepherd" do
  version "0.2.9"
  sha256 "e661821b98dce00101ca5dc810326c6340127caf9d6a80a879558de007bc7333"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
