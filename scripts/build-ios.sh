#!/usr/bin/env bash
# Build Penlift for iPhone and iPad (requires Xcode with the iOS platform, and XcodeGen).
#
#   scripts/build-ios.sh              build for the iOS Simulator
#   scripts/build-ios.sh device       compile for a device, unsigned (no install)
#
# Set PENLIFT_IOS_DESTINATION to build for one simulator, for example
#   PENLIFT_IOS_DESTINATION="platform=iOS Simulator,id=<UDID>"
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

MODE="${1:-simulator}"
case "$MODE" in
  simulator)
    SDK=iphonesimulator
    DESTINATION="${PENLIFT_IOS_DESTINATION:-generic/platform=iOS Simulator}"
    PRODUCTS="Debug-iphonesimulator"
    SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO)
    ;;
  device)
    SDK=iphoneos
    DESTINATION="generic/platform=iOS"
    PRODUCTS="Debug-iphoneos"
    # Proves the device build compiles and links. A build to install needs a signing team.
    SIGNING=(CODE_SIGNING_ALLOWED=NO)
    ;;
  *)
    echo "usage: $0 [simulator|device]" >&2
    exit 2
    ;;
esac

echo "==> Generate Xcode project"
if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen not found. Install with: brew install xcodegen" >&2
  exit 1
fi
xcodegen generate --spec "$ROOT/project.yml"

DERIVED="$ROOT/build/DerivedData-iOS"
LOG="$ROOT/build/xcodebuild-ios-$MODE.log"
mkdir -p "$ROOT/build"

echo "==> Build Penlift for iOS ($MODE: $DESTINATION)"
set +e
xcodebuild \
  -project Penlift.xcodeproj \
  -scheme PenliftMobile \
  -configuration Debug \
  -sdk "$SDK" \
  -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED" \
  "${SIGNING[@]}" \
  build 2>&1 | tee "$LOG"
STATUS=${PIPESTATUS[0]}
set -e

if [[ "$STATUS" -ne 0 ]]; then
  echo ""
  echo "==> Build failed. Last errors:"
  grep -E "error:|fatal error|BUILD FAILED" "$LOG" | tail -60 || true
  echo ""
  echo "Full log: $LOG"
  exit "$STATUS"
fi

echo ""
echo "Built: $DERIVED/Build/Products/$PRODUCTS/Penlift.app"
