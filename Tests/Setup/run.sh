#!/usr/bin/env bash
# Offline only. No simulator, Xcode accounts, Bluetooth or devices are accessed.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
cd "$root"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

bash scripts/muse-pair.sh --check
swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    "$root/Sources/Transport"/Registration.swift \
    "$root/scripts/pairing"/Transfer.swift \
    "$root/Tests/Setup/TransferTests.swift" -o "$work/test-transfer"
"$work/test-transfer" "$work"
bash scripts/install-device.sh --help >/dev/null
python3 -B Tests/Setup/test_install.py
