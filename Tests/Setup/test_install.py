"""Synthetic installer transcripts only. Never invoke devicectl, Xcode or signing tools."""
from contextlib import ExitStack, redirect_stderr, redirect_stdout
from datetime import datetime, timedelta
import io
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import install_device as setup  # noqa: E402

PHONE = "fake-iphone-id"
UDID = "fake-iphone-udid"
TEAM = "TEST" + "0" * 6
BUNDLE = "test.example.muselink"
WIDGET = "MuseProgress.appex"
ARGS = ["--install", "--device", UDID, "--team", TEAM, "--bundle-id", BUNDLE]


def phone():
    return {"identifier": PHONE, "hardwareProperties": {"deviceType": "iPhone", "reality": "physical", "udid": UDID},
            "deviceProperties": {"developerModeStatus": "enabled", "osVersionNumber": "27.0"},
            "connectionProperties": {"pairingState": "paired"}}


def product(path, bundle, host=None, **info):
    path.mkdir(parents=True)
    (path / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle, **info}))
    if host:
        plugin = path / "PlugIns/MusePilot.xctest"
        plugin.mkdir(parents=True)
        (plugin / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": BUNDLE + ".pilot", "MuseLinkHostIdentifier": host}))
        (plugin / "MusePilot").touch()


class Installer(unittest.TestCase):
    def setUp(self):
        self.commands = []
        self.devices = [phone()]
        self.host = BUNDLE
        self.profile_device = UDID
        self.profile_id = TEAM + ".*"
        self.widget_bundle = BUNDLE + ".progress"
        self.widget_profile_id = None
        self.widget_signature_valid = True
        self.installs = []
        self.installed = {}
        self.output = io.StringIO()
        stack = ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(patch.object(setup, "run", self.fake_tool))
        stack.enter_context(redirect_stdout(self.output))
        stack.enter_context(redirect_stderr(self.output))

    def fake_tool(self, command, timeout=20):
        self.commands.append(command)
        if command[0] == "xcodegen":
            return b""
        if command[0] == "xcodebuild":
            built = Path(command[command.index("-derivedDataPath") + 1]) / "Build/Products/Release-iphoneos"
            if command[-1] == "build":
                app = built / "MuseMouse.app"
                product(app, BUNDLE, NSSupportsLiveActivities=True)
                if self.widget_bundle:
                    widget = app / "PlugIns" / WIDGET
                    product(widget, self.widget_bundle,
                            NSExtension={"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"})
                    (widget / "MuseProgress").touch()
            else:
                product(built / "MusePilot-Runner.app", BUNDLE + ".pilot.xctrunner", self.host)
            return b""
        if command[0] == "/usr/bin/security":
            is_widget = Path(command[-1]).parent.name == WIDGET
            profile_id = (self.widget_profile_id or TEAM + "." + self.widget_bundle) if is_widget else self.profile_id
            return plistlib.dumps({"TeamIdentifier": [TEAM], "ApplicationIdentifierPrefix": [TEAM],
                                   "Platform": ["iOS"], "ProvisionedDevices": [self.profile_device],
                                   "ExpirationDate": datetime.now() + timedelta(days=2),
                                   "Entitlements": {"application-identifier": profile_id, "get-task-allow": True}})
        if command[0] == "/usr/bin/codesign":
            if "--verify" in command:
                if Path(command[-1]).name == WIDGET and not self.widget_signature_valid:
                    raise subprocess.CalledProcessError(1, command, stderr=b"private tool output")
                return b""
            bundle = plistlib.loads((Path(command[-1]) / "Info.plist").read_bytes())["CFBundleIdentifier"]
            return plistlib.dumps({"application-identifier": TEAM + "." + bundle, "get-task-allow": True,
                                   "com.apple.developer.team-identifier": TEAM})
        self.assertEqual(command[:len(setup.DEVICECTL)], setup.DEVICECTL)
        args = command[len(setup.DEVICECTL):command.index("--timeout")]
        if args == ["list", "devices"]:
            result = {"devices": self.devices}
        elif args[:3] == ["device", "info", "apps"]:
            bundle = args[args.index("--bundle-id") + 1]
            result = {"apps": [{"bundleIdentifier": bundle, "url": self.installed[bundle]}]
                      if bundle in self.installed else []}
        else:
            self.assertEqual(args[:5], ["device", "install", "app", "--device", PHONE])
            self.installs.append(Path(args[5]).name)
            bundle = plistlib.loads((Path(args[5]) / "Info.plist").read_bytes())["CFBundleIdentifier"]
            updating = bundle in self.installed
            self.installed[bundle] = "file:///updated/" + self.installs[-1]
            # An update with no receipt must be confirmed by a changed location.
            result = {} if updating else {"installedApplications": [{"bundleID": bundle}]}
        return json.dumps({"result": result}).encode()

    def test_valid_pair_and_no_launch(self):
        setup.main(ARGS)
        self.assertEqual(self.installs, ["MuseMouse.app", "MusePilot-Runner.app"])
        self.assertIn(["xcodegen", "generate", "--spec", "project.yml"], self.commands)
        self.assertEqual([Path(cmd[-1]).name for cmd in self.commands if "--verify" in cmd],
                         ["MuseMouse.app", "MusePilot-Runner.app", WIDGET])
        builds = [cmd for cmd in self.commands if cmd[0] == "xcodebuild"]
        self.assertEqual([cmd[-2:] for cmd in builds], [["MuseMouse", "build"], ["MusePilot", "build-for-testing"]])
        for cmd in builds:
            self.assertIn(f"DEVELOPMENT_TEAM={TEAM}", cmd)
            self.assertIn(f"MUSELINK_BUNDLE_ID={BUNDLE}", cmd)
            self.assertNotIn("-allowProvisioningUpdates", cmd)
        for value in (PHONE, UDID, TEAM):
            self.assertNotIn(value, self.output.getvalue())

    def test_update_keeps_both_ids_and_explains_the_new_names(self):
        self.installed = {BUNDLE: "file:///old/MuseMouse.app",
                          BUNDLE + ".pilot.xctrunner": "file:///old/MusePilot-Runner.app"}
        setup.main(ARGS)
        self.assertEqual(self.installed, {BUNDLE: "file:///updated/MuseMouse.app",
                                         BUNDLE + ".pilot.xctrunner": "file:///updated/MusePilot-Runner.app"})
        self.assertEqual(self.installs, ["MuseMouse.app", "MusePilot-Runner.app"])
        output = self.output.getvalue()
        self.assertIn("I14 Installed MuseMouse Settings from MuseMouse.app", output)
        self.assertIn("I14 Installed MuseMouse (Runner) from MusePilot-Runner.app", output)
        self.assertIn("Open MuseMouse Settings for pairing", output)
        self.assertIn("Open MuseMouse to start", output)

    def test_without_activity_installs_same_two_apps_with_only_two_profiles(self):
        self.widget_bundle = None
        setup.main(ARGS + ["--without-activity"])
        self.assertIn(["xcodegen", "generate", "--spec", "project-core.yml"], self.commands)
        self.assertEqual(self.installs, ["MuseMouse.app", "MusePilot-Runner.app"])
        self.assertEqual([Path(cmd[-1]).parent.name for cmd in self.commands if cmd[0] == "/usr/bin/security"],
                         self.installs)

    def test_missing_or_unexpected_extension_stops_both_installs(self):
        with self.assertRaisesRegex(setup.SetupError, "I06"):
            setup.main(ARGS + ["--without-activity"])
        self.widget_bundle = None
        with self.assertRaisesRegex(setup.SetupError, "I06"):
            setup.main(ARGS)
        self.assertFalse(self.installs)

    def test_invalid_widget_stops_both_installs_without_silent_fallback(self):
        for field, value in [("widget_bundle", BUNDLE + ".other"),
                             ("widget_profile_id", TEAM + "." + BUNDLE),
                             ("widget_signature_valid", False)]:
            with self.subTest(field=field), patch.object(self, field, value):
                with self.assertRaisesRegex(setup.SetupError, "I06") as error:
                    setup.main(ARGS)
                self.assertNotIn("private tool output", str(error.exception))
                self.assertFalse(self.installs)
        self.assertNotIn(["xcodegen", "generate", "--spec", "project-core.yml"], self.commands)

    def test_missing_widget_profile_stops_build_and_redacts_details(self):
        failure = subprocess.CalledProcessError(1, ["xcodebuild"], stderr=b"No profiles for private.identifier")
        with patch.object(setup, "run", side_effect=[b"", failure]) as tool:
            with self.assertRaisesRegex(setup.SetupError, "I04.*MuseProgress") as error:
                setup.build(Path("synthetic-output"), TEAM, BUNDLE)
            self.assertEqual(tool.call_count, 2)
            self.assertNotIn("private.identifier", str(error.exception))

    def test_input_required_and_valid_before_device_access(self):
        for args in [ARGS[1:], ARGS[2:], ARGS[:-2], ARGS[:-1] + ["invalid"],
                     ARGS[:2] + ["--all"] + ARGS[3:], ARGS + ["--without"]]:
            with self.assertRaises(SystemExit):
                setup.main(args)
        self.assertEqual(self.commands, [])

    def test_only_selected_paired_physical_phone(self):
        self.assertEqual(setup.phone(PHONE), (PHONE, UDID))
        for group, key, value in [("connectionProperties", "pairingState", "unpaired"),
                                  ("deviceProperties", "osVersionNumber", "26.0"),
                                  ("deviceProperties", "developerModeStatus", "disabled"),
                                  ("hardwareProperties", "reality", "simulated")]:
            self.devices = [phone()]
            self.devices[0][group][key] = value
            with self.assertRaises(setup.SetupError):
                setup.phone(UDID)
        self.devices = [phone(), phone()]
        for identifier in [UDID, "unknown"]:
            with self.assertRaises(setup.SetupError):
                setup.phone(identifier)

    def test_recheck_before_install(self):
        with patch.object(setup, "phone", side_effect=[(PHONE, UDID), ("new-id", UDID)]):
            with self.assertRaisesRegex(setup.SetupError, "I11"):
                setup.main(ARGS)
        self.assertFalse(self.installs)

    def test_bad_host_or_signing_stops_both_installs(self):
        for self.host, self.profile_device in [("wrong.host", UDID), (BUNDLE, "wrong-device")]:
            with self.assertRaisesRegex(setup.SetupError, "I06"):
                setup.main(ARGS)
            self.assertFalse(self.installs)

    def test_app_profile_cannot_be_reused_for_runner(self):
        self.profile_id = TEAM + "." + BUNDLE
        with self.assertRaisesRegex(setup.SetupError, "I06"):
            setup.main(ARGS)
        self.assertFalse(self.installs)

    def test_timeout_alone_cannot_confirm_install(self):
        with patch.object(setup, "location", return_value="file:///unchanged.app"), \
                patch.object(setup, "device_result", side_effect=subprocess.TimeoutExpired("fake", 1)) as install:
            with self.assertRaisesRegex(setup.SetupError, "I12"):
                setup.install(PHONE, Path("MuseMouse.app"), BUNDLE)
            install.assert_called_once()


if __name__ == "__main__":
    unittest.main()
