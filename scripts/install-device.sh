#!/usr/bin/env bash
# Explicitly opt in to installing both apps on one named physical iPhone.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd -P)"
exec python3 -B "$root/scripts/install_device.py" "$@"
