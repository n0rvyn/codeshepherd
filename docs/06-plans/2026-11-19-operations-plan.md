---
type: plan
status: active
contract_version: 2
tags: [macos, codex, operations]
refs: [docs/signals.md, docs/performance.md]
---

# AgentTracter operations plan

**Goal:** Complete a real Codex run from versioned template and local schedule through approval, activity, measurements and a repeatable local eval.

**Architecture:** Keep Workspace as the App Server projection and keep the authenticated OTLP receiver. A local operations store owns versioned templates, schedule occurrences, run identity and evals. Views use the existing session and approval actions with the recorded Codex thread and turn.

**Tech Stack:** Swift, SwiftUI/AppKit, SQLite and Codex App Server JSON-RPC.
**Design doc:** none. The NotebookLM discussion establishes product context. The active goal governs scope.
**Design analysis:** none.
**Crystal file:** none.
**Bug diagnosis:** not applicable.
**Project context contract:** missing.
**Pre-flight risks:** A turn request can reach Codex before its response reaches the app. Never retry an ambiguous dispatch automatically. Managed and existing servers have different telemetry ownership. Saved history and archived telemetry must still load when operations storage is unavailable.

## Impact Map

**User path:** Runs → template → Run now or Schedule → run record → existing Sessions/Workflow and Needs you → selected reply → eval case and stored check result.
**Data path:** immutable template version → schedule occurrence/manual run → durable dispatch state → Codex thread and turn → exact available OTLP correlation and chosen stored reply → versioned eval and result.
**Shared surfaces:** Workspace start/subscription, WorkView sidebar, telemetry lookup, XcodeGen sources and the release/probe source lists.
**Existing consumers:** Compose, Workflow, Needs you, Project Setup, Insights, session cache, release benchmark and verification tool.
**Must remain unchanged:** existing history, exporter ownership, telemetry allowlist, original approval semantics and release budgets.
**Regression checks:** exercise normal app actions, cache reopen, current Workspace XCTest suite, offscreen rendering and reference Intel release command.

## Decisions

- User selected one Runs entry in the sidebar with four top tabs and a list/detail split in each tab.
- User selected skipping occurrences missed while closed or asleep.
- User selected one-time and daily scheduling.
- User selected exact text equality and text containment checks.

### Task 1: Persist templates, schedules, runs and evals

**Files:** Create OperationsStore.swift. Add focused operations tests under Tests.
**Depends on:** None.
**Expected behavior:** Each run retains its template version. An occurrence can be claimed once across store instances and restarts. Eval cases retain the selected reply identity, text and expected value, and repeated checks retain their results.
**Touched surface:** Operations database only. Store selected eval text on explicit save. Keep the session cache and telemetry archive intact.
**Steps**
1. Use transactions to claim an occurrence and to advance its schedule. Use a unique occurrence key and conditional state transitions.
2. Persist the thread ID before allowing turn dispatch. Record dispatch intent before the remote call. Reconcile uncertain starts against history without sending a second turn.
3. Preserve exact source identities and persist explicit eval versions. Store check results with the case version they used.
**Verify:** Exercise duplicate claim across store instances, reopen before and after dispatch intent, template immutability and repeated passing and failing evals.

### Task 2: Connect run execution and observations

**Files:** Modify Workspace.swift and TelemetryArchive.swift. Create an operations coordinator in AgentTracter.
**Depends on:** Task 1.
**Expected behavior:** Manual and scheduled runs use real Codex threads and the existing live approval and Workflow projection. The run restores from backend history after reconnect. Missing scoped telemetry reads as unavailable.
**User interaction:** Open the recorded session and use Needs you for the actual request.
**Steps**
1. Share thread creation and turn submission with New Session. Bind to the acknowledged turn ID or to a persisted user item with the exact client message ID. Retain an explicit unresolved state if neither is available. Never bind to an unrelated first turn.
2. Drive schedules only during the app lifecycle. Account for launch, sleep and wake without catch-up. Persist the daily time zone and test DST transitions and missed one-time occurrences. Serialize dispatch through the store and keep human approvals unchanged.
3. Require exact exported session/conversation and turn identifiers for per-run OTLP. Preserve unlinked activity and show missing data separately from observed zero. Label session token counts and OTLP timing according to their source and availability.
**Verify:** Reopen a durable dispatch fixture. Start an isolated real run with a harmless approval and arithmetic subagent. Check the exact thread, request resolution, known final output and real received telemetry. Exercise both manual and genuinely due scheduled runs and reconcile an accepted dispatch with a missing acknowledgment.

### Task 3: Connect the native Runs page

**Files:** Modify WorkView.swift, Workspace.swift and AgentTracterApp.swift. Add RunsView.swift, update project source membership through XcodeGen and update the release and probe compile inputs.
**Depends on:** Task 2.
**Expected behavior:** A user can create and revise a template, run it or schedule it once/daily, pause a schedule, inspect a run and open its Codex session, select a final response from the recorded root thread and turn, excluding commentary and responses from later turns, save/revise an eval and rerun it.
**User interaction:** Use Runs for operations and the existing Sessions and Needs you views for live Codex activity. Keep the existing sidebar entries and startup selection.
**Verify:** Inspect the rendered Runs page and exercise the UI actions through the normal native path with isolated app data. Check the final response and eval survive reopen and the original request continues after approval.

## Delivery acceptance

Use a fresh fixture for new runs, perform a reconnect and reopen, and save the authoritative results and render evidence under .build. Run the existing macOS tests and Tools/Release.sh with unchanged workload and budgets on the reference Intel Mac. Verify the exact signed bundle includes x86_64 and arm64. Exercise its real window after desktop coordination. Installation, publishing and Git delivery require their own authorization.

## Support entry record

Checked 2026-11-19 in the AgentTracter root. AgentTracterApp.swift keeps the standard macOS app menu and has a Help command that routes to Project Setup. The current source has no custom Feedback entry. About menu rendering, feedback destination, App Store ID and developer portfolio destination are unverified. This goal covers the run workflow and local build.

## Verification

- **Verdict:** Revised
- **Date:** 2026-11-19
- **Changes:** Independent review identified the remote dispatch ambiguity, final-message phase, missing/wrong-scope telemetry and missed-schedule coverage. Tasks 1–3 now require those discriminating checks.
