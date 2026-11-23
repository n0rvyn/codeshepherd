#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
source="$PWD/Tools/ClaudeCode"
runtime="$PWD/.build/ClaudeCodeRuntime"
mkdir -p "$runtime"

fingerprint="$(shasum -a 256 "$source/bridge.mjs" "$source/package.json" "$source/package-lock.json" | shasum -a 256 | cut -d ' ' -f 1)"
if [[ ! -r "$runtime/ClaudeCode/bridge.mjs" ||
      ! -r "$runtime/ClaudeCode/node_modules/@anthropic-ai/claude-agent-sdk/sdk.mjs" ||
      "$(cat "$runtime/ClaudeCode/.fingerprint" 2>/dev/null || true)" != "$fingerprint" ]]; then
  stage="$(mktemp -d "$runtime/prepared.XXXXXX")"
  cp "$source/bridge.mjs" "$source/package.json" "$source/package-lock.json" "$stage/"
  npm ci --prefix "$stage" --cache "$runtime/npm-cache" --omit=optional --ignore-scripts --no-audit --no-fund
  node --check "$stage/bridge.mjs"
  node --input-type=module -e "import(process.argv[1]).then(({ query, listSessions, getSessionMessages }) => {
    if (![query, listSessions, getSessionMessages].every(value => typeof value === 'function')) process.exitCode = 1
  })" "$stage/node_modules/@anthropic-ai/claude-agent-sdk/sdk.mjs"
  printf '%s\n' "$fingerprint" > "$stage/.fingerprint"
  published="$(mktemp -d "$runtime/publish.XXXXXX")"
  ln -s "$stage" "$published/ClaudeCode"
  mv -fh "$published/ClaudeCode" "$runtime/ClaudeCode"
  rmdir "$published"
fi

project="$runtime/Project"
mkdir -p "$project"
AGENTTRACTER_PROJECT_SPEC="$PWD/project.yml" AGENTTRACTER_CLAUDE_RESOURCES="$runtime/ClaudeCode" xcodegen generate \
  --spec "$source/project.yml" --project-root "$project" --project "$project"
workspace="$project/AgentTracter.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
mkdir -p "$workspace"
cp AgentTracter.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved "$workspace/"
