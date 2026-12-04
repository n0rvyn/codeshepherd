# Performance baseline

Run `bash Tools/Release.sh` on the reference Intel Mac with macOS 15.8.3 and Xcode 26.3 (17C529). Keep the fixture, window size and optimization settings fixed. The release script saves its logs and renders under `.build/releases/`.

The cold Workflow fixture uses 3,600 activities across a session and five subagents. The five-process median must be at or below 350 ms. Every trial must finish under 500 ms and stay under 100 MiB of peak memory. The release command also checks Workflow interactions, bidirectional waterfall scrolling, session tab switching, saved-session restore and SQLite telemetry. The benchmark code defines and enforces the detailed budgets. Measured budget overruns warn and remain in the release evidence. Failed checks and missing measurements stop the build before app packaging.

Run on an idle reference Mac, keep the evidence with the signed bundle and verify the exact distributed app against a dense session.

## Vertical waterfall scrolling

Run `CodeShepherdPerformance waterfall-scroll <artifact-directory>` with the Xcode Release benchmark target. The fixture replays 24 precise wheel steps in each direction for three recorded trials, after a warm-up. It verifies the movement and captures before and after views. Update time covers native wheel routing, the main run loop and AppKit layout.

The release check warns when any trial exceeds 90 ms update p95. It fails when a replay fails or a direction and trial measurement is missing. In a paired Retina run on the reference Mac, update p95 went from 120.8 to 82.3 ms down and from 123.7 to 79.4 ms up. All three paired Retina captures were pixel-identical.
