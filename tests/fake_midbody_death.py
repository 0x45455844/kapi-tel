#!/usr/bin/env python3
"""fake_midbody_death.py — a Kapitsa that dies mid-response (R1-F1's fixture).

Answers the discovery and config /status polls in full, takes POST /stop, then
on the NEXT /status poll sends the response headers with a large Content-Length
and part of the body, and os._exit()s — the client's read() comes up short and
raises http.client.IncompleteRead, an HTTPException, NOT an OSError: the exact
mid-exit state restart's stop-wait loop waits for. The plain fake_kapitsa.py
cannot produce this deterministically (a clean exit removes the socket before
the poll), which is why the flake hid.

  fake_midbody_death.py --socket PATH [--model M --port P]
                        [--die-on-poll N] [--status-protocol N]

--die-on-poll N (default 3): the Nth /status poll sends headers with a large
Content-Length, part of a body, and os._exit()s — polls before it answer in
full. --status-protocol N (default 1): the protocol field the full answers
carry; 0 makes a live_instance() read skip the socket instead of accepting it
(the ready-wait-loop test plants the death on a poll AFTER the skip).
"""

from __future__ import annotations

import argparse
import json
import os
import socket
import sys


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--socket", required=True)
    parser.add_argument("--model", default="midbody-model")
    parser.add_argument("--port", default="8013")
    parser.add_argument("--die-on-poll", type=int, default=3)
    parser.add_argument("--status-protocol", type=int, default=1)
    args = parser.parse_args()

    try:
        os.unlink(args.socket)
    except FileNotFoundError:
        pass
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(args.socket)
    srv.listen(4)
    print(f"fake_midbody_death: listening on {args.socket}", file=sys.stderr)

    config = {"model": args.model, "port": int(args.port),
              "context": "128k", "slots": 1}
    polls = 0
    while True:
        conn, _ = srv.accept()
        try:
            head = b""
            while b"\r\n\r\n" not in head:
                chunk = conn.recv(65536)
                if not chunk:
                    break
                head += chunk
            first = head.split(b"\r\n", 1)[0].decode(errors="replace")
            if first.startswith("GET /status"):
                polls += 1
                if polls < args.die_on_poll:  # full answers until the kill
                    body = json.dumps({"protocol": args.status_protocol,
                                       "state": "ready",
                                       "config": config}).encode()
                    conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                                 b"Content-Length: " + str(len(body)).encode()
                                 + b"\r\nConnection: close\r\n\r\n" + body)
                else:  # the wait loop's poll: headers, part of a body, DEATH
                    conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                                 b"Content-Length: 4096\r\nConnection: close\r\n\r\n"
                                 b'{"protocol":1,"partial":')
                    os._exit(0)  # no cleanup, no FIN from a graceful close
            elif first.startswith("POST /stop"):
                body = b'{"ok":true}'
                conn.sendall(b"HTTP/1.1 202 Accepted\r\nContent-Type: application/json\r\n"
                             b"Content-Length: " + str(len(body)).encode()
                             + b"\r\nConnection: close\r\n\r\n" + body)
            else:
                conn.sendall(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n"
                             b"Connection: close\r\n\r\n")
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main())