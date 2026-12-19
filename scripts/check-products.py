"""Check generated product identities and resources without launching either app."""
import argparse
import plistlib
from pathlib import Path


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def info(folder):
    return plistlib.loads((folder / "Info.plist").read_bytes())


def check(root, activity=True):
    host = root / "MuseMouse.app"
    runner = root / "MusePilot-Runner.app"
    plugin = runner / "PlugIns" / "MusePilot.xctest"
    host_info = info(host)
    require(host_info["CFBundleDisplayName"] == host_info["CFBundleName"] == "MuseMouse",
            "Unexpected app name")
    base = host_info["CFBundleIdentifier"]
    require(base == "dev.muselink.ios", "Unexpected unsigned app ID")
    require(info(runner)["CFBundleIdentifier"] == base + ".pilot.xctrunner", "Runner ID mismatch")
    require(info(plugin)["CFBundleIdentifier"] == base + ".pilot", "Test plug-in ID mismatch")
    require(info(plugin)["MuseLinkHostIdentifier"] == base, "Runner cannot resolve app")
    require((plugin / "MusePilot").is_file(), "Missing UI test executable")
    require(host_info["BGTaskSchedulerPermittedIdentifiers"] == [base + ".pilot.*"], "Background task ID mismatch")
    widget = host / "PlugIns/MuseProgress.appex"
    require(list(host.rglob("*.appex")) == ([widget] if activity else []), "Unexpected set of app extensions")
    if activity:
        require(host_info.get("NSSupportsLiveActivities") is True, "Live Activities disabled in host")
        extension = info(widget)
        require(extension["CFBundleIdentifier"] == base + ".progress", "Live Activity ID mismatch")
        require(extension["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension",
                "Wrong Live Activity extension point")
        require((widget / "MuseProgress").is_file(), "Missing Live Activity executable")
        for key in ("CFBundleShortVersionString", "CFBundleVersion"):
            require(extension[key] == host_info[key], f"Live Activity {key} mismatch")
    for folder in (host, plugin):
        for name in ("LICENSE", "NOTICE", "THIRD_PARTY_NOTICES.md", "PrivacyInfo.xcprivacy"):
            require((folder / name).is_file(), f"Missing {name} in {folder.name}")
    localized = [host, widget] if activity else [host]
    for folder in localized:
        for lang in ("en", "ja"):
            for name in ("Localizable.strings", "InfoPlist.strings"):
                require((folder / f"{lang}.lproj" / name).is_file(), f"Missing {lang} {name} in {folder.name}")
    require(not list(root.rglob("*.mobileprovision")), "Unexpected provisioning profile")
    for path in (host, runner):
        require(not list(path.rglob("*pairing*.json")), "Unexpected pairing file in product")
    mode = "with MuseProgress" if activity else "without MuseProgress"
    print(f"Verified both apps {mode}, Runner handoff, task ID, notices and localizations.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("root", type=Path)
    parser.add_argument("--without-activity", action="store_false", dest="activity")
    args = parser.parse_args()
    check(args.root, args.activity)
