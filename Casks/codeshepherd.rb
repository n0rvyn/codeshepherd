cask "codeshepherd" do
  version "0.2.16"
  sha256 "0ea73294c656502e2bd73660a861fc596b81027c161706d29a5ca0ac3c73d215"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
