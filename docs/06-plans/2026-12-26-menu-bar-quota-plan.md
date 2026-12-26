---
type: plan
status: completed
contract_version: 2
tags: [macos, subscriptions]
refs: []
---

# Menu bar quota

**Goal:** Show the selected providers' remaining percentages next to the existing CodeShepherd symbol and show quota details in its status panel.

**Architecture:** Use the workspace's existing SubscriptionMonitor in the MenuBarExtra label and panel. Format the same ordered readings the sidebar draws. Reuse the quota details and usage settings with a persistent switch for menu bar numbers.

**Tech Stack:** SwiftUI, Observation, Swift Testing, macOS 15+

**Design doc:** Approved local preview `.build/subscription-study/MenuBar.html`. One reading shows `37%`, two show `37% · 18%`, and a missing reading keeps its place as `—`.

**Design analysis:** none

**Crystal file:** none

**Bug diagnosis:** not applicable

**Threat model:** not applicable

**Project context contract:** missing

**Project health:** Large existing modules, source/test ratio and active changes in the subscription feature. Limit edits to existing callers and add focused tests.

**Pre-flight risks:** SwiftUI can render the menu label differently from a regular view. Test the actual status item when the panel is closed. Bound long lists so existing actions remain reachable.

## Impact Map

**User path:** Menu bar → CodeShepherd → remaining quota → usage settings. Sidebar → remaining quota → the same settings.

**Data path:** Provider reports → current plan readings → sidebar arcs and menu bar percentages. Keep the existing per-window detail.

**Shared surfaces:** SubscriptionMonitor, quota formatting, Usage settings, StatusPanel and MenuBarExtra.

**Existing consumers:** WorkView, CodeShepherdApp and subscription tests.

**Must remain unchanged:** Keep the status symbol, workspace connection, agent metrics, pending actions, workspace and settings entry points, existing refresh policy and sidebar.

**Regression checks:** Check both providers, single selection, expired and zero readings, settings persistence and status actions. Confirm no extra background reader.

<!-- section: task-1 keywords: MenuBarExtra, SubscriptionMonitor, StatusPanel -->
### Task 1: Present the sidebar readings in the macOS menu bar

**Maps to Impact Map:** User path, Data path, Shared surfaces, Existing consumers, Must remain unchanged, Regression checks

**Files:**
- Modify: `CodeShepherd/CodeShepherdApp.swift`
- Modify: `CodeShepherd/CommandPalette.swift`
- Modify: `CodeShepherd/Theme.swift`
- Modify: `CodeShepherd/Subscriptions/SubscriptionMonitor.swift`
- Modify: `CodeShepherd/Subscriptions/SubscriptionView.swift`
- Modify: `README.md`
- Modify: `docs/signals.md`
- Test: `Tests/Subscriptions/SubscriptionTests.swift`

**Expected outcome:** The existing menu bar item shows one or two remaining percentages by default. Turning off numbers leaves the symbol and the panel available.

**Non-goals:**
- Changes to quota readers, billing, independent apps, installation or distribution.

**Touched surface:** Menu bar label, status panel, usage settings and one preference.

**Regression shield:** Use the current monitor and its refresh limits. Keep the sidebar popover's close control and the existing status actions.

**Task Contract:**
- Expected behavior: A single selected service shows its percentage. Two services show both in sidebar order with a centered dot. Missing data stays distinct from zero. Clicking opens the original status panel with quota details.
- Automated verify: Exercise `SubscriptionTests` with simulated 37%, 18%, unavailable, expired and 0% readings, the saved switch and a native panel render.
- Real path verify: Check the macOS item before and after toggling, selecting services, opening details and returning. Confirm values update while closed.
- Manual/device verify: Inspect the original and changed Mac status items beside neighboring icons. Verify a project preview opens with the normal review configuration.

**Steps:**
1. Capture the existing symbol-only state and status panel. Check the native display against the approved numeric states.
2. Use `iconReadings` with the existing percent formatter, joining individual results with `" · "`. Persist the switch alongside the existing provider selection.
3. Bind the single menu item to these results. Reuse the subscription panel with shared settings and keep the existing status controls visible.
4. Build for testing with two jobs. Duplicate the generated test specification as `.build/SplitMenu/DD/Build/Products/subscriptions.xctestrun` with separate home and CLI paths. Run the targeted tests below, inspect the actual menu and panel, and document the switch in the README.

**Verify:**
Run:

```sh
set -e
run=$(mktemp -d .build/SplitMenu/tests.XXXXXX)
result="$run/menu.xcresult"
xcodebuild test-without-building -xctestrun .build/SplitMenu/DD/Build/Products/subscriptions.xctestrun -destination 'platform=macOS,arch=x86_64' -jobs 2 -parallel-testing-enabled NO -only-testing:CodeShepherdTests/SubscriptionTests -resultBundlePath "$result"
xcrun xcresulttool get test-results summary --path "$result"
xcrun xcresulttool get test-results tests --path "$result" | grep -E 'menuBarQuota|weeklyOnlyPlanAndNativeControls'
xcrun xcresulttool export attachments --path "$result" --output-path "$run/captures"
grep 'menu-status' "$run/captures/manifest.json"
```

Expected: The subscription tests pass with no skips. Inspect the attached menu panel and the live status item for clipping and provider order.
<!-- /section -->

## Decisions
None.

---
## Verification
- **Verdict:** Revised
- **Date:** 2026-12-26
- **Revision:** Use a fresh result directory, check named tests and confirm panel attachments from this run.
- **Advisories:** Use one outer width and check long readings with pending actions.

## Local checks

The final run in `.build/SplitMenu/review/evidence/tests.Fq1hyz` passed 28 tests with no skips. The native fixture recorded both provider selections and the pair, missing data, switch persistence in both entry points, sidebar dismissal, long-list scrolling, the pending request action and Settings in `probe5.log`. The local preview used the regular review configuration. See `actual-bar.png` and `actual-panel.png` in the same evidence directory for the live item and status panel. Claude Code had no live reading, so its numeric cases used fixture data.
