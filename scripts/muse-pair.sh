#!/usr/bin/env bash
# Build the personal registration utility in a private temporary directory.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
case "${1:-}" in
    --help|-h) echo 'Usage: scripts/muse-pair.sh [--check | --token-file PATH]'; exit 0 ;;
    --check) [[ $# == 1 ]] || exit 2 ;;
    --token-file)
        [[ $# == 2 && $2 == /* ]] || { echo 'Pass an absolute file path outside the repository.' >&2; exit 2; } ;;
    '') [[ $# == 0 ]] || exit 2 ;;
    *) echo 'Use the hidden prompt or --token-file PATH.' >&2; exit 2 ;;
esac
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
plist="$work/Registration.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleIdentifier -string dev.muselink.registration "$plist"
plutil -insert NSBluetoothAlwaysUsageDescription -string 'Connect Muse to this Mac for one-time iPhone registration.' "$plist"
xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors -parse-as-library \
    Sources/Transport/{Registration,VMDirectory,MuseHTTP}.swift "$PWD"/scripts/pairing/*.swift \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$plist" \
    -o "$work/registration"
if [[ "${1:-}" == --check ]]; then
    echo 'Registration utility compiled. No Bluetooth or account access.'
    exit 0
fi
"$work/registration" "$@"
