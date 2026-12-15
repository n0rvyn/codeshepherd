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
run_check() {
  local check="$1" output="$2" log="$3"
  local -a statuses
  if "$benchmark" "$check" "$output" 2>&1 | tee "$evidence/$log"; then
    return
  else
    statuses=("${PIPESTATUS[@]}")
  fi
  if [[ "${statuses[0]}" == 2 && "${statuses[1]}" == 0 ]]; then
    printf 'Performance check %s exceeded its budget. See %s\n' "$check" "$evidence/$log" >&2
  fi
  failed=1
}
run_check check "$evidence" cold-render.log
run_check interactions "$evidence/interactions" interactions.log
run_check waterfall-scroll "$evidence/waterfall-scroll" waterfall-scroll.log
if ! awk -v budget=90 '
  /^(down|up)\[[123]\] update p95 / && $4 ~ /^[0-9]+\.[0-9]+$/ { readings[$1] = $4 + 0 }
  END {
    for (trial in readings) {
      count++
      if (readings[trial] > worst) worst = readings[trial]
    }
    if (count != 6) {
      print "Waterfall scroll check did not report all six direction and trial measurements."
      exit 1
    }
    printf "Waterfall scroll worst update p95 %.2f ms (budget %.2f ms)\n", worst, budget
    if (worst > budget) {
      print "Waterfall scroll exceeded its update budget."
      exit 1
    }
  }
' "$evidence/waterfall-scroll.log" | tee "$evidence/waterfall-scroll-budget.log"; then
  failed=1
fi
run_check session-tabs "$evidence/session-tabs" session-tabs.log
switch_logs=()
for run in 1 2 3; do
  output="$evidence/switch-tabs-$run"
  mkdir -p "$output/home"
  CFFIXED_USER_HOME="$output/home" CODEX_HOME="$output/home" \
    run_check switch-tabs "$output" "switch-tabs-$run.log"
  switch_logs+=("$output.log")
done
if ! python3 Tools/SessionSwitchGate.py "${switch_logs[@]}" 2>&1 | tee "$evidence/switch-tabs-budget.log"; then
  failed=1
fi
run_check storage "$evidence" storage.log
if (( failed )); then
  printf 'One or more release checks failed. Evidence: %s\n' "$evidence" >&2
  exit 1
fi

if [[ "${1:-}" == --performance-only ]]; then
  printf 'Performance checks passed. Evidence: %s\n' "$evidence"
  exit 0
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
