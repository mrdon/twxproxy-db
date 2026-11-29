#!/usr/bin/env python3
"""Terminal client for the GUI checks (stdlib only): talks to the proxy's listen port.

    term.py --port 2300 --out DIR steps...

Steps (run in order; every byte received is also appended to DIR/all.bin):
    recv:SECONDS          read for SECONDS, save to DIR/NN-recv.bin
    send:TEXT             send TEXT (\\r, \\n, \\e escapes allowed)
    latency:N             N round trips: send 'P<i>\\r' and wait until it comes back through the
                          proxy from the fake server; writes DIR/latency.json (ms: min/median/p95/max)
    close                 close the connection
"""
import argparse
import json
import os
import socket
import statistics
import time


def unescape(s):
    return s.encode("latin-1").decode("unicode_escape").encode("latin-1")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=2300)
    ap.add_argument("--out", required=True)
    ap.add_argument("steps", nargs="+")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    s = socket.create_connection((a.host, a.port), timeout=10)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    allf = open(os.path.join(a.out, "all.bin"), "ab")
    for n, step in enumerate(a.steps):
        kind, _, arg = step.partition(":")
        if kind == "recv":
            end = time.time() + float(arg)
            buf = b""
            while True:
                left = end - time.time()
                if left <= 0:
                    break
                s.settimeout(left)
                try:
                    d = s.recv(65536)
                except socket.timeout:
                    break
                if not d:
                    break
                buf += d
            allf.write(buf)
            with open(os.path.join(a.out, "%02d-recv.bin" % n), "wb") as f:
                f.write(buf)
        elif kind == "send":
            data = unescape(arg)
            s.sendall(data)
            with open(os.path.join(a.out, "%02d-send.bin" % n), "wb") as f:
                f.write(data)
        elif kind == "latency":
            rtts = []
            s.settimeout(5)
            for i in range(int(arg)):
                tag = b"P%d\r" % i
                t0 = time.perf_counter()
                s.sendall(tag)
                buf = b""
                while tag not in buf:
                    d = s.recv(65536)
                    if not d:
                        raise SystemExit("connection closed during latency probe")
                    buf += d
                rtts.append((time.perf_counter() - t0) * 1000.0)
                allf.write(buf)
                time.sleep(0.02)
            rtts.sort()
            res = {"n": len(rtts), "min": rtts[0], "median": statistics.median(rtts),
                   "p95": rtts[int(len(rtts) * 0.95) - 1], "max": rtts[-1]}
            with open(os.path.join(a.out, "latency.json"), "w") as f:
                json.dump(res, f, indent=1)
            print("latency ms:", json.dumps(res))
        elif kind == "close":
            s.close()
            break
        else:
            raise SystemExit("bad step " + step)
    allf.close()


if __name__ == "__main__":
    main()
