cask "codeshepherd" do
  version "0.2.12"
  sha256 "0cbb8149c08d0c0884a4748a961a211437b08531fdf70a3297b2d96785f4dc7e"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
