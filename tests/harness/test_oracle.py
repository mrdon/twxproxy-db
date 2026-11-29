"""Oracle end-to-end session: runner -> original TWX Proxy 2.7.00a (Wine) -> TWGS.

Run through tests/harness/oracle_flow.sh (`make test-oracle`): it resets TWGS, restarts the oracle, stages the
Pack1 scripts, and serves the host-side requests this test makes through oracle.rpc() (GUI automation of the
original, file copies). The next test files (test_oracle_xdb.py, test_oracle_offline.py) read what this one
left in the oracle's volume.

One sequential live session (proxy menu state is global), recorded as raw + readable transcripts and
summary.json under test-results/phase0/oracle/:

  1  banner and fresh-state checks, connect through the proxy, log in as a new player
  2  Script menu with real Pack1 scripts staged at test time (1_KeepAlive resident + killed; 1_Move run to its end)
  3  binary capture switched on through Setup (twx-setup-logging); a clean span of play with no proxy menu or
     script output in it; a snapshot of the .cap taken at the end of the span
  4  Data menu: the proxy recorded what the game showed
  5  oracle_probe.ts walks setSectorParameter / delete stages; the .xdb is copied after each
  6  quit the game; export the database to .TWX through the original's tray menu
"""
from __future__ import annotations

import os
import re
import time

import oracle
import twgame
import twxexport
from oracle import CMD_PROMPT
from tnclient import TelnetClient, to_text

ORACLE_HOST = os.environ.get('ORACLE_HOST', 'twx-original')
ORACLE_PORT = int(os.environ.get('ORACLE_PORT', '2300'))
TWGS_HOST = os.environ.get('TWGS_HOST', 'twgs')

FRESH_HINT = ('Run this test through `make test-oracle` (it resets TWGS and restarts the oracle first); '
              'a re-run on a used oracle/TWGS is not valid.')
OF = '/work/out/oracle-files'                       # inside the oracle container
PLANET_PROMPT = rb'Planet command \(\?=help\) \[[A-Z]\] '
COMPUTER_PROMPT = rb'Computer command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? '
SCRIPT_PROMPT = rb'Script> '


def test_oracle_session():
    out = oracle.artifact_dir()
    for f in out.glob('*'):
        if f.is_file():
            f.unlink()
    S = oracle.Summary()
    c = None
    try:
        rpc = oracle.rpc()
        c, banner = oracle.open_terminal(ORACLE_HOST, ORACLE_PORT)
        _session(c, banner, S, rpc, out)
    finally:
        if c is not None:
            oracle.save_transcripts(c, out)
            c.close()
        S.save(out)


def script_menu(c):
    oracle.menu_open(c)
    oracle.menu_enter(c, 's', SCRIPT_PROMPT)


def load_script(c, name: str, compiling: bytes | None = None) -> None:
    """From the Script> menu: s, name. Loading closes the menu."""
    c.send('s')
    c.expect_plain(rb'Load Script> ', 10)
    c.send(name + '\r')
    c.expect_plain(rb'Loading and compiling script: scripts\\' + re.escape(name.encode()) + rb'\.ts', 20)


def _session(c: TelnetClient, banner: str, S: oracle.Summary, rpc: oracle.Rpc, out):
    # ---- 1. banner and fresh-state preconditions ---------------------------
    m = re.search(r'TWX Proxy Server (v\d+\.\d+\.\d+\w*)', banner)
    S.check('banner_version', m and m.group(1) == 'v2.7.00a', 'banner was:\n' + banner)
    S['proxy_version'] = m.group(1)
    S.check('fresh_db', 'w/ 1000 sectors and 0 warps' in banner, FRESH_HINT + '\nbanner:\n' + banner)
    S.check('no_server_connection', 'No server connections detected' in banner, FRESH_HINT)
    S.check('db_name', r'Using Database data\test.xdb' in banner)
    S['banner_log_line'] = re.search(r'You are logging to file: ([^\n]*)', banner).group(1)

    # ---- 2. $ menu, connect to the server, log in through the proxy --------
    oracle.menu_open(c)
    c.send('c')
    c.expect_plain(rb'Attempting to connect to: [\w.-]+:23', 10)
    c.expect_plain(rb'Connection accepted\.', 20)
    c.expect_plain(rb'Telnet connection detected', 10)
    trace = []
    sector0 = twgame.login(c, trace=trace)
    S['login_trace'] = trace
    S.check('new_player_path', any('start a new character' in t for t in trace),
            FRESH_HINT + '\nlogin prompts seen: %r' % trace)
    S['start_sector'] = sector0
    c.send('D')
    disp = to_text(c.expect_plain(CMD_PROMPT, 10))
    warps0 = oracle.parse_warps(disp)
    S.check('start_has_warps', len(warps0) > 0, disp)
    visited = {sector0: warps0}
    ports = []
    if re.search(r'^Ports\s*:', disp, re.M):
        ports.append(sector0)
    S['planet_in_start_sector'] = bool(re.search(r'^Planets\s*:', disp, re.M))

    # ---- 3. Pack1 scripts staged at test time (oracle_flow.sh `stage`) -----------------
    script_menu(c)
    listing = oracle.menu_enter(c, 'd', SCRIPT_PROMPT)
    S.check('script_dir_lists_pack1', all(n in listing for n in ('1_Move.ts', '1_KeepAlive.ts', '1_PortFast.ts', '1_Scout.ts')), listing)
    S.check('script_dir_lists_installer_scripts', 'ls_Alien411.ts' in listing, listing)
    S.check('script_none_active', 'No scripts are active' in oracle.menu_enter(c, 'i', SCRIPT_PROMPT))
    load_script(c, '1_KeepAlive')
    # 1_KeepAlive sends `#` at once, then waits 60 s on a delay trigger. The game answers with the player list.
    who = to_text(c.expect_plain(rb"Who's Playing.*?" + CMD_PROMPT, 15))
    S.check('keepalive_sent_hash_to_game', 'Civilian Tester' in who, who)
    script_menu(c)
    active = oracle.menu_enter(c, 'i', SCRIPT_PROMPT)
    S.check('keepalive_active', re.search(r'0\tscripts\\1_KeepAlive\.ts', active), active)
    trig = oracle.menu_enter(c, 't', SCRIPT_PROMPT)
    S.check('keepalive_delay_trigger', 'DELAY = [:WAIT, 60000]' in trig, trig)
    c.send('v')
    c.expect_plain(rb'blank to list them all\)\s*> ', 10)
    c.send('\r')
    dump = to_text(c.expect_plain(rb'Variable Dump Complete\.', 10))
    S.check('keepalive_var_dump_header', r'Variable dump for script: scripts\1_KeepAlive.ts' in dump, dump)
    c.expect_plain(SCRIPT_PROMPT, 10)
    c.send('k')
    c.expect_plain(rb'Kill> ', 10)
    c.send('0\r')
    c.expect_plain(rb'Script terminated: scripts\\1_KeepAlive\.ts', 10)
    oracle.menu_close_to_game(c, 2)

    # 1_Move: land on the home planet, move 1 unit of fuel ore planet -> same planet (the planet holds none).
    # It sends d, qd, l<planet>, tnt1.., tnl1.., l<planet> and halts once the planet screen is back.
    c.send('L')
    c.expect_plain(rb'Planet #\d+ in sector \d+: ', 15)
    land = to_text(c.expect_plain(PLANET_PROMPT, 10))
    S.check('landed_on_home_planet', 'Claimed by: Tester' in land, land)
    start = len(c.plain)
    script_menu(c)
    load_script(c, '1_Move')
    c.expect_plain(rb'Select Product:', 15)
    time.sleep(0.8)
    c.send('1')                                         # getConsoleInput SINGLEKEY: Fuel Ore
    for prompt, answer in ((rb'Enter planet ID to move to', '3'),
                           (rb'Enter sector of planet to move to \(S = same sector\)', 'S'),
                           (rb'Enter quantity to move', '1')):
        c.expect_plain(prompt, 10)
        c.send(answer + '\r')
    c.expect_plain(rb'Script terminated: scripts\\1_Move\.ts', 30)
    move_text = to_text(c.read_idle(2.5, 20))
    full = to_text(bytes(c.plain[start:]))
    S['move_script_game_echo'] = full
    S.check('move_banner', 'Move Product v2.00' in full, full)
    S.check('move_sent_planet_display', 'Planet command (?=help) [D] D' in full, full)
    S.check('move_blasted_off_and_relanded', 'Blasting off from' in full and full.count('Landing sequence engaged') >= 1, full)
    S.check('move_took_ore', re.search(r'<Take/Leave Products>.*?Which product are you taking\?.*?There aren\'t that many on the planet!', full, re.S), full)
    S.check('move_left_ore', re.search(r'\(L\)eave or \(T\)ake Product\? \[T\] L', full), full)
    script_menu(c)
    S.check('move_script_ended', 'No scripts are active' in oracle.menu_enter(c, 'i', SCRIPT_PROMPT))
    oracle.menu_close_to_game(c, 2, PLANET_PROMPT)
    c.send('Q')
    c.expect_plain(CMD_PROMPT, 15)
    S['pack1_scripts_run'] = ['1_KeepAlive', '1_Move']

    # ---- 4. binary capture span (no proxy menu, no script, nothing but the game's own output) ------
    S['setup_logging'] = rpc.call('twx-setup-logging --log on --ansi on --binary on')
    c.read_idle(1.0, 10)
    raw0, plain0 = len(c.raw_received), len(c.plain)
    # fighters: the starting ship has 30; leave 1 defending the sector (a TSpaceObject in the .xdb)
    c.send('F')
    c.expect_plain(rb'How many fighters do you want defending this sector\? ', 10)
    c.send('1\r')
    c.expect_plain(rb'Should they be \(D\)efensive, \(O\)ffensive or Charge a \(T\)oll \? ', 10)
    c.send('D')
    c.expect_plain(CMD_PROMPT, 10)
    c.send('D')
    disp = to_text(c.expect_plain(CMD_PROMPT, 10))
    S.check('fighter_deployed', re.search(r'Fighters\s*: 1 \(yours\) \[Defensive\]', disp), disp)
    S['fighter_sector'] = sector0
    here, hops = sector0, 0
    while (hops < 3 or not ports) and hops < 14:    # walk (no revisits) until 3 hops are made and a port has shown up
        nxt = next((w for w in visited[here] if w not in visited), None) or visited[here][0]
        here, text = oracle.move_to(c, nxt)
        S.check('moved_%d' % hops, here == nxt, text)
        visited[here] = oracle.parse_warps(text)
        if re.search(r'^Ports\s*:', text, re.M):
            ports.append(here)
        hops += 1
    S['span_hops'] = hops
    S['visited_sectors'] = {str(k): v for k, v in visited.items()}
    S['port_sectors'] = ports
    if ports:   # computer port report for the last port seen
        c.send('C')
        c.expect_plain(COMPUTER_PROMPT, 10)
        c.send('R')
        c.expect_plain(rb'What sector is the port in\? \[\d+\] ', 10)
        c.send('%d\r' % ports[-1] if ports[-1] != here else '\r')
        rep = to_text(c.expect_plain(COMPUTER_PROMPT, 10))
        S.check('port_report', 'Commerce report for' in rep, rep)
        S['port_report_sector'] = ports[-1]
        S['port_report_text'] = rep
        c.send('Q')
        c.expect_plain(CMD_PROMPT, 10)
        # CIM port report (`^` R Q): the proxy sets LastPortCIM and refreshes port data from it
        c.send('^')
        c.expect_plain(rb': ', 10)
        c.send('R')
        cim = to_text(c.expect_plain(rb'\n: ', 10))
        S['cim_report'] = cim
        c.send('Q')
        c.expect_plain(CMD_PROMPT, 10)
    c.read_idle(1.0, 10)
    raw1, plain1 = len(c.raw_received), len(c.plain)
    (out / 'terminal.span.raw').write_bytes(bytes(c.raw_received[raw0:raw1]))
    S['span'] = {'raw_start': raw0, 'raw_end': raw1, 'plain_start': plain0, 'plain_end': plain1}
    S['snapcap_span'] = rpc.call('@snapcap span')

    # ---- 5. Data menu: display a visited sector, proxy must have recorded it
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

    # ---- 5b. export the database to .TWX while connected (tray menu Data > Export TWX File) -------------
    S['snap_pre_export'] = rpc.call('@snap pre_export')
    S['twx_export'] = rpc.call('@export-nocwd %s/twx/session.twx' % OF, timeout=120)
    S['twx_export_from_telnet_menu'] = False     # Menu.pas has no export item; only the tray menu does
    # quirk of the original: the save dialog leaves the process in another directory and the export handler does not
    # restore it, so a relative `scripts\name.ts` lookup now fails until some other dialog handler resets it
    script_menu(c)
    c.send('s')
    c.expect_plain(rb'Load Script> ', 10)
    c.send('1_KeepAlive\r')
    after = to_text(c.read_idle(2.0, 15))
    S['cwd_quirk_text'] = after
    S.check('cwd_quirk_script_not_found_after_export', 'Script compilation error: Cannot open file "C:\\TWX27\\1_KeepAlive"' in after, after)
    S['cwd_reset'] = rpc.call('twx-reset-cwd', timeout=120)

    # ---- 6. oracle_probe.ts: sector parameters, one stage per `~` typed at the terminal -------------
    here_now = here
    script_menu(c)
    load_script(c, 'oracle_probe')
    c.expect_plain(rb'PROBE: ready for stage 1 sector=(\d+)', 10)
    S['probe_sector'] = here_now
    for stage in range(1, 7):
        if stage == 6:       # reopen the database (import of an all-unexplored file, keep-recent): rebuilds the free-record cache
            t0 = 2000000000      # 2033: newer than any sector, so keep-recent imports these
            crafted = twxexport.crafted_records(t0)
            S.check('crafted_sectors_unvisited', not (set(visited) & set(crafted)), 'visited %r' % sorted(visited))
            rpc.put('crafted.twx', twxexport.build(1000, crafted, time_created=1700000000))
            S['reopen_import'] = rpc.call('twx-import-twx %s/in/crafted.twx keep' % OF, timeout=120)
            S['probe_snap_5b'] = rpc.call('@snap probe_5b')
        if stage == 3:       # a variable dump of a script that is paused on a text-out trigger
            script_menu(c)
            c.send('v')
            c.expect_plain(rb'blank to list them all\)\s*> ', 10)
            c.send('\r')
            vd = to_text(c.expect_plain(rb'Variable Dump Complete\.', 10))
            S.check('probe_var_dump', re.search(r'"\$SEC" = "%d"' % here_now, vd) and '"$STAGE" = "3"' in vd, vd)
            S['probe_var_dump'] = vd
            c.expect_plain(SCRIPT_PROMPT, 10)
            oracle.menu_close_to_game(c, 2)
        c.send('~')
        c.expect_plain(rb'PROBE: stage %d done: ([^\n]*)' % stage, 10)
        c.expect_plain(rb'PROBE: (ready for stage %d|done)' % (stage + 1), 10)
        S['probe_snap_%d' % stage] = rpc.call('@snap probe_%d' % stage)
    S['probe_stages'] = 6
    c.read_idle(0.5, 5)
    script_menu(c)
    S.check('probe_script_ended', 'No scripts are active' in oracle.menu_enter(c, 'i', SCRIPT_PROMPT))
    oracle.menu_close_to_game(c, 2)

    # ---- 7. leave the game, then export the database through the original's tray menu ---------------
    twgame.quit_game(c)
    c.expect_plain(rb'Connection lost\.', 15)
    time.sleep(3)
    S['snapcap_full'] = rpc.call('@snapcap full')
    S['snap_final'] = rpc.call('@snap final')
    S['twx_export_final'] = rpc.call('twx-export-twx %s/twx/final.twx' % OF, timeout=120)
    with TelnetClient(TWGS_HOST, 23) as d:        # the single TWGS node must be free again
        o = to_text(d.expect_plain(rb'Please enter your name \(ENTER for none\): |currently full', 20))
        S.check('twgs_free_after_session', 'full' not in o, o)
        d.send('\r')
        d.expect_plain(rb'Selection \(\? for menu\): ', 20)
        d.send('Q')
        time.sleep(1)
    S['clean_exit'] = True
