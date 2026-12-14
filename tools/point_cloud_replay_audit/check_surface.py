"""Narrow source-level guards for this fixture; not a privacy audit of iOS or ARKit."""
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
app = (root/"DeviceApp.swift").read_text()
project = (root/"RawDepthProbe.xcodeproj"/"project.pbxproj").read_text()
sources = [p.read_text() for p in root.glob("*.swift") if p.name!="main.swift"]
if any(s not in app for s in [
    "#if DEBUG && os(iOS)", "frame.sceneDepth", "frame.camera.trackingState",
    "frameSemantics = [.sceneDepth]", "RawDepthReplay.imagePixel(",
    "ImageCameraCoordinateSpace.cameraPoint(", "ImageCameraCoordinateSpace.worldPoint(",
    "session.pause()", "active === session", "self.request == id", "self.runID == id",
    "budget: 60_000", "12_288", "frameLimit = 12",
]):
    raise RuntimeError("Capture/ownership assumptions changed; re-audit this fixture.")
if any(s in app for s in [".smoothedSceneDepth", ".capturedImage", "ARWorldMap", "CLLocation"]):
    raise RuntimeError("Unexpected depth source or sensitive capture input.")
if any(s in project for s in ["NSLocation", "NSPhoto", "main.swift", "PBXShellScriptBuildPhase"]):
    raise RuntimeError("Unexpected permission, script or test entry point.")
if "NSCameraUsageDescription" not in project or "DeviceApp.swift" not in project:
    raise RuntimeError("Missing camera permission or device entry point.")
# Conservative regression checks for accidental emitters, not a complete information flow proof.
for source in sources:
    if re.search(r"\b(print|debugPrint|NSLog|os_log|dump|Logger|URLSession|FileManager|FileHandle|JSONEncoder|UserDefaults|UIPasteboard|CoreLocation|Network|Photos|Codable)\b",source):
        raise RuntimeError("Review possible new persistence, logging, location or network path.")
allow = {"accepted","Self.frameLimit","report.rawCount","report.winnerSlots.count",
         "report.strictSlots.count","report.proposedSlots.count","report.confirmedSlots.count",
         "report.retainedSlots.count","elapsed"}
if not set(re.findall(r"\\\(([^)]+)\)", app)) <= allow:
    raise RuntimeError("Unexpected data in a debug text interpolation.")
print("PASS limited source guard: raw-only capture, aggregate readout, no known location/file/network sink")
