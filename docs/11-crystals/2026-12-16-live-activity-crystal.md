---
type: crystal
status: active
tags: [workflow, waterfall, live-activity]
refs: []
---
# Decision Crystal: Live activity

Date: 2026-12-16

## Initial Idea
We need a new design for the whole live activity view. It's not easy to read messages from agents, not good enough as a UX to answer questions (choose option or input text message), and not good enough to filter agents' message types. It's not good enough to have a glance then know the sessions' state.

## Discussion Points
1. Larger type and border removal alone left the information problem intact. Use a terminal-like flow with visible outcomes and actions.
2. A chart on the right competed with reading. Use the existing horizontal chart above the activity, with adjustable height.
3. Opening a sidebar to read details required another click. Keep details in context.

## Rejected Alternatives
- Typography alone failed to surface useful information.
- Comparison features added unwanted complexity.

## Decisions (machine-readable)
- [D-001] Use the Compact mockup's borderless activity stream with time, agent, content, status, duration, type, agent and text filters.
- [D-002] Place Full session and horizontal waterfall above activity. Fold to 28 pt, default to 150 pt with combined subagents, expand into individual lanes. Drag, remember height, double-click to reset and support time zoom.
- [D-003] Pause following on scroll back, show new activity count and keep a jump to the latest reply.
- [D-004] Link marks and rows on hover and click. Expand output, exit code, copy, Turn, timing and related activity in place. Retire the right sidebar here.
- [D-005] Show supported choices, text, multi-question requests and approval scopes inline. Preserve drafts across sessions. Keep Needs you visible and actionable under filters.

## Constraints
Use information provided by Codex and Claude Code. Keep interactions simple.

## Scope Boundaries
- IN: Horizontal waterfall and Live activity.
- OUT: Comparison features and isolated font or border tweaks.

## Source Context
- Design doc: none
- Design analysis: none
- Key files discussed: Compact.html, WorkflowView.swift, WorkView.swift
