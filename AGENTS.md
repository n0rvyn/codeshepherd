# CodeShepherd

## Build artifact cleanup

- Reuse SwiftPM checkouts for the same package revisions and a compatible toolchain. Use separate build directories when jobs run concurrently or when a comparison needs a frozen baseline.
- After verification, clean up the task's unused compiler output, reproducible fixtures, and duplicate staging copies, including after a failed release attempt. Check for active consumers and verify the retained copies before deleting anything. Keep the current review build and profile, test results, and performance evidence.
- At task and release closeout, verify that the checkout uses at most 4 GiB (4,194,304 KiB) with `du -xsk .`. This cap uses the previous verified 3.97 GiB checkout as its reference. Before starting a build, separately check that the volume has enough temporary space with `df -k .`.
- Keep signed release ZIPs and their matching dSYMs in place. If verified cleanup cannot meet the closeout cap, report the remaining allocation and ask before retiring unique evidence or release artifacts.
