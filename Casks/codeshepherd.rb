cask "codeshepherd" do
  version "0.2.17"
  sha256 "325b0fda0a0c3f98042682e396d4343ba146c3e8c2dbdeb599ecd9ac3a0f2c2e"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
