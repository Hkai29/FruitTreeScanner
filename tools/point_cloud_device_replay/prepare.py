#!/usr/bin/env python3
"""Materialize the debug-only project outside the app and repository."""
from pathlib import Path
import argparse
import sys

here = Path(__file__).resolve().parent
repo = here.parents[1]
core = repo / "FruitTreeScanner/Core"
parser = argparse.ArgumentParser()
parser.add_argument("output", type=Path, help="A new output directory")
args = parser.parse_args()
out = args.output.resolve()
if out == repo or repo in out.parents:
    parser.error("Choose a new directory outside the checkout")
out.mkdir(parents=True, exist_ok=False)

def write(name, text):
    (out / name).write_text(text, encoding="utf-8")

def load(path):
    return path.read_text(encoding="utf-8")

# Use the checkout's actual sampling code, not a hand-ported sampler. The
# harness adds only the physical ring slot to the existing winner value.
renderer = load(core / "RendererPointCloudExport.swift")
def span(start, end):
    a = renderer.index(start)
    return renderer[a:renderer.index(end, a)]

snapshot = span("struct RendererPointSample {", "    static func makeSignature(")
snapshot += span("    static func makeFilteredSamples(", "    static func makeExportableSample(")
snapshot += span("    private static func voxelKey(", "enum RendererPLYDataBuilder {")
def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError("Sampler shape changed. Re-audit the slot adapter: " + old)
    return text.replace(old, new, 1)

snapshot = replace_once(snapshot, "    let confidence: Float\n}", "    let confidence: Float\n    let slot: Int\n}")
snapshot = replace_once(snapshot, "confidence: particle.confidence\n", "confidence: particle.confidence, slot: bufferIndex\n")
write("Snapshot.swift", load(here / "CPUTypes.swift") + "\n" + snapshot)

for name in ("PointCloudDenoiser.swift", "KDTree.swift"):
    text = load(core / name)
    if name == "PointCloudDenoiser.swift":
        # Observe only actual restorations in the geometry pass. This avoids
        # building a second KDTree while preserving the original threshold.
        text = replace_once(text, "        scanConfidence: ((Sample) -> Float)? = nil,",
                            "        didRestore: ((Sample) -> Void)? = nil,\n        scanConfidence: ((Sample) -> Float)? = nil,")
        text = replace_once(text, "                result.append(samples[i])",
                            "                if restored?[i] == true { didRestore?(samples[i]) }\n                result.append(samples[i])")
    if sys.platform.startswith("linux"):
        text = text.replace("import simd\n", "")
    write(name, text)
write("ViewLedger.swift", load(here.parent / "point_cloud_provenance/ViewLedger.swift"))
write("RawDepthReplay.swift", load(here / "RawDepthReplay.swift"))

# Test driver is separate from the iOS app target. Never link two entry points.
write("main.swift", load(here / "checks.swift"))
write("DeviceApp.swift", load(here / "DeviceApp.swift"))
write("ImageCameraCoordinateSpace.swift", load(repo / "FruitTreeScanner/Domain/Fusion/ImageCameraCoordinateSpace.swift"))

names = ["KDTree.swift", "PointCloudDenoiser.swift", "ViewLedger.swift",
         "Snapshot.swift", "RawDepthReplay.swift", "ImageCameraCoordinateSpace.swift",
         "DeviceApp.swift"]
file_ids = [f"{100 + i:024X}" for i in range(len(names))]
build_ids = [f"{200 + i:024X}" for i in range(len(names))]
items = []
for name, fid, bid in zip(names, file_ids, build_ids):
    items += [fid + ' = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "' + name + '"; sourceTree = "<group>"; };',
              bid + " = {isa = PBXBuildFile; fileRef = " + fid + "; };"]
template = load(here / "project.template")
project = template.replace("__FILE_OBJECTS__", "\n".join(items))
project = project.replace("__FILE_IDS__", ", ".join(file_ids)).replace("__BUILD_IDS__", ", ".join(build_ids))
(out / "RawDepthProbe.xcodeproj").mkdir()
write("RawDepthProbe.xcodeproj/project.pbxproj", project)
print("Generated standalone DEBUG probe:", out)
