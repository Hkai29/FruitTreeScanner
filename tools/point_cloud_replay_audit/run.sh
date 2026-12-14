#!/usr/bin/env bash
# Run from an audited checkout. No camera, input files or network required.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
compiler="${SWIFTC:-swiftc}"
python3 "$root/tools/point_cloud_device_replay/prepare.py" "$work/device" >/dev/null
src="$work/device"
python3 "$here/check_surface.py" "$src"
"$compiler" -frontend -parse -target arm64-apple-ios16.0 -D DEBUG "$src/DeviceApp.swift"
mkdir -p "$work/ring" "$work/replay"
cp "$here/ledger.swift" "$work/ring/main.swift"
cp "$here/replay.swift" "$work/replay/main.swift"
if [ "$(uname -s)" = Linux ]; then
    sed '/^import simd$/d' "$src/ImageCameraCoordinateSpace.swift" > "$work/replay/ImageCameraCoordinateSpace.swift"
else
    cp "$src/ImageCameraCoordinateSpace.swift" "$work/replay/"
fi
"$compiler" -O -module-cache-path "$work/cache" "$src/ViewLedger.swift" "$work/ring/main.swift" -o "$work/ring/probe"
"$work/ring/probe"
"$compiler" -O -module-cache-path "$work/cache" "$src"/{KDTree,PointCloudDenoiser,Snapshot,ViewLedger,RawDepthReplay}.swift \
    "$here/Projection.swift" "$work/replay/ImageCameraCoordinateSpace.swift" "$work/replay/main.swift" -o "$work/replay/probe"
"$work/replay/probe" "$@"
