cask "codeshepherd" do
  version "0.2.23"
  sha256 "da929a9164d61004b17dae4218d70f5acb3825835e4e09587b278f6d9a78e263"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
