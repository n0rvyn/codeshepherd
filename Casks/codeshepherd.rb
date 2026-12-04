cask "codeshepherd" do
  version "0.2.10"
  sha256 "f9331c9baf98d57c4f3fee161b9f925f54b1bd2bf12d21593841abddad253971"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
