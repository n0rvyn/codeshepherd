---
type: plan
status: draft
contract_version: 2
tags: [codeshepherd, session-evaluation]
refs: []
---

# Session Evaluation V1 implementation plan

Add a fifth tab to Session details so users can see whether a particular task met its criteria, open the evidence, and follow a bounded repair loop in the original session.

**Review sources:** Session Evaluation V1 specification, dashboard reference, the November 28 implementation addendum, and the user’s approval requirements. The existing Session Insight and Evaluation library design provides local component and evidence-navigation precedents.

[Implementation follow-up](session-evaluation-v1/01-session-evaluation-v1-codex-followup.md) · [Profile defaults](session-evaluation-v1/02-session-evaluation-v1-profiles.md) · [Schema contract](session-evaluation-v1/03-session-evaluation-v1-schema.md) · [November 28 addendum](session-evaluation-v1/code-shepherd-evaluation-addendum.md) · [Original spec (archived)](session-evaluation-v1/archive/code-shepherd-session-evaluation-spec.md)

**Architecture:** SwiftUI Workbench, Workspace and SessionManager, and the existing SQLite OperationsStore. Normalize SDK events at the Workspace and SessionManager boundary. The core coordinator owns task state, budget and dispatch. Multi-Agent hosts two versioned profiles that reference an existing Codex provider, Claude Code runtime or compatible Responses API endpoint. The selected connection supplies its existing authentication. Both profiles use independent invocations without execution tools.

**Direct OpenAI streaming.** Enable SSE for the official OpenAI Responses endpoint. Compatible gateways own provider-specific compatibility. Evaluation errors surface the observed stop reason and progress, including the effective request idle timeout when one occurs.

Source (2026-11-29): “just fix the openai endpint SSE support, let's other provinders do the compatibility stuff” and “if we have a fucking timeout litmit, just fucking shows on the UI what's really happened!”

**Project context contract:** No docs/00-AI-CONTEXT.md in the checkout.

## Pre-flight findings

| Surface | Current code and resulting plan change |
| --- | --- |
| Session details | WorkView.swift renders the pane strip from Workspace.Pane. Review is capability-gated. Reuse the native shell, Theme disclosures and Insight’s links to exact Workflow activities. |
| Profiles | Multi-Agent currently contains Runs, Workflows, Topology and Approvals. Runs opens the existing Launch Profiles editor. AgentLaunchProfile and OperationsStore provide immutable revisions and applied selections, with launch-specific validation. Reuse the editor patterns, routing and revision machinery for two typed evaluation roles. Give each role a structured contract and validate it separately from execution launch permissions. |
| Runtime boundaries | Workspace consumes live Codex terminal notifications. Managed Claude distinguishes the foreground SDK result from bridge exit and background work. Normalize from these sources after activity and request state settles. Existing session history can reconcile tracked turns. |
| Evidence | Changes renders reported patches and a combined diff. Neither establishes a task’s baseline by itself. Capture read-only Git baseline and attempt provenance where available, and combine them with Workflow command/test results. Claude tool success is not a general shell exit code. |
| Delivery | Codex supports client message IDs and existing history reconciliation. The Claude bridge returns before a correlated SDK result. Persist stable feedback identities and confirm delivery from runtime evidence. Imported Claude transcripts are read-only. |
| Usage | The Insight request helper returns only text even though its transport validates the served model and response ID. Extend the shared transport to return a receipt for evaluation. Execution telemetry is a separate source and requires a correlated turn or invocation before attribution. |

## Impact Map

**User path:** Sessions → Evaluation → select task messages and prepare specification → review goal and criteria / resolve ambiguity → enable automatic feedback → inspect attempts, evidence and human-review outcomes.

**Data path:** Bound runtime and message membership → immutable specification revision and invocation receipt → terminal turn and evidence snapshot → judgment attempt → optional dispatch and correlated repair turn → shared view projection and independent human outcome label.

**Shared surfaces:** Workspace, SessionManager, OperationsStore, profile editor/routing, existing Workflow and Changes data, and telemetry. Preserve ordinary chat, approvals, existing tabs and Evaluation library, launch profiles and legacy profile loading.

### Task 1: Task activation, intent and criteria

**Files:** Add SessionEvaluation.swift and SessionEvaluationCoordinator.swift. Extend OperationsStore.swift, OperationsCoordinator.swift, existing profile/editor infrastructure in AgentLaunchProfile.swift, and Multi-Agent navigation in WorkView.swift and Workspace.swift. Add Tests/SessionEvaluationTests.swift.

**Depends on:** None.

1. Centrally define, edit and validate **Specification Generator** and **Evaluator** in Multi-Agent. Reuse revision/application and provider authentication infrastructure. Give the two roles editable versioned prompts and routes, role-specific input/output validation, and no execution permissions. Explicit validation or fixture test invocations belong here. Session Evaluation displays the selected destination and model-request allowance for consent, with configuration handled in Multi-Agent. Pin the reviewed profile revisions and destination to the task; a destination change requires refreshed consent before sending further task data. Save actual invocation model, provider, redacted route, profile revision and prompt version, including failed calls where those fields are known.
2. Separate **Prepare specification** from **Enable automatic feedback**. Preparation authorizes generation from the shown task-scoped inputs, displays the Interpreted Goal and Success Criteria and supports corrections. Preserve Original Intent as exact user messages and source references; apply existing redaction at outbound and retention boundaries, labeling any omissions. The generator normally produces the goal, explicit requirements, assumptions, criteria and any clarification question in one structured request. Criteria capture verifiable outcomes or required constraints with stable IDs, source provenance, required status, assertion, validation method, evidence requirements and judgment conditions; the task determines how many criteria are needed. Unresolved material ambiguity or an unsettled required assertion prevents finalization, adjudication and feedback activation.
3. Allow one active evaluation task per runtime-bound session. Bind selected originals and subsequent user messages explicitly assigned to that task. Extend a clear related request with a new version and keep existing criterion IDs where identity continues. Create a separate task for a clearly unrelated request. Ask the user on ambiguous membership and hold applicable automatic work until they decide. Requests after Completed normally create a new task. Exclude system-generated feedback from Original Intent. If a new task would displace an active one, expose the task switch and preserve the earlier task for review. Each criteria change creates an immutable version with user corrections, source provenance and earlier attempts retained. An in-flight result against an old version remains historical.
4. Persist one task-level budget ledger. The initial allowance is five evaluator model requests across both profiles: one generation, one optional clarification/update, and up to three adjudications. Unused requests are available within the same allowance; every dispatched model call, including a failed request, spends one. Further specification updates and manual re-evaluations use the same allowance, with explicit renewal before calls beyond it. Criteria versions, pause and relaunch never reset the task’s counters.

**Verify:** Run the macOS XCTest suite with versioning, migration and role validation tests. Cover draft-versus-enabled behavior, clarification before activation, draft budget usage, related/unrelated/ambiguous membership, post-Completed requests, immutable revisions, stale results, profile pinning, and provider/route changes.

### Task 2: Terminal events, evidence and judgment

**Files:** Modify Workspace.swift, SessionManager.swift and SessionEvaluationCoordinator.swift. Add SessionEvaluationEvidence.swift. Extend EvaluationJudgeExecutor.swift for structured Decision API receipts and update docs/signals.md.

**Depends on:** Task 1

1. Normalize Codex turn completion and managed Claude foreground SDK outcomes into terminal events below the UI. Track explicit failures/interruption separately from successful terminal results and from disconnect, imported history or Idle. A prepared, tracked task can receive its first terminal event before it has a specification. Durably retain that turn, start generation if needed and already authorized, then evaluate that same retained turn after clarification and spec review. Explicitly enabling automatic feedback remains a separate user action. Subsequent eligible terminal events reuse the finalized version or wait for a reviewed requirement change. Reconcile tracked events on reconnect; dedupe claims by task, turn and criterion version and enforce the task-wide attempt budget separately.
2. Assemble task/turn/version-bound evidence from Changes, Workflow, test/command results and read-only Git context. Include applicable committed and uncommitted changes, new files and necessary surrounding context when attributable. Carry baseline/revision and exact source references. Omit unrelated changes and record attribution gaps. Never require Git branch, commit or merge operations.
3. Prefer deterministic checks. Batch semantic judgments in one independent model invocation with scoped original intent, interpreted goal, criteria, evidence and rubrics. Validate that each requested criterion is covered exactly once and each cited evidence ID resolves. Require affirmative evidence for Pass. Treat missing/conflicting evidence as Unknown and Pending as an attempt lifecycle state. An execution agent’s completion statement alone cannot pass a criterion. Persist the method, verdict, rationale, evidence, model and route receipt, timing and usage where available. Recheck all applicable criteria on every valid attempt, including prior passes and revised criteria against relevant evidence.

**Verify:** Check first-event generation and adjudication on the same retained turn, real normalized boundaries on Codex and app-managed Claude, late/duplicate events, restart, no Idle-triggered attempts, evidence attribution for committed/uncommitted/new files, missing baselines, spoofed evidence and malformed output, and regressions on a previously passing criterion.

### Task 3: Same-session feedback and recovery

**Files:** Modify SessionEvaluationCoordinator.swift, OperationsStore.swift, Workspace.swift, SessionManager.swift and Tools/ClaudeCode/bridge.mjs as needed for stable correlation. Extend Tests/SessionEvaluationTests.swift and Tools/Verify.swift.

**Depends on:** Task 2

1. Allow up to two automatic feedback/repair rounds and three automatic attempts, one initial and one after each repair. Check eligibility and reserve both the round and its follow-up attempt capacity transactionally before dispatch. Stop immediately when all required criteria pass and blockers are resolved. Stop automatic execution and request human intervention if still unresolved after the second repair. Block repair for unresolved required criteria, including required Unknowns; try safe evidence collection where useful and otherwise ask for human review. Automatic repair feedback includes only actionable Fail results and their evidence.
2. Persist the structured feedback and stable dispatch identity before sending through the original runtime with its existing approval policy. Recheck the task version, activation, pause state, budgets, runtime ownership, pending approvals, live turn and native queued work just before dispatch. Use the Codex client message ID and history reconciliation. For managed Claude, carry a stable UUID across the bridge and confirm through an SDK echo or correlated result. Keep accepted, confirmed, rejected and uncertain delivery distinct. Never resubmit uncertain delivery automatically. Evaluate the next matching terminal turn, not an arbitrary later session turn.
3. Preserve claims and history on restart and pause; reconcile in-flight results without starting new automatic work while paused. Surface explicit reason and next action for unavailable runtimes, failed sends, exhausted budget and human review. Keep explicit manual Re-evaluate separate from the automatic attempt count, subject to the same model request allowance. A manual re-evaluation after the automatic limit remains a human-directed check and cannot restart the loop.

**Verify:** Exercise 2 repairs / 3 attempts, early completion, unresolved third attempt, required Unknown and mixed Fail/Unknown, independent five-request exhaustion, failed model calls and criteria edits, manual re-evaluation after the automatic limit, duplicate/recovery races, pause/resume, Claude queue priority, and lost acknowledgments. Run benign same-session failure → feedback → pass probes for both runtimes, checking confirmation and the actual subsequent turn ID.

### Task 4: Evaluation UI and native acceptance

**Files:** Add SessionEvaluationView.swift. Modify WorkView.swift, Workspace.swift, Tools/Verify.swift, generated project membership and README.md as needed.

**Depends on:** Task 3

1. Add Evaluation after Insight in the native session tabs. Keep the reference’s Overview, full-height aligned Evaluation Flow, Intent & Goals disclosures, Matrix, History, evidence and actions. Group Overview into two compact rows: Status, Criteria Passed, Evaluation Attempts, Repair Rounds, then Model Requests, Token Usage, Cost, Duration. Prioritize task status and show current round and remaining attempt, repair and request budgets. Add details on demand for input/output tokens, generation and judgment, and separate evaluator and repair execution costs/durations. Reuse existing components and telemetry. Distinguish measurement, estimates and unavailable values. Avoid double-counting and keep resource metrics within Overview.
2. Use a shared persisted attempt projection for Matrix, History and evidence. Group attempt columns by specification version, highlight the latest, and communicate status through icon, text and color. Keep criterion labels visible with scrollable attempts at narrow widths. Link original messages and evidence to their actual Workflow records and show retained evidence if its original record is unavailable. Support Re-evaluate, Edit Success Criteria, Pause / Resume Auto-loop, and View Evidence & Logs. Show clarification and activation in the task workflow. Profile configuration remains in Multi-Agent.
3. Add **Human Feedback** alongside the four actions. The popover asks “Was the original task actually resolved?” and offers Yes and No. Dismissal leaves it unreviewed. Save the selection with task, attempt, specification version and timestamp, then show a brief confirmation toast. Store it independently of model verdicts; it neither triggers repair nor uses a model request. Retain task-scoped source memberships, inputs/outputs, profile/prompt/route versions, revisions, verdicts, usage/timing, corrections, human labels and evidence under existing redaction and retention policies. Make completed, failed and unresolved tasks queryable for future random, stratified and risk-based audits. Defer platform QA/Meta-Evaluation; treat optional human feedback as a calibration signal and use independent review to assess quality.
4. Regenerate with XcodeGen, inspect offscreen renders at normal and minimum widths in light and dark, then launch the project-local review build following README.md after desktop coordination. Exercise real user paths and run a matched benign no-loop comparison as a smoke test, recording observed accuracy, latency, cost and intervention without treating that single comparison as a causal result.

**Verify:** Run `xcodebuild -project CodeShepherd.xcodeproj -scheme CodeShepherd -destination 'platform=macOS' -derivedDataPath .build/Xcode test` and build the CodeShepherdVerify scheme. Check both activation stages and centralized profiles, task/version switching, status and budgets, measured/estimated/unavailable usage, evidence drill-down, Human Feedback Yes/No/dismissal and restart, and all existing session pane and message regressions. Build and open the review app per README.md.

## For approval

The three-attempt ceiling governs automatic execution. A user-initiated Re-evaluate is separately labeled, uses the same model allowance and never restarts the automatic loop. On the first terminal event a task with prior preparation consent can generate its draft; review and ambiguity resolution precede adjudication, and automatic repair requires its own explicit activation. These choices reconcile the approval requirements with the event-driven addendum.

Plan revision only. No application code or repository files changed.
