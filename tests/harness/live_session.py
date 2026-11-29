#!/usr/bin/env python3
"""One scripted live session through ONE proxy (oracle or port) against the dockerized TWGS.

  live_session.py --side oracle|port [--only STAGE,STAGE]

Run inside the `runner` container by tests/harness/verify_headless.sh, after TWGS was reset and the
proxy restarted on a fresh program directory. The two runs execute exactly this code; only the host
differs. Artifacts: test-results/phase3/live/<side>/ (steps.json, readable.txt, raw transcripts,
upstream.srv.jsonl from the recording tap). Exit status 0 even when steps failed (failures are data):
the comparison decides.

Stages (in this order; the bot stage ends the game session, so it is last):
  menus     proxy menus offline: banner, `?`, `+` help for every key, empty-database queries
  connect   `$` `c`, new-player login through the proxy
  explore   deterministic walk (plot to sector 1, move along it, then 1 -> StarDock), port reports, CIM
  data      `$` data menu queries on the visited sectors
  scripts   script menu and three shipped scripts (pro_ZTM4, 2_Query, ls_ShipManifest)
  bots      Zedbot and Mombot startup
  quit      leave the game and TWGS cleanly
  exit      `$` `x`: exit the proxy program itself, so that both proxies save their settings (TWX2401.dat, twxp.cfg)
            at the same point; the caller copies the program directory after the process ended
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import livelib as L  # noqa: E402
import twgame  # noqa: E402
from tnclient import ExpectTimeout, strip_ansi, to_text  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
ALL_STAGES = ['menus', 'connect', 'explore', 'data', 'scripts', 'bots', 'quit', 'exit']
SIDES = {'oracle': ('ORACLE_HOST', 'twx-original', 'ORACLE_PORT'), 'port': ('PORT_HOST', 'twx-port', 'PORT_PORT')}
QUIET = 6.0        # seconds without output that count as "the script has settled"


# ---------------------------------------------------------------------------
def stage_menus(s: L.Session):
    c = s.c
    s.run('banner', banner, s)
    s.run('menu_open', L.menu_open, c)
    mains = s.run('main_?', lambda: s.send_expect('?', rb'Main> '))
    keys = L.help_keys(mains or '')
    s.note(main_keys=keys)
    for k in keys:
        if k.lower() in ('x', '?'):
            continue            # X exits the program: never pressed. `?` while help is pending prints the list
                                # and leaves help pending (quirk of the original, probed separately below)
        s.run('main_help_%s' % k, L.menu_help, c, L.MENU_PROMPT['main'], k)
    s.run('main_help_pending_then_list', _help_then_list, c)
    for name in ('data', 'script', 'port', 'setup'):
        prompt = L.MENU_PROMPT[name]
        s.run('%s_enter' % name, lambda: s.send_expect(L.MENU_KEY[name], prompt))
        txt = s.run('%s_?' % name, lambda: s.send_expect('?', prompt))
        keys = L.help_keys(txt or '')
        s.note(**{'%s_keys' % name: keys})
        for k in keys:
            if k == '?':
                continue
            s.run('%s_help_%s' % (name, k), L.menu_help, c, prompt, k)
        if name == 'data':
            # empty database: every query must say so
            s.run('data_empty_total', lambda: s.send_expect('t', rb'Data> '))
            for k in 'afmr':
                s.run('data_empty_%s' % k, lambda: s.send_expect(k, rb'Data> '))
            s.run('data_empty_s', _density, c)
            s.run('data_empty_sector', _data_sector, c, 1)
            s.run('data_empty_bubbles', lambda: s.send_expect('b', rb'Data> '))
        if name == 'script':
            s.run('script_dir', lambda: s.send_expect('d', rb'Script> '))
            s.run('script_active', lambda: s.send_expect('i', rb'Script> '))
            s.run('script_triggers_none', lambda: s.send_expect('t', rb'Script> '))
            s.run('script_kill_none', _script_kill_none, c)
        s.run('%s_leave' % name, lambda: s.send_expect('q', rb'Main> '))
    s.run('menu_close', L.menu_close_offline, c, 1)


def banner(s: L.Session):
    """Connect output up to the banner end, including the whole telnet exchange (IAC DO 246, our reply, the
    proxy's WILL 3/0/1 after it): the proxy sends the banner before it reads our reply, so the WILLs always
    belong to this step, on both sides, instead of to whichever step happens to read next."""
    s.note(negotiation=s.c.settle_negotiation())
    return s.c.expect_plain(L.BANNER_END, 30)


def _density(c):
    c.send('s')
    c.expect_plain(rb'Enter the lowest density to display\s*Density> ', 10)
    c.send('0\r')
    c.expect_plain(rb'Enter the highest density to display\s*Density> ', 10)
    c.send('9999\r')
    return to_text(c.expect_plain(rb'Data> ', 15))


def _help_then_list(c):
    """`+` then `?`: the original prints the command list and keeps waiting for the help key."""
    c.send('+')
    c.expect_plain(rb'Select the option you need help on\s*Main> ', 10)
    c.send('?')
    a = to_text(c.expect_plain(rb'Main menu:.*Main> ', 10))
    c.send('d')
    b = to_text(c.expect_plain(rb'Main> ', 10))
    return a + b


def _data_sector(c, n):
    c.send('d')
    c.expect_plain(rb'Sector> ', 10)
    c.send('%d\r' % n)
    return to_text(c.expect_plain(rb'Data> ', 10))


def _script_kill_none(c):
    c.send('k')
    c.expect_plain(rb'Kill> ', 10)
    c.send('99\r')
    return to_text(c.expect_plain(rb'Script> ', 10))


# ---------------------------------------------------------------------------
def stage_connect(s: L.Session):
    c = s.c
    # the recording tap (twgs-tap) writes one file per proxy->TWGS connection; they are collected at the end
    (REPO / 'out' / 'live' / 'tap-arm.json').unlink(missing_ok=True)
    s.run('menu_open_2', L.menu_open, c)

    def connect():
        c.send('c')
        out = c.expect_plain(rb'Attempting to connect to: [^\n]*\n', 10)
        c.expect_plain(rb'Connection accepted\.', 25)
        c.expect_plain(rb'Telnet connection detected', 10)
        return out
    s.run('connect', connect)
    trace: list = []

    def login():
        return twgame.login(c, trace=trace)
    start = s.run('login', login)
    s.note(login_trace=trace, start_sector=start)
    if start is None:
        s.dead = True


def stage_explore(s: L.Session):
    g = L.Game(s)
    start = s.facts.get('start_sector')
    if start is None:
        return
    visited: dict = {}
    sectors_walked: list = []

    def remember(txt, sector=None):
        d = L.parse_display(txt)
        if 'sector' in d:
            visited[d['sector']] = d
        return d

    txt = s.run('display_start', g.display)
    remember(txt or '')
    ptxt = s.run('plot_start_to_1', g.plot, 1)
    path = L.parse_path(ptxt) if ptxt else []
    s.note(path_to_1=path)
    for i, hop in enumerate(path[1:], 1):
        txt = s.run('walk1_%02d' % i, g.move, hop)
        remember(txt or '')
        sectors_walked.append(hop)
    here = path[-1] if path else None
    s.run('scan_S_no_scanner', g.command, 'S')
    cim = s.run('cim_after_walk1', g.cim)
    s.run('computer_I_sector1', g.intersector, 1)
    if here == 1:
        s.run('display_1', g.display)
        s.run('port_report_1', g.port_report, 1)
        p2 = s.run('plot_1_to_299', g.plot, 299)
        path2 = L.parse_path(p2) if p2 else []
        s.note(path_1_to_dock=path2)
        d299 = None
        for i, hop in enumerate(path2[1:], 1):
            txt = s.run('walk2_%02d' % i, g.move, hop)
            d = remember(txt or '')
            sectors_walked.append(hop)
        at = path2[-1] if path2 else None
        if at == 299:
            txt = s.run('display_299', g.display)
            d299 = remember(txt or '')
            s.run('port_report_299', g.port_report, 299)
            # neighbours of the StarDock, ascending, there and back; port report where there is a class 1-8 port
            for n in sorted((d299 or {}).get('warps', []))[:3]:
                txt = s.run('side_%d_move' % n, g.move, n)
                d = remember(txt or '')
                if d.get('port') and 1 <= d['port']['class'] <= 8:
                    s.run('side_%d_port_report' % n, g.port_report, n)
                s.run('side_%d_back' % n, g.move, 299)
                remember('')
    s.run('cim_end', g.cim)
    s.run('ship_info_I', g.command, 'I')
    s.run('game_V', g.command, 'V')
    s.note(visited={str(k): v for k, v in visited.items()}, walked=sectors_walked)


# ---------------------------------------------------------------------------
def stage_data(s: L.Session):
    c = s.c
    if s.dead:
        return
    vis = sorted(int(k) for k in s.facts.get('visited', {}))
    both = [1] + [n for n in s.facts.get('path_1_to_dock', []) if n != 1]
    side = sorted(set(vis) - set(s.facts.get('path_to_1', [])) - set(both))
    queries = sorted(set(both + side))[:40]

    def open_data():
        L.menu_open(c)
        c.send('d')
        c.expect_plain(rb'Data> ', 10)
    s.run('data_open', open_data)
    for n in queries + [s.facts.get('start_sector')]:
        if n:
            s.run('data_sector_%d' % n, _data_sector, c, n)
    # never visited, not adjacent to anything visited
    unseen = next((n for n in range(900, 1001) if n not in vis), 1000)
    s.note(unseen_sector=unseen)
    s.run('data_sector_unseen', _data_sector, c, unseen)
    s.run('data_total', lambda: s.send_expect('t', rb'Data> '))
    for k in 'afmr':
        s.run('data_%s' % k, lambda: s.send_expect(k, rb'Data> '))
    s.run('data_s', _density, c)
    s.run('data_bubbles', lambda: s.send_expect('b', rb'Data> '))

    def course(a, b):
        c.send('c')
        c.expect_plain(rb'From:\s*Sector> ', 10)
        c.send('%d\r' % a)
        c.expect_plain(rb'To:\s*Sector> ', 10)
        c.send('%d\r' % b)
        return to_text(c.expect_plain(rb'Data> ', 10))
    s.run('data_course_1_299', course, 1, 299)
    s.run('data_course_299_1', course, 299, 1)
    s.run('data_course_start_1', course, s.facts.get('start_sector') or 1, 1)

    def one_arg(key, n, pattern=rb'Sector> '):
        c.send(key)
        c.expect_plain(pattern, 10)
        c.send('%d\r' % n)
        return to_text(c.expect_plain(rb'Data> ', 10))
    s.run('data_backdoors_1', one_arg, '-', 1)
    s.run('data_holo_1', one_arg, 'h', 1)
    s.run('data_holo_299', one_arg, 'h', 299)
    def bubble_detail():
        c.send('z')
        c.expect_plain(rb'Enter bubble gateway sector\s*Sector> ', 10)
        c.send('1\r')
        c.expect_plain(rb'Enter a sector within the bubble\s*Sector> ', 10)
        c.send('1\r')
        return to_text(c.expect_plain(rb'Data> ', 15))
    s.run('data_bubble_detail', bubble_detail)
    s.run('data_close', L.menu_close_to_game, c, 2)


# ---------------------------------------------------------------------------
def to_script_menu(c):
    L.menu_open(c)
    c.send('s')
    c.expect_plain(rb'Script> ', 10)


def leave_script_menu(c):
    c.send('q')
    c.expect_plain(rb'Main> ', 10)
    c.send('q')
    c.expect_plain(CMD_RE, 10)


CMD_RE = L.CMD_PROMPT


def load_script(c, name: str, banner: bytes = None, timeout=15.0):
    """From the game prompt: `$` `s` `s` NAME, wait for the 'Loading' message, leave the menu."""
    to_script_menu(c)
    c.send('s')
    c.expect_plain(rb'Load Script> ', 10)
    c.send(name + '\r')
    out = to_text(c.expect_plain(rb'Loading (and compiling )?script: [^\n]*\n', timeout))
    return out


def load_script_raw(c, name):
    to_script_menu(c)
    c.send('s')
    c.expect_plain(rb'Load Script> ', 10)
    c.send(name + '\r')


def dump_state(s: L.Session, tag: str, var: str = ''):
    """Script menu is open: active list, variable dump (all), trigger dump."""
    c = s.c
    s.run(tag + '_active', lambda: s.send_expect('i', rb'Script> '))
    s.run(tag + '_triggers', lambda: s.send_expect('t', rb'Script> ', 20))

    def vars_all():
        c.send('v')
        c.expect_plain(rb'blank to list them all\)\s*> ', 10)
        c.send(var + '\r')
        return to_text(c.expect_plain(rb'Variable Dump Complete\..*?Script> ', 20))
    s.run(tag + '_variables', vars_all)


def stage_scripts(s: L.Session):
    c = s.c
    if s.dead:
        return
    g = L.Game(s)

    # ---- 0. a script that does not exist: the error text ----
    s.run('missing_load', lambda: (load_script_raw(c, 'NoSuchScript_xyz'), settle(c, 2.0, 15))[1])

    # ---- 1. pro_ZTM4: text triggers, menu, saveVar file; stopped with `$` ------
    s.run('ztm_load', load_script, c, 'pro_ZTM4')

    def ztm_wait():
        return to_text(c.expect_plain(rb'You have 10 seconds to enter ~', 15))
    s.run('ztm_banner', ztm_wait)
    s.run('ztm_menu_open', to_script_menu_from_script, c)
    dump_state(s, 'ztm', 'VERSION')
    s.run('ztm_leave_menu', lambda: (c.send('qq'), time.sleep(0.5)))
    s.run('ztm_tilde', lambda: (c.send('~'), to_text(c.expect_plain(rb'1\.\s+Monitor who is online\?\s+Yes', 15)))[1])
    s.run('ztm_toggle', lambda: (c.send('1'), to_text(c.expect_plain(rb'1\.\s+Monitor who is online\?\s+No', 10)))[1])
    s.run('ztm_stop_by_dollar', lambda: (c.send('$'), to_text(c.expect_plain(rb'Script terminated: [^\n]*\n', 10)))[1])
    s.run('ztm_none_active', check_none_active, c)

    # ---- 2. 2_Query (Pack2): menus, DB sysconstants, run-time error path ----------
    s.run('query_load', load_script, c, '2_Query')
    s.run('query_settings_menu', lambda: to_text(c.expect_plain(rb'Query Settings:.*Main> ', 15)))
    s.run('query_file', lambda: (c.send('F'), c.expect_plain(rb'Enter a file name to save query output to\s*> ', 10),
                                 c.send('qr.txt\r'), to_text(c.expect_plain(rb'Main> ', 10)))[3])
    s.run('query_define', lambda: (c.send('I'), to_text(c.expect_plain(rb'Sector> ', 10)))[1])
    s.run('query_explored', lambda: (c.send('E'), to_text(c.expect_plain(rb'Explored> ', 10)))[1])
    s.run('query_explored_yes', lambda: (c.send('1'), to_text(c.expect_plain(rb'Sector> ', 10)))[1])
    s.run('query_back', lambda: (c.send('Q'), to_text(c.expect_plain(rb'Main> ', 10)))[1])
    s.run('query_go', lambda: (c.send('G'), settle(c, 8.0))[1])
    s.run('query_after', check_none_active, c)

    # ---- 3. ls_ShipManifest: sends many commands, parses, writes a file, shows a table ----
    s.run('manifest_load', load_script, c, 'ls_ShipManifest')
    s.run('manifest_run', lambda: to_text(c.expect_plain(rb'\[MANIFEST\]> ', 240)))
    s.run('manifest_exit', lambda: (c.send('\r'), settle(c, 4.0))[1])
    s.run('manifest_after', check_none_active, c)


def to_script_menu_from_script(c):
    """A script waits for input: `$` opens the proxy menu (not terminating it) when it is in `pause`/waitFor;
    when it waits in getConsoleInput `$` terminates it (see oracle.py)."""
    c.send('$')
    c.expect_plain(rb'Main> ', 10)
    c.send('s')
    c.expect_plain(rb'Script> ', 10)


def check_none_active(c):
    to_script_menu(c)
    out = to_text(c.expect_plain(rb'.', 1)) if False else ''
    c.send('i')
    out = to_text(c.expect_plain(rb'Script> ', 10))
    leave_script_menu(c)
    return out


def settle(c, quiet=QUIET, timeout=90.0) -> str:
    """Read until nothing arrived for `quiet` seconds (or `timeout`)."""
    start = len(c.received)
    c.read_idle(quiet, timeout)
    return to_text(bytes(c.received[start:]))


# ---------------------------------------------------------------------------
def run_bot(s: L.Session, tag: str, script: str, answers: list[tuple[bytes, str]]):
    """Load a bot, answer its prompts minimally (each prompt is looked for in the text that arrived), let it run
    its startup until quiet. `answers` = [(prompt_regex, reply), ...]: reply is sent when the prompt has appeared."""
    c = s.c
    s.run(tag + '_load', load_script, c, script)

    last = {'txt': None}

    def prompt(pat):
        if last['txt'] is None:
            last['txt'] = settle(c, 8.0, 60.0)       # startup output after the load
        raw = last['txt'].encode('cp437', 'replace')
        if not re.search(pat, raw, re.S):
            last['txt'] += to_text(c.expect_plain(pat, 60))
        return last['txt']

    def answer(reply):
        c.send(reply)
        last['txt'] = settle(c, 6.0, 60.0)
        return last['txt']
    for i, (pat, reply) in enumerate(answers):
        s.run('%s_prompt_%d' % (tag, i), prompt, pat)
        s.run('%s_answer_%d' % (tag, i), answer, reply)
    s.run(tag + '_settle', settle, c, 10.0, 90.0)
    # the game may be waiting for the hidden ENTER after `T` (see twgame.py): give it one and record it
    tail = strip_ansi(bytes(c.received[-400:])).decode('cp437', 'replace')
    if 'Download TWGS at' in tail or 'Show today' in tail or 'Initializing' in tail:
        s.run(tag + '_enter_after_T', lambda: (c.send('\r'), settle(c, 8.0, 60))[1])
    def probe_menu():
        """`$`: a bot waiting in `pause`/`waitFor` lets the proxy menu open; one in getConsoleInput is terminated."""
        c.send('$')
        txt = settle(c, 3.0, 20)
        if 'Main> ' in txt:
            for key, quiet in (('s', 1.5), ('i', 1.5), ('x', 3.0)):     # `x` closes the menus itself in both proxies
                c.send(key)
                txt += settle(c, quiet, 20)
        return txt
    s.run(tag + '_dollar', probe_menu)


def ensure_in_game(s):
    """Get back to the sector command prompt after a bot left the game (it quits to read the game settings
    and its re-login fails: the proxy database holds no login name/password, as provisioned like the oracle).
    Uses the same twgame.login as the first login (existing player: password prompt)."""
    c = s.c
    c.read_idle(2.0, timeout=15)
    tail = strip_ansi(bytes(c.received[-500:])).decode('cp437', 'replace')
    if re.search(r'Command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? : $', tail.rstrip(' ') + ' '):
        return 'already in game'
    if 'Connection lost' in tail[-200:] and 'Connection accepted' not in tail[-200:]:
        L.menu_open(c)
        c.send('c')
        c.expect_plain(rb'Telnet connection detected', 25)
    # the prompt we are standing at was already consumed by the last read: let the login routine see it again
    c._plain_pos = max(0, len(c.plain) - 300)
    sec = twgame.login(c)
    s.facts['relogin_sector'] = sec
    return 'login -> sector %s' % sec


def stage_bots(s: L.Session):
    c = s.c
    if s.dead:
        return
    # Zedbot: ships compiled-only (zedbot220); z-bot.cts is its entry script (Z-Bot Installation Notes.txt).
    run_bot(s, 'zbot', 'z-bot', [])
    s.run('relogin_after_zbot', ensure_in_game, s)
    # Mombot 4.7: scripts/mombot/mombot.cts is the entry script; it asks for the bot name then the login name.
    run_bot(s, 'mombot', 'mombot\\mombot',
            [(rb"in game' name of the bot\? \(one word, no spaces\)\s*> ", 'mombot\r'),
             (rb'Please Enter your Login Name\s*> ', 'Tester\r'),
             (rb'Please Enter your Game password\s*> ', 'pw1234\r')])


# ---------------------------------------------------------------------------
def stage_quit(s: L.Session):
    c = s.c
    if s.dead:
        return

    def leave():
        tail = strip_ansi(bytes(c.received[-600:])).decode('cp437', 'replace')
        if 'Connection lost.' in tail[-120:]:
            return 'already disconnected from the game server'
        if 'Selection (? for menu):' in tail[-60:]:
            c.send('Q')
        elif 'Enter your choice:' in tail[-60:]:
            c.send('X\r')
            c.expect_plain(rb'Selection \(\? for menu\): ', 10)
            c.send('Q')
        else:
            twgame.quit_game(c)
        out = to_text(c.expect_plain(rb'Connection lost\.', 20))
        return out
    s.run('quit_game', leave)
    time.sleep(3)


def stage_exit(s: L.Session):
    c = s.c
    if s.dead:
        return

    def leave():
        L.menu_open(c)
        c.send('x')
        deadline = time.time() + 20
        while not c.closed and time.time() < deadline:
            c.read_idle(1.0, timeout=2)
        if not c.closed:
            raise L.StepFailed('the proxy did not close the connection within 20 s of `$` `x`')
        return 'connection closed by the proxy'
    s.run('proxy_exit', leave)


STAGES = {'menus': stage_menus, 'connect': stage_connect, 'explore': stage_explore, 'data': stage_data,
          'scripts': stage_scripts, 'bots': stage_bots, 'quit': stage_quit, 'exit': stage_exit}


def collect_taps(s: L.Session):
    """Copy this run's tap recordings (files written since the session started) next to the transcripts."""
    import shutil
    files = sorted((f for f in (REPO / 'out' / 'live').glob('tap-*.srv.jsonl') if f.stat().st_mtime >= s.t0 - 2),
                   key=lambda f: f.stat().st_mtime)
    names = []
    accept = {}
    for i, f in enumerate(files):
        ev = [json.loads(ln) for ln in f.read_text().splitlines()[1:]]
        accept['upstream-%02d.srv.jsonl' % i] = f.stat().st_mtime - max([e['t'] for e in ev] or [0])    # accept time
        dst = s.out / ('upstream-%02d.srv.jsonl' % i)
        shutil.copyfile(f, dst)
        os.utime(dst, (f.stat().st_mtime, f.stat().st_mtime))
        names.append(dst.name)
    s.note(upstream_files=names, upstream_accept_epoch=accept)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--side', required=True, choices=sorted(SIDES))
    ap.add_argument('--only', help='comma separated stages (default: all)')
    ap.add_argument('--out', help='artifact directory (default test-results/phase3/live/<side>)')
    a = ap.parse_args()
    hostvar, hostdef, portvar = SIDES[a.side]
    host = os.environ.get(hostvar, hostdef)
    port = int(os.environ.get(portvar, '2300'))
    out = Path(a.out) if a.out else REPO / 'test-results' / 'phase3' / 'live' / a.side
    out.mkdir(parents=True, exist_ok=True)
    for f in out.iterdir():          # fresh artifacts (the data/ copy is made later by the caller)
        if f.is_file():
            f.unlink()
    stages = a.only.split(',') if a.only else ALL_STAGES
    s = L.Session(host, port, out)
    s.connect()
    if stages[0] != 'menus':         # the banner step settles the negotiation; otherwise do it as its own step
        s.run('telnet_negotiation', lambda: s.note(negotiation=s.c.settle_negotiation()))
    try:
        for name in stages:
            t0 = time.time()
            n0 = len(s.steps)
            try:
                STAGES[name](s)
            except Exception as e:      # a harness bug must not lose the transcript
                s.steps.append({'id': len(s.steps), 'name': 'HARNESS_ERROR_in_stage_' + name, 'error': repr(e),
                                't': round(time.time() - s.t0, 1), 'raw': b'', 'sent': b'', 'text': ''})
            print('stage %-8s %3d steps %5.1fs  failed=%d' % (
                name, len(s.steps) - n0, time.time() - t0,
                sum(1 for x in s.steps[n0:] if x.get('error'))), flush=True)
    finally:
        s.note(side=a.side, host=host, duration_s=round(time.time() - s.t0, 1), t0_epoch=s.t0)
        time.sleep(2)
        collect_taps(s)
        s.save()
        if s.c:
            s.c.close()
    bad = [x for x in s.steps if x.get('error')]
    print('%s: %d steps, %d with errors' % (a.side, len(s.steps), len(bad)))
    for x in bad[:20]:
        print('  step %s: %s' % (x['name'], x['error'].splitlines()[0][:160]))


if __name__ == '__main__':
    main()
