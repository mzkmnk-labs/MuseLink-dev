#!/usr/bin/env bash
# Optional offline checks against a separate Muse Gadget SDK checkout.
# Use a Python environment with cryptography and websockets installed.
set -euo pipefail
if [[ $# != 1 || ! -d "$1/linux/src/musegadget" ]]; then
    echo 'Usage: scripts/test-sdk.sh /path/to/muse-gadget-sdk' >&2
    exit 2
fi
sdk="$(cd -- "$1" && pwd -P)"
pairing="$sdk/linux/tests/vectors/link_pairing_v5.json"
selection="$sdk/protocols/test-vectors/vm-select-v1.json"
for vector in "$pairing" "$selection"; do
    if [[ ! -f "$vector" || ! -r "$vector" ]]; then
        echo "Missing or unreadable SDK vector: ${vector##*/}" >&2
        exit 2
    fi
done

cd "$(dirname "$0")/.."
umask 077
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

swiftc -swift-version 6 -warnings-as-errors \
    Sources/Transport/{Registration,VMDirectory}.swift Tests/Transport/VMTests.swift -o "$out/vm-tests"
"$out/vm-tests" "$selection"
swiftc -swift-version 6 -warnings-as-errors \
    Sources/Transport/{Registration,VMDirectory,MuseHTTP}.swift \
    scripts/pairing/{PairingWire,PairingExchange}.swift Tests/Setup/PairingTests.swift -o "$out/pairing-tests"
"$out/pairing-tests" "$pairing"

bash scripts/test-interop.sh "$sdk"
bash scripts/test-gateway.sh "$sdk"
