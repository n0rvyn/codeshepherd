cask "codeshepherd" do
  version "0.2.20"
  sha256 "ee032a03f1224df945a56a8e659713ff07a2913111611b3b8acce3510fee55f3"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
