#!/usr/bin/env bash
# Only explicit, project-dedicated Simulators are eligible. This does not start a session.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${MUSELINK_TEST_SIMULATOR:?Set the UDID of a booted MuseLink Simulator}"
python3 -B Tests/Pilot/simulator.py
dir="build/simulator/Build/Products/Release-iphonesimulator"
python3 -B scripts/check-products.py "$dir"
for product in MuseMouse MusePilot-Runner; do
    xcrun simctl install "$MUSELINK_TEST_SIMULATOR" "$dir/$product.app"
done
xcrun simctl launch "$MUSELINK_TEST_SIMULATOR" dev.muselink.ios
