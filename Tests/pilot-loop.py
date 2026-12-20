"""A real UI loop against an offline SDK peer, with no account or network."""
import base64
import json
import os
import select
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import time

from Pilot.simulator import require_simulator

if "--finish-lifecycle" not in sys.argv:
    from Transport.interop import run

DEVICE = require_simulator()
HOST = "dev.muselink.lab"
DRIVER = HOST + ".driver.xctrunner"
RESTRICTED = ("--secure", "--alert", "--keyboard", "--wrong-source")
TABS = ("--tabs", "--cold-tabs", "--delayed-path", "--from-muse", "--budget")
BROWSE = ("--scroll", "--pages")
STOPPED = ("--stop", "--leave", "--no-tab", *RESTRICTED)
TRANSFER = {"--roam-scroll": ("--scroll", "RIVER", "SUMMIT", "up"),
            "--roam-pages": ("--pages", "FOREST", "OCEAN", "left")}
DELAYED = ("--late-field", "--anonymous-field", "--renamed-field", "--custom-panel")
FIELDS = ("--refresh-field", "--pending-field", "--dense-field", "--opening-field", "--stale-field", "--tap-panel", *DELAYED)
UNVERIFIED = ("--button-field", "--replaced-field", "--reused-field", "--no-keyboard")
FINISH = {"--finish-stalled": ["U49", "M44", "U33"], "--finish-dropped": ["U49", "M44", "M33"],
          "--finish-declined": ["U55", "M44", "M33"], "--finish-next": ["U49", "U13"]}
ROAMING = (*TRANSFER, "--page-cycle", "--recover-tabs", "--path-tabs", "--idle-image", "--roam", "--move",
           *FIELDS, *UNVERIFIED, "--duplicate-field", "--many",
           "--no-field", "--link-exit", "--chat-exit", "--live-stop", "--home", "--roam-secure", "--unstable-screen", "--missing")
CONTROLS = ("--elements", "--path", "--partial", "--danger")
WARMABLE = {"--page-cycle", "--roam", "--move", *FIELDS, *UNVERIFIED, "--duplicate-field", "--many", "--roam-secure",
            "--unstable-screen", "--path-tabs", *TRANSFER, *CONTROLS}
DECISIONS = ("--decline", "--confirm", "--unchanged", "--row")
MODES = {"--normal", "--stale", "--handoff", *TABS, *BROWSE, *STOPPED, *DECISIONS, *ROAMING, *CONTROLS}


def sim(action, *args, env=None, optional=False):
    return subprocess.run(["xcrun", "simctl", action, DEVICE, *args], env=env, check=not optional,
                          timeout=45, capture_output=True, text=True).stdout.strip()


class Mailbox:
    """Only encrypted test frames and fixed fixture markers."""

    def __init__(self, path):
        self.path = path
        self.sent = self.received = 0
        self.stdin = self.stdout = self

    def write(self, data):
        part = self.path / "sending"
        part.write_bytes(data.strip())
        part.rename(self.path / f"in-{self.sent}")
        self.sent += 1

    def flush(self):
        pass

    def readline(self):
        item = self.path / f"out-{self.received}"
        deadline = time.monotonic() + 36
        while time.monotonic() < deadline:
            if item.is_file():
                frame = item.read_bytes()
                item.unlink()
                self.received += 1
                return frame
            time.sleep(.025)
        raise TimeoutError(f"waiting for test frame {self.received}")


def pixels(reply, reader, frames):
    assert reply["ok"], "UI session rejected the step"
    payload = reply["payload"]
    assert payload["format"] == "jpeg-base64" and payload["frame"] not in frames
    window, remaining = payload["input_window_seconds"], payload["remaining_seconds"]
    assert type(window) is int and 0 <= window <= min(37, max(0, remaining - 3))
    frames.add(payload["frame"])
    jpeg = base64.b64decode(payload["data_base64"], validate=True)
    assert len(jpeg) <= 120 * 1024
    assert jpeg.startswith(b"\xff\xd8") and jpeg.endswith(b"\xff\xd9")
    # Independent Vision reader for pixel decisions and for checking the
    # final visible state after a numbered tap or a path.
    reader.stdin.write(base64.b64encode(jpeg) + b"\n")
    reader.stdin.flush()
    assert select.select([reader.stdout], [], [], 35)[0], "test Vision reader timed out"
    return payload, json.loads(reader.stdout.readline())


def tap(call, payload, point, name):
    return call(name, "phone.tap", {"frame": payload["frame"],
                "x": round(point["x"] * 1000), "y": round(point["y"] * 1000)})


def check_metadata(payload, *private_values):
    fields = {k: v for k, v in payload.items() if k != "data_base64"}
    metadata = json.dumps(fields, ensure_ascii=False).casefold()
    for value in ("lab-private-", *private_values):
        assert value.casefold() not in metadata, "A fixture identifier or field value leaked into metadata"


def check_elements(payload, *, reset):
    check_metadata(payload, "PINECONE")
    assert payload["elements_reset"] is reset
    items, removed = payload["elements"], payload["removed_elements"]
    assert isinstance(items, list) and isinstance(removed, list)
    assert len(items) <= 32 and (not reset or not removed)
    ids = [item["id"] for item in items] + removed
    assert all(type(number) is int and number > 0 for number in ids)
    assert len(ids) == len(set(ids))
    for item in items:
        assert set(item) == {"id", "role", "label", "x", "y"}
        assert item["role"] in {"button", "tab", "link", "field", "toggle", "cell"}
        assert isinstance(item["label"], str) and item["label"].strip()
        assert 22 <= item["x"] <= 978 and 80 <= item["y"] <= 963


def button(payload, label):
    matches = [item for item in payload["elements"] if item["role"] == "button" and item["label"] == label]
    assert len(matches) == 1, "Expected one matching numbered button"
    return matches[0]


def controls(call, reader, mode, method):
    frames = set()
    image, rows = pixels(call("first", "phone.screen", {}), reader, frames)
    check_elements(image, reset=True)
    if mode == "--danger":
        target = button(image, "Delete")
        assert any(row["value"] == "READY" for row in rows)
        if method == "path":
            reply = call("route", "phone.path", {"frame": image["frame"], "labels": "Delete"})
        elif method == "element ID":
            reply = call("number", "phone.tap", {"frame": image["frame"], "element": target["id"]})
        else:
            # Choose the contact independently from the JPEG.
            point, = [row for row in rows if row["value"].casefold() == "delete"]
            reply = tap(call, image, point, "coordinates")
        assert reply["ok"] is False and "owner" in reply["error"].casefold()
        assert "data_base64" not in str(reply)
        return
    if mode == "--partial":
        first = button(image, "First")
        args = {"frame": image["frame"], "labels": "First → Unavailable → Second"}
        image, rows = pixels(call("partial", "phone.path", args), reader, frames)
        check_elements(image, reset=False)
        assert image["path"] == {"completed": 1, "status": "missing"}
        assert image["input_performed"] and image["screen_changed"]
        assert image["removed_elements"] == [first["id"]] and button(image, "Second")
        assert any(row["value"].casefold() == "second" for row in rows)
        # This sequence stops before a gesture. Its response must not
        # claim the preceding tap as a new input.
        skipped = call("manual", "phone.path", {"frame": image["frame"], "labels": "Send → Second"})
        assert skipped["ok"]
        payload = skipped["payload"]
        assert payload["path"] == {"completed": 0, "status": "manual"}
        assert not payload["input_performed"] and "screen_changed" not in payload
        assert "input_verification" not in payload and payload["frame"] == image["frame"]
        assert payload["elements"] == payload["removed_elements"] == []
        assert call("end", "phone.finish", {"frame": image["frame"], "outcome": "uncertain"})["ok"]
        return
    if mode == "--path":
        first = button(image, "First")
        assert len(image["elements"]) == 1
        args = {"frame": image["frame"], "labels": "First → Second → Third"}
        image, rows = pixels(call("route", "phone.path", args), reader, frames)
        # The peer never saw Second or Third. Only First can be removed.
        check_elements(image, reset=False)
        assert image["elements"] == [] and image["removed_elements"] == [first["id"]]
        assert image["path"] == {"completed": 3, "status": "complete"}
        assert len(frames) == 2 and any(row["value"] == "ARRIVED" for row in rows)
    else:
        assert mode == "--elements"
        assert any(item["role"] == "field" for item in image["elements"])
        assert any(row["value"] == "PINECONE" for row in rows)
        alpha, move = button(image, "Alpha"), button(image, "Move")
        args = {"frame": image["frame"], "element": move["id"]}
        image, rows = pixels(call("move", "phone.tap", args), reader, frames)
        check_elements(image, reset=False)
        assert image["input_performed"] and image["screen_changed"]
        assert len(image["elements"]) == 1 and image["removed_elements"] == [move["id"]]
        moved = button(image, "Alpha")
        assert moved["id"] == alpha["id"] and moved["x"] - alpha["x"] > 150
        assert any(row["value"] == "MOVED" for row in rows)
        assert not call("stale", "phone.tap", dict(args, element=alpha["id"]))["ok"]
        assert not call("removed", "phone.tap", dict(args, frame=image["frame"]))["ok"]
        args = {"frame": image["frame"], "element": alpha["id"]}
        image, rows = pixels(call("open", "phone.tap", args), reader, frames)
        check_elements(image, reset=False)
        assert image["elements"] == image["removed_elements"] == []
        assert any(row["value"] == "OPENED" for row in rows)
        print("Verified private field metadata, stable moving ID and removal delta.", flush=True)
    assert image["input_performed"] and image["screen_changed"]
    assert call("end", "phone.finish", {"frame": image["frame"], "outcome": "complete"})["payload"]["session_ended"]


def multi_app(call, reader, mode, wait_for_chat=None):
    frames = set()

    def observe(reply, app):
        image, rows = pixels(reply, reader, frames)
        assert image["app"] == HOST + "." + app
        assert "remaining_inputs" not in image
        if app == "writer":
            check_metadata(image)
        return image, rows

    def values(rows):
        return {row["value"] for row in rows}

    def locate(rows, title):
        found = [row for row in rows if row["value"] == title]
        assert len(found) == 1, "Did not find a unique synthetic control"
        return found[0]

    guide = call("guide", "device.guide", {})["payload"]["guide"]
    assert "phone.open" in guide and "phone.type" in guide
    before = call("before", "phone.screen", {})["payload"]
    assert "next" in before and "data_base64" not in before
    assert not call("chat", "phone.open", {"app": HOST + ".chat"})["ok"]
    assert not call("url", "phone.open", {"app": "https://example.invalid"})["ok"]
    if mode == "--chat-exit":
        wait_for_chat()
        sim("terminate", HOST + ".chat")
        return
    if mode == "--missing":
        response = call("missing-app", "phone.open", {"app": "missing"})
        assert not response["ok"] and "data_base64" not in str(response)
        return
    if mode in ("--roam-secure", "--unstable-screen"):
        app = "board" if mode == "--roam-secure" else "writer"
        blocked = call("blocked", "phone.open", {"app": app})
        assert not blocked["ok"] and "payload" not in blocked and "data_base64" not in str(blocked)
        # Local reasons must not expose which protection or sampling step stopped the read.
        assert set(blocked) == {"method", "id", "ok", "error"}
        assert blocked["error"] == ("Session ended. The screen could not be safely shared. "
                                    "Ask the owner to check the phone. Do not retry.")
        return
    if mode == "--live-stop":
        observe(call("open", "phone.open", {"app": "board"}), "board")
        print("Expand the Dynamic Island and press Stop now. Leave the Board in front.", flush=True)
        return
    if mode == "--home":
        observe(call("open", "phone.open", {"app": "board"}), "board")
        subprocess.run(["axe", "button", "home", "--udid", DEVICE], check=True, timeout=18, capture_output=True)
        return
    if mode == "--idle-image":
        _, rows = observe(call("open", "phone.open", {"app": "board"}), "board")
        assert "ALARM" in values(rows)
        # Leave the session open without sending a single gesture. This
        # fixture specifically requires the Simulator's short UIKit grant.
        return
    if mode == "--recover-tabs":
        return tabs(call, reader, (1.3, 1.3), roaming=True)
    if mode == "--page-cycle":
        # Read each returned image before reversing. A drag can return
        # without moving the page. Never repeat it or infer a change from U48.
        image, rows = observe(call("board", "phone.open", {"app": "board"}), "board")
        assert "FOREST" in values(rows) and "OCEAN" not in values(rows)
        for i in range(6):
            direction, before, after = (("left", "FOREST", "OCEAN") if i % 2 == 0
                                        else ("right", "OCEAN", "FOREST"))
            args = {"frame": image["frame"], "direction": direction}
            if i in (2, 3):
                args.update(center_x=515, center_y=520, distance=460)
            image, rows = observe(call(f"advance-{i}", "phone.swipe", args), "board")
            assert image["input_performed"] and image["screen_changed"]
            assert after in values(rows) and before not in values(rows)
        assert call("end", "phone.finish", {"frame": image["frame"], "outcome": "complete"})["ok"]
        return
    if mode == "--path-tabs":
        # Use the Japanese labels on a live tab bar with an updating clock.
        # The intermediate stopwatch screen must stay on the Simulator.
        image, rows = observe(call("open", "phone.open", {"app": "board"}), "board")
        assert "ALARM" in values(rows)
        args = {"frame": image["frame"], "labels": "ストップウォッチ → タイマー"}
        image, rows = observe(call("tabs", "phone.path", args), "board")
        assert image["path"] == {"completed": 2, "status": "complete"}, image["path"]
        assert image["input_performed"] and image["screen_changed"]
        assert len(frames) == 2 and "TIMER" in values(rows)
        assert call("end", "phone.finish", {"frame": image["frame"], "outcome": "complete"})["ok"]
        return
    if mode == "--duplicate-field":
        image, rows = observe(call("open", "phone.open", {"app": "writer"}), "writer")
        assert not any(item["role"] == "field" for item in image["elements"])
        blocked = tap(call, image, locate(rows, "INPUT"), "field")
        assert not blocked["ok"] and "text field" in blocked["error"] and "payload" not in blocked
        return
    if mode in UNVERIFIED:
        image, _ = observe(call("open", "phone.open", {"app": "writer"}), "writer")
        if mode == "--button-field":
            item = button(image, "Edit")
        else:
            item, = [row for row in image["elements"] if row["role"] == "field"]
        image, _ = observe(call("tap", "phone.tap", {"frame": image["frame"], "element": item["id"]}), "writer")
        assert image["input_performed"] and not image["can_type"]
        if mode == "--button-field":
            assert image["typing_status"] == "field_unverified"
        else:
            assert image["typing_status"] == "refresh_once"
            image, _ = observe(call("refresh", "phone.screen", {}), "writer")
            assert not image["can_type"]
            assert image["typing_status"] == ("keyboard_missing" if mode == "--no-keyboard" else "field_unverified")
        assert "Do not type" in image["next"]
        stopped = call("denied", "phone.type", {"frame": image["frame"], "text": "NO"})
        assert not stopped["ok"] and "text field" in stopped["error"] and "payload" not in stopped
        return
    if mode in FIELDS:
        def action_result(key, tool, args):
            reply = call(key, tool, args)
            if mode == "--pending-field":
                assert reply["ok"] and reply["payload"]["input_pending"] and "frame" not in reply["payload"]
                assert "phone.screen" in reply["payload"]["next"] and "input_performed" not in reply["payload"]
                # A second request must not enqueue or replay an app switch or gesture.
                blocked = call(key + "-duplicate", tool, args)
                assert blocked["ok"] and blocked["payload"]["input_pending"]
                for n in range(25):
                    reply = call(f"{key}-collect-{n}", "phone.screen", {})
                    if not reply.get("payload", {}).get("input_pending"):
                        break
                else:
                    raise AssertionError("Action stayed pending")
            return observe(reply, "writer")

        image, rows = action_result("open", "phone.open", {"app": "writer"})
        if mode == "--opening-field":
            assert "INPUT" in values(rows), "Opening cover still visible"
        assert "input_performed" not in image and image["elements_reset"]
        assert image["can_type"] is False
        field, = [item for item in image["elements"] if item["role"] == "field"]
        args = {"frame": image["frame"], "element": field["id"]}
        if mode == "--tap-panel":
            rejected = call("focus", "phone.tap", args)
            assert not rejected["ok"] and set(rejected) == {"method", "id", "ok", "error"}
            assert rejected["error"] == ("Session ended. An input may have run. "
                                         "Ask the owner to check the screen. Do not retry.")
            return
        if mode in DELAYED:
            args = {"frame": image["frame"], "x": field["x"] - 45, "y": field["y"]}
        image, _ = action_result("focus", "phone.tap", args)
        assert image["input_performed"]
        if mode in DELAYED:
            assert image["can_type"] is False and image["typing_status"] == "refresh_once"
            assert "phone.screen once" in image["next"]
            (Path(sim("get_app_container", HOST + ".writer", "data")) / "tmp" / "show-keyboard").touch()
            time.sleep(1)
            if mode == "--custom-panel":
                rejected = call("panel", "phone.screen", {})
                assert not rejected["ok"] and "payload" not in rejected
                return
        else:
            assert image["can_type"] and image["typing_status"] == "ready"
        image, rows = observe(call("refresh", "phone.screen", {}), "writer")
        moved, = [item for item in image["elements"] if item["role"] == "field"]
        assert (moved["id"] != field["id"]) == (mode == "--renamed-field")
        assert field["y"] - moved["y"] > 150
        assert image["can_type"] and image["typing_status"] == "ready"
        if mode == "--stale-field":
            assert "EDITING" in values(rows)
            (Path(sim("get_app_container", HOST + ".writer", "data")) / "tmp" / "change-screen").touch()
            time.sleep(.5)
            stale = image["frame"]
            image, rows = observe(call("stale", "phone.type", {"frame": stale, "text": "NO"}), "writer")
            assert image["reason"] == "screen_changed_before_input" and image["input_performed"] is False
            assert image["can_type"] and image["typing_status"] == "ready" and "REVIEW" in values(rows)
            assert "input_verification" not in image and "Do not retap" in image["next"]
            assert not call("expired", "phone.type", {"frame": stale, "text": "NO"})["ok"]
        args = {"frame": image["frame"], "text": "東京駅"}
        image, rows = action_result("type", "phone.type", args)
        assert image["input_performed"] and image["can_type"] is False
        assert image["input_verification"] == "matched" and "STATION" in values(rows)
        check_metadata(image, "東京駅")
    elif mode in ("--roam", "--move", *TRANSFER):
        image, rows = observe(call("board", "phone.open", {"app": "board"}), "board")
        if mode in TRANSFER:
            _, origin, destination, direction = TRANSFER[mode]
            assert origin in values(rows) and destination not in values(rows)
            args = {"frame": image["frame"], "direction": direction}
            image, rows = observe(call("advance", "phone.swipe", args), "board")
            assert image["input_performed"] and image["screen_changed"]
            assert origin not in values(rows)
            text = locate(rows, destination)["value"]
            expected = {text}
            print("Board: selected the newly visible title in the JPEG after a swipe.", flush=True)
        else:
            numbers = [row["value"] for row in rows if re.fullmatch("[0-9]{3}", row["value"])]
            assert len(numbers) == 4
            smallest = min(numbers)
            text, expected = "東京" + smallest, {"TOKYO", smallest}
            print("Board: selected minimum from four numbers in the JPEG.", flush=True)
        assert not call("missing", "phone.open", {"app": "writer"})["ok"]
        stale = image["frame"]
        image, rows = observe(call("switch", "phone.open", {"app": "writer", "frame": stale}), "writer")
        assert not call("old", "phone.type", {"frame": stale, "text": "NO"})["ok"]
        assert not call("old-app", "phone.open", {"frame": stale, "app": "board"})["ok"]
        assert image["can_type"] is False
        start = locate(rows, "INPUT")
        if mode == "--move":
            initial_field, = [item for item in image["elements"] if item["role"] == "field"]
            initial_marker = locate(rows, "READY")
            assert abs(initial_field["y"] / 1000 - start["y"]) < .05
        image, rows = observe(tap(call, image, start, "field"), "writer")
        assert image["input_performed"] and "EDITING" in values(rows)
        assert image["can_type"] is True
        if mode == "--move":
            # The blinking caret can cover the placeholder. Check the same
            # field's new center and its visible status line independently.
            moved_field, = [item for item in image["elements"] if item["role"] == "field"]
            assert moved_field["id"] == initial_field["id"]
            shift = (initial_field["y"] - moved_field["y"]) / 1000
            marker_shift = initial_marker["y"] - locate(rows, "EDITING")["y"]
            assert shift > .15 and marker_shift > .15 and abs(shift - marker_shift) < .05
        assert not call("return", "phone.type", {"frame": image["frame"], "text": "ab\n"})["ok"]
        print("Writer: verified focus from pixels. Testing text input.", flush=True)
        image, rows = observe(call("text", "phone.type", {"frame": image["frame"], "text": text}), "writer")
        assert image["input_performed"] and not image["can_type"] and expected.issubset(values(rows))
        assert image["input_verification"] == "matched"
        check_metadata(image, text, "東京")
        print("Verified transferred text in the independent Writer JPEG.", flush=True)
        if mode == "--move":
            image, rows = observe(call("back", "phone.open", {"app": "board", "frame": image["frame"]}), "board")
            assert image["can_type"] is False and smallest in values(rows)
            print("Verified moving field and return to the original Board.", flush=True)
    elif mode == "--many":
        image, rows = observe(call("counter", "phone.open", {"app": "writer"}), "writer")
        for n in range(7):
            if n in (0, 2, 5):
                image, rows = observe(call(f"refresh-{n}", "phone.screen", {}), "writer")
            image, rows = observe(tap(call, image, locate(rows, "NEXT"), f"next-{n}"), "writer")
            assert image["input_performed"] and image["screen_changed"]
            print(f"Verified input {n + 1} on frame {len(frames)}.", flush=True)
        assert len(frames) == 11 and "DONE" in values(rows)
    else:
        image, _ = observe(call("writer", "phone.open", {"app": "writer"}), "writer")
        stopped = call("unfocused", "phone.type", {"frame": image["frame"], "text": "NO"})
        assert not stopped["ok"] and "text field" in stopped["error"] and "Do not retry" in stopped["error"]
        return
    assert call("end", "phone.finish", {"frame": image["frame"], "outcome": "complete"})["ok"]


def choose_from_pixels(call, reader, mode):
    if mode == "--handoff":
        for _ in range(2):
            sim("launch", HOST + ".board")
            time.sleep(1.1)
            sim("launch", HOST)
            time.sleep(1.1)
    reply = call("observe", "phone.screen", {})
    frames = set()
    previous = None
    step = 0
    while step <= 3:
        payload, rows = pixels(reply, reader, frames)
        correction = mode == "--stale" and len(frames) == 2
        assert "remaining_inputs" not in payload
        if correction:
            assert payload["input_performed"] is False
            assert payload["reason"] == "screen_changed_before_input"
            assert "screen_changed" not in payload
        else:
            assert payload.get("input_performed") is (True if step else None)
            assert payload.get("screen_changed") is (True if step else None)
        assert not any(row["value"] == "FAILED" for row in rows)
        if step == 3:
            assert any(row["value"] == "DONE" for row in rows)
            assert call("stop", "phone.finish", {"frame": payload["frame"]})["payload"]["session_ended"]
            print(f"Verified completion from JPEG. {len(frames)} distinct frames, three real inputs and phone.finish.", flush=True)
            return
        numbers = [row for row in rows if re.fullmatch("[0-9]{3}", row["value"])]
        assert len(numbers) == 4, f"Expected four visible numbers. Read {len(numbers)}."
        best = min(numbers, key=lambda row: int(row["value"]))
        point = (best["x"] > .5, best["y"] > .5)
        assert point != previous
        previous = point
        print(f"Frame {len(frames)} · independent OCR selected the minimum", flush=True)
        if mode == "--stale" and len(frames) == 1:
            # Simulator-only interference between observation and the decision.
            subprocess.run(["axe", "tap", "--udid", DEVICE, "--id", "lab-shuffle", "--wait-timeout", "6"],
                           check=True, timeout=18, capture_output=True)
        else:
            step += 1
        reply = tap(call, payload, best, f"step-{len(frames)}")


def tabs(call, reader, delays=(10.5, 6.5), *, late=False, roaming=False, batch=False):
    frames = set()
    requested = time.monotonic()
    reply = call("start", "phone.open", {"app": "board"}) if roaming else call("observe", "phone.screen", {})
    # Simulate a slow decision between tabs without using Apple Clock,
    # timers, system settings or hard-coded coordinates.
    for title, label, latency in [("ALARM", "ストップウォッチ", delays[0]), ("STOPWATCH", "タイマー", delays[1]),
                                  ("TIMER", None, None)]:
        received = time.monotonic()
        payload, rows = pixels(reply, reader, frames)
        assert any(row["value"] == title for row in rows), "Expected tab marker missing from the new JPEG"
        assert "remaining_inputs" not in payload
        assert payload.get("input_performed") is (True if len(frames) > 1 else None)
        # The decision above depends on pixels alone. OCR is an optional
        # second signal. Validate its bounds without logging recognized text.
        hints = payload["texts"]
        assert len(hints) <= 32
        assert all(22 <= word["x"] <= 978 and 80 <= word["y"] <= 963 for word in hints)
        print(f"Frame {len(frames)} · confirmed tab from pixels, {len(hints)} hints", flush=True)
        if not label:
            assert call("stop", "phone.finish", {"frame": payload["frame"], "outcome": "complete"})["payload"]["session_ended"]
            return
        options = [row for row in rows if row["value"] == label]
        assert len(options) == 1, "Tab not unique in synthetic image"
        # Synthetic decision time includes image inspection.
        # --budget tests a real pre-commit refusal on the short fallback.
        # All other tab tests must reach TIMER.
        near_expiry = late and len(frames) == 2
        decision = requested + 23.6 if near_expiry else received + latency
        time.sleep(max(0, decision - time.monotonic()))
        if batch:
            # Same cold start and first decision as --cold-tabs. Local
            # navigation avoids a second model decision and image transfer.
            assert len(frames) == 1
            args = {"frame": payload["frame"], "labels": "ストップウォッチ → タイマー"}
            image, rows = pixels(call("route", "phone.path", args), reader, frames)
            assert image["path"] == {"completed": 2, "status": "complete"}
            assert image["input_performed"] and image["screen_changed"]
            assert len(frames) == 2 and any(row["value"] == "TIMER" for row in rows)
            assert call("end", "phone.finish", {"frame": image["frame"], "outcome": "complete"})["ok"]
            return
        reply = tap(call, payload, options[0], f"tab-{len(frames)}")
        if near_expiry:
            assert not reply["ok"] and "payload" not in reply
            assert "Too little time" in reply["error"] and "Do not retry" in reply["error"]
            return


def browse(call, reader, mode):
    # An independent Vision process reads every JPEG, including after going
    # back. No previously seen coordinates, app hierarchy or device labels.
    first, goal, forward, back = (("FOREST", "OCEAN", "left", "right") if mode == "--pages"
                                  else ("RIVER", "SUMMIT", "up", "down"))
    frames = set()
    reply = call("see", "phone.screen", {})
    for index, (title, motion) in enumerate([(first, forward), (goal, back), (first, forward), (goal, None)]):
        payload, rows = pixels(reply, reader, frames)
        assert "remaining_inputs" not in payload
        assert payload.get("screen_changed") is (True if index else None)
        assert not any(row["value"] == (goal if title == first else first) for row in rows)
        matches = [row for row in rows if row["value"] == title]
        assert len(matches) == 1, "Expected one matching marker in the synthetic frame"
        print(f"Frame {index+1} · verified card, choosing {motion or 'tap'}", flush=True)
        if motion:
            params = {"frame": payload["frame"], "direction": motion}
            if index == 0:
                # Bad requests may not move the viewport or consume the image.
                assert not call("edge", "phone.swipe", dict(params, center_x=5, center_y=500))["ok"]
                assert not call("unknown", "phone.swipe", dict(params, duration=2))["ok"]
            if index != 1:
                params.update(center_x=515, center_y=520, distance=460)
            reply = call(f"move-{index}", "phone.swipe", params)
        else:
            reply = tap(call, payload, matches[0], "open")
    payload, rows = pixels(reply, reader, frames)
    assert "remaining_inputs" not in payload and payload.get("screen_changed")
    assert {"OPENED", goal}.issubset({row["value"] for row in rows}), "Wrong card"
    assert call("end", "phone.finish", {"frame": payload["frame"], "outcome": "complete"})["ok"]
    print("Verified the destination and opened card from pixels.", flush=True)


def decide(call, reader, mode):
    if mode in ("--decline", "--confirm"):
        sim("launch", HOST + ".chat")
        time.sleep(1.6)
        assert not call("early", "phone.finish", {"outcome": "complete"})["ok"]
        outcome = "declined" if mode == "--decline" else "needs_confirmation"
        assert call("end", "phone.finish", {"outcome": outcome})["payload"]["session_ended"]
        return
    frames = set()
    payload, rows = pixels(call("first", "phone.screen", {}), reader, frames)
    assert not call("no-frame", "phone.finish", {"outcome": "declined"})["ok"]
    if mode == "--row":
        params = {"frame": payload["frame"], "direction": "left"}
        payload, rows = pixels(call("row", "phone.swipe", params), reader, frames)
        titles = {row["value"] for row in rows}
        assert payload["screen_changed"] and "INFO" in titles and "ACTIVATED" not in titles
        print("Verified the synthetic row action was revealed without tapping it.", flush=True)
    else:
        for label in ("STAY", "OPEN"):
            options = [row for row in rows if row["value"] == label]
            assert len(options) == 1
            previous = payload["frame"]
            payload, rows = pixels(tap(call, payload, options[0], label.lower()), reader, frames)
            assert payload["input_performed"] and payload["screen_changed"] == (label == "OPEN")
            assert not call("stale-" + label, "phone.tap", {"frame": previous, "x": 500, "y": 500})["ok"]
        assert any(row["value"] == "OPENED" for row in rows)
        print("Verified a new decision on a fresh frame after no visual change.", flush=True)
    assert call("end", "phone.finish", {"frame": payload["frame"], "outcome": "complete"})["ok"]


def stop_after_first_frame(call, mode):
    if mode == "--wrong-source":
        # Even the selected app itself isn't an authorized source.
        sim("launch", HOST + ".board")
        time.sleep(1.3)
    response = call("observe", "phone.screen", {})
    if mode in RESTRICTED:
        assert not response["ok"] and "payload" not in response and "data_base64" not in str(response)
        return
    assert response["ok"]
    if mode == "--stop":
        sim("launch", HOST)
    elif mode == "--no-tab":
        # A caption coordinate alone must never authorize a bottom-edge tap.
        assert not call("caption", "phone.tap",
                        {"frame": response["payload"]["frame"], "x": 600, "y": 955})["ok"]
    else:
        sim("terminate", HOST + ".board")


def preferences(container):
    prefs = container / "Library" / "Preferences" / (HOST + ".plist")
    return plistlib.loads(prefs.read_bytes()) if prefs.exists() else {}


def read_session(container, started):
    values = preferences(container)
    entries = json.loads(values.get("muse-link.diagnostics.v1", b"[]"))
    return [item for item in reversed(entries) if item["at"] >= started], values.get("muse-link.pending-pilot.v1", False)


def report_failure(container, started, mode):
    # The peer may throw before verify_journal runs. Keep only fixed codes
    # and elapsed times, without dumping parameters, frames or identifiers.
    # UserDefaults can flush the pending flag before the last journal entry.
    terminal = {"U13", "U14", "U21", "U22", "U23", "U24", "U25", "U29", "U33", "U34", "U44",
                "U51", "U53", "U61", "U62", "U69", "M33", "M42"}
    deadline = time.monotonic() + 8
    while True:
        entries, pending = read_session(container, started)
        if (entries and not pending and entries[-1]["code"] in terminal) or time.monotonic() >= deadline:
            codes = [f'{e["code"]} {e["ms"]}ms' for e in entries
                     if re.fullmatch(r"[UM][0-9]{2}", e.get("code", "")) and isinstance(e.get("ms"), int)]
            print(f"Failed {mode}:", " ".join(codes) or "no journal yet", file=sys.stderr, flush=True)
            return
        time.sleep(.2)


def verify_journal(container, started, mode):
    # A foreground stop can take longer than 10s to reach the on-disk
    # preferences even though the session ended immediately. This only
    # extends the offline reader's wait, never the actor's input deadline.
    deadline = time.monotonic() + 36
    stopped = mode in STOPPED
    preflight = mode in ("--decline", "--confirm")
    visible = int(mode not in RESTRICTED and not preflight)
    if stopped or preflight or mode == "--danger":
        expected = 0
    elif mode in ("--row", "--budget", "--partial"):
        expected = 1
    elif mode in TABS or mode in ("--unchanged", "--elements"):
        expected = 2
    else:
        expected = 4 if mode in BROWSE else 3
    recent = []
    while time.monotonic() < deadline:
        entries, pending = read_session(container, started)
        if entries:
            # After a killed process, Journal records a single U31 for the
            # previous run before the new consent. It has no session clock.
            if entries[0]["code"] == "U31":
                # A run before the suite may have been killed. Subsequent
                # launches must follow complete local teardown.
                assert mode not in FINISH or mode == "--finish-stalled"
                assert set(entries[0]) == {"at", "code"}
                entries = entries[1:]
            recent = [item["code"] for item in entries]
            assert all(re.fullmatch(r"[UM][0-9]{2}", code) for code in recent)
            if "U03" in recent and not pending:
                if mode == "--link-exit":
                    if recent[-1] == "M30":
                        time.sleep(.2)
                        continue
                    assert recent == ["U03", "U57", "U04", "M30", "U25"]
                    assert all(set(e) == {"at", "ms", "code"} for e in entries)
                    print("Verified", mode, *recent, flush=True)
                    return
                if mode in FINISH:
                    if recent[-1] != FINISH[mode][-1]:
                        time.sleep(.2)
                        continue
                    assert not {"U31", "U06", "U10", "U29", "U84", "U85"}.intersection(recent)
                    assert not preferences(container).get("muse-link.interruption-notice.v1", False)
                    for code in ("U03", "U05", "M43"):
                        assert recent.count(code) == 1
                    for code in ("U59", "U63", "U07", "U12"):
                        assert recent.count(code) == int(mode != "--finish-declined")
                    finish = recent.index("M43")
                    # Independent background progress can arrive during a send.
                    terminal = [c for c in recent[finish:] if c not in {"U39", "U40", "U47", "U67"}]
                    assert terminal == ["M43", *FINISH[mode]]
                    assert entries[-1]["ms"] - entries[finish]["ms"] < 4000
                    print("Verified", mode, *FINISH[mode], flush=True)
                    return
                print("Session:", " ".join(recent), flush=True)
                assert recent.count("U99") == recent.count("U10")
                dispatch = [code for code in recent if code in ("U10", "U99", "U48")]
                assert dispatch == ["U10", "U99", "U48"] * recent.count("U10")
                if mode in ("--secure", "--roam-secure"):
                    assert recent[-2:] == ["U88", "U23"]
                if mode == "--alert":
                    assert recent[-2:] == ["U87", "U23"]
                if mode == "--keyboard":
                    assert recent[-2:] == ["U89", "U23"]
                if mode in ROAMING:
                    assert recent.count("U57") == recent.count("U58") == recent.count("U19") == 1
                    assert not {"U08", "U30", "U42"}.intersection(recent)
                    assert recent.count("U29") == int(mode == "--tap-panel")
                    if mode == "--tap-panel":
                        assert recent[-5:] == ["U48", "M55", "U89", "U23", "U29"]
                        assert recent.count("U82") == 1 and "U77" not in recent
                    expected, images, result = {
                        **{name: (3, 5, "U13") for name in TRANSFER},
                        "--live-stop": (0, 1, "U14"), "--page-cycle": (6, 7, "U13"),
                        **{name: (2, 4, "U13") for name in FIELDS},
                        "--stale-field": (2, 5, "U13"),
                        "--custom-panel": (1, 2, "U23"), "--tap-panel": (1, 1, "U29"),
                        **{name: (1, 2 if name == "--button-field" else 3, "U62") for name in UNVERIFIED},
                        "--duplicate-field": (0, 1, "U62"),
                        "--missing": (0, 0, "U61"), "--move": (2, 5, "U13"), "--home": (0, 1, "U44"),
                        "--roam": (2, 4, "U13"), "--many": (7, 11, "U13"), "--no-field": (0, 1, "U62"),
                        "--recover-tabs": (2, 3, "U13"), "--path-tabs": (2, 2, "U13"),
                        "--idle-image": (0, 1, "M42"),
                        "--chat-exit": (0, 0, "U44"), "--roam-secure": (0, 0, "U23"),
                        "--unstable-screen": (0, 0, "U23"),
                    }[mode]
                    if mode in DELAYED:
                        assert recent.count("U83") == recent.count("U78") == 1
                        if mode == "--custom-panel":
                            assert recent[-4:] == ["U06", "M55", "U89", "U23"]
                            assert "U77" not in recent and "U60" not in recent
                        else:
                            assert recent.count("U77") == 1
                            assert recent.index("U78") < recent.index("U77") < recent.index("U60")
                    if mode in UNVERIFIED:
                        reason = {"--button-field": "U93", "--replaced-field": "U95", "--reused-field": "U95",
                                  "--no-keyboard": "U79"}[mode]
                        assert reason in recent and not {"U77", "U74", "U75", "U76"}.intersection(recent)
                    if mode == "--duplicate-field":
                        assert recent[-2:] == ["U94", "U62"] and recent.count("U83") == 1
                    if mode == "--unstable-screen":
                        assert recent[-4:] == ["U63", "M48", "U91", "U23"]
                    else:
                        assert not {"M45", "M46", "M47", "M48", "M49", "M50"}.intersection(recent)
                    if mode in ("--dense-field", "--opening-field"):
                        assert recent.index("U92") < recent.index("U07")
                    if mode == "--refresh-field":
                        assert recent.count("U82") == 1 and recent.count("U77") == 2
                    if mode == "--stale-field":
                        assert recent.count("U82") == 1 and recent.count("U77") == 3
                        assert [c for c in recent if c in {"U60", "U38", "U10", "U74"}] == [
                            "U10", "U60", "U38", "U60", "U10", "U74"]
                    if mode == "--pending-field":
                        assert recent.count("U84") >= 3 and recent.count("U85") == recent.count("U84")
                        assert recent.count("U98") == 3
                        assert recent.index("U20") < recent.index("U84") < recent.index("U12") < recent.index("U10")
                        assert recent.count("U97") == recent.count("U84") + recent.count("U98")
                        assert recent.count("U82") == 1 and recent.count("U60") == 1
                    if mode == "--chat-exit":
                        assert recent[-2:] == ["U81", "U44"]
                    if mode == "--live-stop":
                        assert "U40" in recent and "U39" not in recent
                        assert not {"U15", "U09", "U10", "U13", "U44"}.intersection(recent)
                    if mode == "--idle-image":
                        assert "U40" in recent and "U39" not in recent
                        assert not {"U15", "U09", "U11", "U13"}.intersection(recent)
                        assert recent[-3:] == ["U12", "U65", "M42"]
                    if mode == "--recover-tabs":
                        assert recent.count("U68") == recent.count("M65") == 1
                        # Registration and foreground confirmation can finish
                        # in either order. Opening the target needs both.
                        for ready in ("U58", "U05", "U19"):
                            assert recent.count(ready) == 1
                            assert recent.index("U68") < recent.index(ready) < recent.index("U59")
                        assert recent.index("U59") < recent.index("U07")
                    assert recent.count("U10") == recent.count("U48") == expected
                    assert recent.count("U12") == images
                    assert recent.count("U07") == images + int(mode == "--path-tabs")
                    assert recent.count("U72") == int(mode == "--path-tabs") and "U73" not in recent
                    assert recent.count("U17") == int(mode == "--roam-scroll")
                    assert recent.count("U54") == {"--roam-pages": 1, "--page-cycle": 6}.get(mode, 0)
                    opens = {"--move": 3, "--roam": 2, "--chat-exit": 0}.get(mode, 2 if mode in TRANSFER else 1)
                    assert recent.count("U59") == opens
                    assert recent.count("U63") == recent.count("U59") - int(mode == "--missing")
                    if mode != "--missing":
                        assert [c for c in recent if c in {"U59", "U20", "U63"}] == ["U59", "U20", "U63"] * opens
                    typed = mode not in ("--custom-panel", "--tap-panel") and mode in ("--roam", "--move", *FIELDS, *TRANSFER)
                    assert recent.count("U60") == int(typed or mode in ("--no-field", *UNVERIFIED)) + int(mode == "--stale-field")
                    if typed:
                        assert recent.count("U74") == 1 and not {"U75", "U76"}.intersection(recent)
                    assert recent[-1] == result
                    if result == "U13":
                        assert recent[-2] == "U49" and recent.count("U11") == expected
                    assert all(set(e) == {"at", "ms", "code"} for e in entries)
                    print(f"Verified {mode}: {expected} inputs, {images} images, no retained grant.", flush=True)
                    return
                assert recent.count("U36") == visible and "U08" not in recent
                events = [code for code in recent if code in ("U09", "U10", "U48", "U11", "U28")]
                sequence = ["U09", "U10", "U48", "U11"] * expected
                if mode == "--unchanged":
                    sequence[3] = "U28"
                assert events == sequence
                captures = expected + visible + int(mode == "--stale")
                assert recent.count("U07") == captures
                assert recent.count("U12") == {"--path": 2, "--delayed-path": 2, "--partial": 3}.get(mode, captures)
                if mode == "--delayed-path":
                    assert recent.count("U72") == 1 and "U73" not in recent
                assert recent.count("U37") + recent.count("U38") == int(mode == "--stale")
                if mode in CONTROLS:
                    assert not {"U29", "U30", "U42"}.intersection(recent)
                    if mode == "--partial":
                        assert recent.count("U72") == recent.count("U73") == 2
                        assert recent[-2:] == ["U50", "U13"]
                    else:
                        assert recent.count("U72") == int(mode == "--path") and "U73" not in recent
                    assert all(set(e) == {"at", "ms", "code"} for e in entries)
                if preflight:
                    assert not {"U06", "U18", "U52"}.intersection(recent)
                    assert recent[-2:] == ["U55" if mode == "--decline" else "U56", "U13"]
                elif mode == "--budget":
                    assert "U40" in recent and "U39" not in recent, "requires the short background grant"
                    # Both requests identify a coordinate tap. Only the first
                    # can reach commitment, dispatch and return from XCTest.
                    assert [c for c in recent if c in {"U15", "U82", "U83", "U10", "U99", "U48", "U51"}] == [
                        "U15", "U83", "U10", "U99", "U48", "U15", "U83", "U51"]
                    assert recent[-3:] == ["U15", "U83", "U51"]
                    assert not {"U29", "M42", "U13"}.intersection(recent)
                elif mode in (*TABS, *BROWSE, *DECISIONS, "--elements", "--path"):
                    assert recent[-2:] == ["U49", "U13"]
                assert recent.count("U17") == (3 if mode == "--scroll" else 0)
                assert recent.count("U54") == (3 if mode == "--pages" else int(mode == "--row"))
                if mode in ("--from-muse", "--wrong-source"):
                    assert recent.count("U19") == recent.count("U52") == 1
                    assert "U18" not in recent and "U42" not in recent
                else:
                    assert "U52" not in recent
                if mode == "--handoff":
                    assert recent.count("U19") == recent.count("U42") == 2
                if mode == "--danger":
                    assert recent[-1] == "U69" and "U13" not in recent
                elif mode == "--wrong-source":
                    assert recent[-1] == "U53"
                elif mode == "--no-tab" or mode in RESTRICTED:
                    assert recent[-1] == "U23"
                elif stopped:
                    assert recent[-1] in (["U44"] if mode == "--leave" else ["U14", "U44"])
                elif mode != "--budget":
                    assert recent[-1] == "U13"
                print(f"Verified {mode}: {expected} inputs, {recent.count('U12')} shared images, no retained grant.", flush=True)
                return
        time.sleep(.2)
    raise TimeoutError(f"No end in the test host journal. {recent}")


def main():
    if not __debug__:
        raise SystemExit("Do not disable assertions")
    if sys.argv[1] == "--check":
        return
    options = sys.argv[3:]
    if options == ["--finish-lifecycle"]:
        for index, mode in enumerate(FINISH):
            exercise(mode, install=index == 0)
        return
    if "--finish-lifecycle" in options:
        raise SystemExit("Run --finish-lifecycle by itself.")
    warm = "--warm-fixtures" in options
    modes = [option for option in options if option != "--warm-fixtures"] or ["--normal"]
    if "--live-stop" in modes and options != ["--live-stop"]:
        raise SystemExit("Run --live-stop by itself.")
    if unknown := set(modes) - MODES:
        raise SystemExit("Unknown Simulator case " + ", ".join(sorted(unknown)))
    if warm and not WARMABLE.intersection(modes):
        raise SystemExit("--warm-fixtures needs one of " + ", ".join(sorted(WARMABLE)))
    if {"--stale", "--home"}.intersection(modes) and not shutil.which("axe"):
        sys.exit("Install the axe Simulator CLI for --stale or --home.")
    for index, mode in enumerate(modes):
        exercise(mode, install=index == 0, warm=warm and mode in WARMABLE)
        if mode == "--danger":
            # Owner review ends the session. Each method needs a fresh
            # grant, a new Board and an empty indicator.
            for method in ("element ID", "path"):
                exercise(mode, install=False, warm=warm, method=method)


def warm_fixtures(mode):
    # Launch only these isolated fixtures, after writing their test cases.
    # Give each app time to settle before the host's background clock starts.
    # All subsequent app switches, observations and inputs still go through XCTest.
    names = ("board",) if mode in CONTROLS else ("writer", "board", "chat")
    print("Prelaunching offline fixtures:", ", ".join(names), flush=True)
    for name in names:
        sim("launch", HOST + "." + name)
        time.sleep(4)


def exercise(mode, *, install=True, warm=False, method="coordinates"):
    assert mode in MODES or mode in FINISH
    products = Path(sys.argv[1])
    for name in (DRIVER, HOST, HOST + ".board", HOST + ".chat", HOST + ".writer"):
        if mode in FINISH and not install and name in (DRIVER, HOST):
            # A forced restart could hide a stuck Runner or stale host.
            continue
        sim("terminate", name, optional=True)
    if install:
        for name in ("PilotLab", "Board", "Chat", "Writer", "LabDriver-Runner"):
            sim("install", str(products / f"{name}.app"))
    flag = Path(sim("get_app_container", HOST + ".board", "data")) / "tmp" / "pilot-test-case"
    indicator = flag.with_name("pilot-danger")
    indicator.unlink(missing_ok=True)
    board = TRANSFER[mode][0] if mode in TRANSFER else mode
    if mode == "--page-cycle":
        board = "--pages"
    if mode == "--delayed-path":
        board = "--cold-tabs"
    if mode in ("--idle-image", "--recover-tabs", "--path-tabs"):
        board = "--from-muse"
    flag.write_text("--secure" if mode == "--roam-secure" else board)
    modes = [Path(sim("get_app_container", HOST + "." + name, "data")) / "tmp" / "pilot-test-case"
             for name in ("chat", "writer")]
    for item in modes:
        item.write_text(mode)
    if mode in DELAYED:
        modes[1].with_name("show-keyboard").unlink(missing_ok=True)
    if mode == "--stale-field":
        modes[1].with_name("change-screen").unlink(missing_ok=True)
    if mode in ("--tabs", "--budget", "--secure", "--alert", "--keyboard"):
        # The owner checks the initial tab or blocked state before starting.
        sim("launch", HOST + ".board")
        time.sleep(1)
    container = Path(sim("get_app_container", HOST, "data"))
    assert container.is_absolute() and container.is_dir()
    wake = container / "tmp" / "wake-unavailable"
    wake.unlink(missing_ok=True)
    if mode == "--recover-tabs":
        wake.touch()
    short = container / "tmp" / "short-report"
    short.unlink(missing_ok=True)
    if mode == "--pending-field":
        short.touch()
    automatic = container / "tmp" / "multi-app"
    automatic.unlink(missing_ok=True)
    if mode in ROAMING or mode in FINISH:
        automatic.touch()
    scenario = container / "tmp" / "finish-test"
    scenario.unlink(missing_ok=True)
    if mode in FINISH:
        scenario.write_text(mode)
    folder = container / "tmp" / "pilot-lab"
    if folder.exists():
        shutil.rmtree(folder)
    root = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip())
    dev = root / "Platforms/iPhoneSimulator.platform/Developer"
    env = dict(os.environ, SIMCTL_CHILD_DYLD_FRAMEWORK_PATH=str(dev / "Library/Frameworks"),
               SIMCTL_CHILD_DYLD_LIBRARY_PATH=str(dev / "usr/lib"))
    started = None
    try:
        if warm:
            warm_fixtures(mode)
        started = int(time.time() * 1000)
        print("Starting Simulator-only session with the local peer", flush=True)
        sim("launch", DRIVER, env=env)
        if mode in FINISH:
            verify_journal(container, started, mode)
            if mode == "--finish-stalled":
                assert Mailbox(folder).readline() == b"closed\n"
            return
        if mode == "--link-exit":
            # Leave the host after the registration request, before its acknowledgement.
            run(Mailbox(folder), roaming=True, before_ack=lambda: sim("launch", HOST + ".board"))
            verify_journal(container, started, mode)
            return
        if mode in STOPPED:
            run(Mailbox(folder), pilot=True, observe=lambda call: stop_after_first_frame(call, mode))
        else:
            with subprocess.Popen([sys.argv[2]], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as reader:
                try:
                    def observe(call):
                        if mode in ROAMING:
                            def wait_for_chat():
                                end = time.monotonic() + 14
                                while time.monotonic() < end:
                                    events, _ = read_session(container, started)
                                    if any(entry["code"] == "U58" for entry in events):
                                        return
                                    time.sleep(.15)
                                raise TimeoutError("Chat did not become ready")
                            return multi_app(call, reader, mode, wait_for_chat)
                        if mode in DECISIONS:
                            return decide(call, reader, mode)
                        if mode in CONTROLS:
                            return controls(call, reader, mode, method)
                        if mode in BROWSE:
                            return browse(call, reader, mode)
                        if mode == "--from-muse":
                            sim("launch", HOST + ".chat")
                            time.sleep(2.2)
                            return tabs(call, reader, (2.2, 2.2))
                        if mode in TABS:
                            return tabs(call, reader, late=mode == "--budget", batch=mode == "--delayed-path")
                        return choose_from_pixels(call, reader, mode)
                    run(Mailbox(folder), pilot=True, observe=observe, roaming=mode in ROAMING)
                finally:
                    if reader.poll() is None:
                        reader.terminate()
        verify_journal(container, started, mode)
        if mode == "--danger":
            assert indicator.read_text() == "ready", "Synthetic destructive action was activated"
            print(f"Verified owner review by {method}. The protected control was untouched.", flush=True)
    except Exception:
        if started is not None:
            report_failure(container, started, mode)
        raise
    finally:
        for item in [flag, indicator, automatic, wake, scenario, *modes]:
            item.unlink(missing_ok=True)
        if folder.exists():
            shutil.rmtree(folder)


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.SubprocessError) as error:
        # System errors can include device identifiers, arguments and paths.
        sys.exit(f"Simulator test interrupted ({type(error).__name__}).")
