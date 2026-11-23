# AgentTracter desktop app

The user chose “for now, we keep it simple, just create a macos app in swift.” The active goal attachment specifies the approved mockup, Work, Insights, project setup, a version-specific signal inventory, and real-session acceptance. Use that mockup for layout, with waiting times aligned to the event timestamps.

⚠️ AI 补充 — Use a native macOS Xcode app target. Keep telemetry local and configured per app-launched Codex process. Treat attachment to an existing session as a separate transport mode.

### Task 1: Connect Codex and project live state

**Files:** AgentTracter/RPC.swift, AgentTracter/Workspace.swift
**Depends on:** None
**Verify:** Initialize the installed App Server over stdio and probe the existing control socket. Compare lifecycle, child and prompt events against the installed schema. Verify one pending request resolves and the original turn resumes.

### Task 2: Build the approved Work view

**Files:** AgentTracter/AgentTracterApp.swift, AgentTracter/WorkView.swift, AgentTracter/WorkflowView.swift, project.yml
**Depends on:** Task 1
**Verify:** Build and inspect native rendering. Exercise the global queue, real parallel agents, approval and option replies, history, reconnect, Changes, Review, and project setup.

### Task 3: Collect and surface telemetry

**Files:** AgentTracter/Telemetry.swift, AgentTracter/InsightsView.swift, docs/signals.md
**Depends on:** Task 1
**Verify:** Ingest real Codex telemetry, verify actual session joins and metric aggregation, and document every advertised signal using generated coverage plus the usage policy.

### Task 4: Verify delivery

**Files:** Tests, README.md
**Depends on:** Task 3

Verification also requires Task 2.
**Verify:** Clean app build, focused behavior tests, visual inspection, and real-session results. Record the exact status of already-open session attachment and any unavailable runtime capability.
