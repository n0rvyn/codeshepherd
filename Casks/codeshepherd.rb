cask "codeshepherd" do
  version "0.2.18"
  sha256 "814e751a9586928f1003b71dafd9bd15085f3ef9ecd0d3a2f44c49c821649c03"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
