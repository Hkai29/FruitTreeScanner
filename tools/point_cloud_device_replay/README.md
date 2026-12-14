# Raw depth replay — standalone DEBUG device probe

**Not the shipping app.** This directory generates a separate iOS diagnostic project outside the checkout. It does not modify the production session, renderer, Metal ABI, scan archive, PLY or yield. The parent branch contains an experimental sampler; this probe is not a recommendation to merge it.

## Run locally

From this branch, on a Mac with Xcode, Python 3 and an attached LiDAR-capable device:

```sh
work="$(mktemp -d)"
python3 tools/point_cloud_device_replay/prepare.py "$work/Probe"
cd "$work/Probe"
swiftc -O Snapshot.swift PointCloudDenoiser.swift KDTree.swift RawDepthReplay.swift ViewLedger.swift main.swift -o check
./check
open RawDepthProbe.xcodeproj
```

Use your development team and an available bundle identifier under Signing & Capabilities. Choose your device and Debug. The application has no Release configuration. The simulator can check compilation but cannot capture LiDAR. On Linux the first four commands through the CPU check work with Swift 6.0.3 and a small vector-math compatibility layer; omit the final `open`.

**Explicit start only:** follow [the two-volume jig protocol](REGIONS.md) at **1 m**. Hold level, phone top edge to the left, until first lock. Tap “开始一次测试”, allow camera access, then move laterally by roughly 20–30 cm without losing tracking. Twelve accepted frames, at least 240 ms apart, are collected within 15 seconds. A timeout, interruption, backgrounding or tracking loss after capture starts discards the attempt. For a negative control repeat from a stationary pose. Output is aggregate counts and replay time, not accuracy. The app records no images, position files, trajectories, raw scan files or network uploads. World-space points, camera centres and frame times exist transiently in memory to validate independent support; they are not logged. Use only where camera use is permitted.

## v6 sensitivity diagnostic

This branch's standalone app explicitly requests a 3/5/8 mm sensitivity sweep on its frozen snapshot. Library calls default to sweep off (3/8 fields are unpopulated zero placeholders then). Each physical witness selects one nearest eligible proposal across both volumes and outside them. The 8 mm search uses at most 125 cells per return, inner cells first. Repeated votes for a proposal count once at each qualifying radius. Only 5 mm affects retention. Extra runtime is part of reported replay time.

Do not infer registration error from these counts. Offsets can split 5 mm voxel winners and change SOR proposals even before matching. Wide matches can be unrelated neighbours or persistent ghosts. A zero without proposals is inconclusive. Compare only within the same frozen scene, and record winners, proposals and clipping as well as supported counts. Synthetic shift checks validate implementation, not physical camera calibration.

## Scope and safeguards

- Only raw `frame.sceneDepth` and its confidence map are requested. No smoothed fallback. A nil, mismatched, unsupported or unreadable map contributes nothing. The buffer locks are read-only and released before returning the frame. Camera-to-world projection uses the checkout's `ImageCameraCoordinateSpace` helper and a pixel-centre mapping `(g + 0.5) * imageSize / depthSize - 0.5`. This differs from the coverage and Metal conventions. Calibrate registration on real captures before interpreting the 5 mm gate.
- Only confidence 1/2 and depth 0.25–5 m pass the debug frame prefilter. Each frame contributes at most 12,288 grid samples; 147,456 ring slots fit 12 full frames. The frozen pre-voxel sampling cap is 60,000. The CPU ring uses synchronous writes, not renderer GPU completion events. A view ticket is completed only after all corresponding slots are written. No renderer bytes are read. The serial session queue keeps capture and replay apart. A new recording uses a new session and ledger.
- The generator extracts the actual checkout sampler, adapts its buffer to a CPU array, and adds the slot index to the selected value. Higher-confidence replacements carry their true physical slot. Colour is a neutral placeholder; this is not an RGB capture test. A generated callback observes restored points in the original SOR loop so one KD-tree suffices. Source-shape mismatches abort generation. The checks compare exact strict/proposed memberships with two-pass reference masks and exercise wrapped buffers, stale inputs, validity, pixel centres, source rejection and an attached single-view artefact.
- Raw support is evaluated once over the complete proposal batch. See [the ledger contract](../point_cloud_provenance/README.md). A persistent artefact may remain supported, while a real, badly registered twig may not. Coverage, power, privacy, runtime and repeatability need actual device evaluation. Counts from two runs are not proof of recall, precision or yield improvement.
- Before any production use: test raw-vs-smoothed registration and labelled scenes; profile peak memory and latency on supported devices; validate interruptions and camera permission handling. Any integration with the existing Metal ring needs mandatory command-status checks before semaphore release, epoch invalidation, an actual GPU drain, and immutable snapshot ownership. These requirements are deliberately not simulated by this standalone CPU recorder.
