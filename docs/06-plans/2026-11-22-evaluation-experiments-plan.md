---
type: plan
status: active
tags: [evaluation, experiments, runtime-evidence]
---

# Evaluation Experiments

Reuse the saved dataset and grader revisions to compare two versions of one Skill, Prompt, AGENTS.md, CLAUDE.md or Hook in the same isolated test environment. The owner specified the three-column layout and the five experiment types. Phase 4 covers portable datasets, exact identity and the existing compare flow. [Phase 4](2026-11-19-platform-dev-guide.md#phase-4-evaluation-and-dataset-regression) · [NotebookLM Evaluation](../Discussion_with_NotebookLM.md#L32)

- Baseline: frozen Nov 20 checkpoint, tree `37e90b24e1fc05ffa33bc58cc9951a0731b3cf66`. Sessions uses the same source checkpoint. Its navigation lives in WorkView. Experiments enters through RunsView’s Evaluation picker.
- Project context contract: missing. Bug diagnosis: not applicable.
- Pre-flight risks: existing comparisons assume pre-saved text. Experiment verdicts also require runtime identity, action evidence and scope readback. Existing runtime operations inherit the usual App Server connection and therefore cannot establish isolation for an A/B run.
- Shared paths: add an Evaluation destination in RunsView and use the existing OperationsStore schema and evaluation revision validation. Current Checks, Datasets, Graders, Scores and Trace Extractor remain selectable. XcodeGen owns new source membership.

### Task 1: Model and evidence

**Files:** `AgentTracter/EvaluationExperiment.swift`, `Tests/EvaluationExperimentTests.swift`.
**Depends on:** None.

- Save exact artifact, dataset, grader and environment identities. Hash revision bytes and reject a pair that targets different locations or leaves the tested object unchanged. Reuse the existing exact/contains grader and the case's reviewed input.
- Pin an expectation per case to the dataset revision. Prompt uses final output. Skill names the exact skill and requires invocation or absence. Rules name an observable action and its expected occurrence or disposition. Hook names the event, target call and expected outcome, plus an exit-code check when the runtime exposes it. A hook with a categorical status keeps its numeric exit code unknown. Distinguish both directions of change, matching outcomes and insufficient evidence. The evidence must establish the selected configuration and completed observation before a missing event can count as a negative.
- Keep sanitized native runtime events and receipt identities so the case inspector can open the observation behind a judgment. Distinguish evidence supplied by a runtime from the app's calculation.

**Verify:** Add coverage for fail→pass, pass→fail, ties, nonmatching identities, an unobserved terminal event, a cataloged but uninvoked Skill, mismatched scope, absent scope evidence and missing terminal Hook disposition.

### Task 2: Launch isolation and persistence

**Files:** `AgentTracter/EvaluationExperimentRuntime.swift`, `AgentTracter/OperationsStore.swift`, `AgentTracter/OperationsCoordinator.swift`.
**Depends on:** Task 1.

- Stage one revision at a time at the same absolute path in a disposable workspace, with a pristine manifest before each attempt. Pin HOME, config, tools, permissions, networks, model and adapter version. Exclude inherited plugins, hooks, MCP and credential sources. Verify the actual configuration and pin matching values for both arms. Launch a fresh isolated process per attempt and retain adapter version, model, actual scope and permission readback by case. Pin the provider and scope, require confirmation of data and destination, and keep runs sequential. Keep active runs out of the ordinary Sessions connection and schedule store.
- Use installed Codex App Server and Claude Code machine-readable output for supported observations. Skill discovery alone is insufficient for activation. Capture proof of loaded instructions from available runtime evidence. Run executable hooks only inside an observed isolation boundary with reviewed code. Keep trust limited to the ephemeral runtime. Join matching hook start and completion to the exact tool call or prompt action and its native final outcome. Do not treat the absence of unsupported events as proof of behavior.
- In SQLite, save immutable inputs before launch and append each completed attempt transactionally. Expose incomplete and cancelled runs on reopen. Retries create new attempts and require an explicit run request. Reject stale dataset and grader snapshots and duplicate writes. Keep raw evidence local using existing redaction policy. Reopening must show the revisions and resulting evidence even if a source file changes.
- Use a harmless local provider first and verify same-version repeatability before starting a full selected set. When repeatability evidence is weak, disclose the observed spread and hold the run for design review. Model scoring remains explicit and follows the existing allowance and judge controls.

**Verify:** Run a thin actual local Codex or Claude process with zero paid calls first. Use controlled inputs to cover each adapter capability and real reviewed rule or Hook revisions to observe one behavior change. Confirm the versioned evidence from a second OperationsStore connection.

### Task 3: Native Experiment view

**Files:** `AgentTracter/EvaluationExperimentsView.swift`, `AgentTracter/RunsView.swift`, `AgentTracter.xcodeproj/project.pbxproj`.
**Depends on:** Task 2.

- Experiment history and five-kind filter on the left. Edit the dataset, grader, two versions and environment in the center, then show the exact diff and one row per case. Inspect the selected input, outcomes, reasons and native evidence on the right.
- Show errors and incomplete attempts in place. Confirm the actual contents, runtime, permission, provider and intended action before running. Preserve access to evaluated evidence after an app relaunch.

**Verify:** Observe the native window, exercise each Evaluation destination from its normal segmented control, and reopen saved experiments with positive, regression, tied and unverified results. Run the complete macOS suite and the existing Intel release gate in a coordinated quiet window. Attach the results, screenshots, platform gaps and evidence links to the acceptance matrix.

## Verification

- **Verdict:** Revised following independent plan review.
- **Date:** 2026-11-22.
- Findings integrated above for case-specific predicates, actual isolation and tool identity, and durable attempt boundaries.
