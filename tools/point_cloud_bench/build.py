#!/usr/bin/env python3
"""Compile the real renderer sampler and SOR against a CPU-only buffer adapter."""
from pathlib import Path
import argparse, tempfile, subprocess, os

p = argparse.ArgumentParser()
p.add_argument("repo", type=Path, help="Checkout containing FruitTreeScanner/Core")
p.add_argument("out", type=Path)
args = p.parse_args()
core = args.repo / "FruitTreeScanner" / "Core"
renderer = (core / "RendererPointCloudExport.swift").read_text()

def portion(start, end):
    begin = renderer.index(start)
    return renderer[begin:renderer.index(end,begin)]

# Include the actual filter/voxel code; strip unrelated signatures, PLY and Metal imports.
source = portion("struct RendererPointSample {", "    static func makeSignature(")
source += portion("    static func makeFilteredSamples(", "enum RendererPLYDataBuilder {")
for file in ("KDTree.swift","PointCloudDenoiser.swift"):
    source += "\n" + (core / file).read_text().replace("import simd\n", "")
adapter = Path(__file__).with_name("adapter.swift").read_text()
with tempfile.TemporaryDirectory() as temp:
    main = Path(temp)/"main.swift"
    main.write_text(adapter.replace("// INSERT_APP_CODE",source))
    subprocess.run([os.getenv("SWIFTC","swiftc"), "-O", str(main), "-o", str(args.out)],check=True)
