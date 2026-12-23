#!/usr/bin/env python3
"""Exercise the shipped executable in a disposable home without a phone."""
import http.client
from contextlib import redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import plistlib
import select
import socket
import subprocess
import sys
import tempfile
import time
import exercise as trials

ADDRESS = "127.0.0.1"


def check(condition, label):
    if not condition:
        raise SystemExit("CLI check failed at " + label)


def check_trial_failure():
    class Interrupted:
        calls = 0

        def begin(self):
            return "usb"

        def call(self, name, **args):
            self.calls += 1
            raise trials.Stop("outcome_unknown")

        def close(self):
            pass

    fixture = Interrupted()
    with redirect_stdout(StringIO()) as progress:
        passed = trials.exercise(fixture, True)
        trials.report(1, "start", trials.Stop("synthetic_noncode"))
        trials.report(1, "start", KeyError("synthetic_noncode"))
    output = progress.getvalue()
    check(not passed and fixture.calls == 1, "no replay after uncertain input")
    check("Round 1 calculator_launch failed (outcome_unknown)" in output, "trial failure location")
    check("synthetic_noncode" not in output, "trial report redaction")


def request(method, params=None, serial=1):
    return {"jsonrpc": "2.0", "method": method, "params": params or {}, "id": serial}


def post(port, token, message, extra=None, method="POST"):
    headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
    if token:
        headers["Authorization"] = "Bearer " + token
    headers.update(extra or {})
    client = http.client.HTTPConnection(ADDRESS, port, timeout=5)
    try:
        client.request(method, "/mcp", json.dumps(message), headers)
        response = client.getresponse()
        payload = response.read()
        check(response.getheader("Cache-Control") == "no-store", "cache policy")
        return response.status, json.loads(payload) if payload else {}
    finally:
        client.close()


def line(client, message, reply=True):
    client.stdin.write(json.dumps(message).encode() + b"\n")
    client.stdin.flush()
    if not reply:
        return None
    check(select.select([client.stdout], [], [], 5)[0], "stdio response deadline")
    data = client.stdout.readline()
    check(data, "stdio EOF")
    return json.loads(data)


def exercise(home, binary):
    env = {"PATH": "/usr/bin:/bin", "MUSELINK_HOME": str(home)}

    for flags in [[], ["--http", ADDRESS, "--port", "8765"], ["--http", "fd00::2", "--identity", "Lab & TLS"]]:
        result = subprocess.run(["/bin/bash", "scripts/service.sh", "render", *flags],
                                env={"HOME": str(home), "PATH": env["PATH"]},
                                capture_output=True, timeout=5, check=True)
        job = plistlib.loads(result.stdout)
        check(job["ProgramArguments"] == [str(home / ".muselink/bin/muselink"), "daemon"] + flags,
              "login arguments")
        check(job["RunAtLoad"] and job["LimitLoadToSessionType"] == "Aqua" and job["Umask"] == 0o077,
              "login job scope")
    check(not (home / "Library").exists(), "render has no installation side effects")

    def cli(*args, ok=True):
        result = subprocess.run([binary, *args], env=env, stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=8, check=False)
        check((result.returncode == 0) == ok, args[0])
        return result.stdout

    with socket.socket() as listener:
        listener.bind((ADDRESS, 0))
        port = listener.getsockname()[1]
    for address in ("0.0.0.0", "203.0.113.8", "localhost", "fc00::12", "172.19.1.1", "::ffff:127.0.0.1"):
        cli("daemon", "--http", address, "--port", str(port), ok=False)

    def launch():
        job = subprocess.Popen([binary, "daemon", "--http", ADDRESS, "--port", str(port)], env=env,
                               stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            end = time.monotonic() + 7
            while time.monotonic() < end and job.poll() is None:
                if (home / "control.sock").is_socket():
                    try:
                        if post(port, "", request("ping"))[0] == 401:
                            return job
                    except OSError:
                        pass
                time.sleep(0.05)
            check(False, "daemon readiness")
        except BaseException:
            if job.poll() is None:
                job.terminate()
            job.wait(timeout=5)
            raise

    job, client = launch(), None
    token_path = home / "client.secret"
    try:
        check(cli("token", "list") == b"", "empty registry")
        cli("token", "issue", "desk", "--out", str(token_path))
        check(token_path.stat().st_mode & 0o777 == 0o600, "file permissions")
        token = token_path.read_text().strip()
        check(len(token) == 43 and token not in (home / "credentials").read_text(), "stored digest")
        cli("token", "issue", "desk", "--out", str(home / "second.secret"), ok=False)
        cli("token", "issue", "another", "--out", str(token_path), ok=False)
        cli("daemon", ok=False)
        check(cli("token", "list") == b"desk\n", "named registry")
        init = request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                     "clientInfo": {"name": "fixture", "version": "1"}})
        status, hello = post(port, token, init)
        check(status == 200 and hello["result"]["protocolVersion"] == "2025-11-25", "initialize")
        check(post(port, "", init)[0] == 401, "token required")
        check(post(port, "a" * 43, init)[0] == 401, "bad token")
        check(post(port, token, init, {"Origin": "https://untrusted.invalid"})[0] == 403, "origin")
        check(post(port, token, init, {"Host": "untrusted.invalid"})[0] == 403, "host")
        check(post(port, token, init, {"X-Forwarded-For": ADDRESS})[0] == 403, "forwarded")
        check(post(port, token, init, method="GET")[0] == 405, "no SSE listener")
        status, denied = post(port, token, init, {"Mcp-Protocol-Version": "unknown"})
        check(status == 400 and denied["error"]["code"] == -32022 and
              "2026-07-28" in denied["error"]["data"]["supported"], "unsupported version")
        notify = {"jsonrpc": "2.0", "method": "notifications/initialized"}
        check(post(port, token, notify)[0] == 202, "notification")
        version = "2026-07-28"
        metadata = {"io.modelcontextprotocol/protocolVersion": version,
                    "io.modelcontextprotocol/clientCapabilities": {}}
        discover = request("server/discover", {"_meta": metadata})
        headers = {"Mcp-Method": "server/discover", "Mcp-Protocol-Version": version}
        status, hello = post(port, token, discover, headers)
        check(status == 200 and version in hello["result"]["supportedVersions"], "discovery")
        check(post(port, token, discover)[0] == 400, "missing modern headers")
        missing = request("server/discover", {"_meta": {"io.modelcontextprotocol/protocolVersion": version}})
        check(post(port, token, missing, headers)[0] == 400, "missing capabilities")
        unknown = request("unknown", {"_meta": metadata})
        status, denied = post(port, token, unknown, dict(headers, **{"Mcp-Method": "unknown"}))
        check(status == 404 and denied["error"]["code"] == -32601, "unknown method")
        modern = request("tools/call", {"_meta": metadata, "name": "device_status", "arguments": {}})
        routing = {"Mcp-Method": "tools/call", "Mcp-Protocol-Version": version, "Mcp-Name": "device_status"}
        status, answer = post(port, token, modern, routing)
        check(status == 200 and answer["result"]["resultType"] == "complete" and
              answer["result"]["structuredContent"]["error"] == "session_required", "modern call")
        routing["Mcp-Name"] = "tap"
        status, denied = post(port, token, modern, routing)
        check(status == 400 and denied["error"]["code"] == -32020, "tool header mismatch")
        check(post(port, token, init, {"Mcp-Method": "tools/list"})[0] == 400, "routing mismatch")
        tools = post(port, token, request("tools/list"))[1]["result"]["tools"]
        expected = {"screen", "tap", "tap_element", "launch_app", "swipe", "type_text", "wait", "device_status"}
        check({t["name"] for t in tools} == expected, "tool inventory")
        for tool in ["approve", "unlock", "token", "start", "run", "open_url"]:
            response = post(port, token, request("tools/call", {"name": tool}))[1]
            check(response["error"]["code"] == -32602, "owner-only operations")
        status_call = request("tools/call", {"name": "device_status"})
        response = post(port, token, status_call)[1]
        check(response["result"]["structuredContent"]["error"] == "session_required", "idle")
        job.terminate()
        check(job.wait(timeout=5) == 0, "graceful shutdown")
        job = launch()
        check(post(port, token, init)[0] == 200, "registry reload")
        client = subprocess.Popen([binary, "stdio", "--token-file", str(token_path)], env=env,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        check(line(client, init)["result"]["serverInfo"]["name"] == "muselink", "stdio hello")
        line(client, notify, False)
        check(line(client, request("tools/list"))["result"]["tools"] == tools, "transport parity")
        check(line(client, discover)["result"]["supportedVersions"][0] == version, "stdio discovery")
        check(line(client, modern)["result"]["isError"], "modern stdio call")
        check(line(client, status_call)["result"]["isError"], "stdio idle")
        start = time.monotonic()
        cli("token", "revoke", "desk")
        check(client.wait(timeout=2) == 0, "revoke disconnect")
        elapsed = time.monotonic() - start
        check(post(port, token, init)[0] == 401, "revoke blocks HTTP")
        cli("stdio", "--token-file", str(token_path), ok=False)
        cli("token", "issue", "desk", "--out", str(home / "renewed.secret"))
        check(post(port, token, init)[0] == 401, "name reuse")
        cli("stop")
        check(token not in (home / "audit.ndjson").read_text(), "audit privacy")
        print(f"CLI and both transports passed. Revocation to stdio EOF {elapsed * 1000:.0f} ms.")
    finally:
        for item in (client, job):
            if item is not None and item.poll() is None:
                item.terminate()
                item.wait(timeout=5)


if __name__ == "__main__":
    check_trial_failure()
    with tempfile.TemporaryDirectory(prefix="ml-", dir="/tmp") as directory:
        exercise(Path(directory), sys.argv[1])
