"""Optional offline interoperability test against the official Muse Gadget SDK.
Set PYTHONPATH to its linux/src and supply the path to the Swift fixture.
"""
import base64
import json
import signal
import struct
import subprocess
import sys

from musegadget import device_guide, noise


def encode(message):
    raw = json.dumps(message).encode()
    return struct.pack("<I", len(raw)) + raw


def decode(framed):
    assert len(framed) == 4 + struct.unpack("<I", framed[:4])[0]
    return json.loads(framed[4:])


def run(client, *, pilot=True, observe=None, roaming=False, before_ack=None):
    """Use an SDK responder with the Swift fixture or isolated Simulator lab."""
    if not __debug__ or not pilot:
        raise RuntimeError("The responder requires assertions and a screen session")

    def receive():
        line = client.stdout.readline()
        assert line, "Swift process ended early"
        return base64.b64decode(line)

    def send(data):
        client.stdin.write(base64.b64encode(data) + b"\n")
        client.stdin.flush()

    responder = noise.NoiseXXResponder()
    responder.initialize()
    send(responder.read_message1_and_write_message2(receive()))
    responder.read_message3(receive())
    outgoing, incoming = responder.split()
    decoder = noise.NoiseFrameDecoder()

    def device_frame():
        wire = None
        while wire is None:
            wire = decoder.decode(incoming.decrypt_with_ad(b"", receive()))
        request = noise.decode_service_request(wire)
        assert request.service == noise.ServiceType.SERVICE_GADGET
        return noise.decode_service_frame(request.payload)

    opening = device_frame()
    assert opening.value.verb == "POST"
    assert opening.value.path == "/api/gadget/control"
    assert not opening.value.end_body
    registration = decode(device_frame().value.data)
    assert registration["method"] == "link.register"
    expected = {"phone.screen", "phone.tap", "phone.swipe", "phone.path", "phone.finish"}
    if roaming:
        expected.update({"phone.open", "phone.type"})
    assert set(registration["params"]["commands_v2"]) == expected | {"device.health", "device.guide"}
    if before_ack is not None:
        return before_ack()
    stream = opening.stream_id

    def deliver(frame, replies=0):
        response = noise.ServiceResponse(payload=noise.encode_service_frame(frame))
        packets = noise.encode_noise_frames(noise.encode_service_response(response))
        assert len(packets) == 1
        send(outgoing.encrypt_with_ad(b"", packets[0]))
        results = [decode(device_frame().value.data) for _ in range(replies)]
        assert client.stdout.readline() == b"done\n"
        return results

    ack = encode({"id": registration["id"], "ok": True})
    deliver(noise.ServiceFrame.response(stream, noise.ApplicationResponse(status=200, body=ack[:2])))

    def call(identifier, name, params, prefix=b""):
        request = {"id": identifier, "method": "link.invoke", "command": name, "params": params}
        packet = noise.BodyChunk(data=prefix + encode(request))
        reply, = deliver(noise.ServiceFrame.body_chunk(stream, packet), 1)
        assert reply["id"] == identifier and reply["method"] == "link.result"
        return reply

    assert not call("not-this", "phone.unknown", {}, ack[2:])["ok"]
    assert not call("typed", "phone.type", {"text": "ignored"})["ok"]
    if observe:
        return observe(call)

    assert call("health", "device.health", {})["payload"]["screen_session"] is True
    guide = device_guide.check(call("guide", "device.guide", {})["payload"]["guide"])
    assert ("phone.open" in guide) == roaming
    assert "phone.finish" in guide
    seen = set()

    def inspect(reply, *, changed=None, editable=False):
        assert reply["ok"]
        body = reply["payload"]
        assert body["format"] == "jpeg-base64"
        data = base64.b64decode(body["data_base64"], validate=True)
        assert data == b"\xff\xd8" + bytes([len(seen) + 1]) * 118000 + b"\xff\xd9"
        assert "remaining_inputs" not in body
        assert body.get("screen_changed") is changed
        assert body.get("can_type") is (editable if roaming else None)
        assert body["frame"] not in seen
        seen.add(body["frame"])
        return body

    if roaming:
        assert "phone.open" in call("before", "phone.screen", None)["payload"]["next"]
        first = inspect(call("open", "phone.open", {"app": "clock"}))
        assert not call("missing", "phone.open", {"app": "maps"})["ok"]
    else:
        assert not call("open", "phone.open", {"app": "clock"})["ok"]
        first = inspect(call("start", "phone.screen", {}))

    press = {"frame": first["frame"], "x": 350, "y": 510}
    assert not call("extra", "phone.tap", dict(press, app="other"))["ok"]
    current = inspect(call("tap", "phone.tap", press), changed=True, editable=True)
    assert not call("tap", "phone.tap", dict(press, frame=current["frame"]))["ok"]
    assert not call("stale", "phone.tap", press)["ok"]
    assert not call("old", "phone.finish", {"frame": first["frame"]})["ok"]

    if roaming:
        prior = current
        current = inspect(call("switch", "phone.open", {"app": "maps", "frame": prior["frame"]}))
        assert current["app"] != prior["app"]
        assert not call("old-app", "phone.type", {"frame": prior["frame"], "text": "hello"})["ok"]
        current = inspect(call("field", "phone.tap", dict(press, frame=current["frame"])),
                          changed=True, editable=True)
        assert not call("newline", "phone.type", {"frame": current["frame"], "text": "a\nb"})["ok"]
        current = inspect(call("input", "phone.type", {"frame": current["frame"], "text": "東京駅"}),
                          changed=True)
    else:
        assert not call("input", "phone.type", {"frame": current["frame"], "text": "hello"})["ok"]

    # Exercise all directions across repeated turns.
    for index, direction in enumerate(["up", "down", "left", "right"] * 2):
        args = {"frame": current["frame"], "direction": direction}
        current = inspect(call(f"swipe-{index}", "phone.swipe", args), changed=True)

    finish = {"frame": current["frame"], "outcome": "complete"}
    assert call("done", "phone.finish", finish)["payload"]["session_ended"]
    assert not call("after", "phone.screen", {})["ok"]
    client.stdin.close()
    assert client.wait(timeout=5) == 0
    mode = "multi-app" if roaming else "single-app"
    print(f"Verified {mode} registration, {len(seen)} segmented images, stale and duplicate refusal, finish")


def timed_out(_signal, _frame):
    raise TimeoutError("Timed out waiting for the client fixture")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Do not disable assertions")
    signal.signal(signal.SIGALRM, timed_out)
    for multi in (False, True):
        cmd = [sys.argv[1]] + (["--roaming"] if multi else [])
        with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as test:
            try:
                signal.alarm(45)
                run(test, roaming=multi)
            finally:
                signal.alarm(0)
                if test.poll() is None:
                    test.kill()
