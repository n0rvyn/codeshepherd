---
category: bug-postmortem
keywords: [SwiftUI, GestureState, Binding, magnification, performance]
date: 2026-12-07
verified_on: macOS 15.8.3, Xcode 26.3, Intel MacBookPro15,2
source_project: CodeShepherd
---

# Trace SwiftUI magnification redraws at runtime

The fixed native magnification fixture initially evaluated Workflow and its chart twice per gesture. The first chart evaluation consumed the live preview. The next used the committed interval. Both had the same duration. Zoom-in starts differed by 84–91 ms of timeline time. Omitting only a coincident content-height notification left both evaluations in place. In a separate native window, combining preview and committed values into one state field also left the two evaluations when every preview was published immediately.

Publishing only the most recent preview still awaiting presentation preserved the live preview, cancellation and reverse gesture in the native probe. It reduced app Workflow evaluations from two to one on all 24 gestures. The exact native trace showed a second chart evaluation when the saved scroll-position flag changed. Skipping only that write in a disposable debugger process removed the remaining extra chart pass across all 24 gestures. A standalone Observation probe found that `Binding(get:set:)` invokes its getter during construction. Use a deferred reader for read-only values so the chart does not observe the flag while constructing its scroll modifiers.

Optimized source locations can point to an adjacent branch or an inlined accessor. The first presumed latest-position breakpoint landed in code that computes scroll-offset correction. The successful check used exact method entries and image-relative instruction addresses, confirmed the actual setter with disassembly, and then isolated it with a one-variable counterfactual. Use the normal uninstrumented executable for timings. The native timing and selection suites used the fixed 2× capture, unchanged workloads, and all 3,600 activity details. One release exception is a decision about that build. Retain the recorded measurements and the original limits.

Evidence is indexed in `.build/performance-goal/README.md`. The original full-release run is under `.build/releases/release.ytbHEn/performance/`. The independent zoom experiments are under `.build/performance-goal/zoom-preview-commit/` and `.build/performance-goal/zoom-viewport-scope/`.
