cask "codeshepherd" do
  version "0.2.19"
  sha256 "ea5d6cecbc62e2bdc58074d42fcf4fe71bc26bfcc40892fc2f06bef65450ef19"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
