---
type: crystal
status: active
tags: [performance, release, CodeShepherd]
refs: []
---

# CodeShepherd 0.2.14 release decision

## Initial request

> Measure the bottleneck first and test one change at a time against the same baseline. Keep the budgets and workloads fixed, preserve existing interactions and full history, and verify all 3,600 activities remain selectable. Save before-and-after measurements and logs, then stop once the full gate passes locally.

## Release decision

> Cold render median and Filter p95 差不多了，不再吹毛求疵了，结晶一下经验和教训，然后就止步如何？then release the latest version.
>
> do a deep cleanup after release.

- [D-001] End performance tuning for cold-render median and filter p95 and proceed with the current release.
- [D-002] Preserve the fixed workloads, existing interactions, full history, and before-and-after measurements.
- [D-003] Record the lessons, release the current version, and clean the project after release.
