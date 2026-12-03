cask "codeshepherd" do
  version "0.2.8"
  sha256 "186ec650387646317da9c1dd2c07e71edcf33d64a6839ee936b9c9046df48af3"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
