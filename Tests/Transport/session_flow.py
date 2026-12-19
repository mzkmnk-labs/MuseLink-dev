"""Loopback-only, post-upgrade checks with the official Muse Gadget SDK."""
import asyncio
import base64
import json
import sys

from musegadget import noise
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed


def encode(message):
    raw = json.dumps(message).encode()
    return len(raw).to_bytes(4, "little") + raw


async def exchange(socket, scenario):
    peer = noise.NoiseXXResponder()
    peer.initialize()
    await socket.send(peer.read_message1_and_write_message2(await socket.recv()))
    peer.read_message3(await socket.recv())
    outbound, inbound = peer.split()
    decoder = noise.NoiseFrameDecoder()

    async def read():
        frame = None
        while frame is None:
            frame = decoder.decode(inbound.decrypt_with_ad(b"", await socket.recv()))
        request = noise.decode_service_request(frame)
        return noise.decode_service_frame(request.payload)

    async def message():
        data = (await read()).value.data
        assert int.from_bytes(data[:4], "little") == len(data) - 4
        return json.loads(data[4:])

    stream = (await read()).stream_id
    registration = await message()

    async def send(*messages, status=None):
        body = b"".join(map(encode, messages))
        if status:
            frame = noise.ServiceFrame.response(stream, noise.ApplicationResponse(status=status, body=body))
        else:
            frame = noise.ServiceFrame.body_chunk(stream, noise.BodyChunk(data=body))
        outer = noise.ServiceResponse(payload=noise.encode_service_frame(frame))
        for packet in noise.encode_noise_frames(noise.encode_service_response(outer)):
            await socket.send(outbound.encrypt_with_ad(b"", packet))

    def invoke(key, command="screen", **params):
        return {"id": key, "method": "link.invoke", "command": "phone." + command, "params": params}

    if scenario == "routed-drop":
        await socket.close()
        return
    await send({"id": registration["id"], "ok": scenario != "rejected"},
               status=403 if scenario == "denied" else 200)
    if scenario == "pending":
        await send(invoke("first"))
        waiting = await message()
        assert waiting["ok"] and waiting["payload"]["input_pending"]
        await send(invoke("collect"), invoke("after"))
        terminal = await message()
        assert terminal["id"] == "collect" and not terminal["ok"]
        assert "Do not retry" in terminal["error"] and "payload" not in terminal
    if scenario == "unpaired":
        await send({"event": "link.unpaired"})
    if scenario in ("ordered", "live-drop"):
        await socket.send("ignore after handshake")
        # Two commands in one delivery. Each image spans several encrypted frames.
        await send(invoke("a"), invoke("b"))
        for index, identifier in enumerate(("a", "b"), 1):
            reply = await message()
            assert reply["id"] == identifier and reply["ok"]
            data = base64.b64decode(reply["payload"]["data_base64"], validate=True)
            assert data == bytes([index]) * 118_000
        if scenario == "live-drop":
            await socket.close()
            return
        await send(invoke("refuse", "tap", frame="000000000002", x=400, y=400),
                   invoke("finish", "finish", frame="000000000002"), invoke("after"))
        refusal, finish = await message(), await message()
        assert refusal["id"] == "refuse" and not refusal["ok"]
        assert finish["id"] == "finish" and finish["payload"]["session_ended"]
    try:
        await socket.recv()
    except ConnectionClosed:
        return
    raise AssertionError("Unexpected additional packet")


async def verify(client, scenario, ending):
    paths = []
    done = asyncio.get_running_loop().create_future()

    def route(connection, request):
        paths.append(request.path)
        if request.path == "/fetch_vms":
            vm = {"vm_id": "x+1/y?a=2&b=3#z", "vm_ws_url": "wss://ignored.invalid/", "vm_auth_token": "mock"}
            return connection.respond(200, json.dumps({"vm_list": [vm]}))
        assert request.path == "/v1/noise?vm_id=x%2B1%2Fy%3Fa%3D2%26b%3D3%23z"
        assert request.headers["Authorization"] == "Bearer mock"

    async def handler(socket):
        try:
            await exchange(socket, scenario)
        except Exception as error:
            done.set_exception(error)
        else:
            done.set_result(None)

    async with serve(handler, "127.0.0.1", 0, process_request=route, close_timeout=1) as server:
        port = server.sockets[0].getsockname()[1]
        proc = await asyncio.create_subprocess_exec(client, str(port), scenario, stdout=asyncio.subprocess.PIPE)
        try:
            output, _ = await proc.communicate()
            assert proc.returncode == 0, (scenario, proc.returncode)
            await done
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()
    assert len(paths) == 2, (scenario, paths)
    assert output.decode().strip() == "M10 M20 M23 M35 M30 " + ending, (scenario, output)
    print(f"Verified {scenario}")


async def main(client):
    for name, marks in {
        "ordered": "M00 U12 U12 M51",
        "pending": "M00 U97",
        "cancel": "M00",
        "routed-drop": "M33",
        "live-drop": "M00 U12 U12 M33",
        "unpaired": "M00 M32",
        "rejected": "M31",
        "denied": "M22",
    }.items():
        await asyncio.wait_for(verify(client, name, marks), timeout=10)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Do not disable assertions")
    asyncio.run(main(sys.argv[1]))
