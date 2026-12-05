cask "codeshepherd" do
  version "0.2.11"
  sha256 "c0fefdd66513a204b5f05b09af11b50d3c8baf54de857b19103e7505b790a40d"

  url "https://github.com/n0rvyn/codeshepherd-public/releases/download/v#{version}/CodeShepherd-#{version}.zip"
  name "CodeShepherd"
  desc "Native workbench for local Codex and Claude Code sessions"
  homepage "https://github.com/n0rvyn/codeshepherd-public"

  depends_on macos: :sequoia

  app "CodeShepherd.app"
end
