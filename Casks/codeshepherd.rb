cask "codeshepherd" do
  version "0.2.2"
  sha256 "2e2d9ec9841e35b4d82f38f2150def652c6dd77412d064c5a8037f1ac7e7a4dc"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
