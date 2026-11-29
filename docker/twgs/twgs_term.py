"""Minimal telnet terminal for driving TWGS (stdlib only; the image must not depend on tests/).

Used by tedit.py (admin port 2003 and game port 23) and by the scenario
proofs. Same expect-driven style as twgs_admin.py: every wait is a regex with
a timeout and fails loudly with the unconsumed tail.

TWGS facts encoded here (see README.md / TEDIT.md):
- One connection at a time across ports 23 and 2003 ("Game server is
  currently full."): connect() retries, close() waits so the node is freed.
- Every new connection gets NUL + IAC DO 0xF6 and must answer before prompts
  appear; all options are refused.
"""
import re
import socket
import time

IAC, DONT, DO, WONT, WILL, SB, SE = 255, 254, 253, 252, 251, 250, 240
ANSI = re.compile(rb'\x1b\[[0-9;?]*[A-Za-z]')


class ExpectTimeout(AssertionError):
    pass


class Term:
    def __init__(self, host='127.0.0.1', port=23, wait_free=90, log=None):
        self.log = log                      # optional file object: plain transcript
        self.text = ''                      # plain text received, ANSI/telnet removed
        self.pos = 0                        # consumed up to here
        self.closed = False
        self._pend = b''
        self._pend_txt = b''
        deadline = time.time() + wait_free
        while True:
            self.sock = socket.create_connection((host, port), timeout=10)
            self._pump(4)
            if 'currently full' not in self.text:
                break
            self.sock.close()
            self.text, self.pos = '', 0
            if time.time() > deadline:
                raise RuntimeError('TWGS: server full (another session is open)')
            time.sleep(2)

    # -- wire -------------------------------------------------------------
    def _pump(self, timeout):
        if self.closed:
            return False
        self.sock.settimeout(max(timeout, 0.01))
        try:
            data = self.sock.recv(65536)
        except socket.timeout:
            return False
        except OSError:
            data = b''
        if not data:
            self.closed = True
            return False
        data = self._pend + data
        self._pend = b''
        data = getattr(self, '_pend_txt', b'') + data
        self._pend_txt = b''
        out = bytearray()
        i, n = 0, len(data)
        while i < n:
            b = data[i]
            if b != IAC:
                out.append(b)
                i += 1
                continue
            if i + 1 >= n:
                self._pend = data[i:]
                break
            c = data[i + 1]
            if c == IAC:
                out.append(IAC)
                i += 2
            elif c in (DO, DONT, WILL, WONT):
                if i + 2 >= n:
                    self._pend = data[i:]
                    break
                o = data[i + 2]
                if c == DO:
                    self.sock.sendall(bytes([IAC, WONT, o]))
                elif c == WILL:
                    self.sock.sendall(bytes([IAC, DONT, o]))
                i += 3
            elif c == SB:
                j = data.find(bytes([IAC, SE]), i)
                if j < 0:
                    self._pend = data[i:]
                    break
                i = j + 2
            else:
                i += 2
        raw = bytes(out).replace(b'\x00', b'')
        # hold back an incomplete ANSI escape sequence until the rest arrives
        esc = raw.rfind(b'\x1b')
        if esc >= 0 and not re.match(rb'\x1b\[[0-9;?]*[A-Za-z]', raw[esc:]):
            self._pend_txt = raw[esc:]
            raw = raw[:esc]
        else:
            self._pend_txt = b''
        txt = ANSI.sub(b'', raw).decode('cp437').replace('\r\n', '\n').replace('\r', '\n')
        self.text += txt
        if self.log and txt:
            self.log.write(txt)
            self.log.flush()
        return True

    def send(self, s):
        self.sock.sendall(s.encode('latin-1').replace(b'\xff', b'\xff\xff'))
        if self.log:
            self.log.write('\n<<< %r\n' % s)

    # -- expect -----------------------------------------------------------
    def expect(self, pattern, timeout=30):
        """Wait for regex (str) in unconsumed text; return text up to and including the match."""
        rx = re.compile(pattern, re.S)
        deadline = time.time() + timeout
        while True:
            m = rx.search(self.text, self.pos)
            if m:
                out = self.text[self.pos:m.end()]
                self.pos = m.end()
                return out
            left = deadline - time.time()
            if left <= 0 or self.closed:
                why = 'connection closed' if self.closed else 'timeout after %ds' % timeout
                raise ExpectTimeout('%s waiting for %r. Unconsumed tail:\n%s' % (why, pattern, self.text[self.pos:][-700:]))
            self._pump(min(left, 1.0))

    def expect_any(self, patterns, timeout=30):
        """Wait for the first of several regexes; return (index, text up to match)."""
        rxs = [re.compile(p, re.S) for p in patterns]
        deadline = time.time() + timeout
        while True:
            best = None
            for i, rx in enumerate(rxs):
                m = rx.search(self.text, self.pos)
                if m and (best is None or m.end() < best[1].end()):
                    best = (i, m)
            if best:
                out = self.text[self.pos:best[1].end()]
                self.pos = best[1].end()
                return best[0], out
            left = deadline - time.time()
            if left <= 0 or self.closed:
                why = 'connection closed' if self.closed else 'timeout after %ds' % timeout
                raise ExpectTimeout('%s waiting for any of %r. Unconsumed tail:\n%s' % (why, patterns, self.text[self.pos:][-700:]))
            self._pump(min(left, 1.0))

    def read_idle(self, idle=1.0, timeout=20):
        """Read until quiet for `idle` seconds; return the new text."""
        end = time.time() + timeout
        while time.time() < end and self._pump(idle):
            pass
        out = self.text[self.pos:]
        self.pos = len(self.text)
        return out

    def close(self, settle=3.0):
        try:
            self.sock.close()
        finally:
            self.closed = True
            time.sleep(settle)   # let TWGS free its single node
