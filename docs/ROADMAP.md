# CodeShepherd roadmap

## Planned

### Project instructions in Session Evaluation

- Include applicable project documentation and rules, including `AGENTS.md` and `CLAUDE.md`, in Session Evaluation. Show which files and revisions apply to the session. Preserve selected user messages as the source of task intent and use applicable project rules to interpret constraints and judge compliance.
- Add a focused evaluation for `AGENTS.md` and `CLAUDE.md`. Compare baseline and proposed rules on the same reviewed tasks with the runtime, model, and inputs held constant. Show which rules affected observable behavior and link to the supporting session evidence.

### Shared platform adapters for Runs, Evaluation, and usage

**Deferred.** Route Runs and scheduled workflows through the session adapters for launch and recovery. Reuse those adapters for isolated Evaluation runs with a recorded effective configuration. Associate SDK usage and OTLP signals with the same platform-scoped session identity, preserving native units and counting overlapping reports only once where the evidence identifies the same work.

### Project workspace

**Deferred.** Add a single top-level **Project** tab for the existing project inspection tools. Choose a project folder and inspect the Skills, Hooks, and MCP connections reported for it. Show whether MCP status comes from a connected session or the server configuration. Keep project inventory out of Agent Configuration.

### Evaluation refactor

[Design proposal and reference images](06-plans/2026-11-23-session-insight-evaluation-ui.md)

**Deferred.** Revisit after the owner has had time to learn more about Evaluation.

1. Make candidate review in Evaluation the primary entry point. Scan saved session history for a focused test that failed and later passed, and show the exact two Workflow records and any recorded changes between them. Group the evidence around the relevant turns. Present each candidate for review, with missing replay inputs or a missing starting revision called out. The reviewer confirms the input, starting revision and fixtures, and pass condition before saving through the existing Trace Extractor. Keep manual promotion from Turn review as a secondary entry point.
2. Define an experiment from the reviewed case. Lock the case set, model, runtime, and run configuration. Repeat both baseline and candidate runs with only the selected variable changed. External machines are registered for manual result import.
3. Show run progress, per-case results and denominators, and evidence gaps. Link each trial to the original session and evidence for review.

The Evaluation sidebar placement remains open for design review. The proposal preserves Experiments, Datasets, Graders, Scores, Trace Extractor, and Checks.

### Cross-session behavior analysis

**Deferred.** Extend the existing Insights → Overview with evidence-backed findings across root sessions, using the current project and time filters. Validate one recurring pattern against saved history and show the affected sessions, observation coverage, and original events. The first pattern remains open pending a coverage check.

[Research report](../reports/CodeShepherd%20%E8%B7%A8%E4%BC%9A%E8%AF%9D%E8%A1%8C%E4%B8%BA%E5%88%86%E6%9E%90.md)

## Under consideration

### Verified file handoffs between workflow steps

Extend [workflow handoffs](../CodeShepherd/WorkflowOperations.swift) so a step can share a named file alongside its final response. Record which run and step produced the file, its type, and its content hash. Verify the required file before passing it to a dependent step.

For example, if a report step promises a CSV but returns only a message saying “Export complete,” show which file is missing and keep the chart step from starting. A valid CSV should reach the chart step with the same content hash.

### Separate retrieval and analysis checks in Evaluation

For a reviewed case, check whether the agent retrieved the expected records, then check whether its conclusions follow from the records it actually received. Report both results with the evidence for each.

For example, if page two fails to load, the agent can still sum page one correctly. Retrieval fails, the calculation passes for the available rows, and the overall case fails. With both pages present and an incorrect total, only the analysis check fails.

## Completed

- [x] Session Insight → Repeated activity → Commands shows each run's duration and status in chronological order. Runs after the first successful completion are highlighted, and each row opens its original Workflow event. The summary chart counts runs.
