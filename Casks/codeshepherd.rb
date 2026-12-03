cask "codeshepherd" do
  version "0.2.7"
  sha256 "8122c88c3e171306ed217b37a92c992a5fbb1aabc075445954e35abcaa65030a"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
