#!/usr/bin/env python3
"""Drive one MCP stdio session against an already running awake daemon.

Creates a 45s hold, renews it, releases it, and exits. The parent shell kills
the daemon if this process is interrupted. detach is false, so the daemon also
drops the hold when this process exits.
"""

import argparse
import json
import os
import select
import subprocess
import sys
import threading
import time


class LineReader:
    def __init__(self, stream):
        self.stream = stream
        self.buffer = b""

    def read_json(self, timeout):
        deadline = time.time() + timeout
        while b"\n" not in self.buffer:
            remaining = deadline - time.time()
            if remaining <= 0:
                raise TimeoutError(self.buffer.decode("utf-8", "replace"))
            ready, _, _ = select.select([self.stream], [], [], remaining)
            if not ready:
                raise TimeoutError(self.buffer.decode("utf-8", "replace"))
            chunk = os.read(self.stream.fileno(), 4096)
            if chunk == b"":
                raise EOFError(self.buffer.decode("utf-8", "replace"))
            self.buffer += chunk
        line, _, self.buffer = self.buffer.partition(b"\n")
        if not line.strip():
            return None
        return json.loads(line.decode("utf-8"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", required=True)
    parser.add_argument("--extra-arg", action="append", default=[])
    parser.add_argument("--reason", required=True)
    parser.add_argument("--owner", default="ci")
    args = parser.parse_args()
    if not os.access(args.binary, os.X_OK):
        raise SystemExit("not executable: %s" % args.binary)

    command = [args.binary] + args.extra_arg
    proc = subprocess.Popen(
        command,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    stderr_box = []

    def drain():
        while True:
            chunk = os.read(proc.stderr.fileno(), 4096)
            if not chunk:
                break
            stderr_box.append(chunk)

    thread = threading.Thread(target=drain)
    thread.daemon = True
    thread.start()
    reader = LineReader(proc.stdout)
    hold_id = None
    released = False

    def stderr_text():
        return b"".join(stderr_box).decode("utf-8", "replace")

    def fail(message):
        err = stderr_text()
        if err:
            sys.stderr.write(err)
            if not err.endswith("\n"):
                sys.stderr.write("\n")
        raise SystemExit(message)

    def send(payload):
        proc.stdin.write((json.dumps(payload) + "\n").encode("utf-8"))
        proc.stdin.flush()

    def response(expected_id):
        deadline = time.time() + 10
        while True:
            remaining = deadline - time.time()
            if remaining <= 0:
                fail("timed out waiting for MCP id %s" % expected_id)
            try:
                message = reader.read_json(remaining)
            except (TimeoutError, EOFError) as error:
                fail("MCP id %s: %s" % (expected_id, error))
            if message is None:
                continue
            if message.get("id") == expected_id:
                return message

    def tool_payload(message, what):
        result = message.get("result")
        if not isinstance(result, dict):
            fail("%s: %s" % (what, json.dumps(message)))
        if result.get("isError"):
            fail("%s error: %s" % (what, json.dumps(result)))
        content = result.get("content") or []
        if not content or not isinstance(content[0], dict):
            fail("%s missing content: %s" % (what, json.dumps(result)))
        text = content[0].get("text") or ""
        try:
            return json.loads(text)
        except json.JSONDecodeError as error:
            fail("%s not JSON (%s): %s" % (what, error, text))

    try:
        send(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2025-11-25",
                    "capabilities": {},
                    "clientInfo": {"name": "ci-smoke", "version": "0.0.0"},
                },
            }
        )
        initialized = response(1)
        if "result" not in initialized:
            fail("initialize failed: %s" % json.dumps(initialized))
        send({"jsonrpc": "2.0", "method": "notifications/initialized"})

        send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        listed = response(2)
        tools = (listed.get("result") or {}).get("tools") or []
        names = sorted(tool.get("name") for tool in tools)
        expected = ["create_hold", "get_status", "release_hold", "renew_hold"]
        if names != expected:
            fail("tools %s, want %s" % (names, expected))
        release_tool = next(tool for tool in tools if tool.get("name") == "release_hold")
        properties = (release_tool.get("inputSchema") or {}).get("properties") or {}
        if "all" in properties:
            fail("release_hold schema has an all property")

        send(
            {
                "jsonrpc": "2.0",
                "id": 3,
                "method": "tools/call",
                "params": {"name": "get_status", "arguments": {}},
            }
        )
        before = tool_payload(response(3), "get_status")
        if before.get("effective", {}).get("keepingSystemAwake"):
            fail("daemon already keeping the system awake: %s" % json.dumps(before))

        send(
            {
                "jsonrpc": "2.0",
                "id": 4,
                "method": "tools/call",
                "params": {
                    "name": "create_hold",
                    "arguments": {
                        "owner": args.owner,
                        "reason": args.reason,
                        "mode": "duration",
                        "duration": "45s",
                        "lease": "30s",
                        "display": False,
                        "detach": False,
                    },
                },
            }
        )
        created = tool_payload(response(4), "create_hold")
        hold_id = (created.get("hold") or {}).get("id")
        if not hold_id:
            fail("create_hold returned no id: %s" % json.dumps(created))

        send(
            {
                "jsonrpc": "2.0",
                "id": 5,
                "method": "tools/call",
                "params": {"name": "get_status", "arguments": {}},
            }
        )
        live = tool_payload(response(5), "get_status after create")
        if not live.get("effective", {}).get("keepingSystemAwake"):
            fail("create_hold did not keep the system awake: %s" % json.dumps(live))
        if live.get("effective", {}).get("keepingDisplayAwake"):
            fail("no-display hold kept the display awake: %s" % json.dumps(live))
        reasons = [hold.get("reason") for hold in live.get("holds") or []]
        if args.reason not in reasons:
            fail("status missing %s: %s" % (args.reason, reasons))

        send(
            {
                "jsonrpc": "2.0",
                "id": 6,
                "method": "tools/call",
                "params": {"name": "renew_hold", "arguments": {"id": hold_id}},
            }
        )
        tool_payload(response(6), "renew_hold")

        send(
            {
                "jsonrpc": "2.0",
                "id": 7,
                "method": "tools/call",
                "params": {
                    "name": "release_hold",
                    "arguments": {"id": hold_id, "owner": args.owner},
                },
            }
        )
        released_doc = tool_payload(response(7), "release_hold")
        released_ids = released_doc.get("released") or []
        if hold_id not in released_ids:
            fail("release_hold did not return %s: %s" % (hold_id, json.dumps(released_doc)))
        released = True

        send(
            {
                "jsonrpc": "2.0",
                "id": 8,
                "method": "tools/call",
                "params": {"name": "get_status", "arguments": {}},
            }
        )
        after = tool_payload(response(8), "get_status after release")
        if after.get("effective", {}).get("keepingSystemAwake"):
            fail("system still awake after release: %s" % json.dumps(after))
        remaining = [hold.get("id") for hold in after.get("holds") or []]
        if hold_id in remaining:
            fail("hold %s still listed" % hold_id)

        proc.stdin.close()
        code = proc.wait(timeout=5)
        if code != 0:
            fail("MCP process exited %s" % code)
    except Exception:
        if hold_id and not released and proc.poll() is None:
            try:
                send(
                    {
                        "jsonrpc": "2.0",
                        "id": 99,
                        "method": "tools/call",
                        "params": {
                            "name": "release_hold",
                            "arguments": {"id": hold_id, "owner": args.owner},
                        },
                    }
                )
            except Exception:
                pass
        raise
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)

    print("mcp smoke ok: %s" % args.reason)


if __name__ == "__main__":
    main()
