# Compact Workflow
Goal: read, navigate and answer in the same pane. See ../11-crystals/2026-12-16-live-activity-crystal.md.
Architecture: reuse WorkflowView projections, session state, request and output views. Preserve Vertical.
Threat model: included

## Threat Model
- Attack surface: untrusted agent output and requests.
- Failure modes: keep server-provided choices and request receipt checks. Never send from navigation.
- Resource lifecycle: existing workspace owns connections. No new service or temporary runtime files.
- Input validation: render text, reuse existing request serializers and handlers.

### Task 1: Chart and reading
Crystal ref: [D-001] [D-002] [D-003]
Modify CodeShepherd/WorkflowView.swift. Share filters, move navigator above plot, size lanes and support following and jumps. Verify with CodeShepherdVerify vertical-workflow-render and waterfall-navigation.

### Task 2: Inline inspection and interaction
Crystal ref: [D-004] [D-005]
Depends on Task 1. Modify CodeShepherd/WorkView.swift, WorkflowView.swift, Tools/Verify.swift and README.md. Keep full command details, request identity and drafts. Verify filtered requests, chart navigation, composer and shell in native fixtures. Compare same-session captures and launch review build.

## Decisions
None.
