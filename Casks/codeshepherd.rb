cask "codeshepherd" do
  version "0.2.15"
  sha256 "c8863f510d60ddf81d6de239db8e03ac2aa9b7496b38208125e9ac9747c09c69"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
