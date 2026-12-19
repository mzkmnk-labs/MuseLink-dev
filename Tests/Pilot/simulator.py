"""Limit optional UI checks to an explicitly selected MuseLink Simulator."""
import json
import os
import subprocess


def require_simulator():
    identifier = os.getenv("MUSELINK_TEST_SIMULATOR")
    if not identifier:
        raise SystemExit("Set MUSELINK_TEST_SIMULATOR to a booted MuseLink Simulator UDID.")
    devices = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "-j", "devices", "booted"], timeout=20
    ))
    if not any(item["udid"] == identifier and item["name"].startswith("MuseLink")
               and item["state"] == "Booted"
               for runtime in devices["devices"].values() for item in runtime):
        raise SystemExit("Use a booted Simulator dedicated to MuseLink.")
    return identifier


if __name__ == "__main__":
    require_simulator()
