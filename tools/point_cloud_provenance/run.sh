#!/usr/bin/env bash
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
core="$here/../../FruitTreeScanner/Core"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
for file in KDTree.swift PointCloudDenoiser.swift; do
    if [ "$(uname -s)" = Linux ]; then
        sed '/^import simd$/d' "$core/$file" > "$work/$file"
    else
        cp "$core/$file" "$work/$file"
    fi
done
"${SWIFTC:-swiftc}" -O -module-cache-path "$work/cache" "$work/KDTree.swift" \
    "$work/PointCloudDenoiser.swift" "$here/ViewLedger.swift" "$here/main.swift" \
    -o "$work/check"
"$work/check"
