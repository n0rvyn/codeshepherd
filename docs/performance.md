# Performance baseline

Run `bash Tools/Release.sh` on the reference Intel Mac with macOS 15.8.3 and Xcode 26.3 (17C529). Keep the fixture, window size and optimization settings fixed. The release script saves its logs and renders under `.build/releases/`.

The cold Workflow fixture uses 3,600 activities across a session and five subagents. The five-process median must be at or below 350 ms. Every trial must finish under 500 ms and stay under 100 MiB of peak memory. The release command also checks Workflow interactions, session tab switching, saved-session restore and SQLite telemetry. The benchmark code defines and enforces the detailed budgets. Measured budget overruns warn and remain in the release evidence. Failed checks and missing measurements stop the build before app packaging.

Run on an idle reference Mac, keep the evidence with the signed bundle and verify the exact distributed app against a dense session.
