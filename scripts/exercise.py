#!/usr/bin/env python3
"""Ten supervised repetitions on a previously authorized, dedicated iPhone."""
import argparse
from collections import Counter
import json
import select
import subprocess
import sys
import time
import unicodedata

CALCULATOR = "com.apple.calculator"
CLOCK = "com.apple.mobiletimer"
MAPS = "com.apple.Maps"
STAGES = ("calculator_launch", "calculator_tap", "clock_launch", "clock_tap",
          "maps_launch", "maps_tap", "maps_readback", "complete")
SAFE_CODES = frozenset("""
    invalid_arguments unauthorized expired cancelled busy denied approval_timeout owner_required
    session_required daemon_unavailable network pairing_required disconnected locked lock_unknown
    developer_mode_required service_unavailable transport timeout protocol_mismatch accessibility
    display capture hid pasteboard app_not_allowed launch_required foreground protected_screen
    mask unavailable stale ambiguous no_verified_focus outcome_unknown different unverified
    too_large invalid_request not_found unexpected_result wrong_session wrong_route handoff_timeout
    missing_screen no_input transport_error
""".split())


class Miss(Exception):
    """A checked precondition was absent. Do not retry an action."""


class Stop(Exception):
    """A session ended or an input may already have run."""


def report(number, phase, error):
    # Never echo exception details, JSON-RPC data or phone-provided labels.
    code = error.args[0] if isinstance(error, (Miss, Stop)) and error.args else None
    if not isinstance(code, str) or code not in SAFE_CODES:
        code = "unexpected_result" if isinstance(error, Miss) else "transport_error"
    print(f"Round {number} {phase} failed ({code})", flush=True)


def normalized(text):
    return unicodedata.normalize("NFKC", text).strip().casefold()


def unique(items):
    if len(items) != 1:
        raise Miss("ambiguous" if items else "not_found")
    return items[0]


class Client:
    def __init__(self, binary, token_file):
        self.io = subprocess.Popen([binary, "stdio", "--token-file", token_file],
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.counter, self.session, self.frame = 0, None, None

    def close(self):
        self.io.stdin.close()
        try:
            self.io.wait(timeout=2)
        except subprocess.TimeoutExpired:
            self.io.terminate()
            self.io.wait(timeout=3)

    def rpc(self, method, params, notification=False):
        body = {"jsonrpc": "2.0", "method": method, "params": params}
        self.counter += 1
        if not notification:
            body["id"] = self.counter
        self.io.stdin.write(json.dumps(body).encode() + b"\n")
        self.io.stdin.flush()
        if notification:
            return None
        if not select.select([self.io.stdout], [], [], 80)[0]:
            raise Stop()
        reply = json.loads(self.io.stdout.readline())
        if reply.get("id") != self.counter or "result" not in reply:
            raise Stop()
        return reply["result"]

    def begin(self):
        self.rpc("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                "clientInfo": {"name": "muselink-check", "version": "1.0"}})
        self.rpc("notifications/initialized", {}, True)
        status = self.call("device_status")
        if not status["ready"]:
            raise Stop(status.get("issue"))
        return status["route"]

    def call(self, name, **args):
        if name in ("tap_element", "tap", "swipe", "type_text") or (name == "launch_app" and self.frame):
            args["frame"] = self.frame
        answer = self.rpc("tools/call", {"name": name, "arguments": args})
        result = answer["structuredContent"]
        if result.get("error"):
            if result["error"] in {"stale", "unavailable", "no_verified_focus", "ambiguous", "mask"}:
                raise Miss(result["error"])
            raise Stop(result["error"])
        if self.session is None:
            self.session = result["session"]
        if result.get("session") != self.session:
            raise Stop("wrong_session")
        if name != "device_status":
            self.frame = result["frame"]
            if not any(x["type"] == "image" and x.get("data") for x in answer["content"]):
                raise Stop("missing_screen")
        if name in ("tap_element", "tap", "type_text", "launch_app") and not result["input_performed"]:
            raise Stop("no_input")
        if answer["isError"]:
            if result.get("verification") == "different":
                raise Miss("different")
            raise Stop("unverified")
        return result

    def tap(self, element, use_point):
        if use_point:
            return self.call("tap", x=element["x"], y=element["y"])
        return self.call("tap_element", element=element["element"])


def launch(client, app, counts, name):
    client.phase = name + "_launch"
    frame = client.call("launch_app", app=app)
    if frame.get("app") != app or not frame["elements"]:
        raise Miss()
    counts[name + "_launch"] += 1
    client.phase = name + "_tap"
    return frame


def calculator(client, counts, number):
    frame = launch(client, CALCULATOR, counts, "calculator")
    digit = "7" if number % 2 == 0 else "8"
    names = {digit, {"7": "seven", "8": "eight"}[digit]}
    matches = [e for e in frame["elements"] if e["enabled"] and normalized(e["label"]) in names
               and e["y"] > frame["height"] * 0.4]
    buttons = [e for e in matches if "button" in e["role"].lower()]
    key = unique(buttons or matches)

    def display(screen):
        return {normalized(e.get("value", "") or e["label"]) for e in screen["elements"] if e["y"] < key["y"] - 25}

    before = display(frame)
    after = client.tap(key, number % 2 == 0)
    if after["app"] != CALCULATOR or not any(s.endswith(digit) for s in display(after) - before):
        raise Miss()
    counts["calculator_tap"] += 1


def clock(client, counts, number):
    frame = launch(client, CLOCK, counts, "clock")
    names = ({"world clock", "世界時計"}, {"stopwatch", "ストップウォッチ"})
    tabs = [e for e in frame["elements"] if e["enabled"] and e["y"] > frame["height"] * 0.78
            and normalized(e["label"]) in names[0] | names[1]]
    selected = {normalized(e["label"]) for e in tabs if e["selected"]}
    choice = names[number % 2]
    if selected & choice:
        choice = names[(number + 1) % 2]
    target = unique([e for e in tabs if normalized(e["label"]) in choice])
    after = client.tap(target, number % 2 == 1)
    if after["app"] != CLOCK or not any(
            e["selected"] and normalized(e["label"]) in choice for e in after["elements"]):
        raise Miss()
    counts["clock_tap"] += 1


def maps(client, counts, number):
    frame = launch(client, MAPS, counts, "maps")

    def searches(view):
        return [e for e in view["elements"] if e["editable"] and e["enabled"]
                and ("search" in e["role"].lower() or "検索" in e["label"]
                     or "search" in e["label"].lower())]

    def in_search(view):
        return view["app"] == MAPS and view["can_type"] and sum(e["focused"] for e in searches(view)) == 1

    candidates = searches(frame)
    # A search bar can expose both a container and its editable child.
    fields = [e for e in candidates if "field" in e["role"].lower()]
    field = unique(fields or candidates)
    focused = client.tap(field, number % 2 == 1)
    if not in_search(focused):
        focused = client.call("wait", milliseconds=500)
    if not in_search(focused):
        raise Miss("no_verified_focus")
    counts["maps_tap"] += 1
    client.phase = "maps_readback"
    # Prevent the previous round's identical field contents from passing a
    # failed paste. Each round must first show a different, shorter query.
    for query in ("東京", "東京駅"):
        result = client.call("type_text", text=query)
        if result.get("verification") != "matched" or not in_search(result):
            raise Miss()
    counts["maps_readback"] += 1


def exercise(client, handoff):
    counts = Counter()
    route_changed = False
    stopped = False
    number = 0
    client.phase = "start"
    try:
        route = client.begin()
        if handoff and route != "usb":
            raise Stop("wrong_route")
        for number in range(10):
            if number == 5 and handoff:
                client.phase = "handoff"
                input("Disconnect USB now. Press Return while the phone stays unlocked on Wi-Fi. ")
                deadline = time.monotonic() + 45
                while time.monotonic() < deadline:
                    status = client.call("device_status")
                    if status["ready"] and status["route"] == "wifi":
                        route_changed = True
                        break
                    time.sleep(1)
                if not route_changed:
                    raise Stop("handoff_timeout")
                client.call("screen")
            success = True
            for scenario in [calculator, clock, maps]:
                try:
                    scenario(client, counts, number)
                except Miss as failure:
                    report(number + 1, client.phase, failure)
                    success = False
                    # Re-observe to start the next independent scenario. The
                    # submitted input is never replayed.
                    client.phase = "refresh"
                    client.call("screen")
            if success:
                counts["complete"] += 1
            print("Round", number + 1, "passed" if success else "incomplete", flush=True)
    except (KeyError, OSError, EOFError, ValueError, TypeError, Stop, Miss) as failure:
        report(number + 1, client.phase, failure)
        stopped = True
        print("Stopped. Check the phone and grant before any new input.")
    finally:
        client.close()
    for stage in STAGES:
        print(f"{stage} {counts[stage]}/10 ({counts[stage] * 10}%)")
    if handoff:
        print("Same grant on Wi-Fi", "observed" if route_changed else "unconfirmed")
    return not stopped and counts["complete"] >= 9


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", default="muselink")
    parser.add_argument("--token-file", required=True)
    parser.add_argument("--handoff", action="store_true")
    options = parser.parse_args()
    sys.exit(0 if exercise(Client(options.binary, options.token_file), options.handoff) else 1)
