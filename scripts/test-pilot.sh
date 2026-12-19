#!/usr/bin/env bash
# Exercise the command rules, session progress and loopback. The optional
# Simulator pass adds synthetic image, keyboard masking and OCR checks.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
sources=(
    Sources/Shared/PilotRequestLifecycle.swift Tests/Pilot/RequestLifecycleTests.swift
    Sources/Shared/{ActionReview,ScreenMap,PilotTarget,PilotRules,TapTicket,PilotWire}.swift
    Sources/Journal.swift Sources/Pilot/PilotStop.swift Sources/Shared/SessionStatus.swift Sources/Progress/PilotLiveProgress.swift
    Sources/Pilot/PilotProgress.swift Sources/Transport/{GadgetControl,PilotControl}.swift
    Tests/Pilot/{Assertions,ScreenTests,PilotTests}.swift
)
if [[ $# == 0 ]]; then
    xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors "${sources[@]}" -o "$out/pilot-tests"
    "$out/pilot-tests"
elif [[ $# == 1 && $1 == --simulator ]]; then
    python3 -B Tests/Pilot/simulator.py
    xcrun --sdk iphonesimulator swiftc -swift-version 6 -warnings-as-errors \
        -target "$(uname -m)-apple-ios27.0-simulator" "${sources[@]}" \
        Sources/Shared/{PilotOCR,PilotFrame}.swift Tests/Pilot/DenseImage.swift -o "$out/pilot-tests"
    xcrun simctl spawn "$MUSELINK_TEST_SIMULATOR" "$out/pilot-tests"
else
    echo 'Usage: scripts/test-pilot.sh [--simulator]' >&2
    exit 2
fi
