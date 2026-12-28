#!/usr/bin/env python3
"""Integration checks for the stdio recorder; run after `swift build`."""
import base64
import json
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

RECORDER = Path(__file__).resolve().parents[1] / ".build/debug/MCPRecorder"


class RecorderTests(unittest.TestCase):
    def test_demo_server_exchange(self):
        demo = RECORDER.parent / "MCPDemo"
        with tempfile.TemporaryDirectory() as directory:
            capture = Path(directory) / "capture.jsonl"
            request = {"jsonrpc": "2.0", "id": 1, "method": "initialize",
                       "params": {"protocolVersion": "2025-11-25", "capabilities": {},
                                  "clientInfo": {"name": "recorder-test", "version": "1"}}}
            result = subprocess.run(
                [str(RECORDER), "--log", str(capture), "--", str(demo), "2025-11-25"],
                input=(json.dumps(request) + "\n").encode(), capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            response = json.loads(result.stdout)
            self.assertEqual(response["id"], 1)
            self.assertEqual(response["result"]["protocolVersion"], "2025-11-25")
            events = [json.loads(line) for line in capture.read_text().splitlines()]
            self.assertEqual({event["direction"] for event in events},
                             {"client_to_server", "server_to_client"})

    def test_round_trip_and_existing_capture(self):
        with tempfile.TemporaryDirectory() as directory:
            capture = Path(directory) / "capture.jsonl"
            data = b'{"jsonrpc":"2.0","method":"test"}\n' + bytes(range(256)) * 300
            command = [str(RECORDER), "--log", str(capture), "--", "/bin/cat"]
            result = subprocess.run(command, input=data, capture_output=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, data)
            events = [json.loads(line) for line in capture.read_text().splitlines()]
            for direction in ("client_to_server", "server_to_client"):
                observed = b"".join(base64.b64decode(event["dataBase64"])
                                    for event in events if event["direction"] == direction)
                self.assertEqual(observed, data)
            self.assertEqual(stat.S_IMODE(capture.stat().st_mode), 0o600)
            before = capture.read_bytes()
            retry = subprocess.run(command, input=b"x", capture_output=True, timeout=5)
            self.assertNotEqual(retry.returncode, 0)
            self.assertEqual(retry.stdout, b"")
            self.assertEqual(capture.read_bytes(), before)

    def test_server_exit_and_stderr(self):
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(
                [str(RECORDER), "--log", str(Path(directory) / "capture"), "--",
                 "/bin/sh", "-c", "printf error >&2; exit 7"],
                input=b"", capture_output=True, timeout=5)
            self.assertEqual(result.returncode, 7)
            self.assertEqual(result.stderr, b"error")
            self.assertEqual(result.stdout, b"")


if __name__ == "__main__":
    unittest.main()
