---
type: plan
status: complete
contract_version: 2
---

# Claude Code runtimes

User request: “different cc+gateway or cc+sub, they share the same configuration, because they indeed are the same tools, just use the different URL and models.” Use the approved native preview for New Session and Agent Configuration. Issues #31 and #32 remain separate.

## Impact map

New Session selects one runtime and reads that runtime’s model list. Agent Configuration keeps the existing Connection panel and adds named gateways. Session identity records the selected runtime, and Claude history, stop, and approvals still use the native session ID. Use the existing SDK options for tool configuration. Preserve the existing Keychain gateway on migration and handle legacy sessions from the previous connection.

## Decisions

No open product decision for the reviewed Runtime UI.

### Task 1: Store and resolve runtimes

**Files:** CodeShepherd/ClaudeCode.swift, CodeShepherd/SessionManager.swift, CodeShepherd/Workspace.swift, Tools/ClaudeCode/bridge.mjs
**Depends on:** None
**Verify:** Check legacy decoding and resolved model and endpoint for two simultaneous sessions. Check saved session identity and verify a changed destination is rejected before sending a prompt.

### Task 2: Use native runtime controls

**Files:** CodeShepherd/AgentRuntimeConfiguration.swift, CodeShepherd/WorkView.swift, CodeShepherd/SessionInsightDashboard.swift
**Depends on:** Task 1
**Verify:** Render the modified SwiftUI views. Verify runtime and model selection, gateway save, and the session’s reported model.

### Task 3: Verify the branch

**Files:** Tests/WorkspaceTests.swift, README.md
**Depends on:** Task 2
**Verify:** Run macOS tests and the Claude bridge fixture. Build a project-local review app and check the main window when the desktop is released.

## Support entry status

The existing support record is in the 2026-11-19 operations plan. CodeShepherdApp.swift keeps the macOS app menu and Help routes to Project Setup. Public feedback and App Store metadata remain unverified. This feature changes session routing and local configuration.


## Verification

- 104 macOS tests passed. The Claude tests cover legacy gateway migration, endpoint changes, and permission replies for a bound runtime.
- Two concurrent Claude CLI sessions reached separate loopback gateways with their selected endpoints, model IDs, and credentials. The same sessions resumed through a fresh bridge with their own histories. Both discovered the same project skill. A conflicting project Base URL reached a control server before the routing fix and reached the selected gateways after it.
- The signed review build opened its main window. The native Runtime menu showed Codex, CC · Subscription, and the existing gateway. The gateway Model menu loaded model choices. The Add Gateway form populated its Default model menu from typed IDs. The draft was canceled.
- Keychain access runs outside the UI thread. The native review bundle and screenshots are under `.build/claude-runtimes/`. The gateway transport test used local fixtures and sent no inference requests to the subscription or a production gateway.


## Gateway cards

“one gw one card” and “use design tokens and 比例 in the real impl” apply to the Claude Code configuration page. Each gateway has a compact card sized by the Claude proportion of the shared configuration width. Add Gateway stays in the page header. Edit opens the existing fields in that gateway’s card, including Name. Renaming keeps the runtime ID and endpoint binding.

## Claude follow-up with background work

The live review cache recorded a completed reply at 15:13:27 and rejected follow-ups at 15:13:31 and 15:13:54. Its native transcript omitted the rejected draft and showed background activity after the first reply. The previous bridge reproduced the same rejection against the real CLI and a loopback gateway. The fixed bridge accepted the follow-up in the same streaming query, reported background completion on the first turn, and accepted another follow-up as that query closed. The two-gateway routing and resume checks also passed.


## Optional subscription

Remove hides Subscription from New Session and Check Setup. Add Subscription restores it. The preference persists in the app settings, and existing subscription sessions retain their runtime binding.
