#!/usr/bin/env python3
"""Trivial fake game server for the GUI checks (stdlib only).

    fake_server.py [--port 2002] [--log FILE]

Accepts connections on 127.0.0.1:PORT, sends a banner line, then echoes every chunk it receives
prefixed by 'ECHO:' (lines) -- except chunks that start with 'P', which are echoed back unchanged
at once (latency probes). Everything received is appended to --log.
"""
import argparse
import socket
import threading

BANNER = b"FAKE GAME SERVER READY\r\n"


def handle(conn, log):
    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    conn.sendall(BANNER)
    while True:
        data = conn.recv(4096)
        if not data:
            break
        if log:
            with open(log, "ab") as f:
                f.write(data)
        if data.startswith(b"P"):
            conn.sendall(data)
        else:
            conn.sendall(b"ECHO:" + data)
    conn.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=2002)
    ap.add_argument("--log")
    a = ap.parse_args()
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", a.port))
    s.listen(5)
    while True:
        c, _ = s.accept()
        threading.Thread(target=handle, args=(c, a.log), daemon=True).start()


if __name__ == "__main__":
    main()
