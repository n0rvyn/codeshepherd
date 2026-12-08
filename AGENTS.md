# CodeShepherd

For session continuation, read the [latest handoff](docs/06-plans/HANDOFF-2026-12-07-1937.md) first.

CodeShepherd is a native SwiftUI app for macOS 15 and later. It observes local Codex sessions, lets the user answer pending requests, and displays exported telemetry.

## Build and verify

- Open `CodeShepherd.xcodeproj` and use the shared `CodeShepherd` scheme. Update `project.yml` and regenerate the project with `xcodegen generate` when target settings or source membership change.
- Build and test on macOS with output under `.build/`. The live probes and offscreen render commands are in [README.md](README.md).
- After each completed app change, launch the new project-local build with the user's normal configuration, confirm its main window opens, and leave it running for review before reporting completion. Run this step automatically. Offscreen renders and isolated test launches serve as separate verification.
- Use the durable review preference domain and launcher documented in [README.md](README.md). Keep fixture preference domains separate.
- For small UI-only changes, use a local app build and a targeted check of the affected interaction.
- Produce delivery builds with `bash Tools/Release.sh` on the reference Mac. Deliver the app only after the performance gate passes and keep its evidence with the build. Use [Performance baseline](docs/performance.md) for the reference environment and budgets.

```sh
xcodebuild -project CodeShepherd.xcodeproj -scheme CodeShepherd \
  -destination 'platform=macOS' -derivedDataPath .build/Xcode test
```

- Use isolated sessions for probes that send model prompts. Verify approval or answer changes through the actual App Server request and confirm the original turn continues. Inspect an offscreen render for UI changes. Keep builds, captures, profiles, and local Xcode state out of Git.

## Build artifact cleanup

- Reuse SwiftPM checkouts for the same package revisions and a compatible toolchain. Use separate build directories when jobs run concurrently or when a comparison needs a frozen baseline.
- After verification, clean up the task's unused compiler output, reproducible fixtures, and duplicate staging copies, including after a failed release attempt. Check for active consumers and verify the retained copies before deleting anything. Keep the current review build and profile, test results, and performance evidence.
- At task and release closeout, verify that the checkout uses at most 4 GiB (4,194,304 KiB) with `du -xsk .`. This cap uses the previous verified 3.97 GiB checkout as its reference. Before starting a build, separately check that the volume has enough temporary space with `df -k .`.
- Keep signed release ZIPs and their matching dSYMs in place. If verified cleanup cannot meet the closeout cap, report the remaining allocation and ask before retiring unique evidence or release artifacts.

## Code map and behavior

- `CodeShepherd/RPC.swift` and `UnixWebSocket.swift` handle the managed stdio connection and the existing daemon’s Unix socket. `Workspace.swift` projects App Server events into sessions, activity, and pending requests. Verify protocol changes against the installed server schema and update [docs/signals.md](docs/signals.md).
- `WorkView.swift` and `WorkflowView.swift` show sessions, timeline activity, and the request inspector. Match replies to the original request and clear pending state when Codex resolves it.
- Use the [Vertical Waterfall interaction rules](docs/vertical-waterfall.md) for changes to its card viewport, jump controls, composer, or Inspector behavior.
- `Telemetry.swift` normalizes and stores telemetry for `InsightsView.swift`. Managed sessions use an authenticated loopback receiver. Respect the exporter configuration of an existing daemon. Preserve the telemetry field allowlist and distinguish missing data from measured zero.
- For performance changes, compare the same workload before and after using [docs/performance.md](docs/performance.md). Preserve complete, selectable history and keep historical timeline layout out of periodic clock updates.

## Visual communication

- Treat `Theme.swift` as the shared app design system. Reuse its semantic layout, typography, colors, and interaction styles across screens. Extend a shared token or component when the same UI role needs a new treatment. Check the rendered control, its alignment, and its hit area in the app.
- Use the shared `Theme.disclosureGroup` style for standard SwiftUI disclosure groups. Workbench and Settings already apply it to their descendants. Keep independent buttons outside the disclosure label.

- Prefer a diagram, flow, chart, or other visual when it makes relationships, dependencies, sequences, or comparisons easier to understand. Apply this across CodeShepherd’s interface and project documentation. Show the actual direction and state of connections so people can follow them at a glance.
- Keep concise labels, precise values, and accessible descriptions where people need them. Use text or tables for details that are easier to read, search, or copy in that form.
