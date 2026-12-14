#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
python3 "$here/../point_cloud_device_replay/prepare.py" "$work/device" >/dev/null
swiftc -O -module-cache-path "$work/cache" "$work/device"/{KDTree,PointCloudDenoiser,Snapshot,ViewLedger,RawDepthReplay}.swift "$here/main.swift" -o "$work/check"
"$work/check"
