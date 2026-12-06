#!/usr/bin/env python3
"""tests/fake_kapitsa.py — a Kapitsa control-socket-shaped server for tests.

One copy for the suite: the tests need a server that answers on a REAL Unix
socket, because the shape that matters is protocol 1 over HTTP/AF_UNIX —
stubbing the transport would stub the thing under test. Nothing here touches
a real Kapitsa or the real $KAPITSA_HOME.

The shape (docs/control-socket.md, protocol 1):
  GET  /status   200 with the identity + state + engine block
  GET  /models   200 with downloaded models
  POST /stop     202, then the process exits 0 and removes its socket
  anything else  404

Flags:
  --socket PATH     where to listen (the test points KAPI_SOCKET at it)
  --state STATE     the state /status reports (default: ready)
  --model NAME      the model id /status reports (default: qwen3.6-35b-a3b)
  --stop-after N    exit by itself N seconds after a POST /stop (default 0:
                    the handler exits at once, like the real instance)
"""

from __future__ import annotations

import argparse
import http.server
import json
import os
import socketserver
import sys
import threading


class UnixServer(socketserver.UnixStreamServer):
    allow_reuse_address = True


STATUS = {
    "protocol": 1,
    "instance_id": "default",
    "run_id": "fake0000fake0000",
    "name": "default",
    "pid": 424242,
    "version": "0.24.0-fake",
    "started_at": "2026-12-01T00:00:00Z",
    "lifecycle": "keep_running",
    "state": "ready",
    "api_url": "http://127.0.0.1:8000",
    "model": {"id": "qwen3.6-35b-a3b", "context_length": 262144, "slots": 2},
    "config": {"model": "35b", "port": 8000, "context": "256k", "slots": 2},
    "tick_ms": 1000,
    "last_event_id": "fake0000fake0000.7",
    "requests": [
        {"request_id": "req-1", "api": "openai", "client": "pi", "phase": "writing",
         "prompt_tokens": 1000, "cached_tokens": 512, "completion_tokens": 42,
         "elapsed_ms": 1000, "tokens_per_second": 42.0}
    ],
    "engine": {
        "memory": {"budget_bytes": 40 * 2**30, "allocated_bytes": 30 * 2**30,
                   "weights_bytes": 18 * 2**30, "kv_bytes": 10 * 2**30},
        "slots": [{"index": 0, "busy": True, "tokens": 1042, "request_id": "req-1"},
                  {"index": 1, "busy": False, "tokens": 0}],
        "cache": {"ram": {"entries": 1, "bytes": 2**30, "hits": 3, "hit_tokens": 900},
                  "ssd": {"entries": 2, "bytes": 4 * 2**30, "limit_bytes": 32 * 2**30,
                          "read_bytes": 0, "written_bytes": 2**30, "hits": 1,
                          "hit_tokens": 300}},
        "drafts": {"cycles": 100, "tokens": 260},
    },
}

MODELS = {
    "models": [
        {"name": "qwen3.6-35b-a3b", "title": "Qwen3.6 35B-A3B", "variant": "4bit",
         "bytes": 22 * 2**30, "includes": ["drafter"], "current": True,
         "up_to_date": True, "fits": "fits"},
        {"name": "qwen3.8-27b", "title": "Qwen3.8 27B", "variant": "4bit",
         "bytes": 20 * 2**30, "includes": [], "current": False,
         "up_to_date": False, "fits": "no_drafter"},
    ]
}


def make_handler(options):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):  # silence
            pass

        def _send(self, code, obj):
            body = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            route = self.path.split("?", 1)[0]
            if route == "/status":
                self._send(200, STATUS)
            elif route == "/models":
                self._send(200, MODELS)
            else:
                self._send(404, {"error": "not_found"})

        def do_POST(self):
            route = self.path.split("?", 1)[0]
            if route == "/stop":
                self._send(202, {"stopping": True})
                threading.Thread(target=self._exit, daemon=True).start()
            else:
                self._send(404, {"error": "not_found"})

        def _exit(self):
            try:
                os.unlink(options.socket)
            except OSError:
                pass
            os._exit(0)

    return Handler


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--socket", required=True)
    parser.add_argument("--state", default="ready")
    parser.add_argument("--model", default="qwen3.6-35b-a3b")
    args = parser.parse_args()

    STATUS["state"] = args.state
    if STATUS["model"]:
        STATUS["model"]["id"] = args.model

    try:
        os.unlink(args.socket)
    except OSError:
        pass
    server = UnixServer(args.socket, make_handler(args))
    os.chmod(args.socket, 0o600)
    print(f"fake_kapitsa: listening on {args.socket}", flush=True)
    server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
