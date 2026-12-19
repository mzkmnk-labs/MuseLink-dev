"""Sign and install MuseMouse Settings and the MuseMouse Runner. Never launch them."""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
DEVICECTL = ["/usr/bin/devicectl"] if Path("/usr/bin/devicectl").is_file() else ["xcrun", "devicectl"]
TOOL_ERRORS = (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError, plistlib.InvalidFileException)


class SetupError(Exception):
    """Only print fixed messages. Raw tool output can include device and signing details."""


def run(command, timeout=20):
    return subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          timeout=timeout, check=True).stdout


def device_result(args, timeout=15):
    raw = run(DEVICECTL + args + ["--timeout", str(timeout), "--json-output", "-"], timeout + 5)
    return json.loads(raw)["result"]


def phone(device_id):
    matches = []
    for device in device_result(["list", "devices"])["devices"]:
        hardware = device.get("hardwareProperties", {})
        if device_id in (device.get("identifier"), hardware.get("udid")):
            matches.append(device)
    if len(matches) != 1:
        raise SetupError("I01 Select exactly one iPhone by its full identifier in Xcode.")
    device = matches[0]
    hardware = device.get("hardwareProperties", {})
    if (hardware.get("reality") != "physical" or hardware.get("deviceType", "").lower() != "iphone"
            or device.get("connectionProperties", {}).get("pairingState") != "paired"
            or not device.get("identifier") or not hardware.get("udid")):
        raise SetupError("I01 Unlock and pair the selected iPhone with this Mac in Xcode.")
    props = device.get("deviceProperties", {})
    if int(props.get("osVersionNumber", "0").split(".")[0]) < 27:
        raise SetupError("I02 Confirm that Xcode detects iOS 27 or newer on this iPhone.")
    if props.get("developerModeStatus") != "enabled":
        raise SetupError("I08 Enable Developer Mode on your iPhone and wait for Xcode to reconnect.")
    return device["identifier"], hardware["udid"]


def build(output, team, bundle, activity=True):
    spec = "project.yml" if activity else "project-core.yml"
    try:
        run(["xcodegen", "generate", "--spec", spec], 60)
    except TOOL_ERRORS as e:
        raise SetupError(f"I07 Check XcodeGen and {spec}.") from e
    options = ["xcodebuild", "-project", "MuseMouse.xcodeproj", "-configuration", "Release",
               "-destination", "generic/platform=iOS", "-derivedDataPath", str(output),
               "CODE_SIGN_STYLE=Automatic", "CODE_SIGN_IDENTITY=Apple Development",
               f"DEVELOPMENT_TEAM={team}", f"MUSELINK_BUNDLE_ID={bundle}"]
    for scheme, action in [("MuseMouse", "build"), ("MusePilot", "build-for-testing")]:
        print(f"I03 Building {scheme} with local development signing.", flush=True)
        try:
            run(options + ["-scheme", scheme, action], 600)
        except subprocess.CalledProcessError as e:
            details = ((e.stdout or b"") + (e.stderr or b"")).lower()
            if any(term in details for term in
                   [b"provisioning profile", b"requires a development team", b"no profiles for",
                    b"signing certificate", b"code signing is required"]):
                targets = "MuseMouse and MuseProgress" if activity and scheme == "MuseMouse" else scheme
                raise SetupError(f"I04 Check the development profiles and team for {targets} in Xcode.") from e
            raise SetupError(f"I05 {scheme} build failed. Inspect the build locally in Xcode.") from e
    products = output / "Build/Products/Release-iphoneos"
    return products / "MuseMouse.app", products / "MusePilot-Runner.app"


def verify(app, team, udid, bundle):
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)])
    info = plistlib.loads((app / "Info.plist").read_bytes())
    profile = plistlib.loads(run(["/usr/bin/security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")]))
    signed = plistlib.loads(run(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", str(app)]))
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    app_id = signed["application-identifier"]
    allowed_id = profile["Entitlements"]["application-identifier"]
    exact = allowed_id == app_id
    wildcard = allowed_id.endswith(".*") and app_id.startswith(allowed_id[:-1])
    if (info["CFBundleIdentifier"] != bundle or team not in profile["TeamIdentifier"]
            or "iOS" not in profile["Platform"] or profile["ExpirationDate"] <= now
            or udid not in profile["ProvisionedDevices"]
            or not profile["Entitlements"].get("get-task-allow") or not signed.get("get-task-allow")
            or signed.get("com.apple.developer.team-identifier") != team
            or not (exact or wildcard)
            or app_id not in {f"{prefix}.{bundle}" for prefix in profile["ApplicationIdentifierPrefix"]}):
        raise SetupError("I06 Check the bundle IDs, device, team and development profiles in Xcode.")
    return info


def verify_pair(app, runner, team, udid, bundle, activity=True):
    try:
        host = verify(app, team, udid, bundle)
        verify(runner, team, udid, bundle + ".pilot.xctrunner")
        widget = app / "PlugIns/MuseProgress.appex"
        if list(app.rglob("*.appex")) != ([widget] if activity else []):
            raise SetupError("I06 Embedded extensions do not match the selected build.")
        if activity:
            extension = verify(widget, team, udid, bundle + ".progress")
            if (host.get("NSSupportsLiveActivities") is not True or not (widget / "MuseProgress").is_file()
                    or extension["NSExtension"]["NSExtensionPointIdentifier"] != "com.apple.widgetkit-extension"):
                raise SetupError("I06 Check the embedded MuseProgress extension in Xcode.")
        plugin = runner / "PlugIns/MusePilot.xctest"
        info = plistlib.loads((plugin / "Info.plist").read_bytes())
        if (info["MuseLinkHostIdentifier"] != bundle or info["CFBundleIdentifier"] != bundle + ".pilot"
                or not (plugin / "MusePilot").is_file()):
            raise SetupError("I06 This Runner does not match MuseMouse Settings.")
    except TOOL_ERRORS as e:
        raise SetupError("I06 Could not verify all signed products. Check signing in Xcode.") from e


def location(identifier, bundle):
    """Only compare bundle paths in memory. A missing location means the baseline is uncertain."""
    result = device_result(["device", "info", "apps", "--device", identifier, "--bundle-id", bundle])
    for app in result["apps"]:
        if app.get("bundleIdentifier") == bundle:
            url = app.get("url")
            return url if isinstance(url, str) and url.startswith("file:///") else ""
    return None


def install(identifier, app, bundle):
    try:
        before = location(identifier, bundle)
    except TOOL_ERRORS:
        before = ""
    try:
        receipt = device_result(["device", "install", "app", "--device", identifier, str(app)], 90)
        if any(row.get("bundleID") == bundle for row in receipt.get("installedApplications", [])):
            return
    except TOOL_ERRORS:
        pass
    # A transfer can finish after devicectl times out. Check for a changed
    # location once. Never retry automatically or trust the wrapper version.
    try:
        after = location(identifier, bundle)
    except TOOL_ERRORS:
        after = None
    if not after or before == "" or before == after:
        raise SetupError(f"I12 Cannot confirm {app.name}. Inspect the unlocked iPhone before retrying.")


def main(argv=None):
    parser = argparse.ArgumentParser(prog="bash scripts/install-device.sh", description=__doc__, allow_abbrev=False)
    parser.add_argument("--install", required=True, action="store_true", help="install or update both apps")
    parser.add_argument("--device", required=True, help="full iPhone UDID or CoreDevice identifier")
    parser.add_argument("--team", required=True, help="Apple development team ID")
    parser.add_argument("--bundle-id", required=True, help="unique base bundle identifier you control")
    parser.add_argument("--without-activity", action="store_false", dest="activity",
                        help="omit the MuseProgress Live Activity extension and its development profile")
    args = parser.parse_args(argv)
    if (not re.fullmatch(r"[A-Za-z0-9-]{8,128}", args.device) or not re.fullmatch(r"[A-Z0-9]{10}", args.team)
            or not re.fullmatch(r"[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+", args.bundle_id)):
        parser.error("Check the device identifier, 10-character team ID and reverse-DNS bundle ID.")
    identifier, udid = phone(args.device)
    with tempfile.TemporaryDirectory(prefix="muselink-install-") as temp:
        output = Path(temp).resolve()
        if ROOT == output or ROOT in output.parents:
            raise SetupError("I09 Set TMPDIR to a private directory outside the checkout.")
        app, runner = build(output, args.team, args.bundle_id, args.activity)
        verify_pair(app, runner, args.team, udid, args.bundle_id, args.activity)
        for product, bundle, name in [(app, args.bundle_id, "MuseMouse Settings"),
                                      (runner, args.bundle_id + ".pilot.xctrunner", "MuseMouse (Runner)")]:
            if phone(args.device) != (identifier, udid):
                raise SetupError("I11 Selected iPhone changed. Stopping installation.")
            install(identifier, product, bundle)
            print(f"I14 Installed {name} from {product.name}.", flush=True)
    print("Neither app has been launched. Open MuseMouse Settings for pairing or preferences.")
    print("Open MuseMouse to start a session. The Runner label may include a suffix.")


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main()
    except SetupError as error:
        sys.exit(str(error))
    except TOOL_ERRORS:
        sys.exit("I15 Check Xcode tools, device connection and local development signing.")
