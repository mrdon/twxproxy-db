"""Phase 0 oracle end-to-end smoke test: runner -> original TWX Proxy (Wine) -> TWGS.

Run via `make test-oracle`, which first resets TWGS and restarts the oracle
(the runner container cannot do that itself) and afterwards copies the
oracle's database out for test_oracle_xdb.py.

Everything is one sequential session (proxy menu state is global), recorded as
raw + readable transcripts and summary.json under test-results/phase0/oracle/.
"""
from __future__ import annotations

import os
import re
import time

import pytest

import oracle
import twgame
from oracle import CMD_PROMPT
from tnclient import TelnetClient, to_text

ORACLE_HOST = os.environ.get('ORACLE_HOST', 'twx-original')
ORACLE_PORT = int(os.environ.get('ORACLE_PORT', '2300'))
TWGS_HOST = os.environ.get('TWGS_HOST', 'twgs')

FRESH_HINT = ('Run this test through `make test-oracle` (it resets TWGS and restarts the oracle first); '
              'a re-run on a used oracle/TWGS is not valid.')
SCRIPT = 'pro_ZTM4'   # see test_oracle_session for why


def test_oracle_session():
    out = oracle.artifact_dir()
    for f in out.glob('*'):
        if f.is_file():
            f.unlink()
    S = oracle.Summary()
    c = None
    try:
        c, banner = oracle.open_terminal(ORACLE_HOST, ORACLE_PORT)
        _session(c, banner, S)
    finally:
        if c is not None:
            oracle.save_transcripts(c, out)
            c.close()
        S.save(out)


def _session(c: TelnetClient, banner: str, S: oracle.Summary):
    # ---- 1. banner and fresh-state preconditions ---------------------------
    m = re.search(r'TWX Proxy Server (v\d+\.\d+\.\d+\w*)', banner)
    S.check('banner_version', m and m.group(1) == 'v2.7.00a', 'banner was:\n' + banner)
    S['proxy_version'] = m.group(1)
    S.check('fresh_db', 'w/ 1000 sectors and 0 warps' in banner, FRESH_HINT + '\nbanner:\n' + banner)
    S.check('no_server_connection', 'No server connections detected' in banner, FRESH_HINT)
    S.check('db_name', r'Using Database data\test.xdb' in banner)

    # ---- 2. $ menu, connect to the server, log in through the proxy --------
    oracle.menu_open(c)
    c.send('c')
    c.expect_plain(rb'Attempting to connect to: twgs:23', 10)
    c.expect_plain(rb'Connection accepted\.', 20)
    c.expect_plain(rb'Telnet connection detected', 10)
    trace = []
    sector0 = twgame.login(c, trace=trace)
    S['login_trace'] = trace
    S.check('new_player_path', any('start a new character' in t for t in trace),
            FRESH_HINT + '\nlogin prompts seen: %r' % trace)
    S['start_sector'] = sector0

    # ---- 3. play a little --------------------------------------------------
    c.send('D')
    disp = to_text(c.expect_plain(CMD_PROMPT, 10))
    warps0 = oracle.parse_warps(disp)
    S.check('start_has_warps', len(warps0) > 0, disp)
    visited = {sector0: warps0}
    ports = []
    if re.search(r'^Ports\s*:', disp, re.M):
        ports.append(sector0)

    hop1 = warps0[0]
    here, text = oracle.move_to(c, hop1)
    S.check('moved_1', here == hop1, text)
    visited[here] = oracle.parse_warps(text)
    if re.search(r'^Ports\s*:', text, re.M):
        ports.append(here)
    onward = [w for w in visited[here] if w != sector0]
    if onward:
        hop2 = onward[0]
        here, text = oracle.move_to(c, hop2)
        S.check('moved_2', here == hop2, text)
        visited[here] = oracle.parse_warps(text)
        if re.search(r'^Ports\s*:', text, re.M):
            ports.append(here)
    S['visited_sectors'] = {str(k): v for k, v in visited.items()}

    if ports:   # computer port report (optional: only when a visited sector has a port)
        c.send('C')
        c.expect_plain(rb'Computer command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? ', 10)
        c.send('R')
        c.expect_plain(rb'What sector is the port in\? \[\d+\] ', 10)
        c.send('%d\r' % ports[-1] if ports[-1] != here else '\r')
        rep = to_text(c.expect_plain(rb'Computer command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? ', 10))
        S.check('port_report', 'Commerce report for' in rep, rep)
        S['port_report_sector'] = ports[-1]
        c.send('Q')
        c.expect_plain(CMD_PROMPT, 10)

    # ---- 4a. Data menu: display a visited sector, proxy must have recorded it
    for sec, warps in visited.items():
        oracle.menu_open(c)
        oracle.menu_enter(c, 'd', rb'Data> ')
        oracle.menu_enter(c, 'd', rb'Sector> ')
        c.send('%d\r' % sec)
        shown = to_text(c.expect_plain(rb'Data> ', 10))
        S.check('data_sector_%d_recorded' % sec, 'Last seen on' in shown, shown)
        S.check('data_sector_%d_warps' % sec, oracle.parse_warps(shown) == warps,
                'game said %r, proxy DB shows %r\n%s' % (warps, oracle.parse_warps(shown), shown))
        oracle.menu_close_to_game(c, 2)
    # a never-visited sector must NOT be recorded
    unseen = next(n for n in range(1, 1001) if n not in visited and all(n not in w for w in visited.values()))
    oracle.menu_open(c)
    oracle.menu_enter(c, 'd', rb'Data> ')
    oracle.menu_enter(c, 'd', rb'Sector> ')
    c.send('%d\r' % unseen)
    shown = to_text(c.expect_plain(rb'Data> ', 10))
    S.check('data_unseen_not_recorded', 'has not been recorded' in shown, shown)
    c.send('t')
    total = to_text(c.expect_plain(rb'Total accounted for: \d+', 10))
    m = re.search(r'Total scanned: (\d+)', total)
    S.check('data_total_scanned', m and int(m.group(1)) == len(visited),
            'expected %d scanned sectors: %s' % (len(visited), total))
    c.expect_plain(rb'Data> ', 10)
    oracle.menu_close_to_game(c, 2)

    # ---- 4b. Script menu: directory, load/run a shipped script, stop it ----
    # pro_ZTM4 (Pack1): prints "You have 10 seconds to enter ~" and then waits
    # in `pause`; `~` opens its menu. Deterministic, no files written outside
    # data\, and it can be stopped cleanly. DO NOT leave it idle for 10 s: it
    # then starts a universe-wide scan, so the steps below are time-checked.
    oracle.menu_open(c)
    oracle.menu_enter(c, 's', rb'Script> ')
    listing = oracle.menu_enter(c, 'd', rb'Script> ')
    S.check('script_dir_lists_ztm', 'pro_ZTM4.ts' in listing and 'ls_Alien411.ts' in listing, listing)
    S.check('script_none_active', 'No scripts are active' in oracle.menu_enter(c, 'i', rb'Script> '))
    c.send('s')
    c.expect_plain(rb'Load Script> ', 10)
    c.send(SCRIPT + '\r')
    t0 = time.time()
    c.expect_plain(rb'Loading and compiling script: scripts\\pro_ZTM4\.ts', 15)
    c.expect_plain(rb'You have 10 seconds to enter ~', 15)
    oracle.menu_open(c)                       # script is in `pause`: `$` opens the menu
    oracle.menu_enter(c, 's', rb'Script> ')
    active = oracle.menu_enter(c, 'i', rb'Script> ')
    S.check('script_active_listed', re.search(r'0\tscripts\\pro_ZTM4\.ts', active), active)
    c.send('v')
    c.expect_plain(rb'blank to list them all\)\s*> ', 10)
    c.send('VERSION\r')
    dump = to_text(c.expect_plain(rb'Variable Dump Complete\.', 10))
    S.check('script_var_dump', 'VERSION' in dump, dump)
    c.expect_plain(rb'Script> ', 10)
    c.send('qq')                              # leave Script> and Main>; back to the script's pause
    time.sleep(0.5)
    c.send('~')                                # cancels the 10 s default-run timer, shows the script menu
    S.check('script_started_in_time', time.time() - t0 < 8, 'ZTM default timer may have fired')
    c.expect_plain(rb'ZTM by Promethius', 10)
    c.expect_plain(rb'1\.\s+Monitor who is online\?\s+Yes', 10)
    c.send('1')                                # script toggles its first option (proves it is interactive)
    c.expect_plain(rb'1\.\s+Monitor who is online\?\s+No', 10)
    S['script_run'] = SCRIPT
    # `$` while the script waits for a key terminates it
    c.send('$')
    c.expect_plain(rb'Script terminated: scripts\\pro_ZTM4\.ts', 10)
    oracle.menu_open(c)
    oracle.menu_enter(c, 's', rb'Script> ')
    S.check('script_stopped', 'No scripts are active' in oracle.menu_enter(c, 'i', rb'Script> '))
    oracle.menu_close_to_game(c, 2)

    # ---- 5. database export -----------------------------------------------
    # .TWX export is GUI-only (FormMain.pas miExportTWXClick -> TWXExport.ExportTWXFile;
    # Menu.pas has no export item). The .xdb is copied out by the Makefile after this
    # test and checked by test_oracle_xdb.py.
    S['twx_export_from_telnet_menu'] = False

    # ---- 6. leave everything clean -----------------------------------------
    twgame.quit_game(c)
    c.expect_plain(rb'Connection lost\.', 15)
    time.sleep(3)
    # the single TWGS node must be free again: connect to it directly and leave
    with TelnetClient(TWGS_HOST, 23) as d:
        out = to_text(d.expect_plain(rb'Please enter your name \(ENTER for none\): |currently full', 20))
        S.check('twgs_free_after_session', 'full' not in out, out)
        d.send('\r')
        d.expect_plain(rb'Selection \(\? for menu\): ', 20)
        d.send('Q')
        time.sleep(1)
    S['clean_exit'] = True
