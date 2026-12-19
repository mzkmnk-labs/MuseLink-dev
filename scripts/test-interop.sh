#!/usr/bin/env bash
# No arguments runs the in-process Swift checks. Pass a local SDK checkout
# for the additional Python responder, with cryptography in the active venv.
set -euo pipefail
if [[ $# -gt 1 || ( $# -eq 1 && ! -d "$1/linux/src/musegadget" ) ]]; then
    echo 'Usage: scripts/test-interop.sh [/path/to/muse-gadget-sdk]' >&2
    exit 2
fi
if [[ $# -eq 1 ]]; then
    PYTHONPATH="$(cd "$1/linux/src" && pwd -P)"
    export PYTHONPATH
fi
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
sources=(Sources/Journal.swift Sources/Shared/{ActionReview,ScreenMap,PilotRules,PilotTarget}.swift Sources/Transport/*.swift)
swiftc -swift-version 6 -warnings-as-errors "${sources[@]}" Tests/Transport/Smoke.swift -o "$out/smoke"
"$out/smoke"
swiftc -swift-version 6 -warnings-as-errors "${sources[@]}" Tests/Transport/TransportTests.swift -o "$out/frames"
"$out/frames"

if [[ $# -eq 1 ]]; then
    swiftc -swift-version 6 -warnings-as-errors "${sources[@]}" Tests/Transport/Interop.swift -o "$out/interop"
    PYTHONDONTWRITEBYTECODE=1 python3 -u Tests/Transport/interop.py "$out/interop"
fi
