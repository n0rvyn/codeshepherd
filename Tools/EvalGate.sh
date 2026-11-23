#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$root/.build/PreviewCache"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/agenttracter-eval.XXXXXX")"
trap 'rm -f "$scratch/EvalGate"; rmdir "$scratch"' EXIT
xcrun swiftc -module-cache-path "$root/.build/PreviewCache" \
  "$root/CodeShepherd/EvaluationDataset.swift" "$root/CodeShepherd/EvaluationCSV.swift" \
  "$root/CodeShepherd/EvaluationModelJudge.swift" "$root/Tools/EvalGate.swift" -o "$scratch/EvalGate"
"$scratch/EvalGate" "$@"
