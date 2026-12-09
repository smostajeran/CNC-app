#!/usr/bin/env bash
# Print the UDID of an available iOS simulator: a large iPad if there is one, since
# every snapshot size fits on its screen, otherwise any iPad, otherwise an iPhone.
# Prints nothing when no simulator is available.
set -euo pipefail

xcrun simctl list devices available -j | python3 -c '
import json, sys

devices = json.load(sys.stdin).get("devices", {})

def version(runtime):
    # com.apple.CoreSimulator.SimRuntime.iOS-18-5
    parts = runtime.rsplit(".", 1)[-1].split("-")[1:]
    return tuple(int(part) for part in parts if part.isdigit())

best = None
for runtime, entries in devices.items():
    if ".iOS-" not in runtime:
        continue
    for device in entries:
        if not device.get("isAvailable", True):
            continue
        name = device.get("name", "")
        if "iPad Pro" in name and ("13" in name or "12.9" in name):
            kind = 3
        elif "iPad" in name:
            kind = 2
        else:
            kind = 1
        rank = (kind, version(runtime))
        if best is None or rank > best[0]:
            best = (rank, device["udid"])

if best:
    print(best[1])
'
