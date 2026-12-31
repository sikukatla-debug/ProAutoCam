#!/usr/bin/env bash
set -euo pipefail

# ProAutoCam — Automated Unit Test Runner (iOS 17+ Simulator)
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_FILE="$PROJECT_ROOT/ProAutoCam.xcodeproj"
SCHEME="ProAutoCam"
DESTINATION="${IOS_SIM_DESTINATION:-platform=iOS Simulator,name=iPhone 15 Pro,OS=latest}"

if [[ "$(uname)" != "Darwin" ]]; then
  echo "Error: xcodebuild unit tests require macOS with Xcode 15+."
  exit 1
fi

echo "==> Running ProAutoCamTests on [$DESTINATION]..."
xcodebuild test \
  -project "$PROJECT_FILE" \
  -scheme "$SCHEME" \
  -destination "$DESTINATION" \
  -enableCodeCoverage YES \
  CODE_SIGNING_ALLOWED=NO

echo "==> All ProAutoCam unit tests passed!"
