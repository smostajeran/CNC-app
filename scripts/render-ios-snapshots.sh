#!/usr/bin/env bash
# Draw the workspace screens at iPhone and iPad sizes in the iOS Simulator.
#
# Run scripts/build-ios.sh first. The app is started with --render-snapshots: it draws
# every screen from fixture state, writes PNG files and exits. It opens no connection.
# The files are copied to build/ios-snapshots.
#
# Set PENLIFT_IOS_SIMULATOR to a simulator UDID to choose the device.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUNDLE_ID="ae.one52.penlift"
APP="$ROOT/build/DerivedData-iOS/Build/Products/Debug-iphonesimulator/Penlift.app"
OUT="$ROOT/build/ios-snapshots"

if [[ ! -d "$APP" ]]; then
  echo "No simulator build at $APP. Run scripts/build-ios.sh first." >&2
  exit 1
fi

UDID="${PENLIFT_IOS_SIMULATOR:-$("$ROOT/scripts/pick-ios-simulator.sh")}"
if [[ -z "$UDID" ]]; then
  echo "No iOS simulator is available. Install an iOS runtime in Xcode > Settings > Components." >&2
  exit 1
fi
echo "==> Simulator $UDID"

xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b

echo "==> Install and start Penlift"
xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl uninstall "$UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl install "$UDID" "$APP"

rm -rf "$OUT"
mkdir -p "$OUT"
LOG="$ROOT/build/ios-snapshots.log"
xcrun simctl launch --console-pty "$UDID" "$BUNDLE_ID" --render-snapshots >"$LOG" 2>&1 &
LAUNCH=$!

DATA=""
RESULT=""
for _ in $(seq 1 150); do
  sleep 2
  if [[ -z "$DATA" ]]; then
    DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data 2>/dev/null || true)"
  fi
  if [[ -n "$DATA" && -f "$DATA/Documents/snapshots/RESULT" ]]; then
    RESULT="$(cat "$DATA/Documents/snapshots/RESULT")"
    break
  fi
done
kill "$LAUNCH" 2>/dev/null || true
xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true

echo "==> App output"
cat "$LOG" || true

if [[ -n "$DATA" && -d "$DATA/Documents/snapshots" ]]; then
  cp "$DATA"/Documents/snapshots/*.png "$OUT"/ 2>/dev/null || true
fi
COUNT="$(find "$OUT" -name '*.png' | wc -l | tr -d ' ')"
echo "==> $COUNT snapshots in $OUT"

if [[ "$RESULT" != "ok" ]]; then
  echo "Snapshot run did not finish cleanly (result: ${RESULT:-none})." >&2
  exit 1
fi
