# Distinct-view recovery experiment

**Offline only. Do not merge into the live app or use for yield claims.** This directory adds no app target, shader, Metal buffer layout, persistent metadata or export changes. The parent commit already contains an experimental geometry candidate. This prototype does **not** rewire that app.

From the repository root, with a local Swift compiler:

```sh
bash tools/point_cloud_provenance/run.sh
```

The script builds in temporary storage. It compiles the checkout's actual `KDTree.swift` and `PointCloudDenoiser.swift`, uses the CPU return shape in the harness, and supplies vector math equivalents for Linux only. There is no Apple SDK, ARKit, camera or Metal simulation here.

## What is measured

The fixture has two geometrically identical 24-return extensions connected to a 41×41 dense surface. Both are high confidence. One is a twig observed again with 1 mm registration displacement from a laterally shifted camera, the other is an attached one-view artefact. No semantic labels enter the decision. This is a synthetic counterexample to geometry-only rescue, **not** orchard accuracy.

| Decision | Twig | Attached artefact |
| --- | ---: | ---: |
| Strict global SOR | 1/24 | 1/24 |
| Connected geometry proposal | 23/24 | 23/24 |
| Two-view validation, artefact observed once | 23/24 | 1/24 |
| Negative control: artefact repeats in both views | 23/24 | 23/24 |

Only points newly restored by the renderer's geometry candidate are validated. Strict inliers are never removed. The remaining 1/24 false return was already an inlier. A persistent false return supported by multiple views can still pass. A genuine branch seen only once or with a registration error larger than 5 mm will not be restored. Do not claim either case is solved.

## State and evidence

- Track a chronological suffix of the physical ring as spans of slots, not a permanent per-point pose array. Trim partially overwritten spans in ring order. Discard old provenance beyond the span budget even if those particle bytes still exist; unknown slots cannot support a new recovery.
- Default limits: 512 spans, three outstanding write tickets, 120,000 distinct proposed winners. A new epoch has a unique identifier. Record the actual encoded start slot and number of vertices each time; never reconstruct from the most recent grid size. The reservation order must match physical execution on **one serial Metal command queue**.
- A reservation consumes the indicated span. No read is admitted until every ticket completes successfully. A failed command or backwards/invalid timestamp invalidates the epoch. Stop and fully drain before reset. Reset also on coordinate-origin changes, relocalization or particle-buffer replacement. Preserve the ledger only when preserving the same tracked world and backing storage. Equal timestamps cannot corroborate one another.
- The immutable input must pair the exact ledger identity (epoch, revision, valid ring count, head) with its own buffer. Check the identity before accepting results. A read lease refuses new writes, other reads and resets; it does not protect external writers bypassing the contract. A missing result is a strict-SOR fallback, not approval to use all geometry proposals.
- A witness must be a different valid raw return in a trusted, independent capture with ARKit high confidence. The provisional gates are at least 100 ms separation, 8 cm camera baseline, ray **lines** separated by at least 5° (both parallel and antiparallel degeneracies excluded), and at most 5 mm separation in world coordinates. These are experimental settings, not calibrated sensor limits.
- Index one eligible proposal per 5 mm cell, check the 27 surrounding cells, and assign each witness to at most its nearest eligible proposal. Equal distances use fixed cell order. Keep matched proposals in the index so duplicates do not spill into nearby unmatched proposals. Pass **all proposals in one call** per snapshot; a split batch could reuse witnesses. Complexity is bounded by two passes over tracked slots, with up to 27 candidate lookups per valid witness; memory scales with tracked spans and proposal count. No claim of mobile real-time performance.

## Required integration boundary (not implemented)

1. In `RendererFrameRendering.accumulatePoints`, bind the exact draw's `pointIndex`, actual `gridPointsBuffer.count`, frame timestamp, track quality, world-space camera centre, and provenance of the depth source. Synchronize with the renderer's point-buffer state. Do not encode a draw after a rejected reservation. The current implementation prefers smoothed scene depth and stores no per-return origins. **Never** label smoothed history as independent second-view evidence. Raw, tracked observations or an independently verified raw-depth side channel are required.
2. Commit or cancel every ticket in one completion path. Resolve success from Metal command status **before** releasing the in-flight semaphore. The current code advances the head when encoding and releases a permit without checking success. A second completion callback added after that signal would race a drain. Poison the epoch on failure; never treat stale XYZ with zero confidence as evidence.
3. Stop capture submission, drain all pending GPU work successfully, and freeze the matching buffer with immutable ownership or a measured bounded copy. A metadata lock alone cannot stop asynchronous Metal writes. Pin the same storage until sampling and validation finish. Avoid live-preview or per-frame validation. If a copy, identity, deadline or memory budget cannot be guaranteed, skip the recovery.
4. Propagate the winning **physical slot** through the existing confidence/voxel selection; when replacing a winner, replace its slot too. The harness uses unique synthetic positions for mapping only. Never reconstruct real slot identity from XYZ or dictionary iteration. Scan raw trusted slots for witnesses before deduplication discards repeats. Maintain the normal renderer validity gates, including colour/depth validity. Do not serialize the sidecar or send it into PLY, yield or analytics.
5. Preserve strict inliers plus only confirmed restorations. Keep downstream strict candidate SOR and reliable fusion gates unchanged. Key or invalidate caches by epoch, identity and policy. Profile full scan-to-export latency, peak memory and thermal load on supported devices. Replay labelled orchard captures with motion, occlusion, persistent artefacts and sparse fruit, test resets, cancellations, GPU errors and allocation pressure in Xcode before considering a release.
