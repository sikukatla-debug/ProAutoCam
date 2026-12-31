#!/usr/bin/env bash
set -euo pipefail

# ProAutoCam — Automated macOS Build & iPhone 14 Pro USB Deployment Script
# Usage:
#   ./scripts/setup_and_deploy.sh [--team-id TEAM_ID] [--bundle-id com.yourname.ProAutoCam] [--device-id UDID]

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_FILE="$PROJECT_ROOT/ProAutoCam.xcodeproj"
SCHEME="ProAutoCam"
BUNDLE_ID="${BUNDLE_ID:-com.sikukatla.ProAutoCam}"
TEAM_ID="${TEAM_ID:-}"
DEVICE_ID="${DEVICE_ID:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --team-id)   TEAM_ID="$2"; shift 2 ;;
    --bundle-id) BUNDLE_ID="$2"; shift 2 ;;
    --device-id) DEVICE_ID="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 [--team-id TEAM_ID] [--bundle-id com.yourname.ProAutoCam] [--device-id UDID]"
      exit 0
      ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

echo "==> Checking macOS & Xcode environment..."
if [[ "$(uname)" != "Darwin" ]]; then
  echo "Error: iOS builds and deployment require macOS with Xcode 15+."
  exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "Error: Xcode Command Line Tools not found. Install Xcode from the Mac App Store."
  exit 1
fi

xcodebuild -version

if [[ -z "$DEVICE_ID" ]]; then
  echo "==> Detecting connected iOS devices..."
  xcrun devicectl list devices 2>/dev/null || xcrun xctrace list devices
  echo ""
  echo "Tip: Pass --device-id <UDID> and --team-id <APPLE_TEAM_ID> to deploy headless,"
  echo "     or press Enter to open ProAutoCam.xcodeproj in Xcode for 1-click Cmd+R deployment."
  read -r -p "Open in Xcode now? [Y/n] " REPLY
  if [[ "${REPLY:-Y}" =~ ^[Yy]$ ]]; then
    open "$PROJECT_FILE"
    exit 0
  fi
  echo "Cancelled. Re-run with --device-id and --team-id for CLI deployment."
  exit 0
fi

BUILD_ARGS=(
  -project "$PROJECT_FILE"
  -scheme "$SCHEME"
  -configuration Debug
  -destination "id=$DEVICE_ID"
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID"
  -allowProvisioningUpdates
)

if [[ -n "$TEAM_ID" ]]; then
  BUILD_ARGS+=(DEVELOPMENT_TEAM="$TEAM_ID")
fi

echo "==> Building ProAutoCam for device $DEVICE_ID..."
xcodebuild "${BUILD_ARGS[@]}" build

APP_PATH="$(xcodebuild "${BUILD_ARGS[@]}" -showBuildSettings | awk -F ' = ' '/TARGET_BUILD_DIR/ {dir=$2} /FULL_PRODUCT_NAME/ {name=$2} END {print dir "/" name}')"

echo "==> Installing $APP_PATH onto iPhone ($DEVICE_ID)..."
xcrun devicectl device install app --device "$DEVICE_ID" "$APP_PATH"

echo "==> Launching ProAutoCam..."
xcrun devicectl device process launch --device "$DEVICE_ID" "$BUNDLE_ID" || true

echo ""
echo "Done! If this is your first install with a free Apple ID:"
echo "  iPhone Settings -> General -> VPN & Device Management -> Trust your Apple ID."
