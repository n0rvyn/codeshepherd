---
type: plan
status: completed
contract_version: 2
tags: [macos, icons]
refs: []
---

# CodeShepherd app and menu bar icons

**Goal:** Apply the user's choice of A with a more graphic border collie to the Dock, the sidebar and the menu bar. The subsequent spacing request applies to the menu label. Center the mark, digits, separators and missing reading on one line. Keep the stable text format and expose the reading through the native accessibility title.

**Architecture:** Keep the app's existing macOS asset catalog. Use its app icon in the sidebar and a purpose-drawn template in the existing MenuBarExtra. Artwork is local. No new service, preference, dependency or build phase.

**Tech Stack:** AppKit, SwiftUI, macOS 15+, Swift Testing

**Design doc:** Local preview `.build/Icons/CodeShepherd.html`, choice A. The requested refinement is in `.build/Icons/design/Shepherd.png`. Preserve the tilted head, one raised and one folded ear, dark patches and central blaze. Reserve the tiny terminal tag for the color icon.

**Design analysis:** none

**Crystal file:** none

**Bug diagnosis:** not applicable

**Threat model:** not applicable

**Project context contract:** missing

**Project health:** Large existing views, active work in the same files, source/test ratio 12.7 to 1. Keep changes local to the graphics and test fixtures.

**Pre-flight risks:** The two callers currently share only an SF Symbol string. The unbundled command-line renderers exclude the asset catalog. The menu bar can size or tint an image differently from a standalone preview. The app icon has transparent margins.

## Impact Map

**User path:** Identify the app in the Dock or the sidebar, glance at the menu bar, click to open the status panel.

**Data path:** Color art → AppIcon → Dock and sidebar. Monochrome art and the existing monitor readings → one template for SubscriptionMenuLabel and the equivalent accessible title.

**Shared surfaces:** Asset catalog, Theme.Sidebar and the menu label.

**Existing consumers:** CodeShepherdApp, WorkView, subscription tests, CodeShepherdVerify and CodeShepherdPerformance workbench renders.

**Must remain unchanged:** Provider order, percentage visibility and updates, quota ring, sidebar layout, click targets, accessible name and values, status actions, settings, signing and release policy.

**Regression checks:** Compare single and dual readings, no reading and hidden percentages. Inspect actual macOS renders and click the status item with and without text.

<!-- section: task-1 keywords: AppIcon, MenuBarIcon, WorkView, SubscriptionView -->
### Task 1: Apply the collie artwork and check its native rendering

**Maps to Impact Map:** User path, Data path, Shared surfaces, Existing consumers, Must remain unchanged, Regression checks

**Files:**
- Modify: `CodeShepherd/Assets.xcassets/AppIcon.appiconset/Icon-{16,32,64,128,256,512,1024}.png`
- Create: `CodeShepherd/Assets.xcassets/MenuBarIcon.imageset/Contents.json`
- Create: `CodeShepherd/Assets.xcassets/MenuBarIcon.imageset/MenuBarIcon.png`
- Create: `CodeShepherd/Assets.xcassets/MenuBarIcon.imageset/MenuBarIcon@2x.png`
- Modify: `CodeShepherd/Theme.swift`
- Modify: `CodeShepherd/WorkView.swift`
- Modify: `CodeShepherd/Subscriptions/SubscriptionView.swift`
- Test: `Tests/Subscriptions/SubscriptionTests.swift`

**Expected outcome:** The three surfaces show the same character. The menu bar symbol stays legible at 16 pt, including when percentages are off.

**Non-goals:**
- Changing subscription logic or the menu, replacing the installed app, publishing, altering other controls or changing the release gate.

**Touched surface:** Standard AppIcon slots, the sidebar's 33 pt brand slot and the image preceding the menu text.

**Regression shield:** Use the native template tint, retain the menu label and the sidebar's name, avoid additional accessibility stops or control padding. Keep unbundled renderers usable from the checkout.

**Task Contract:**
- Expected behavior: The blue dog appears in the Dock and next to CodeShepherd. A matching monochrome dog sits next to the existing percentages. Clicking opens the same panel.
- Automated verify: Validate the output asset catalog, template intent and both image scales. Use SubscriptionTests to check the bundled resources, the quota label and actual light and dark native workspace renders.
- Real path verify: Inspect the running preview's Dock tile, menu bar, panel and sidebar. Use a separate fixture profile to exercise the percentage switch and provider changes and inspect the status item after closing the panel.
- Manual/device verify: Inspect glyph legibility, spacing and the unchanged ring on macOS at actual size. Leave the review build open with the normal preview preferences.

**Steps:**
1. Export all seven color PNGs to the existing filenames. Draw the 16 pt dog with fewer shapes. Compile the two monochrome scales as a macOS template and keep original alpha. Compare the result with the baseline and the selected design.
2. Reuse the system app icon for the sidebar within the existing space using Theme. Compensate for its transparent margins. Only repository probes without an app bundle need the source PNG. The real menu discarded separate child spacing and baseline offsets. Use a single template with Core Text ink bounds and a measured gap of about 6 pt. Keep the bare glyph when numbers are hidden. Check accessibility titles along with visible output.
3. Extend the existing subscription tests for the macOS resource and appearance checks. Build for testing with a maximum of two jobs, run with an isolated home and inspect the resulting workspace attachments. Verify the signed review copy by PID using the README preview launcher. Keep the app and evidence under `.build/Icons`.

**Verify:**
Run:

```sh
set -e
xcrun assetutil --info .build/Icons/CodeShepherd.app/Contents/Resources/Assets.car > .build/Icons/assets.json
xcrun xcresulttool get test-results summary --path .build/Icons/subscriptions.xcresult > .build/Icons/summary.json
xcrun xcresulttool get test-results tests --path .build/Icons/subscriptions.xcresult > .build/Icons/tests.json
python3 - <<'PY'
import json
from pathlib import Path
def read(key):
    return json.loads(Path('.build/Icons', key + '.json').read_text())
def cases(node):
    if isinstance(node, dict):
        if node.get('nodeType') == 'Test Case':
            yield node
        for child in node.values():
            yield from cases(child)
    if isinstance(node, list):
        for child in node:
            yield from cases(child)
assets = read('assets')
app = {(r['PixelWidth'], r['PixelHeight'], r['Scale']) for r in assets
       if r.get('Name') == 'AppIcon' and r.get('AssetType') == 'Icon Image'}
assert app == {(n*s, n*s, s) for n in (16, 32, 128, 256, 512) for s in (1, 2)}, app
menu = {(r['PixelWidth'], r['PixelHeight'], r['Scale'], r['Template Mode'])
        for r in assets if r.get('Name') == 'MenuBarIcon' and r.get('AssetType') == 'Image'}
assert menu == {(16, 16, 1, 'template'), (32, 32, 2, 'template')}, menu
print('AppIcon', len(app), 'MenuBarIcon', menu)
s = read('summary')
assert s['result'] == 'Passed' and s['failedTests'] == s['skippedTests'] == 0, s
assert s['passedTests'] == s['totalTestCount'] and s['passedTests'] >= 3, s
tests = list(cases(read('tests')))
for name in ('menuBarQuotaFollowsSelectionAndVisibility', 'weeklyOnlyPlanAndNativeControls', 'menuBarArtwork'):
    matches = [t['result'] for t in tests if t.get('nodeIdentifier') == 'SubscriptionTests/' + name + '()']
    assert matches == ['Passed'], (name, matches)
    print(name, matches)
PY
codesign --verify --deep --strict .build/Icons/CodeShepherd.app
```

Expected: Both template scales and the full set of app icon sizes are present. All targeted tests pass without skips. The signed project preview opens with the collie on all three surfaces. The menu remains accessible with or without percentages.
<!-- /section -->

---
## Verification
- **Verdict:** Revised
- **Date:** 2026-12-26
- **Revisions:** Check every compiled app icon size and scale, and both menu template records. Check the results of all three named cases and require a passing run with no failures or skips.
- **Advisories:** none

## Local checks

All 29 subscription tests passed without skips. The signed review copy opened with the existing preview preferences. The Dock, sidebar and menu bar showed the new icon. Clicking the real status item opened the quota panel. The live Claude Code reading was unavailable, so the dual-percentage checks used test data.

The native Retina captures show 6–7 pt of clear space. The icon and both percentages have the same vertical center in the 37% · 18% sample. Across all samples, the largest difference between glyph centers was one display pixel. Hiding the numbers retained the icon position and the CodeShepherd accessibility title. The sidebar name and ring were pixel-identical to the previous captures. See `.build/Icons/Verified.html`, `.build/Icons/centers.log` and `.build/Icons/subscriptions.xcresult`.
