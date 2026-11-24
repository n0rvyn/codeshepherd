# CodeShepherd roadmap

## Planned

### Evaluation refactor

[Design proposal and reference images](06-plans/2026-11-23-session-insight-evaluation-ui.md)

1. Carry one human-reviewed Session Insight finding into the existing Trace Extractor. Keep the exact Workflow evidence attached and let the reviewer confirm the case input, expected behavior, and pass condition.
2. Define an experiment from the reviewed case. Lock the case set, model, runtime, and run configuration. Repeat both baseline and candidate runs with only the selected variable changed. External machines are registered for manual result import.
3. Show run progress, per-case results and denominators, and evidence gaps. Link each trial to the original session and evidence for review.

The Evaluation sidebar placement remains open for design review. The proposal preserves Experiments, Datasets, Graders, Scores, Trace Extractor, and Checks.
