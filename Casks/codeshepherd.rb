cask "codeshepherd" do
  version "0.2.4"
  sha256 "7042ccc6b7b661b7ef175a41d6597f2437fb8bae67a39dbaf5826ac426cb8670"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
