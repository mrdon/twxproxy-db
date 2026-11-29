"""Minimal raw telnet client for the test harness (stdlib only).

Records every byte in both directions so transcripts can be saved and
compared. Works against TWGS directly, the original TWX Proxy (oracle) and
the port. No telnetlib (removed in Python 3.13) and no pexpect dependency,
so it also runs natively on macOS/Windows CI runners.
"""
from __future__ import annotations

import re
import socket
import time

IAC, DONT, DO, WONT, WILL, SB, SE = 255, 254, 253, 252, 251, 250, 240

ANSI_RE = re.compile(rb'\x1b\[[0-9;?]*[A-Za-z]')


def strip_ansi(data: bytes) -> bytes:
    return ANSI_RE.sub(b'', data)


def to_text(data: bytes) -> str:
    """Printable view of server output: ANSI removed, CP437 decoded."""
    return strip_ansi(data).replace(b'\x00', b'').decode('cp437').replace('\r\n', '\n').replace('\r', '\n')


class ExpectTimeout(AssertionError):
    pass


class TelnetClient:
    """A terminal: connects, answers telnet negotiation, sends keys, expects patterns.

    `received` holds all application bytes (telnet commands removed);
    `raw_received` / `raw_sent` hold the exact wire bytes.
    """

    def __init__(self, host: str, port: int, connect_timeout: float = 30.0, refuse_options: bool = True):
        self.raw_received = bytearray()
        self.raw_sent = bytearray()
        self.received = bytearray()
        self._pos = 0          # start of unconsumed data in self.received
        self.plain = bytearray()   # `received` with ANSI escape sequences removed
        self._plain_pos = 0
        self._plain_src = 0    # how much of self.received has been stripped into self.plain
        self._pending = b''    # incomplete telnet sequence carried between reads
        self.refuse_options = refuse_options
        self.options_received: list[tuple[int, int]] = []   # (DO|DONT|WILL|WONT, option) in arrival order
        self.closed = False
        deadline = time.time() + connect_timeout
        while True:
            try:
                self.sock = socket.create_connection((host, port), timeout=5)
                break
            except OSError:
                if time.time() > deadline:
                    raise
                time.sleep(0.5)

    # -- wire ---------------------------------------------------------------
    def _send_raw(self, data: bytes) -> None:
        self.raw_sent += data
        self.sock.sendall(data)

    def send(self, data: bytes | str) -> None:
        if isinstance(data, str):
            data = data.encode('latin-1')
        self._send_raw(data.replace(b'\xff', b'\xff\xff'))

    def _pump(self, timeout: float) -> bool:
        """Read once; return False on timeout or EOF."""
        if self.closed:
            return False
        self.sock.settimeout(max(timeout, 0.01))
        try:
            data = self.sock.recv(65536)
        except socket.timeout:
            return False
        except OSError:
            self.closed = True
            return False
        if not data:
            self.closed = True
            return False
        self.raw_received += data
        self._feed(self._pending + data)
        return True

    def _feed(self, data: bytes) -> None:
        self._pending = b''
        i, n = 0, len(data)
        while i < n:
            b = data[i]
            if b != IAC:
                j = data.find(b'\xff', i)
                if j < 0:
                    j = n
                self.received += data[i:j]
                i = j
                continue
            if i + 1 >= n:
                self._pending = data[i:]
                return
            cmd = data[i + 1]
            if cmd == IAC:
                self.received.append(IAC)
                i += 2
            elif cmd in (DO, DONT, WILL, WONT):
                if i + 2 >= n:
                    self._pending = data[i:]
                    return
                opt = data[i + 2]
                self.options_received.append((cmd, opt))
                if self.refuse_options:
                    if cmd == DO:
                        self._send_raw(bytes([IAC, WONT, opt]))
                    elif cmd == WILL:
                        self._send_raw(bytes([IAC, DONT, opt]))
                i += 3
            elif cmd == SB:
                j = data.find(bytes([IAC, SE]), i)
                if j < 0:
                    self._pending = data[i:]
                    return
                i = j + 2
            else:
                i += 2

    def _update_plain(self) -> None:
        chunk = bytes(self.received[self._plain_src:])
        # Hold back an incomplete escape sequence at the end of the chunk.
        cut = len(chunk)
        esc = chunk.rfind(b'\x1b')
        if esc >= 0 and not ANSI_RE.match(chunk, esc):
            cut = esc
        self.plain += strip_ansi(chunk[:cut])
        self._plain_src += cut

    def expect_plain(self, pattern: bytes | str, timeout: float = 30.0) -> bytes:
        """Like expect(), but matches against the ANSI-stripped stream.

        Keeps its own read position; do not mix with expect()/read_idle() on
        the same stretch of output.
        """
        if isinstance(pattern, str):
            pattern = pattern.encode('latin-1')
        rx = re.compile(pattern, re.S)
        deadline = time.time() + timeout
        while True:
            self._update_plain()
            m = rx.search(self.plain, self._plain_pos)
            if m:
                out = bytes(self.plain[self._plain_pos:m.end()])
                self._plain_pos = m.end()
                self._pos = len(self.received)
                return out
            left = deadline - time.time()
            if left <= 0 or self.closed:
                tail = bytes(self.plain[self._plain_pos:]).decode('cp437')[-600:]
                why = 'connection closed' if self.closed else 'timeout after %.0fs' % timeout
                raise ExpectTimeout('%s waiting for %r. Unconsumed tail:\n%s' % (why, pattern, tail))
            self._pump(min(left, 1.0))

    # -- expect -------------------------------------------------------------
    def expect(self, pattern: bytes | str, timeout: float = 30.0) -> bytes:
        """Wait for a regex in the unconsumed output; return everything up to and including the match."""
        if isinstance(pattern, str):
            pattern = pattern.encode('latin-1')
        rx = re.compile(pattern, re.S)
        deadline = time.time() + timeout
        while True:
            m = rx.search(self.received, self._pos)
            if m:
                out = bytes(self.received[self._pos:m.end()])
                self._pos = m.end()
                return out
            left = deadline - time.time()
            if left <= 0 or self.closed:
                tail = to_text(bytes(self.received[self._pos:]))[-600:]
                why = 'connection closed' if self.closed else 'timeout after %.0fs' % timeout
                raise ExpectTimeout('%s waiting for %r. Unconsumed tail:\n%s' % (why, pattern, tail))
            self._pump(min(left, 1.0))

    def read_idle(self, idle: float = 1.0, timeout: float = 30.0) -> bytes:
        """Read until nothing has arrived for `idle` seconds; return the new output."""
        deadline = time.time() + timeout
        while time.time() < deadline and not self.closed:
            if not self._pump(idle):
                break
        out = bytes(self.received[self._pos:])
        self._pos = len(self.received)
        self._update_plain()
        self._plain_pos = len(self.plain)
        return out

    # -- connect-time negotiation -------------------------------------------
    PROXY_AYT = 246                  # TWX Proxy sends IAC DO 246 when a terminal connects (TCP.pas, ClientConnect)
    PROXY_AYT_WILLS = (3, 0, 1)      # ... and IAC WILL 3, WILL 0, WILL 1 once the terminal answered it (ProcessTelnet)

    def settle_negotiation(self, timeout: float = 10.0, quiet: float = 2.0) -> str:
        """Finish TWX Proxy's connect-time telnet exchange, so where its bytes land no longer depends on timing.

        Reads (answering options as usual) until IAC WILL 3, WILL 0 and WILL 1 have all arrived after the
        proxy's IAC DO 246 (our reply to the DO is sent by the read that parsed it). Without an IAC DO 246
        (a server that does not negotiate like TWX Proxy, or refuse_options=False, so no reply goes out) it
        stops after `quiet` seconds of silence instead. Never longer than `timeout`; never raises.

        Read positions are not moved: everything that arrived stays unconsumed for the next expect*()/
        read_idle(), and the bytes are in raw_received/raw_sent as always (a caller recording steps by slicing
        those sees them in the step that called this). Returns a short description of the outcome.
        """
        deadline = time.time() + timeout
        seen_ayt = False
        while True:
            ops = self.options_received
            k = next((j for j, op in enumerate(ops) if op == (DO, self.PROXY_AYT)), None)
            if k is not None:
                seen_ayt = True
                if self.refuse_options and all((WILL, o) in ops[k + 1:] for o in self.PROXY_AYT_WILLS):
                    return 'negotiated: DO %d answered, WILL %s received' % (
                        self.PROXY_AYT, '/'.join(map(str, self.PROXY_AYT_WILLS)))
            left = deadline - time.time()
            if left <= 0 or self.closed:
                return '%s while waiting (DO %d %s)' % ('connection closed' if self.closed else 'timeout',
                                                        self.PROXY_AYT, 'seen' if seen_ayt else 'not seen')
            if seen_ayt and self.refuse_options:
                self._pump(min(left, 1.0))
            elif not self._pump(min(left, quiet)) and not self.closed:
                return 'quiet for %.1fs without DO %d' % (quiet, self.PROXY_AYT)

    def close(self) -> None:
        self.closed = True
        try:
            self.sock.close()
        except OSError:
            pass

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
