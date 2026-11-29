"""Offline tests for tnclient.TelnetClient.settle_negotiation (local socket servers, no Docker stack needed).

  python3 -m pytest -q tests/harness/test_tnclient.py
"""
from __future__ import annotations

import socket
import threading
import time

from tnclient import DO, DONT, IAC, WILL, WONT, TelnetClient

BANNER = b'\r\nTWX Proxy Server v2.07\r\n' + bytes([IAC, DO, 246]) + b'\r\nPress $ to activate terminal menu\r\n'
WILLS = bytes([IAC, WILL, 3, IAC, WILL, 0, IAC, WILL, 1])


def serve(script):
    """Run `script(conn)` for the first connection on a local port; return (port, thread, got) where got
    collects the bytes the client sent."""
    srv = socket.socket()
    srv.bind(('127.0.0.1', 0))
    srv.listen(1)
    got = bytearray()

    def run():
        conn, _ = srv.accept()
        try:
            script(conn, got)
        finally:
            time.sleep(0.3)
            conn.close()
            srv.close()
    t = threading.Thread(target=run, daemon=True)
    t.start()
    return srv.getsockname()[1], t, got


def read_until(conn, got, needle, timeout=5.0):
    conn.settimeout(timeout)
    while needle not in got:
        d = conn.recv(100)
        if not d:
            break
        got += d


def proxy_like(delay):
    """Banner + DO 246; after the client's reply to it, wait `delay`, then WILL 3/0/1; then later output."""
    def script(conn, got):
        conn.sendall(BANNER)
        read_until(conn, got, bytes([IAC, WONT, 246]))
        time.sleep(delay)
        conn.sendall(WILLS)
        time.sleep(1.0)
        conn.sendall(b'LATER')
    return script


def test_waits_for_wills_after_reply_and_keeps_record_exact():
    port, t, got = serve(proxy_like(0.8))
    c = TelnetClient('127.0.0.1', port)
    t0 = time.time()
    res = c.settle_negotiation(timeout=5, quiet=0.2)       # quiet must not end it once DO 246 was seen
    dt = time.time() - t0
    assert res.startswith('negotiated'), res
    assert 0.7 < dt < 1.8, dt
    assert bytes(c.raw_received) == BANNER + WILLS            # nothing dropped, nothing later read
    assert bytes(c.raw_sent) == bytes([IAC, WONT, 246, IAC, DONT, 3, IAC, DONT, 0, IAC, DONT, 1])
    # read positions untouched: the banner is still there for the next expect
    assert c.expect_plain(rb'Press \$ to activate terminal menu', 2).startswith(b'\r\nTWX Proxy Server')
    assert c.expect(rb'LATER', 3).endswith(b'LATER')
    c.close()
    t.join(3)


def test_no_ayt_stops_after_quiet():
    def script(conn, got):
        conn.sendall(b'Welcome\r\n')
        time.sleep(2.0)
        conn.sendall(b'LATER')
    port, t, got = serve(script)
    c = TelnetClient('127.0.0.1', port)
    t0 = time.time()
    res = c.settle_negotiation(timeout=5, quiet=0.5)
    assert res.startswith('quiet'), res
    assert time.time() - t0 < 1.5
    assert bytes(c.raw_received) == b'Welcome\r\n'
    assert c.expect(rb'LATER', 3) == b'Welcome\r\nLATER'
    c.close()
    t.join(4)


def test_timeout_when_wills_never_come():
    def script(conn, got):
        conn.sendall(BANNER)
        read_until(conn, got, bytes([IAC, WONT, 246]))
        time.sleep(2.0)
    port, t, got = serve(script)
    c = TelnetClient('127.0.0.1', port)
    t0 = time.time()
    res = c.settle_negotiation(timeout=1.0, quiet=0.2)
    assert res.startswith('timeout'), res
    assert 0.9 < time.time() - t0 < 1.6
    assert bytes(c.raw_received) == BANNER
    c.close()
    t.join(4)
