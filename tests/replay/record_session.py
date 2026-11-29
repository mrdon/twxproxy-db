#!/usr/bin/env python3
"""Runs INSIDE the runner container: drives one scripted terminal session through the proxy
(oracle) while the tap in front of the real TWGS records the server side; this process
records the terminal side (keys + sync anchors). See README.

  record_session.py SCENARIO NAME [--host oracle --port 2300] [--out-dir DIR]

Scenarios:
  new      brand-new player: login, look around, move, port report, course plot, CIM, quit
  return   returning player (needs `new` to have run against the same TWGS state)
  clv      new player + shipped script ls_CLV (T6)
  quicklogs  new player + shipped script dny_quicklogs (T6)
  ports    new player + shipped script ls_Ports (T6)
  ansi     new player + shipped script EP_ansi (T6)
  menudata new player + tests/replay/scripts/rp_menudata.ts: server data arrives while the menu is open
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import termrec  # noqa: E402  (also puts tests/harness on sys.path)
import oracle  # noqa: E402
import twgame  # noqa: E402
from termrec import RecClient  # noqa: E402
from tnclient import ExpectTimeout, to_text  # noqa: E402

CMD = oracle.CMD_PROMPT
COMP = rb'Computer command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? '
CIM = rb'\n: '
MOVE_PROMPT = rb'To which Sector[^?]*\? '


def say(*a):
    print(*a, flush=True)


def cmd(c, keys, pat, label=None, timeout=20, sink=None):
    c.send(keys, label=label or keys.strip() or 'ENTER')
    out = to_text(c.expect_plain(pat, timeout))
    return out


def sector_info(text):
    warps = oracle.parse_warps(text)
    port = bool(re.search(r'^Ports\s*:', text, re.M))
    return warps, port


def move(c, dest):
    c.send('M', label='M')
    c.expect_plain(MOVE_PROMPT, 10)
    c.send('%d\r' % dest, label='move %d' % dest)
    # a [Pause] may show up; keep going until the command prompt
    here = None
    deadline = time.time() + 20
    start = len(c.plain)
    while time.time() < deadline:
        out = c.expect_plain(rb'(\[Pause\])|' + CMD, 20)
        m = re.search(CMD, out)
        if m:
            here = int(m.group(1))
            break
        c.send(' ', label='pause')
    text = bytes(c.plain[start:]).decode('cp437')
    return here, text + out.decode('cp437')


def play(c, sector0, hops=4, plot_to=500):
    """Look around, wander `hops` sectors, port report, course plot, CIM."""
    out = cmd(c, 'D', CMD, 'display')
    warps, port = sector_info(out)
    visited = {sector0: warps}
    port_here = sector0 if port else None
    here = sector0
    for _ in range(hops):
        cand = [w for w in visited[here] if w not in visited]
        if not cand:
            cand = [w for w in visited[here] if w != here]
        dest = cand[0]
        here2, text = move(c, dest)
        if here2 != dest:
            say('  move to %d ended at %s (autopilot or blocked)' % (dest, here2))
        here = here2
        try:
            w, p = sector_info(text)
        except AssertionError:
            w, p = [], False
        visited[here] = w
        if p:
            port_here = here
    if port_here == here:
        c.send('C', label='C')
        c.expect_plain(COMP, 10)
        c.send('R', label='port report')
        c.expect_plain(rb'What sector is the port in\? \[\d+\] ', 10)
        c.send('\r', label='ENTER')
        rep = to_text(c.expect_plain(COMP, 10))
        say('  port report:', rep.strip().splitlines()[:3])
        c.send('Q', label='Q')
        c.expect_plain(CMD, 10)
    # course plot (computer F)
    c.send('C', label='C')
    c.expect_plain(COMP, 10)
    c.send('F', label='plot')
    c.expect_plain(rb'starting sector[^?]*\? ', 10)
    c.send('\r', label='ENTER')
    c.expect_plain(rb'destination sector\? ', 10)
    c.send('%d\r' % plot_to, label='dest')
    c.expect_plain(COMP, 20)
    # CIM downloads: port data and warp data (these feed the proxy database)
    c.send('^', label='CIM')
    c.expect_plain(CIM, 10)
    c.send('R', label='CIM R')
    c.expect_plain(CIM, 20)
    c.send('I', label='CIM I')
    c.expect_plain(CIM, 20)
    c.send('Q', label='CIM Q')
    c.expect_plain(COMP, 10)
    c.send('Q', label='Q')
    c.expect_plain(CMD, 10)
    return here, visited


def open_proxy_menu(c, keys, final_prompt):
    for k in keys:
        c.send(k, label='menu ' + k.strip())
    c.expect_plain(final_prompt, 15)


def run_script(c, name, steps):
    """Load a script through the proxy menu ($ s s NAME) and run `steps`: [(keys, expect_regex)]."""
    c.send('$', label='$')
    c.expect_plain(rb'Main> ', 10)
    c.send('s', label='s')
    c.expect_plain(rb'Script> ', 10)
    c.send('s', label='s')
    c.expect_plain(rb'Load Script> ', 10)
    c.send(name + '\r', label='load ' + name)
    c.expect_plain(rb'Loading and compiling script: scripts\\' + name.encode() + rb'\.ts', 20)
    for keys, pat in steps:
        if keys:
            c.send(keys, label=keys.strip() or 'ENTER')
        if pat:
            c.expect_plain(pat, 60)


SCRIPT_FLOWS = {
    # ls_CLV: on load it sends ^Q/ and clvq, parses the player list, echoes its banner and waits for '!'
    'clv': ('ls_CLV', [(None, rb'Lines : '), ('!', rb'(No Data|No Change)[^\n]*: |Displaying Previous')]),
    # dny_quicklogs: from the command prompt goes C, D (daily log), answers [Pause]s, quits the computer
    'quicklogs': ('dny_quicklogs', [(None, rb'Command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? : ')]),
    # ls_Ports: echo menu; U = CIM port update, F/O/E toggle product filters, X = execute, Q = quit
    'ports': ('ls_Ports', [(None, rb'Update CIM[^\n]*\n[^\n]*\n[^\n]*Execute'),
                           ('U', rb'ENDINTERROG'), ('F', rb'Fuel[^\n]*\n'),
                           ('X', rb'Sector Class[^\n]*Equipment'), (None, rb'Quit\s*\r?\n'), ('Q', None)]),
    'ansi': ('EP_ansi', [(None, rb'Otherwise ENJOY')]),
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('scenario')
    ap.add_argument('name')
    ap.add_argument('--host', default=os.environ.get('ORACLE_HOST', 'oracle'))
    ap.add_argument('--port', type=int, default=int(os.environ.get('ORACLE_PORT', '2300')))
    ap.add_argument('--out-dir', default='/work/out/replay/rec')
    ap.add_argument('--idle', type=float, default=0.5)
    a = ap.parse_args()
    os.makedirs(a.out_dir, exist_ok=True)
    c = RecClient(a.host, a.port, idle=a.idle)
    meta = {'scenario': a.scenario, 'name': a.name, 'host': a.host}
    t0 = time.time()
    try:
        banner = to_text(c.expect_plain(oracle.BANNER_END, 30))
        c.send('$', label='$')
        c.expect_plain(rb'Main> ', 10)
        c.send('c', label='c connect')
        c.expect_plain(rb'Connection accepted\.', 20)
        c.expect_plain(rb'Telnet connection detected', 10)
        trace = []
        sector0 = twgame.login(c, trace=trace)
        meta['login_new_player'] = any('start a new character' in t for t in trace)
        say('logged in, sector', sector0, 'new player' if meta['login_new_player'] else 'returning player')
        if a.scenario == 'new':
            assert meta['login_new_player'], 'scenario new needs a freshly reset TWGS'
            play(c, sector0, hops=4)
        elif a.scenario == 'return':
            assert not meta['login_new_player'], 'scenario return needs the player created by `new`'
            play(c, sector0, hops=3, plot_to=250)
        elif a.scenario in SCRIPT_FLOWS:
            play(c, sector0, hops=2, plot_to=300)
            name, steps = SCRIPT_FLOWS[a.scenario]
            meta['script'] = name
            c.next_label = 'script start'
            run_script(c, name, steps)
            meta['script_done_key_index'] = len(c.keys)
            say('script', name, 'ran; key index at end', len(c.keys))
            if a.scenario in ('clv',):
                c.settle()
        elif a.scenario == 'menudata':
            # server data arriving while the proxy menu is open: rp_menudata sends `d` 4 s after it is
            # loaded; the menu is opened right after loading and kept open until the data has arrived
            play(c, sector0, hops=1, plot_to=300)
            run_script(c, 'rp_menudata', [])
            c.send('$', label='$')
            c.expect_plain(rb'Main> ', 10)
            say('menu open; waiting for server data')
            c.expect_plain(rb'Command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? : ', 30)
            c.send('q', label='q')
            c.expect_plain(CMD, 10)
        else:
            raise SystemExit('unknown scenario')
        twgame.quit_game(c)
        c.expect_plain(rb'Connection lost\.', 15)
        c.settle()
        meta['ok'] = True
    except (ExpectTimeout, AssertionError) as e:
        meta['ok'] = False
        meta['error'] = str(e)[-800:]
        say('FAILED:', e)
    finally:
        base = os.path.join(a.out_dir, a.name)
        meta['duration_s'] = round(time.time() - t0, 1)
        meta['keys'] = len(c.keys)
        c.save(base + '.term.jsonl', meta)
        with open(base + '.rec-run.term.raw', 'wb') as f:
            f.write(bytes(c.raw_received))
        with open(base + '.rec-run.transcript.txt', 'w', encoding='utf-8') as f:
            f.write(to_text(bytes(c.received)))
        c.close()
    say(json.dumps(meta))
    sys.exit(0 if meta.get('ok') else 1)


if __name__ == '__main__':
    main()
