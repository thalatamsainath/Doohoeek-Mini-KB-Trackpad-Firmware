#!/usr/bin/env python3
"""Local web server for K31 Studio (http://127.0.0.1:8765).

Serves index.html and forwards /api/* requests to the compiled macOS
CoreBluetooth helper ./k31_ble_bridge so any browser works (Safari, Chrome, etc.).
"""

from __future__ import annotations

import json
import pathlib
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = pathlib.Path(__file__).resolve().parent
BRIDGE = HERE / "k31_ble_bridge"
INDEX_HTML = HERE / "index.html"
PORT = 8765

BLE_LOCK = threading.Lock()


def run_bridge(args: list[str], timeout: int = 20) -> tuple[int, dict]:
    if not BRIDGE.exists():
        return 500, {"ok": False, "error": f"Missing binary: {BRIDGE}"}
    with BLE_LOCK:
        try:
            proc = subprocess.run(
                [str(BRIDGE)] + args,
                capture_output=True,
                text=True,
                timeout=timeout,
            )
        except subprocess.TimeoutExpired:
            return 504, {"ok": False, "error": "BLE command timed out"}
        out = proc.stdout.strip().splitlines()
        if out:
            try:
                data = json.loads(out[-1])
                return (200 if data.get("ok") else 502), data
            except json.JSONDecodeError:
                pass
        return 502, {
            "ok": False,
            "error": proc.stderr.strip() or proc.stdout.strip() or f"Bridge exited {proc.returncode}",
        }


class Handler(BaseHTTPRequestHandler):
    def _send_json(self, status: int, payload: dict) -> None:
        raw = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(raw)

    def _read_json(self) -> dict:
        ln = int(self.headers.get("Content-Length", "0"))
        if ln <= 0:
            return {}
        return json.loads(self.rfile.read(ln).decode("utf-8"))

    def do_GET(self) -> None:  # noqa: N802
        if self.path in ("/", "/index.html"):
            html = INDEX_HTML.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            self.wfile.write(html)
            return
        if self.path == "/api/read":
            code, data = run_bridge(["--read-all"])
            self._send_json(code, data)
            return
        self._send_json(404, {"ok": False, "error": "Not found"})

    def do_POST(self) -> None:  # noqa: N802
        try:
            body = self._read_json()
        except Exception as exc:
            self._send_json(400, {"ok": False, "error": f"Invalid JSON: {exc}"})
            return

        if self.path == "/api/apply":
            cfg_hex = str(body.get("config_hex", "")).strip()
            if len(cfg_hex) not in (188, 124):
                self._send_json(400, {"ok": False, "error": "config_hex must be 94 bytes (188 hex chars) for v7 or 62 bytes (124 hex chars) for v6"})
                return
            code, data = run_bridge(["--write-config", cfg_hex])
            self._send_json(code, data)
            return

        if self.path == "/api/save":
            code, data = run_bridge(["--save"])
            self._send_json(code, data)
            return

        if self.path == "/api/reset":
            code, data = run_bridge(["--reset"])
            self._send_json(code, data)
            return

        if self.path == "/api/rollback":
            exp_rev = str(body.get("expected_rev", "K31_DEUK_02")).strip()
            exp_sum = str(body.get("expected_sum16", "0xD0F3")).strip()
            code, data = run_bridge(
                ["--rollback", "--expected-rev", exp_rev, "--expected-sum16", exp_sum],
                timeout=35,
            )
            self._send_json(code, data)
            return

        if self.path == "/api/channel":
            try:
                ch = int(body.get("channel", -1))
            except (TypeError, ValueError):
                ch = -1
            if ch not in (0, 1, 2):
                self._send_json(400, {"ok": False, "error": "channel must be 0, 1, or 2"})
                return
            code, data = run_bridge(["--channel", str(ch)])
            self._send_json(code, data)
            return

        self._send_json(404, {"ok": False, "error": "Not found"})

    def log_message(self, fmt: str, *args) -> None:
        print(f"[K31 Studio] {fmt % args}")


def main() -> None:
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"K31 Studio running at http://127.0.0.1:{PORT}")
    print("Press Ctrl+C to stop.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
