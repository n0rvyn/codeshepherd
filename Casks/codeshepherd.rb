cask "codeshepherd" do
  version "0.2.6"
  sha256 "03521e849041da29ce33cce2747084f3e1a5763d352323e1a521abb8e64dc69c"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
