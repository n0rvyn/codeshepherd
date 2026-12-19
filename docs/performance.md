# Performance baseline

Run `bash Tools/Release.sh` on the reference Intel Mac with macOS 15.8.3 and Xcode 26.3 (17C529). Keep the fixture, window size and optimization settings fixed. The release script saves its logs and renders under `.build/releases/`.
## Horizontal Workflow verification

The scroll replay now targets the native Live activity list below the chart. Range drags follow the horizontal axis. Tab switches verify that the selected activity reopens inline. The existing report keys containing `inspector` refer to this selection. Fixture size, trial counts and budgets are unchanged. Historical timings below used a different layout and do not establish a horizontal baseline.


The cold Workflow fixture uses 3,600 activities across a session and five subagents. The five-process median must be at or below 350 ms. Every trial must finish under 500 ms and stay under 100 MiB of peak memory. The release command also checks Workflow interactions, bidirectional waterfall scrolling, session tab switching, saved-session restore and SQLite telemetry. The benchmark code defines and enforces the detailed budgets. Budget overruns, failed checks, and missing measurements stop the build before app packaging.

Run on an idle reference Mac, keep the evidence with the signed bundle and verify the exact distributed app against a dense session.

## Vertical waterfall scrolling

Run `CodeShepherdPerformance waterfall-scroll <artifact-directory>` with the Xcode Release benchmark target. The fixture replays 24 precise wheel steps in each direction for three recorded trials, after a warm-up. It verifies the movement and captures before and after views. Update time covers native wheel routing, the main run loop and AppKit layout.

The release check warns when any trial exceeds 90 ms update p95. It fails when a replay fails or a direction and trial measurement is missing. In a paired Retina run on the reference Mac, update p95 went from 120.8 to 82.3 ms down and from 123.7 to 79.4 ms up. All three paired Retina captures were pixel-identical.

## Open session switching

Run `bash Tools/Release.sh --performance-only` to run the same gates without packaging the app.

#### Open session tabs (#81, December 15)

The shared Workflow toolbar stays mounted across session switches. The timeline and composer use session identity, and transient gesture state resets on each visit. An Intel macOS 15.8.3 sample placed 943 of 2,516 main-thread samples under the window layout observer during the keyboard replay. Three runs per build used Swift `-Onone`, Xcode 26.3 dependencies, a 1,420 × 850 point window at 2× and the same tab action. The run order was control, control, candidate, candidate, control, candidate. The table gives pooled medians.

| Tab destination | Samples per build | Strip before → after | Pane before → after |
| --- | ---: | ---: | ---: |
| Long, first visit | 15 | 112.5 → 111.1 ms | 411.1 → 433.4 ms |
| Long, repeat | 60 | 189.8 → 143.9 ms | 228.3 → 183.8 ms |
| Short, repeat | 60 | 187.2 → 145.5 ms | 217.5 → 177.0 ms |
| Long with Inspector | 15 | 246.2 → 212.7 ms | 286.7 → 257.3 ms |

The first visit includes disk restore and showed no reliable improvement. With 20 repeat returns to the long session per build, Control+Tab measured 225.4 → 191.3 ms and sidebar clicks measured 294.2 → 216.1 ms. The sidebar control had concurrent compiler activity. Treat those single runs as directional. All tab trials restored the Inspector and drafts. Each final trial found 3,601 activities. Long-session captures matched byte for byte. The short-session clock labels and ticks reflect the fixture creation time. [Local measurements](../.build/81/results.log) · [CPU sample](../.build/81/profileKeys.txt.gz) · [Inspector](../.build/81/final1/repeat-long-with-inspector.png)

#### Open session switch release gate

On the reference Intel Mac, the release command runs `switch-tabs` in three separate Release processes with isolated homes. Each process must report the 2,840 × 1,700 bitmap, all 57 events in order, and completion after the final history check. The gate pools individual times across processes, including outliers. The limits use the optimized December 15 medians above plus 10%, rounded to the nearest 5 ms. The original calibration used `-Onone`. Release builds must stay within the same ceilings.

| Destination | Samples | Median strip limit | Median pane limit |
| --- | ---: | ---: | ---: |
| Long, first visit | 15 | — | 475 ms |
| Long, repeat | 60 | 160 ms | 200 ms |
| Short, repeat | 60 | 160 ms | 195 ms |
| Long with Inspector | 15 | — | 285 ms |

A median equal to its limit passes. The return from the Inspector and background-update events are required for correctness. Sidebar clicks and Control+Tab remain comparison probes. The separate `session-tabs` command switches between Workflow, Changes, Review and Insight within one session.

Read `switch-tabs-budget.log` beside the three raw logs and capture directories in the release evidence. To rescore a completed run, set `evidence` to its performance directory and use these commands.

```sh
python3 Tools/SessionSwitchGate.py "$evidence"/switch-tabs-{1,2,3}.log
python3 -B -m unittest discover -s Tools -p test_session_switch_gate.py
```

On December 15, the [Release run](../.build/releases/release.jumZUl/performance/switch-tabs-budget.log) passed all six switch limits. The long and short strip medians were 146.5 and 148.0 ms. The corresponding pane medians were 185.4 and 180.1 ms. First visit measured 346.7 ms and Inspector return measured 240.3 ms. A [replay of the earlier timings](../.build/gate81/replay-slow.log) exceeded five limits and blocked packaging in an isolated script test. The full run also blocked packaging because [cold render](../.build/releases/release.jumZUl/performance/cold-render.log), [interactions](../.build/releases/release.jumZUl/performance/interactions.log) and [waterfall scroll](../.build/releases/release.jumZUl/performance/waterfall-scroll-budget.log) exceeded their separate budgets.

## Metric export comparison

`CodeShepherdPerformance metric-ingest <artifact-directory>` times 12 sequential exports of 1,000 metrics to a fresh SQLite archive. Timing includes each commit and acknowledgement. After reopening, the probe verifies input and output totals and the combined mean. Run alternating pairs of Release binaries on the same Mac. Keep the separate `storage` workload for mixed traffic, search and restore. Only `storage` contributes to the release storage budget.
