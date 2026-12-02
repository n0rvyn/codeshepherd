cask "codeshepherd" do
  version "0.2.5"
  sha256 "ea2bff221baebb324151d0754f43a738bf79879f2619e3874ccd96972a7daeb4"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
