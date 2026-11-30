# Code Shepherd — Session Evaluation Implementation Addendum

Date: 2026-11-28

Use this addendum together with the previous implementation prompt, specification and UI reference. It supplements the existing plan rather than replacing it. Preserve all previous requirements except where explicitly updated below. Reuse the existing architecture and design system.

## 1. Evaluation attempts — superseding limit

The automatic evaluation loop permits a maximum of **three evaluation attempts per task**, comprising one initial evaluation and up to two automatic feedback/repair rounds. Stop immediately when all required criteria pass. If the third attempt remains unresolved, stop automatic work and surface human intervention. Do not automatically treat Unknown as a repairable failure.

Retain the previously agreed allowance of five model requests per task (one specification generation, one optional clarification/update, and up to three adjudications). This is a request budget, not an enforceable monetary cap. Additional specification updates, failed requests or manual re-evaluations must respect the applicable budget and require renewed authorization if exhausted. Do not silently reset budgets when criteria change.

## 2. Specification Generator and Evaluator profiles

Reuse the **existing Multi-Agent sidebar page** to define, edit and validate two reusable profiles:

- **Specification Generator:** understands the selected user messages and relevant context; produces Interpreted Goal and Success Criteria, with clarification questions when necessary.
- **Evaluator:** judges each criterion against a scoped evidence snapshot and returns structured verdicts, evidence references and concise rationales.

Use the existing profile infrastructure where possible. Define and validate the prompts, model/runtime routes, input/output contracts and applicable permissions. Record the actual profile version, model and prompt version used for each invocation. The default approach may use an independent LLM API invocation; do not introduce an autonomous evaluator session unless justified by the existing implementation and approved scope.

Session Evaluation consumes the centrally defined profiles. **Do not add a settings icon, profile selector, configuration popover or separate configuration page to the Session Evaluation tab.** Profile validation or test invocation belongs in Multi-Agent, not in the session dashboard. Do not build a general-purpose multi-agent orchestration engine.

## 3. Specification generation

Generate the Interpreted Goal (structured readback) and Success Criteria in a single structured model request where practical. Preserve Original Intent as exact source messages and references, not model-rewritten quotations. Distinguish explicit requirements, assumptions and material ambiguity. Criteria describe verifiable outcomes or explicitly required constraints, not prescribed implementation steps. Each criterion has a stable ID, source provenance, required status, assertion, validation method, evidence requirements and judgment conditions. The number of criteria is task-dependent.

Resolve material ambiguity with the user before adjudication or automatic feedback. Preserve immutable specification versions. Related follow-up requirements extend or revise the existing task; unrelated requests become separate tasks; ask when the relationship is ambiguous. Preserve previous attempts and re-evaluate changed criteria against relevant evidence.

## 4. Event-driven lifecycle

Use normalized runtime lifecycle events exposed by the existing **Core Engine**, beneath the UI and above the runtime adapters. Reuse Codex and Claude Code SDK event integration rather than adding runtime-specific user-configured hooks or polling for inactivity. A confirmed terminal turn event, not merely an Idle indicator, triggers the coordinator for an eligible activated task.

- On the first eligible completed turn, generate the specification if none exists. Once it is finalized, evaluate that same retained turn; do not require an extra execution turn just to trigger the initial evaluation.
- On subsequent eligible completed turns, reuse the current specification and collect fresh evidence for all applicable criteria. If requirements changed, finalize a new version first.
- Reconcile duplicate events, reconnection, late results, pause state, pending work and uncertain feedback delivery using existing architecture and durable state.
- The Core Engine owns state transitions and budgets. Models generate specifications or judgments; they do not control the loop.

## 5. Evidence and Decision API

Reuse existing Changes and Workflow data to assemble a task-scoped evidence snapshot: relevant code diff (including applicable committed and uncommitted changes and new files), necessary surrounding context, test and command results, and source/event references. Bind evidence to the evaluated task, turn and specification version. Exclude unrelated changes where possible; treat uncertain attribution or missing evidence as a limitation.

Prefer deterministic checks where supported. For semantic checks, send the original intent, interpreted goal, applicable criteria, relevant evidence and rubrics to the Evaluator profile through a structured Decision API. A single invocation can return independent verdicts for all criteria; do not require one model call per criterion. Validate output coverage and evidence references. Use Pass, Fail and Unknown, with Pending as a UI/lifecycle state. Agent narration alone is not proof of completion.

After actionable failures, send structured feedback to the original session using the existing messaging and delivery reconciliation mechanism. Recheck all applicable criteria on every subsequent attempt, including previously passing ones, to detect regressions.

## 6. Evaluation UI refinements

Keep the existing reference layout and fifth Session tab. Align the left Evaluation Overview with the full height of the right Evaluation Flow. Use two compact rows of overview metrics:

- Task status: Status, Criteria Passed, Evaluation Attempts, Repair Rounds.
- Resource usage: Model Requests, Token Usage, Cost, Duration.

Give task status visual priority. Expose details on demand, including input/output tokens, specification and judgment usage, evaluator cost/duration and repair execution cost/duration. Distinguish measured usage, estimated cost and unavailable values; never display missing data as zero. Avoid double-counting durations or costs. Reuse existing telemetry and presentation components. Do not add a separate Evaluation settings or resource-usage card. Keep Evaluation Matrix and History linked to the same persisted attempts and evidence.

## 7. Human Feedback

Add **Human Feedback** as the fifth action alongside the four existing actions. Open a lightweight popover asking: “Was the original task actually resolved?” Offer Yes and No; dismissal leaves it unreviewed. Save the selection and show a brief confirmation toast. No mandatory rating scale, comment or additional model call.

Store human outcome feedback independently of the model verdict, bound to the task, evaluated attempt and specification version, with a timestamp. Do not overwrite model judgments or automatically trigger repairs. A human Yes/No is an outcome label, not necessarily agreement with every individual criterion or proof of evaluator accuracy.

## 8. Observability and future Meta-Evaluation

Retain the necessary task-scoped provenance, evidence snapshots, input/output records, profile/model/prompt versions, specification revisions, verdicts, feedback, human outcome labels, resource usage and timing, subject to existing redaction and retention policies. Do not store credentials or unnecessary sensitive content.

Do not implement the platform-level Meta-Evaluation dashboard in this work. Later, use rolling 7-day or 30-day windows for random, stratified and risk-driven audits, including failed and unresolved tasks. Voluntary human feedback is a calibration signal, not an unbiased estimate of accuracy. Use independent outcome checks and controlled comparisons with and without the evaluation loop to assess actual quality improvement, cost and latency; observed repairs alone do not establish causal benefit.

## 9. Implementation and verification

Integrate these supplemental requirements into the existing four-task implementation plan. Preserve the previously agreed activation, permissions, task boundaries, evidence validation, delivery safety, persistence and regression requirements. Update tests to cover the three-attempt limit, two repair rounds, first-event specification generation followed by initial evaluation, centralized profile use, regression detection, overview usage reporting, and optional human feedback. Continue implementation according to the user's existing approval process; this addendum does not independently grant new permissions.

## Engineering background — not part of this implementation request

A clean repository and well-defined task change boundaries are useful project-wide engineering practices for trustworthy evidence attribution. Git branches, worktrees, commits, merges, workspace cleanup and Git quality gates are **not** new feature requirements in this addendum. Do not implement or enforce a Git workflow, automatic commit/merge or mandatory merge gate as part of this task. Reuse available Git evidence only for evaluation.
