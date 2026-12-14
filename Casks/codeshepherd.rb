cask "codeshepherd" do
  version "0.2.21"
  sha256 "f1fadfc55ada4996c201b92e6d279d9c6516d1d57a901ce3fe2263a54cf338e8"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
