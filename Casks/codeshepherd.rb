cask "codeshepherd" do
  version "0.2.14"
  sha256 "7344a68af5448dd33f453be726d02dd5a4c7b1b76836df3cbf704752e9b4a8c6"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
