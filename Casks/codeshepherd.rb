cask "codeshepherd" do
  version "0.1.0"
  sha256 "1964f0730d716443210687fe9c09bcf2e8ac885a00bf9509c84b3ce216ac2011"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
