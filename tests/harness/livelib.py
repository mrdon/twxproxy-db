"""Scripted live session for T7 (make verify-headless): the SAME steps run through the oracle (original TWX
under Wine) and through the port (twxpd), each against a freshly reset TWGS. Stdlib only.

`Session` wraps a TelnetClient and records every step: what was sent, the exact raw bytes that came back
(both directions are also kept whole), and an error if the step failed. A failed step never stops the run:
the session tries to get back to a known prompt and carries on, so one failure does not hide the rest.

Nothing here knows which proxy it is talking to. The only per-side input is host:port.
"""
from __future__ import annotations

import base64
import json
import re
import sys
import time
from pathlib import Path

import twgame
from tnclient import ExpectTimeout, TelnetClient, strip_ansi, to_text

BANNER_END = rb'Press \$ to activate terminal menu'
CMD_PROMPT = rb'Command \[TL=[^\]]*\]:\[(\d+)\] \(\?=Help\)\? : '
COMP_PROMPT = rb'Computer command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? '
MENU_PROMPT = {'main': rb'Main> ', 'data': rb'Data> ', 'script': rb'Script> ', 'port': rb'Port> ', 'setup': rb'Setup> '}
MENU_KEY = {'data': 'd', 'script': 's', 'port': 'p', 'setup': 't'}
ANY_MENU = rb'(Main|Data|Script|Port|Setup)> '


class StepFailed(Exception):
    pass


class Session:
    def __init__(self, host: str, port: int, outdir: Path):
        self.out = outdir
        self.host, self.port = host, port
        self.c: TelnetClient | None = None
        self.steps: list[dict] = []
        self.facts: dict = {}
        self.dead = False
        self.t0 = time.time()
        self._cur: dict | None = None

    # -- step bookkeeping ----------------------------------------------------
    def connect(self):
        self.c = TelnetClient(self.host, self.port)

    def run(self, name: str, fn, *a, optional_dead=False, **kw):
        """Run `fn` as a named step. Returns fn's result or None on failure."""
        c = self.c
        st = {'id': len(self.steps), 'name': name, 'error': None, 't': round(time.time() - self.t0, 1)}
        if self.dead:
            st.update(skipped='connection to the proxy is gone', sent='', raw='', text='')
            self.steps.append(st)
            return None
        r0, s0 = len(c.raw_received), len(c.raw_sent)
        res = None
        try:
            res = fn(*a, **kw)
        except ExpectTimeout as e:
            st['error'] = 'ExpectTimeout: ' + str(e)[:1500]
        except AssertionError as e:
            st['error'] = 'AssertionError: ' + str(e)[:1500]
        except (OSError, ValueError, KeyError, IndexError, StepFailed) as e:
            st['error'] = '%s: %s' % (type(e).__name__, str(e)[:1500])
        if c.closed:
            self.dead = True
            st['connection_closed'] = True
        st['raw'] = bytes(c.raw_received[r0:])
        st['sent'] = bytes(c.raw_sent[s0:])
        st['text'] = to_text(st['raw'])
        self.steps.append(st)
        print('  [%3d] %-28s %5.1fs %s' % (st['id'], name, time.time() - self.t0 - st['t'], ('ERR ' + st['error'].splitlines()[0][:100]) if st['error'] else 'ok'), file=sys.stderr, flush=True)
        if st['error'] and not self.dead:
            self.recover()
        return res

    def recover(self):
        """Best effort after a failed step: drain, and leave any proxy menu without ever pressing a
        key that the game would read as a command."""
        c = self.c
        for _ in range(4):
            tail = strip_ansi(bytes(c.received[-300:]))
            c.read_idle(1.5, timeout=8)
            tail = strip_ansi(bytes(c.received[-300:]))
            m = re.search(rb'(Main|Data|Script|Port|Setup|Load Script|Sector|Explored|Figs|Planets)> $', tail.rstrip(b' ') + b' ') or \
                re.search(rb'(Main|Data|Script|Port|Setup)> ', tail[-40:])
            if m and not tail.rstrip().endswith(b'(?=Help)? :'):
                c.send('q')
                continue
            break
        c.read_idle(1.0, timeout=5)

    def note(self, **kw):
        self.facts.update(kw)

    # -- low-level helpers -----------------------------------------------------
    def send_expect(self, keys, pattern, timeout=15.0) -> str:
        self.c.read_idle(0.25, timeout=3)          # a late duplicate prompt must not satisfy the next expect
        self.c.send(keys)
        return to_text(self.c.expect_plain(pattern, timeout))

    def save(self):
        d = self.out
        d.mkdir(parents=True, exist_ok=True)
        c = self.c
        if c is not None:
            (d / 'terminal.recv.raw').write_bytes(bytes(c.raw_received))
            (d / 'terminal.sent.raw').write_bytes(bytes(c.raw_sent))
            (d / 'terminal.transcript.txt').write_text(to_text(bytes(c.received)), encoding='utf-8')
        steps = []
        lines = []
        for st in self.steps:
            e = dict(st)
            e['raw'] = base64.b64encode(st.get('raw') or b'').decode()       # skipped steps carry '' instead of bytes
            e['sent'] = base64.b64encode(st.get('sent') or b'').decode()
            steps.append(e)
            lines.append('=' * 78)
            lines.append('STEP %d  %s   (t=%ss)%s' % (st['id'], st['name'], st['t'],
                                                     '   ERROR: ' + st['error'] if st.get('error') else ''))
            lines.append('SENT: %r' % st.get('sent', b'').decode('latin-1'))
            lines.append('-' * 78)
            lines.append(st.get('text', ''))
        (d / 'steps.json').write_text(json.dumps({'facts': self.facts, 'steps': steps}, indent=1, default=str) + '\n')
        (d / 'readable.txt').write_text('\n'.join(lines) + '\n', encoding='utf-8', errors='replace')


# ---------------------------------------------------------------------------
# proxy menu helpers (menu state is global to the proxy: always leave menus)
# ---------------------------------------------------------------------------
def menu_open(c: TelnetClient):
    c.send('$')
    c.expect_plain(rb'Main> ', 10)


def menu_close_to_game(c: TelnetClient, levels: int):
    for _ in range(levels):
        c.send('q')
    c.expect_plain(CMD_PROMPT, 10)


def menu_close_offline(c: TelnetClient, levels: int):
    """Not connected to a game: closing the last level prints nothing; flush a CR to detect."""
    for _ in range(levels):
        c.send('q')
    time.sleep(0.5)
    c.read_idle(0.8, timeout=5)


def help_keys(menu_text: str) -> list[str]:
    """Keys offered by a proxy menu, from its `?` output ("X - description" lines)."""
    return [m.group(1) for m in re.finditer(r'^(\S) - ', menu_text, re.M)]


def menu_help(c: TelnetClient, prompt: bytes, key: str) -> str:
    c.send('+')
    c.expect_plain(rb'Select the option you need help on\s*' + prompt, 10)
    c.send(key)
    return to_text(c.expect_plain(prompt, 10))


def parse_path(text: str) -> list[int]:
    """Course plotter output "449 > (152) > (53) > ... > 1" -> [449,152,53,...,1]."""
    # the plotter wraps a long course (about 9 or more hops) onto further lines: take everything up to the blank line
    m = re.search(r'is:\s*\n(.*?)(?:\n\s*\n|\Z)', text, re.S)
    if not m:
        raise StepFailed('no course in plotter output:\n' + text[-400:])
    return [int(n) for n in re.findall(r'\d+', m.group(1))]


def parse_display(text: str) -> dict:
    """Facts from a sector display (game output)."""
    d = {}
    m = re.search(r'Sector\s+:\s+(\d+) in ([^\n.]*)', text)
    if m:
        d['sector'], d['constellation'] = int(m.group(1)), m.group(2).strip()
    m = re.search(r'Warps to Sector\(s\)\s*:\s*([^\n]*)', text)
    if m:
        d['warps'] = [int(n) for n in re.findall(r'\d+', m.group(1))]
    m = re.search(r'^Ports\s*:\s*([^,\n]+), Class (\d+) \(([^)]*)\)', text, re.M)
    if m:
        d['port'] = {'name': m.group(1).strip(), 'class': int(m.group(2)), 'kind': m.group(3)}
    d['planets'] = re.findall(r'^Planets\s*:\s*([^\n]*)', text, re.M)
    return d


class Game:
    """In-game operations. All return the text of the output (ANSI stripped)."""

    def __init__(self, s: Session):
        self.s = s
        self.c = s.c

    def drain(self):
        """Let any late output of the previous command (a delayed second prompt) arrive before the next one is
        sent, so an expect cannot match a stale prompt."""
        self.c.read_idle(0.3, timeout=3)

    def command(self, key: str, pattern: bytes = CMD_PROMPT, timeout: float = 15.0) -> str:
        self.drain()
        self.c.send(key)
        return self._until_prompt(pattern, timeout)

    def _until_prompt(self, pattern, timeout):
        start = len(self.c.plain)
        deadline = time.time() + timeout
        while True:
            out = self.c.expect_plain(rb'(\[Pause\])|' + pattern, max(deadline - time.time(), 1))
            if re.search(pattern, out):
                return self.c.plain[start:].decode('cp437').replace('\r\n', '\n').replace('\r', '\n')
            self.c.send(' ')

    def display(self) -> str:
        return self.command('D')

    def move(self, sector: int) -> str:
        self.drain()
        self.c.send('M')
        self.c.expect_plain(rb'To which Sector (\[\d+\] )?\? ', 10)
        self.c.send('%d\r' % sector)
        return self._until_prompt(CMD_PROMPT, 20)

    def plot(self, dest: int) -> str:
        self.drain()
        self.c.send('C')
        self.c.expect_plain(COMP_PROMPT, 10)
        self.c.send('F')
        self.c.expect_plain(rb'starting sector \[\d+\] \? ', 10)
        self.c.send('\r')
        self.c.expect_plain(rb'destination sector\? ', 10)
        self.c.send('%d\r' % dest)
        out = to_text(self.c.expect_plain(COMP_PROMPT, 15))
        self.c.send('Q')
        self.c.expect_plain(CMD_PROMPT, 10)
        return out

    def port_report(self, sector: int) -> str:
        self.drain()
        self.c.send('C')
        self.c.expect_plain(COMP_PROMPT, 10)
        self.c.send('R')
        self.c.expect_plain(rb'port in\? \[\d+\] ', 10)
        self.c.send('%d\r' % sector)
        out = to_text(self.c.expect_plain(COMP_PROMPT, 15))
        self.c.send('Q')
        self.c.expect_plain(CMD_PROMPT, 10)
        return out

    def intersector(self, sector: int) -> str:
        self.drain()
        self.c.send('C')
        self.c.expect_plain(COMP_PROMPT, 10)
        self.c.send('I')
        self.c.expect_plain(rb'sector do you wish to examine\? \[\d+\]', 10)
        self.c.send('%d\r' % sector)
        out = to_text(self.c.expect_plain(COMP_PROMPT, 15))
        self.c.send('Q')
        self.c.expect_plain(CMD_PROMPT, 10)
        return out

    def cim(self) -> tuple[str, str]:
        """CIM mode: `I` = warp download, `R` = port download. Returns (warps, ports)."""
        self.drain()
        self.c.send('^')
        self.c.expect_plain(rb': ', 10)
        self.c.send('I')
        w = to_text(self.c.expect_plain(rb'\n: ', 15))
        self.c.send('R')
        p = to_text(self.c.expect_plain(rb'\n: ', 15))
        self.c.send('Q')
        self.c.expect_plain(CMD_PROMPT, 10)
        return w, p
