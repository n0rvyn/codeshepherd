# Sessions on launch

**Goal:** Read the uploaded goal at `~/.codex/attachments/885247e3-020d-4923-bced-76f216bb9d6c/pasted-text-1.txt`.

**Impact map:** Launch and New Session run through Workspace. The session index and previously loaded history are durable. Insights reads saved telemetry independently of Codex. Approval controls use live requests from the current connection. The existing timeline, Changes, Review, and request inspector still consume the same Workspace data.

**Pre-flight risks:** App Server uses opaque pagination and second-resolution session update timestamps. Saved approvals cannot authorize replies. Existing JSONL telemetry needs an idempotent migration. Telemetry links, snapshot previews, and both developer probes consume the changed model.

### Task 1: Restore and refresh Sessions

**Files:** Workspace.swift, AgentTracterApp.swift, WorkView.swift, local session storage, WorkspaceTests.swift.

**Depends on:** None

Restore the index and last viewed timeline before connecting. Write projected session data and per-thread history separately from live request state. Store a refresh checkpoint only after the associated records are durable. Compare server metadata and reconcile new turns and items using supported pagination. Surface freshness when offline and keep cached histories navigable.

**Verify:** Run a real App Server against an isolated cache. Confirm unchanged relaunch makes no cached history requests, roll the server forward, and compare incremental results with a fresh history read. Shut the server down and reopen the same cache. Confirm stale approvals cannot be submitted.

### Task 2: Persist indexed Insights

**Files:** Telemetry.swift, InsightsView.swift, local telemetry storage, WorkspaceTests.swift.

**Depends on:** None

Migrate existing normalized JSONL safely. Persist indexed telemetry and metric totals so startup need not replay raw records. Keep details and filters available through paged reads and retain the existing rules for cumulative points and missing measurements.

**Verify:** Reopen migrated data, compare totals and search results before and after, and check incremental ingestion across two launches.

### Task 3: Start work from New Session

**Files:** WorkView.swift, InsightsView.swift, Workspace.swift, RPC.swift, Tools/Verify.swift, README.md, docs/signals.md, docs/performance.md.

**Depends on:** Task 1

Remove the manual connection buttons. Keep the connection and failure details in Project Setup. Use the existing session form and a native folder picker to accept a task or a Codex goal. Start or reuse the background connection on submission. A goal uses the persisted App Server goal API.

**Verify:** Submit and observe a task and a goal through the Workspace path the real form invokes with Codex initially stopped. Inspect offline and live native renders. Re-run the 3,600-activity benchmark and activity selection checks.

### Task 4: Pinch the Workflow timeline

**Files:** WorkflowView.swift, WorkspaceTests.swift, README.md.

**Depends on:** None

User instruction: “两手指分开就可以放大，这样方便点击，手指合并缩小，就能看到全貌。”

Follow-up instruction: “两指放大后得能左右滑动啊大哥！”

Keep the agent labels fixed while zooming the time range at the gesture’s anchor. Keep activity actions and the full Activity details list available.

**Verify:** Compare full and zoomed native renders. Verify anchor stability and the return to full history. Exercise all 3,600 Activity details actions.

### Task 5: Show prompts and readable activity details

**Files:** Workspace.swift, SessionCache.swift, WorkflowView.swift, WorkspaceTests.swift, README.md, docs/signals.md.

**Depends on:** Task 1

The user approved showing prompts at the top of Workflow and asked to “make the fucking sidebar text well-organised, and human readable.” Show root-session prompts on their own lane, group command and output separately, and wrap replies as readable text. Preserve legacy cached inspector content and fetch missing prompts once when Codex is reachable.

**Verify:** Render a selected prompt, a reply with Markdown emphasis, and a multiline command with output. Reopen an older cache, recover its missing prompts, and verify that the next unchanged reconnect skips history.

## Decisions

None.
