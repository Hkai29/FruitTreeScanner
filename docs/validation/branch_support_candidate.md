# Bounded sampling and branch support — experimental candidate

Decision: **do not merge for production** pending real captures and device checks.

Base: `feae0e7ad92a13aafdf8fdfa1214347f34e66ff3` (balanced sampler). This is a candidate on an isolated branch. It does not change capture confidence thresholds, fruit fusion admission, the later generic clustering SOR, or any resource budget.

## What changed

* Divide valid returns into disjoint strata, take one per stratum before voxelization, and rotate the selection within each using a deterministic low-discrepancy phase. This avoids repeatedly choosing the same scan column at exact stride ratios. The budget is not a guarantee of that many final voxels.
* The first encounter of each voxel fixes its output position. A later higher-confidence sample replaces the winner in place; ties keep the first one. Invalid keys must not trap the CPU sampler.
* Preserve the global statistical threshold as the first pass. Only in the confidence-bearing renderer overload, a rejected point can be recovered if high-confidence, bidirectionally supported within 35 mm, and connected through similarly supported points to an original high-confidence inlier. Short links must be roughly opposed (cosine at most −0.8), with lengths within a factor of two. The graph only visits rejected centres and at most 12 neighbours per centre. There is no recursion and no second tree. Reported threshold remains the first-pass threshold; retained count includes restorations.
* Renderer output is shared by PLY and analysis. This can influence later candidates even though their own thresholds and admissibility policy are unchanged. It is not a claim of improved fruit counts.

## Validation and limits

Use the FruitTreeScanner scheme and run `PointCloudProcessingTests` plus the scan-fusion and replay suites in Xcode. Standalone Swift/Linux checks use an array instead of Metal and scalar vector shims; they cannot verify the Apple SDK, a GPU, depth capture, or on-device timing.

Independent synthetic checks recovered 23/24 points on each of six high-confidence curved branch scenes, with no additional isolated points, small detached packs or detached streaks in those scenes. At 4096:2048 valid returns, 1023 even and 1025 odd ranks were sampled. Medium-confidence attached false lines stayed at the first-pass count. **A high-confidence attached false line rose from 2/18 to 17/18.** A dense detached 16-point pack survived both algorithms. These are counterexamples, not acceptance for release.

The ring only stores position, colour and confidence; neither a repeated voxel nor a ring offset proves an independent view. A real straight twig and an identical attached artefact cannot be separated by these observables alone. Do not tune away straight twigs to fit a synthetic fixture. Before enabling this in a release:

1. Record independent per-capture view provenance (track ring ranges, evictions, reconfiguration and pose changes); verify genuinely independent support rather than treating a larger sample count as corroboration.
2. Replay labelled real scans including attached artefacts, foliage, fruit boundaries, mixed confidence, straight twigs and motion. Evaluate missing points and false retention separately, plus downstream count and fusion regressions.
3. Compare the bounded full scan-to-PLY and analysis paths on supported LiDAR devices; profile latency, peak memory and thermal load. Re-run the original replay/fusion suites and verify no new low-confidence reliable yield.
