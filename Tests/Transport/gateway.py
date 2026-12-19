"""Loopback-only Muse API, failed upgrades and an SDK registration exchange."""
import base64
import hashlib
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import subprocess
import sys
import threading

from musegadget import noise
from interop import decode, encode


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def answer(self, status, data=b"", retry=None):
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        if status == 302:
            self.send_header("Location", "/invalid-destination")
        if retry:
            self.send_header("Retry-After", retry)
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        case = self.server.case
        if self.path == "/device_token/refresh":
            self.server.requests.append("refresh")
            assert case.startswith("refresh")
            assert self.headers["Authorization"] == "Bearer hatch_refresh:not-used"
            assert json.loads(self.rfile.read(int(self.headers["Content-Length"]))) == {"device_id": "test-node"}
            if case == "refresh-denied":
                self.answer(401)
                return
            payload = {"access_token": "mock-next", "refresh_token": "next-test"}
            if case == "refresh-malformed":
                del payload["refresh_token"]
            self.answer(200, json.dumps({"payload": payload}).encode())
            return
        self.server.requests.append("wake")
        assert self.path == "/vm/wake"
        assert self.headers["Authorization"] == "Bearer device-test"
        assert self.headers["X-API-Version"] == "1.0.0"
        assert self.headers.get_content_type() == "application/json"
        assert json.loads(self.rfile.read(int(self.headers["Content-Length"]))) == {"vm_id": "first"}
        status = {"denied": 403, "absent": 404, "limited": 429, "repeat": 429,
                  "roam-denied": 403, "roam-absent": 404, "roam-cached": 403,
                  "roam-auth": 403, "roam-limited": 429,
                  "unavailable": 503, "failed": 500}.get(case, 200)
        self.answer(status, retry="45" if case == "unavailable" else None)

    def do_GET(self):
        case = self.server.case
        if self.path == "/fetch_vms":
            self.server.requests.append("fetch")
            self.server.count += 1
            number = self.server.count
            updated = case.startswith("refresh") and number > 1
            expected = "mock-next" if updated else "device-test"
            assert self.headers["Authorization"] == f"Bearer {expected}"
            assert self.headers["X-API-Version"] == "1.0.0"
            if case.startswith("refresh") and (number == 1 or case == "refresh-expired"):
                self.answer(401)
                return
            if case == "lookup-denied":
                self.answer(403)
                return
            # Change the default during recovery, but not between the two
            # separate launches that check the same VM's rate limit.
            def vm(key, default):
                return {"vm_id": key, "vm_ws_url": "wss://ignored.invalid/",
                        "vm_auth_token": f"{key}-{number}", "default": default}
            changed = number > 1 and not updated and case not in ("repeat", "roam-cached")
            vms = [vm("second", changed)]
            if not (case == "replaced" and number > 1):
                vms.append(vm("first", not changed))
            self.answer(200, json.dumps({"vm_list": vms}).encode())
            return
        self.server.requests.append("upgrade")
        assert self.path == "/v1/noise?vm_id=first"
        assert self.headers["Authorization"] == f"Bearer first-{self.server.count}"
        status = self.server.statuses.pop(0)
        if status != 101:
            self.answer(status, retry="80" if case == "defer" else None)
            return
        self.socket_exchange(case)

    def socket_exchange(self, case):
        # Only the short, unfragmented frames of this synthetic handshake.
        self.request.settimeout(8)
        self.close_connection = True
        magic = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.send_response(101)
        self.send_header("Connection", "Upgrade")
        self.send_header("Upgrade", "websocket")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(hashlib.sha1(magic.encode()).digest()).decode())
        self.end_headers()

        def receive():
            tag, size = self.rfile.read(2)
            assert tag == 130 and size & 128
            size &= 127
            if size == 126:
                size = int.from_bytes(self.rfile.read(2), "big")
            else:
                assert size < 126
            mask = self.rfile.read(4)
            raw = self.rfile.read(size)
            assert len(raw) == size
            return bytes(c ^ mask[i % 4] for i, c in enumerate(raw))

        def send(data):
            assert len(data) < 126
            self.wfile.write(bytes([130, len(data)]) + data)

        first = receive()
        assert len(first) == 32 and first not in self.server.hellos
        self.server.hellos.add(first)
        if case == "drop" and self.server.count == 1:
            return
        if case == "invalid":
            send(b"not a Noise reply")
            return
        if case == "text":
            self.wfile.write(bytes([129, 2]) + b"no")
            return
        peer = noise.NoiseXXResponder()
        peer.initialize()
        send(peer.read_message1_and_write_message2(first))
        peer.read_message3(receive())
        outgoing, incoming = peer.split()
        decoder = noise.NoiseFrameDecoder()

        def frame():
            decoded = decoder.decode(incoming.decrypt_with_ad(b"", receive()))
            request = noise.decode_service_request(decoded)
            assert request.service == noise.ServiceType.SERVICE_GADGET
            return noise.decode_service_frame(request.payload)

        opening = frame()
        assert opening.value.path == "/api/gadget/control"
        register = decode(frame().value.data)
        assert register["method"] == "link.register"
        assert "phone.screen" in register["params"]["commands_v2"]
        assert ("phone.open" in register["params"]["commands_v2"]) == case.startswith("roam-")
        self.server.requests.append("register")
        ack = encode({"id": register["id"], "ok": True})
        reply = noise.ServiceFrame.response(opening.stream_id, noise.ApplicationResponse(status=200, body=ack))
        outer = noise.ServiceResponse(payload=noise.encode_service_frame(reply))
        packet, = noise.encode_noise_frames(noise.encode_service_response(outer))
        send(outgoing.encrypt_with_ad(b"", packet))


def verify(cmd, scenario, statuses, expected, wake=0, *, fetch=None):
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.case, server.statuses = scenario, list(statuses)
        server.count, server.requests, server.hellos = 0, [], set()
        worker = threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True)
        worker.start()
        try:
            out = subprocess.check_output([*cmd, str(server.server_port), scenario], timeout=45, text=True)
        finally:
            server.shutdown()
            worker.join(timeout=3)
        got = out.strip()
        assert got == expected, (scenario, got, expected, server.requests)
        assert not server.statuses and server.requests.count("upgrade") == len(statuses)
        assert server.requests.count("wake") == wake
        assert server.requests.count("refresh") == expected.count("M11")
        assert server.requests.count("fetch") == (fetch or len(statuses))
        assert server.requests.count("register") == expected.count("M00")
        print(f"Verified {scenario}: {got.replace(chr(10), ' / ')}")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Do not disable assertions")
    client = sys.argv[1:]
    begin = "M10 M20 "
    ready = begin + "M23 M35 M30 M00"
    retry = "M63 M64 M69 "
    verify(client, "ready", [101], ready)
    verify(client, "lookup-denied", [], "M10 M22", fetch=1)
    verify(client, "refresh", [101], "M10 M11 " + ready, fetch=2)
    verify(client, "refresh-denied", [], "M10 M11 M12", fetch=1)
    verify(client, "refresh-expired", [], "M10 M11 M10 M12", fetch=2)
    verify(client, "refresh-malformed", [], "M10 M11 M14", fetch=1)
    verify(client, "refresh-store", [], "M10 M11 M03", fetch=1)
    verify(client, "resume", [502, 101], begin + "M60 " + retry + ready, 1)
    verify(client, "slow", [503, 504, 101], begin + "M61 " + retry + begin + "M62 M69 " + ready, 1)
    verify(client, "drop", [101, 101], begin + "M23 M34 M69 " + ready)
    verify(client, "invalid", [101], begin + "M23 M35 M24")
    verify(client, "text", [101], begin + "M23 M24")
    for code, mark in [(401, "M22"), (403, "M22"), (302, "M28"), (500, "M28"), (429, "M29")]:
        verify(client, str(code), [code], begin + mark)
    for case, mark in [("denied", "M65"), ("absent", "M65"), ("limited", "M66"), ("unavailable", "M66")]:
        verify(client, case, [504], begin + "M62 M63 " + mark, 1)
    # Only the optional wake can fall back to a foreground handoff. The
    # socket still requires its own authorization, and a throttle is final.
    handoff = begin + "M60 M63 M65 M69 "
    for case in ("roam-denied", "roam-absent"):
        verify(client, case, [502, 101], handoff + ready, 1)
    verify(client, "roam-cached", [502, 101, 502, 101],
           handoff + ready + "\n" + begin + "M60 M65 M69 " + ready, 1)
    verify(client, "roam-auth", [502, 403], handoff + begin + "M22", 1)
    verify(client, "roam-limited", [502], begin + "M60 M63 M66", 1)
    verify(client, "defer", [503], begin + "M61 M29")
    verify(client, "repeat", [502, 503], begin + "M60 M63 M66\n" + begin + "M61 M66", 1)
    verify(client, "failed", [502, 101], begin + "M60 M63 M67 M69 " + ready, 1)
    verify(client, "stop", [503], begin + "M61 " + retry.strip(), 1)
    verify(client, "replaced", [502], begin + "M60 " + retry + "M10 M13", 1, fetch=2)
    verify(client, "exhausted", [502] * 4, begin + "M60 " + retry + (begin + "M60 M69 ") * 2 +
           begin + "M60 M70", 1)
