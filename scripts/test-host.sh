#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors Sources/Journal.swift \
    Sources/App/LaunchPolicy.swift Tests/Host/HostTests.swift -o "$out/host-tests"
"$out/host-tests"
