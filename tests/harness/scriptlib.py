"""Driving a script through a proxy for the scenario script tests (runs inside the runner container; stdlib only).

`Ctx` wraps a livelib.Session (steps, raw transcripts) and adds what a script run needs: log the scenario's prepared
player in through the proxy, load a script from the script menu, answer its prompts, bound its run, dump the script
menu state, stop it the same way on both proxies. `drive()` is the one loop: it reads what the proxy sends, answers the
first prompt that appeared, and stops at the bound. Nothing here knows which proxy it talks to.
"""
from __future__ import annotations

import re
import time
from dataclasses import dataclass, field

import livelib as L
import twgame
from tnclient import ExpectTimeout, strip_ansi, to_text

CMD_RE = L.CMD_PROMPT


@dataclass
class Answer:
    rx: bytes                    # looked for in the ANSI-stripped, CP437 text that arrived since the last answer
    reply: str                   # sent when it appeared ("\r" ends a line; keys are sent as typed)
    times: int = 1               # how often it may fire (a menu that comes back); -1 = unlimited
    note: str = ''
    fired: int = field(default=0, init=False)

    def active(self):
        return self.times < 0 or self.fired < self.times


class Ctx:
    def __init__(self, s: L.Session, scen: dict):
        self.s = s
        self.c = s.c
        self.scen = scen
        self.marks: list[dict] = []      # named points in the stream (see mark())

    # ---- logging in ---------------------------------------------------------
    def login(self):
        """`$` `c` (connect through the proxy), then the prepared player's login (existing player: password prompt)."""
        s, c = self.s, self.c
        s.run('menu_open', L.menu_open, c)

        def connect():
            c.send('c')
            out = c.expect_plain(rb'Attempting to connect to: [^\n]*\n', 10)
            c.expect_plain(rb'Connection accepted\.', 25)
            c.expect_plain(rb'Telnet connection detected', 10)
            return out
        s.run('connect', connect)
        trace: list = []
        who = self.scen['player']
        if self.scen.get('use_login'):
            # 'Use login script' is stored: the proxy loads the login script (1_Login) at connect and logs the player in itself
            def passive():
                out = c.expect_plain(twgame.COMMAND_PROMPT, 120)
                trace.append('login script: %d bytes until the command prompt' % len(out))
                return int(re.search(twgame.COMMAND_PROMPT, out).group(1))
            start = s.run('login', passive)
        else:
            start = s.run('login', lambda: twgame.login(c, trace=trace, name=who['name'], password=who['password']))
        s.note(login_trace=trace, start_sector=start)
        if start is None:
            s.dead = True
        return start

    def quit(self):
        """Leave the game when the command prompt is showing; otherwise do nothing (the caller removes the proxy)."""
        s, c = self.s, self.c
        if s.dead:
            return

        def leave():
            tail = strip_ansi(bytes(c.received[-300:])).decode('cp437', 'replace')
            if not re.search(r'Command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? : *$', tail.rstrip('\r\n') + ''):
                return 'not at the command prompt: left as is'
            twgame.quit_game(c)
            return to_text(c.expect_plain(rb'Connection lost\.', 20))
        try:
            s.run('quit_game', leave)
        finally:
            # leaving the game is a courtesy (the proxy is removed afterwards); a script that still holds the prompt is not a failure
            if s.steps and s.steps[-1]['name'] == 'quit_game' and s.steps[-1].get('error'):
                s.steps[-1]['quit_note'] = s.steps[-1].pop('error')

    # ---- a second player on a direct TWGS connection (needs a registered TWGS: 4 connections) -----------------
    def second_player(self, name: str, password: str):
        """Log `name` in on a plain TWGS connection (not through the proxy). Returns the client, or None with a
        `SKIPPED:` note when the TWGS instance only allows one connection (no registration)."""
        import os
        from tnclient import TelnetClient
        nodes = '1'
        try:
            nodes = open('/work/out/live/nodes').read().strip() or '1'
        except OSError:
            pass
        if nodes == '1':
            self.s.note(skipped_two_player='SKIPPED: this TWGS instance allows one connection (not registered): second player not logged in')
            print('SKIPPED: two-player part (TWGS allows 1 connection)', flush=True)
            return None
        w = TelnetClient(os.environ.get('TWGS_HOST', 'twgs'), 23)
        self.s.note(second_player_sector=twgame.login(w, name=name, password=password))
        return w

    # ---- time/stream marks ---------------------------------------------------
    def mark(self, name: str):
        """Record the point in the terminal stream and the wall clock; the comparison cuts windows at marks."""
        self.marks.append({'name': name, 't': time.time(), 'recv': len(self.c.raw_received), 'sent': len(self.c.raw_sent),
                           'plain': len(self.c.plain)})
        self.s.note(marks=self.marks)

    # ---- script menu ------------------------------------------------------------
    def load(self, name: str, timeout=20.0):
        """From the game prompt: `$` `s` `s` NAME; wait for the 'Loading' message. The menu closes itself."""
        c = self.c
        L.menu_open(c)
        c.send('s')
        c.expect_plain(rb'Script> ', 10)
        c.send('s')
        c.expect_plain(rb'Load Script> ', 10)
        c.send(name + '\r')
        return to_text(c.expect_plain(rb'Loading (and compiling )?script: [^\n]*\n', timeout))

    def menu_script(self):
        """`$` `s`: the script menu on top of whatever runs (a script waiting in getConsoleInput is terminated by `$`)."""
        c = self.c
        c.send('$')
        c.expect_plain(rb'Main> ', 10)
        c.send('s')
        c.expect_plain(rb'Script> ', 10)

    def menu_leave(self):
        c = self.c
        c.send('q')
        c.expect_plain(rb'Main> ', 10)
        c.send('q')
        time.sleep(0.3)

    def dump(self, tag: str, var: str = '', var_timeout: float = 60.0):
        """Script menu state at this point: active list, triggers, variables (all or matching `var`)."""
        s, c = self.s, self.c
        try:
            self.menu_script()
        except ExpectTimeout as e:
            s.steps.append({'id': len(s.steps), 'name': tag + '_menu', 'error': 'ExpectTimeout: ' + str(e)[:300],
                            't': round(time.time() - s.t0, 1), 'raw': b'', 'sent': b'', 'text': ''})
            return False
        s.run(tag + '_active', lambda: s.send_expect('i', rb'Script> '))
        s.run(tag + '_triggers', lambda: s.send_expect('t', rb'Script> ', 30))

        def vars_all():
            c.send('v')
            c.expect_plain(rb'blank to list them all\)\s*> ', 10)
            c.send(var + '\r')
            return to_text(c.expect_plain(rb'Variable Dump Complete\..*?Script> ', var_timeout))
        s.run(tag + '_variables', vars_all)
        s.run(tag + '_menu_leave', self.menu_leave)
        return True

    def stop_all(self, tag='stop'):
        """`$` `s` `x`: stop all scripts, the same gesture on both proxies; then let the output settle."""
        s, c = self.s, self.c

        def stop():
            c.send('$')
            try:
                c.expect_plain(rb'Main> ', 6)
            except ExpectTimeout:
                return 'no menu (script took the key)'
            c.send('s')
            c.expect_plain(rb'Script> ', 10)
            c.send('x')
            c.read_idle(2.0, 15)
            return to_text(bytes(c.received[-600:]))
        return s.run(tag, stop)

    def settle(self, quiet=3.0, timeout=60.0) -> str:
        start = len(self.c.received)
        self.c.read_idle(quiet, timeout)
        return to_text(bytes(self.c.received[start:]))

    # ---- the drive loop --------------------------------------------------------------
    def drive(self, name: str, answers: list[Answer], until: bytes | None = None, count: int = 1, limit: float = 120.0,
              stall: float = 40.0, until_script_ends: bool = False, quiet_end: float | None = None, timed: bool = False):
        """Answer prompts and watch for the bound; recorded as one step `name`.

        Reads the ANSI-stripped stream from the current position. Each loop: the earliest match among the active
        `answers` and the `until` pattern is acted on (answers are sent; the Nth `until` match ends the drive).
        `until_script_ends`: also ends when 'Script terminated' shows up. `quiet_end`: ends after that many seconds
        without output (script has finished its work / is waiting). Otherwise it ends at `limit` seconds or `stall`
        seconds of silence (recorded as the reason; the step is NOT an error in itself: the comparison judges).
        Returns a dict with the reason and what happened.
        """
        s, c = self.s, self.c
        info = {'reason': None, 'answers': [], 'until_hits': 0}

        def run():
            t_start = time.time()
            last_data = time.time()
            n_raw = len(c.raw_received)
            c._update_plain()
            pos = c._plain_pos
            end_rx = re.compile(rb'Script terminated: [^\n]*\n') if until_script_ends else None
            until_rx = re.compile(until, re.S) if until else None
            hits = 0
            start_pos = pos
            while True:
                c._update_plain()
                buf = bytes(c.plain[pos:])
                cands = []                                   # (abs start, abs end, kind, obj)
                for a in answers:
                    if a.active():
                        m = re.search(a.rx, buf, re.S)
                        if m:
                            cands.append((pos + m.start(), pos + m.end(), 'answer', a))
                if until_rx:
                    ms = list(until_rx.finditer(bytes(c.plain[start_pos:])))
                    info['until_hits'] = len(ms)
                    if len(ms) >= count:
                        cands.append((start_pos + ms[count - 1].start(), start_pos + ms[count - 1].end(), 'until', None))
                if end_rx:
                    m = end_rx.search(buf)
                    if m:
                        cands.append((pos + m.start(), pos + m.end(), 'end', None))
                if cands:
                    cands.sort(key=lambda x: (x[0], x[1]))
                    st, en, kind, obj = cands[0]
                    if kind == 'answer':
                        a = obj
                        a.fired += 1
                        info['answers'].append({'t': round(time.time() - t_start, 1),
                                                'prompt': bytes(c.plain[max(st, en - 80):en]).decode('cp437', 'replace'),
                                                'reply': a.reply, 'note': a.note})
                        c.send(a.reply)
                        pos = en
                        last_data = time.time()
                        c._plain_pos = pos
                        continue
                    pos = max(pos, en)
                    c._plain_pos = pos
                    info['reason'] = 'until' if kind == 'until' else 'script_ended'
                    break
                now = time.time()
                if now - t_start > limit:
                    info['reason'] = 'timed' if timed else 'limit'
                    break
                if quiet_end is not None and now - last_data > quiet_end:
                    info['reason'] = 'quiet'
                    break
                if now - last_data > stall:
                    info['reason'] = 'stall'
                    break
                if c.closed:
                    info['reason'] = 'closed'
                    break
                before = len(c.raw_received)
                c._pump(0.5)
                if len(c.raw_received) != before:
                    last_data = time.time()
            info['seconds'] = round(time.time() - t_start, 1)
            info['recv_bytes'] = len(c.raw_received) - n_raw
            return info
        res = s.run(name, run)
        self.s.note(**{'drive_' + name: info})
        return info
