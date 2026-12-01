#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p .build/releases
release_directory="$(mktemp -d "$PWD/.build/releases/release.XXXXXX")"
printf 'Release build and performance evidence: %s\n' "$release_directory"

evidence="$release_directory/performance"
mkdir -p "$evidence"
derived_data="${AGENTTRACTER_RELEASE_DERIVED_DATA:-$release_directory/Xcode}"
xcodebuild -project CodeShepherd.xcodeproj -scheme CodeShepherdPerformance \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath "$derived_data" ARCHS=x86_64 build 2>&1 | tee "$evidence/build.log"
benchmark="$derived_data/Build/Products/Release/CodeShepherdPerformance"
if [[ "$derived_data" != "$release_directory/Xcode" ]]; then
  cp -p "$benchmark" "$evidence/CodeShepherdPerformance"
  benchmark="$evidence/CodeShepherdPerformance"
fi
failed=0
"$benchmark" check "$evidence" 2>&1 | tee "$evidence/cold-render.log" || failed=1
"$benchmark" interactions "$evidence/interactions" 2>&1 | tee "$evidence/interactions.log" || failed=1
"$benchmark" session-tabs "$evidence/session-tabs" 2>&1 | tee "$evidence/session-tabs.log" || failed=1
"$benchmark" storage "$evidence" 2>&1 | tee "$evidence/storage.log" || failed=1
if (( failed )); then
  printf 'One or more release checks failed. Evidence: %s\n' "$evidence" >&2
  exit 1
fi

bash Tools/PrepareClaudeCode.sh
xcodebuild -project .build/ClaudeCodeRuntime/Project/CodeShepherd.xcodeproj -scheme CodeShepherd \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath "$derived_data" ARCHS="x86_64 arm64" ONLY_ACTIVE_ARCH=NO build

app="$derived_data/Build/Products/Release/CodeShepherd.app"
test -f "$app/Contents/Resources/ClaudeCode/node_modules/@anthropic-ai/claude-agent-sdk/sdk.mjs"
cmp "$app/Contents/Resources/ClaudeCode/bridge.mjs" Tools/ClaudeCode/bridge.mjs
codesign --verify --strict "$app"
if [[ "$derived_data" != "$release_directory/Xcode" ]]; then
  ditto "$app" "$release_directory/CodeShepherd.app"
  app="$release_directory/CodeShepherd.app"
  codesign --verify --strict "$app"
fi
printf 'Verified release bundle: %s\n' "$app"
