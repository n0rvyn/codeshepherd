cask "codeshepherd" do
  version "0.2.1"
  sha256 "3206c00f69f80ad1ebeb6a1c8a601c429aa5b02fbc47660cf7d917173d8b3fc9"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
