#!/usr/bin/env bash
set -euo pipefail

# ProAutoCam — Cross-platform project integrity check (runs on macOS & Linux)
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 - "$PROJECT_ROOT" << 'EOF'
import json, os, sys, xml.etree.ElementTree as ET

root = sys.argv[1]
required_files = [
    "ProAutoCam/ProAutoCamApp.swift",
    "ProAutoCam/CameraManager.swift",
    "ProAutoCam/SceneAnalyzer.swift",
    "ProAutoCam/PhotoEnhancer.swift",
    "ProAutoCam/CameraView.swift",
    "ProAutoCam/Info.plist",
    "ProAutoCam/Assets.xcassets/Contents.json",
    "ProAutoCam/Assets.xcassets/AppIcon.appiconset/Contents.json",
    "ProAutoCam/Assets.xcassets/AccentColor.colorset/Contents.json",
    "ProAutoCamTests/SceneAnalyzerTests.swift",
    "ProAutoCamTests/PhotoEnhancerTests.swift",
    "ProAutoCamTests/OpticalZoomMappingTests.swift",
    "ProAutoCam.xcodeproj/project.pbxproj",
    "ProAutoCam.xcodeproj/xcshareddata/xcschemes/ProAutoCam.xcscheme",
    "README.md",
]

for rel in required_files:
    path = os.path.join(root, rel)
    assert os.path.isfile(path), f"Missing required file: {rel}"

# Validate Info.plist XML & mandatory privacy keys
plist_tree = ET.parse(os.path.join(root, "ProAutoCam/Info.plist"))
plist_text = open(os.path.join(root, "ProAutoCam/Info.plist")).read()
for key in ("NSCameraUsageDescription", "NSPhotoLibraryAddUsageDescription", "NSMotionUsageDescription"):
    assert key in plist_text, f"Missing Info.plist key: {key}"

# Validate Asset Catalog JSONs
for rel in (
    "ProAutoCam/Assets.xcassets/Contents.json",
    "ProAutoCam/Assets.xcassets/AppIcon.appiconset/Contents.json",
    "ProAutoCam/Assets.xcassets/AccentColor.colorset/Contents.json",
):
    with open(os.path.join(root, rel)) as f:
        json.load(f)

# Validate Xcode scheme XML
ET.parse(os.path.join(root, "ProAutoCam.xcodeproj/xcshareddata/xcschemes/ProAutoCam.xcscheme"))

# Validate project.pbxproj brace balance & references
pbx = open(os.path.join(root, "ProAutoCam.xcodeproj/project.pbxproj")).read()
assert pbx.count("{") == pbx.count("}"), "Unbalanced braces in project.pbxproj"
assert pbx.count("(") == pbx.count(")"), "Unbalanced parentheses in project.pbxproj"
for name in ("ProAutoCamApp.swift", "CameraManager.swift", "SceneAnalyzer.swift", "PhotoEnhancer.swift", "CameraView.swift", "SceneAnalyzerTests.swift", "PhotoEnhancerTests.swift", "OpticalZoomMappingTests.swift"):
    assert name in pbx, f"Missing {name} reference in project.pbxproj"

print("OK: All ProAutoCam project files, Info.plist, Assets, Scheme, and Tests verified.")
EOF
