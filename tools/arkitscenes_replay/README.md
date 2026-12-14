# Indoor replay, not field accuracy

Independent offline adapter for Baruch et al., [ARKitScenes](https://github.com/apple/ARKitScenes), NeurIPS 2021. Read Apple's [license](https://github.com/apple/ARKitScenes/blob/main/LICENSE), [formats](https://github.com/apple/ARKitScenes/blob/main/DATA.md) and [raw notes](https://github.com/apple/ARKitScenes/blob/main/raw/README.md) first. Personal noncommercial research diagnostic only. No dataset, poses, Apple code or raw point logs included. Keep inputs outside the repository. Training 47333462 raw (not 3dod), ~92.8 MB compressed. No RGB required. From Apple's checkout:

```
python download_data.py raw --split Training --video_id 47333462 --download_dir /tmp/ARKitScenes --raw_dataset_assets lowres_depth confidence lowres_wide.traj lowres_wide_intrinsics
```

SHA256 of the downloaded files before extraction:
```
77db6ba3805e09b7f00c19d3875b4b77e4fd8cae267371ac740f4f3f36e8613c  confidence.zip
594ca34250a4d7b3d0fd75d97b9af32a2772e60f76578735936a69f899806525  lowres_depth.zip
aec877f5e0cb7ff489eef533f302dc9e4000c676200ee2fc31aceb9a00f0e9e0  lowres_wide_intrinsics.zip
353a743efa50c613117b43941aa63d100fe8c2b6d2f18ac59dd8ba4afe5a0ecd  lowres_wide.traj
```

From FruitTreeScanner root on little-endian Linux with Swift 6.0.3, Python, NumPy, Pillow, SciPy and bash:

```bash
set -eo pipefail
tmp=$(mktemp -d)
src="$PWD/tools/arkitscenes_replay"
data=/tmp/ARKitScenes/raw/Training/47333462
python tools/point_cloud_device_replay/prepare.py "$tmp/generated"
cd "$tmp/generated"
swiftc -O Snapshot.swift PointCloudDenoiser.swift KDTree.swift RawDepthReplay.swift ViewLedger.swift "$src/main.swift" -o replay
python "$src/adapter.py" "$data" | ./replay
python "$src/adapter.py" "$data" 300 | ./replay
```

The optional zero-based pose offset selects one 12-frame clip. Only use the local pipe: stdout from Python contains ephemeral camera centres and XYZ. Require both processes to succeed. Trajectory keys rounded to milliseconds must match all three filenames exactly; no interpolation. Inverse world-to-camera Rodrigues transform; integer depth-grid pixels with supplied 256×192 intrinsics, not the phone probe RGB rescaling. Depth mm to m, 0.25–5 m, confidence 1/2, every second row and column starting at zero. Pose availability is assumed trusted for this experiment, not verified ARKit tracking. Cadence ≥240 ms. Reset each 12 frames, max 15 s, 147456 raw slots and 60000 pre-voxel budget. v6 nearest witness sweep; only 5 mm affects retained count.

596/596 pose keys matched; 199 selected; 16 complete windows, 7 trailing frames excluded. Window sums (not unique scene points): 2278169 valid returns, 888221 winners, 830277 strict, 24276 extra geometry proposals, 45/220/778 supported at 3/5/8 mm, 830497 retained. Offset 0 and 300 clips independently had 1339 and 376 proposals with no confirmations. The offset 300 clip overlaps full-run windows; do not add it to totals. Missing support may reflect baseline, parallax, sampling, registration or confidence. Additional support may be unrelated neighbours. Indoor iPad measurements are neither orchard labels nor proof of accuracy; no threshold change.
