"""Terminal side of the harness: RecClient (records keys + sync anchors) and replay helpers.

SYNC RULE (see README "Causal sync rules"). A key is sent only after the terminal has received
the output that preceded it in the recording. "That output" is identified by content, not by
byte counts or time (which differ between runs): every recorded key carries
    anchor  the last ANCHOR_LEN raw wire bytes the terminal had received (after the output had
            gone quiet), count = number of occurrences of the anchor that END at or after the
            end of the previous key's anchor match and at or before this key's send position.
Replay waits until the stream holds `count` such occurrences after the previous key's match end,
then sends the key; the end of the count-th occurrence becomes the new "previous end".
"""
from __future__ import annotations

import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '..', 'harness'))

import recfmt  # noqa: E402
from tnclient import ExpectTimeout, TelnetClient  # noqa: E402


class RecClient(TelnetClient):
    """TelnetClient that settles (no output for `idle` s) before every send and records the send."""

    def __init__(self, *a, idle: float = 0.5, **kw):
        super().__init__(*a, **kw)
        self.keys: list = []
        self.idle = idle
        self._prev = 0
        self._t0 = time.time()
        self.next_label = ''

    def settle(self) -> None:
        while self._pump(self.idle):
            pass

    def send(self, data, label: str | None = None) -> None:
        if isinstance(data, str):
            data = data.encode('latin-1')
        self.settle()
        pos = len(self.raw_received)
        anchor = bytes(self.raw_received[max(0, pos - recfmt.ANCHOR_LEN):pos])
        cnt = len(recfmt.count_ends(self.raw_received, anchor, self._prev, pos))
        lab = label if label is not None else self.next_label
        self.next_label = ''
        self.keys.append(recfmt.Key(len(self.keys), data, lab, anchor, cnt, pos, time.time() - self._t0))
        self._prev = pos
        super().send(data)

    def save(self, path, meta: dict) -> None:
        recfmt.save_terminal(path, meta, self.keys)


class ReplayStall(AssertionError):
    pass


def skip_to_end(c: TelnetClient) -> None:
    """Mark everything received so far as consumed for expect()/expect_plain()."""
    c._update_plain()
    c._plain_pos = len(c.plain)
    c._pos = len(c.received)


def wait_quiet(c: TelnetClient, idle: float = 0.5, timeout: float = 30.0) -> None:
    end = time.time() + timeout
    while time.time() < end and c._pump(idle):
        pass


def run_steps(c: TelnetClient, steps: list, out_dir: str | None) -> dict:
    """Injected interactions: [{"send": "$", "expect": "Main> ", "timeout": 10, "capture": "name"}].
    `send` and `expect` are both optional; `expect` is a regex on the ANSI-stripped stream and
    only matches output that arrives after the previous step. `capture` saves the matched output
    (plain text, latin-1 -> utf-8) as OUT/<capture>.txt and returns it in the result dict."""
    got = {}
    skip_to_end(c)
    for st in steps:
        if 'send' in st:
            c.send(st['send'].encode('latin-1').decode('unicode_escape').encode('latin-1')
                   if st.get('escape') else st['send'])
        if 'expect' in st:
            data = c.expect_plain(st['expect'], timeout=st.get('timeout', 15))
            if 'capture' in st:
                got[st['capture']] = data
                if out_dir:
                    with open(os.path.join(out_dir, st['capture'] + '.txt'), 'wb') as f:
                        f.write(data)
        if 'sleep' in st:
            time.sleep(st['sleep'])
    return got


def replay_keys(c: TelnetClient, keys: list, inject: dict | None = None, out_dir: str | None = None,
                key_timeout: float = 60.0, log=None) -> dict:
    """Replay recorded keys causally. `inject` maps key index (int, or "end") -> steps list;
    steps for index i run after the output preceding key i has arrived and before key i is sent.
    Returns captured injection results."""
    inject = {str(k): v for k, v in (inject or {}).items()}
    prev_end = 0
    captured = {}
    for i, k in enumerate(keys):
        deadline = time.time() + key_timeout
        while True:
            ends = recfmt.count_ends(c.raw_received, k.anchor, prev_end)
            if len(ends) >= k.count:
                break
            if c.closed or time.time() > deadline:
                tail = bytes(c.raw_received[prev_end:])[-300:]
                raise ReplayStall('key %d (%r, label %r): anchor %r x%d not seen after stream offset %d '
                                  '(%s); tail of terminal output: %r' % (
                                      i, k.data, k.label, k.anchor, k.count, prev_end,
                                      'connection closed' if c.closed else 'timeout', tail))
            c._pump(0.05)
        end = ends[k.count - 1]
        if str(i) in inject:
            wait_quiet(c, 0.3)
            captured.update(run_steps(c, inject[str(i)], out_dir))
            wait_quiet(c, 0.3)
            end = len(c.raw_received)
        if log:
            log('key %d %r %s' % (i, k.data, k.label))
        TelnetClient.send(c, k.data)
        prev_end = end
    if 'end' in inject:
        wait_quiet(c, 0.5)
        captured.update(run_steps(c, inject['end'], out_dir))
    return captured
