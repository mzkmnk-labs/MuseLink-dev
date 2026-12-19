#!/usr/bin/env bash
# Loopback HTTP and WebSocket servers with an SDK responder. Requires cryptography and websockets.
set -euo pipefail
if [[ $# != 1 || ! -d "$1/linux/src/musegadget" ]]; then
    echo 'Usage: scripts/test-gateway.sh /path/to/muse-gadget-sdk' >&2
    exit 2
fi
export PYTHONDONTWRITEBYTECODE=1
PYTHONPATH="$(cd "$1/linux/src" && pwd -P)"
export PYTHONPATH
cd "$(dirname "$0")/.."
umask 077
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
# Each executable supplies its own loopback origins and in-memory credential store.
sources=(
    Sources/Journal.swift Sources/Shared/{ActionReview,ScreenMap,PilotRules,PilotTarget}.swift
    Sources/Transport/{GadgetControl,DeviceSession,MuseChannel,MuseHTTP,MuseNoise,MuseFraming,MuseRecovery,LinkFailure,PilotControl,Registration,VMDirectory}.swift
)
swiftc -swift-version 6 -warnings-as-errors "${sources[@]}" Tests/Transport/GatewayFixture.swift -o "$out/gateway-fixture"
swiftc -swift-version 6 -warnings-as-errors "${sources[@]}" Tests/Transport/SessionFlow.swift -o "$out/session-flow"
python3 -u Tests/Transport/gateway.py "$out/gateway-fixture"
python3 -u Tests/Transport/session_flow.py "$out/session-flow"
