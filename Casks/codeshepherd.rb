cask "codeshepherd" do
  version "0.2.13"
  sha256 "ffbc821c007110b53277032eb851cfe2d8db7deea32f04977391f45602860ecd"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
