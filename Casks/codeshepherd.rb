cask "codeshepherd" do
  version "0.2.22"
  sha256 "81fb55947491ac679d72d43df7dca71d2b5dcd137daa7a44629f15138cca2c6f"

  url "https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
