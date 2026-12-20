cask "codeshepherd" do
  version "0.2.24"
  sha256 "e31f35fc24148834b41b79fc3464efec80388c264e7d0e507e5ac5ef4b062eeb"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
