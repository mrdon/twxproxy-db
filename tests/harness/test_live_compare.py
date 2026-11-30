"""T7: structural comparison of the live session through the oracle and through the port.

Input: test-results/phase3/live/{oracle,port}/ written by live_session.py (run via `make verify-headless`).
Every check is one test; a failing check lists the differences with excerpts from BOTH sides. Output:
test-results/phase3/live/summary.json and report.md. Normalisations are named in livecmp.NORMS and are
reported with how often they fired. There is no fuzzy matching beyond them.
"""
from __future__ import annotations

import json
import re
import sys
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 't2'))
import livecmp as C  # noqa: E402

LIVE = C.LIVE
RESULTS: list[dict] = []
CHECKS: list = []


def check(name, group, what):
    def deco(fn):
        CHECKS.append((name, group, what, fn))
        return fn
    return deco


def load():
    try:
        o, p = C.Run('oracle'), C.Run('port')
        RUNS.update(oracle=o, port=p)
        return o, p
    except FileNotFoundError as e:
        pytest.fail('missing session artifacts (%s): run `make verify-headless`' % e)


class Diff(Exception):
    """A failed check; message = precise differences with excerpts."""


def _excerpt(t, n=700):
    t = t or ''
    return t if len(t) <= n else t[:n] + '...[%d more chars]' % (len(t) - n)


# ---------------------------------------------------------------------------------------------------------
# generic step comparison
# ---------------------------------------------------------------------------------------------------------
HEAP_RX = re.compile(r'\n*Memory heap status:.*?(?=\n[A-Za-z]+> |\Z)', re.S)


RUNS: dict = {}          # side -> Run of the comparison in progress (LIVE_NPC evidence: the side's own server text)


def _npc_evidence(side):
    r = RUNS.get(side)
    ro = RUNS.get('port' if side == 'oracle' else 'oracle')
    C.npc_context(_server_lines(r) if r is not None else None, _server_lines(ro) if ro is not None else None)


def n_text(t, heap=True, raw=None, side=None):
    C.redraw_context(raw, side)        # MENU_REDRAW fires only on prompts the raw bytes show erased for server data
    _npc_evidence(side)                # LIVE_NPC removes only event lines the side's own server sent
    try:
        t = C.normalise(t)
    finally:
        C.redraw_context(None)
        C.npc_context(None)
    if heap:
        t, n = HEAP_RX.subn('\n<HEAPDUMP>', t)
        C.hit('HEAPDUMP', n)
    return t


C.NORMS['HEAPDUMP'] = ('the data menu "total" report appends the Delphi memory-manager statistics (heap sizes, '
                       'script command counters): meaningless for the port, removed from both sides')
C.NORMS['QT_TRAY_NOICON'] = ('GUI port only (port-build.txt "port kind gui"): Qt prints "QSystemTrayIcon::setVisible: No Icon set" on stderr '
                             'once at start; the tray icon is shown only after a database is opened (docs/not-ported.md, macOS/Qt tray note; '
                             'the original shows the exe icon from the start). A stderr line of the toolkit, no protocol or file behaviour; '
                             'only that exact line is dropped from the GUI\'s stderr, anything else the GUI prints still fails the check')
GUI_STDERR_BENIGN = ('QSystemTrayIcon::setVisible: No Icon set',)


def shape(t, start, raw, side):
    """C.shape with the side's MENU_REDRAW/DUP_PROMPT (raw) and LIVE_NPC (own server text) evidence."""
    _npc_evidence(side)
    try:
        return C.shape(t, start, raw, side)
    finally:
        C.npc_context(None)


def step_pair(o, p, name):
    so, sp = o.step(name), p.step(name)
    if so is None or sp is None:
        raise Diff('step %r missing: oracle=%s port=%s' % (name, so is not None, sp is not None))
    return so, sp


def cmp_step(o, p, name, raw=False, shape_mode=False, start=None, transform=None, relogin=False):
    so, sp = step_pair(o, p, name)
    msgs = []
    for side, s in (('oracle', so), ('port', sp)):
        if s.get('error'):
            msgs.append('%s step failed: %s' % (side, s['error'].splitlines()[0][:300]))
    if msgs:
        raise Diff('\n'.join(msgs) + '\n--- oracle text:\n%s\n--- port text:\n%s' % (_excerpt(so['text']), _excerpt(sp['text'])))
    if raw and so['raw'] != sp['raw']:
        raise Diff('raw bytes differ (%d vs %d bytes):\n%s' % (len(so['raw']), len(sp['raw']), C.udiff(repr(so['raw']), repr(sp['raw']))))
    to, tp = so['text'], sp['text']
    if relogin:
        def rl(r, t):
            n = r.facts.get('relogin_sector')
            if n is None:
                return t
            return C.sub_sector(t, n, '<RELOGIN>')
        to, tp = rl(o, to), rl(p, tp)
    if transform:
        to, tp = transform(to), transform(tp)
    if shape_mode:
        a, b = shape(to, o.facts.get('start_sector'), so['raw'], 'oracle'), shape(tp, p.facts.get('start_sector'), sp['raw'], 'port')
    else:
        a, b = n_text(to, raw=so['raw'], side='oracle'), n_text(tp, raw=sp['raw'], side='port')
        if a != b:
            a, b = C.cut_at_npc(a, b, _server_lines(o), _server_lines(p))
    if a != b and not shape_mode and _merged_equal(o, p, name, transform, relogin):
        C.hit('READ_BOUNDARY')
        return
    if a != b:
        raise Diff('text differs after normalisation:\n' + C.udiff(a, b) +
                   '\n--- oracle (excerpt):\n%s\n--- port (excerpt):\n%s' % (_excerpt(a, 500), _excerpt(b, 500)))


def _server_lines(r):
    """Lines of the side's own server text (LIVE_NPC_TAIL evidence), None without a recording tap."""
    if not list(r.dir.glob('upstream-*.srv.jsonl')):
        return None
    return _server(r)[1]


def _merged_equal(o, p, name, transform=None, relogin=False):
    """READ_BOUNDARY: the step before + this step + the step after read as one text on both sides."""
    def merged(r):
        names = [s['name'] for s in r.steps]
        if name not in names:
            return None
        i = names.index(name)
        grp = name.split('_')[0]
        idx = [j for j, nm in enumerate(names) if nm.split('_')[0] == grp] if grp in ('ztm', 'query', 'manifest', 'zbot', 'mombot') else \
            list(range(max(0, i - 1), min(len(names), i + 2)))
        t = ''.join(r.steps[j]['text'] for j in idx)
        raw = b''.join(r.steps[j]['raw'] for j in idx)
        if relogin and r.facts.get('relogin_sector') is not None:
            t = C.sub_sector(t, r.facts['relogin_sector'], '<RELOGIN>')
        t = n_text(transform(t) if transform else t, raw=raw, side=r.side)
        return re.sub(r'\n{2,}', '\n', t)       # whitespace-only differences at a boundary
    a, b = merged(o), merged(p)
    return a is not None and a == b


def register_steps(group, names_fn, **kw):
    """Register one check per step name found in the ORACLE run (the reference)."""
    try:
        ref = C.Run('oracle')
        names = names_fn(ref)
    except FileNotFoundError:
        names = []
    for nm in names:
        CHECKS.append(('%s:%s' % (group, nm), group, 'step %s: text equal after named normalisations%s' % (
            nm, ' + raw bytes identical' if kw.get('raw') else ''),
            (lambda o, p, nm=nm: cmp_step(o, p, nm, **kw))))


STATIC = ('banner', 'menu_open', 'main_', 'data_enter', 'data_?', 'data_help', 'script_enter', 'script_?', 'script_help',
          'port_', 'setup_', 'script_dir', 'script_active', 'script_triggers_none', 'script_kill_none', 'data_empty',
          'script_leave', 'data_leave', 'menu_close')


def _is_static(nm):
    return any(nm.startswith(x) for x in STATIC) and not nm.startswith('data_empty_total')


# raw bytes identical where no variable data is involved (menus, help text, empty-database answers)
register_steps('menus-raw', lambda r: [s['name'] for s in r.steps[:r.names('menu_close')[0] and r.steps.index(r.step('menu_close')) + 1]
                                       if _is_static(s['name']) and s['name'] not in ('banner', 'script_dir')], raw=True)
CHECKS.append(('menus-banner', 'menus', 'welcome banner: text equal after CLOCK/LOGFILE/CLIENTIP', lambda o, p: cmp_step(o, p, 'banner')))
CHECKS.append(('menus-script-dir', 'menus', 'script directory listing (same files, same order, same formatting): raw bytes identical',
               lambda o, p: cmp_step(o, p, 'script_dir', raw=True)))
CHECKS.append(('menus-empty-total', 'menus', 'data menu total scanned on empty database (heap dump removed)',
               lambda o, p: cmp_step(o, p, 'data_empty_total')))


# ---------------------------------------------------------------------------------------------------------
# session health: no step failed on either side (the port is expected to fail here first)
# ---------------------------------------------------------------------------------------------------------
@check('health-oracle-no-step-errors', 'health', 'every scripted step succeeded through the ORACLE (otherwise the harness is wrong)')
def _h_o(o, p):
    bad = [s for s in o.steps if s.get('error') or s.get('skipped')]
    if bad:
        raise Diff('\n'.join('%s: %s' % (s['name'], (s.get('error') or s.get('skipped')).splitlines()[0][:200]) for s in bad))


@check('health-port-no-step-errors', 'health', 'every scripted step succeeded through the PORT')
def _h_p(o, p):
    bad = [s for s in p.steps if s.get('error') or s.get('skipped')]
    if bad:
        raise Diff('%d steps failed:\n' % len(bad) + '\n'.join(
            '%s: %s' % (s['name'], (s.get('error') or s.get('skipped')).splitlines()[0][:220]) for s in bad[:40]))


ERROR_PATTERNS = ['NOT PORTED', 'Unknown command', 'run-time error', 'Access violation', 'access violation',
                  'Script compilation error', 'Exception', 'EAccessViolation', 'Runtime error', 'Segmentation']


@check('health-error-texts-same', 'health',
       'error texts (run-time error, compilation error, access violation, NOT PORTED, Unknown command) occur in the same steps with the same text on both sides')
def _h_err(o, p):
    out = []
    for nm in sorted({s['name'] for s in o.steps} | {s['name'] for s in p.steps}):
        def hits(r):
            s = r.step(nm)
            if not s:
                return []
            return sorted({C.norm_progdir(ln.strip()) for ln in (s['text'] or '').split('\n') if any(k in ln for k in ERROR_PATTERNS)})
        a, b = hits(o), hits(p)
        if a != b:
            out.append('step %s:\n  oracle: %s\n  port:   %s' % (nm, a, b))
    if out:
        raise Diff('\n'.join(out[:30]))


@check('health-port-process-output', 'health', 'twxpd stdout/stderr: no crash, no unexpected NOT PORTED lines beyond the GUI/tray ones printed at start')
def _h_proc(o, p):
    lines = []
    for f in ('twxpd.stdout', 'twxpd.stderr'):
        fp = LIVE / 'port' / f
        if fp.exists():
            lines += [(f, ln) for ln in fp.read_text(errors='replace').splitlines() if ln.strip()]
    start_only = ('GUI form (main)', 'GUI tray')
    bk = LIVE / 'port-build.txt'
    gui = bk.exists() and 'port kind gui' in bk.read_text(errors='replace')
    bad = []
    for f, ln in lines:
        if any(k in ln for k in start_only):
            continue
        if gui and f == 'twxpd.stderr' and ln.strip() in GUI_STDERR_BENIGN:
            C.hit('QT_TRAY_NOICON')
            continue
        bad.append((f, ln))
    if bad:
        raise Diff('twxpd printed:\n' + '\n'.join('%s: %s' % x for x in bad[:40]))


# ---------------------------------------------------------------------------------------------------------
# connect, login, exploration
# ---------------------------------------------------------------------------------------------------------
@check('connect-handshake', 'connect', '`$` `c`: "Attempting to connect" ... "Telnet connection detected": text equal (CLOCK)')
def _connect(o, p):
    cmp_step(o, p, 'connect')


def _login_tail(t):
    """Everything up to the start-sector-dependent sector display at the end of the login."""
    i = t.rfind('Command [TL=')
    return t[:i] if i >= 0 else t


@check('login-new-player', 'connect', 'new-player login through the proxy: same prompts in the same order (login_trace); the character-creation dialogue from "start a new character" on has the same shape (the TWGS intro animation before it is timing dependent and not compared)')
def _login(o, p):
    def trace(r):
        return [re.sub(r'\(Class [A-Z],[^)]*\)', '(Class <C>)', re.sub(r'\[\d+\]', '[<START>]', x)) for x in (r.facts.get('login_trace') or [])]
    msgs = []
    if trace(o) != trace(p):
        msgs.append('login prompt trace differs:\noracle: %r\nport:   %r' % (trace(o), trace(p)))
    for r in (o, p):
        if r.step('login') and r.step('login').get('error'):
            msgs.append('%s login failed: %s' % (r.side, r.step('login')['error'][:300]))
    if not msgs:
        def tail(r):
            t = r.step('login')['text']
            i = t.find('start a new character')
            return t[i:] if i >= 0 else t
        a = shape(tail(o), o.facts.get('start_sector'), o.step('login')['raw'], 'oracle')
        b = shape(tail(p), p.facts.get('start_sector'), p.step('login')['raw'], 'port')
        if a != b:
            msgs.append('character-creation dialogue differs:\n' + C.udiff(a, b))
    if msgs:
        raise Diff('\n'.join(msgs))


@check('explore-walk-to-sector-1', 'explore', 'both runs plotted a course from the random start sector to sector 1 and arrived there; plotter text has the same shape')
def _walk1(o, p):
    msgs = []
    for r in (o, p):
        path = r.facts.get('path_to_1') or []
        if not path or path[-1] != 1:
            msgs.append('%s: no path to sector 1 (%r)' % (r.side, path))
        bad = [n for n in r.names('walk1_') if r.step(n).get('error')]
        if bad:
            msgs.append('%s: failed moves %s' % (r.side, bad))
    try:
        cmp_step(o, p, 'plot_start_to_1', shape_mode=True, transform=lambda t: re.sub(r'\d+ > .*?(?=\n\n)', 'PATH', t, flags=re.S))
    except Diff as e:
        msgs.append(str(e))
    if msgs:
        raise Diff('\n'.join(msgs))


@check('explore-walk-display-shape', 'explore', 'each move along the start walk prints a well-formed sector display on both sides (shape only: start-dependent)')
def _walk_shape(o, p):
    msgs = []
    for r in (o, p):
        for nm in r.names('walk1_') + ['display_start']:
            s = r.step(nm)
            if s and not re.search(r'Sector\s+:\s+\d+ in ', s['text']) or (s and 'Warps to Sector' not in s['text']):
                msgs.append('%s %s: not a sector display:\n%s' % (r.side, nm, _excerpt(s['text'], 400)))
    if msgs:
        raise Diff('\n'.join(msgs[:8]))


register_steps('explore', lambda r: [n for n in (r.names('display_1') + r.names('port_report_1') + r.names('plot_1_to_299') +
                                                 r.names('walk2_') + r.names('display_299') + r.names('port_report_299') +
                                                 r.names('side_') + r.names('scan_S') + r.names('computer_I') +
                                                 r.names('ship_info_I') + r.names('game_V'))])


def _cim_rows(text, common):
    rows = []
    for ln in text.split('\n'):
        m = re.match(r'\s*(\d+)\s', ln)
        if m and int(m.group(1)) in common:
            rows.append(' '.join(ln.split()))
    return rows


def _common_sectors(o, p):
    def seen(r):
        return {int(k) for k in r.facts.get('visited', {})}
    # start sectors are excluded: how a sector was first seen (login screen vs arrival by move) differs, and
    # the home planet is attached there (START normalisation)
    common = seen(o) & seen(p) - {o.facts.get('start_sector'), p.facts.get('start_sector')}
    C.hit('START', 1)
    return common


for _nm in ('cim_after_walk1', 'cim_end'):
    def _cim(o, p, _nm=_nm):
        so, sp = step_pair(o, p, _nm)
        if so.get('error') or sp.get('error'):
            raise Diff('step failed: oracle=%s port=%s' % (so.get('error'), sp.get('error')))
        common = _common_sectors(o, p)
        if _nm == 'cim_after_walk1':          # only what both had visited by then
            common = (set(o.facts.get('path_to_1', [])) & set(p.facts.get('path_to_1', []))) - {o.facts.get('start_sector'), p.facts.get('start_sector')}
        a, b = _cim_rows(so['text'], common), _cim_rows(sp['text'], common)
        a, b = [C.cim_amounts(x) for x in a], [C.cim_amounts(x) for x in b]
        C.hit('COMMON_ROWS')
        if not a:
            raise Diff('no CIM rows for common sectors %s in the oracle text:\n%s' % (sorted(common)[:20], _excerpt(so['text'])))
        if a != b:
            raise Diff('CIM rows for sectors visited by both differ:\n' + C.udiff('\n'.join(a), '\n'.join(b)))
    CHECKS.append(('explore:%s' % _nm, 'explore', 'CIM download (warps `I`, ports `R`): rows of sectors visited in both runs equal', _cim))


@check('explore-start-independent-facts', 'explore', 'facts both runs must share: path from sector 1 to the StarDock, and the sectors reached')
def _facts(o, p):
    msgs = []
    for k in ('path_1_to_dock',):
        if o.facts.get(k) != p.facts.get(k):
            msgs.append('%s: oracle %r port %r' % (k, o.facts.get(k), p.facts.get(k)))
    if msgs:
        raise Diff('\n'.join(msgs))


# ---------------------------------------------------------------------------------------------------------
# data menu
# ---------------------------------------------------------------------------------------------------------
def _data_names(r):
    start = r.facts.get('start_sector')
    return [n for n in r.names('data_') if n not in ('data_open', 'data_close', 'data_sector_%s' % start, 'data_course_start_1')]


def _visitcount(t):
    t, n = re.subn(r'(Visual/holo|Density|Calculation|Total scanned|Total accounted for): \d+ \(\d+%\)', r'\1: <N> (<P>%)', t)
    C.hit('VISITCOUNT', n)
    return t


register_steps('data', lambda r: [n for n in _data_names(r) if n not in ('data_total', 'data_holo_1')])


@check('data:data_holo_1', 'data', 'simulated holo scan from sector 1 lists exactly the neighbours of sector 1 that this run has visited (the set depends on the random start walk: checked within each run, not across runs)')
def _holo1(o, p):
    msgs = []
    for r in (o, p):
        s = r.step('data_holo_1')
        if not s or s.get('error'):
            msgs.append('%s: step missing or failed' % r.side)
            continue
        shown = sorted(int(x) for x in re.findall(r'Sector\s+:\s+(\d+) in', s['text']))
        w1 = (r.facts.get('visited', {}).get('1') or {}).get('warps', [])
        vis = {int(k) for k in r.facts.get('visited', {})}
        want = sorted(set(w1) & vis)
        C.hit('VISITED_MARK')
        if shown != want:
            msgs.append('%s: holo from 1 shows sectors %s, expected visited neighbours %s\n%s' % (r.side, shown, want, _excerpt(s['text'], 500)))
    if msgs:
        raise Diff('\n'.join(msgs))


CHECKS.append(('data:data_total', 'data', 'data menu total scanned: same layout; counts replaced (VISITCOUNT) and checked against own visits in data-total-matches-visits',
               lambda o, p: cmp_step(o, p, 'data_total', transform=_visitcount)))
CHECKS.append(('data:data_sector_start', 'data', 'proxy answer for the random start sector: same structure',
               lambda o, p: cmp_step(o, p, 'data_sector_%s' % o.facts['start_sector'], shape_mode=True)
               if False else _data_start(o, p)))


def _data_start(o, p):
    so = o.step('data_sector_%s' % o.facts.get('start_sector'))
    sp = p.step('data_sector_%s' % p.facts.get('start_sector'))
    if not so or not sp or so.get('error') or sp.get('error'):
        raise Diff('step missing or failed: oracle=%s port=%s' % (so and so.get('error'), sp and sp.get('error')))
    a = shape(so['text'], o.facts['start_sector'], so['raw'], 'oracle')
    b = shape(sp['text'], p.facts['start_sector'], sp['raw'], 'port')
    if a != b:
        raise Diff(C.udiff(a, b))


@check('data-matches-game', 'data', 'within each run, the proxy database answers (D D n) agree with what the game itself printed: warp list, port, last-seen')
def _data_vs_game(o, p):
    msgs = []
    for r in (o, p):
        for k, d in r.facts.get('visited', {}).items():
            s = r.step('data_sector_%s' % k)
            if not s:
                continue            # only a sample is queried
            t = s['text']
            warps = [int(x) for x in re.findall(r'\d+', (re.search(r'Warps to Sector\(s\)\s*:\s*([^\n]*)', t) or [None, ''])[1])]
            if warps != d.get('warps'):
                msgs.append('%s sector %s: game warps %s, proxy %s\n%s' % (r.side, k, d.get('warps'), warps, _excerpt(t, 300)))
            gp, pp = d.get('port'), re.search(r'^Ports\s*:\s*([^,\n]+), Class (\d+) \(([^)]*)\)', t, re.M)
            if bool(gp) != bool(pp) or (gp and (gp['name'], gp['class']) != (pp.group(1).strip(), int(pp.group(2)))):
                msgs.append('%s sector %s: game port %r, proxy port %r' % (r.side, k, gp, pp and pp.group(0)))
            if 'Last seen' not in t and 'last seen' not in t:
                msgs.append('%s sector %s: no "last seen" marker:\n%s' % (r.side, k, _excerpt(t, 300)))
    if msgs:
        raise Diff('\n'.join(msgs[:10]))


@check('data-total-matches-visits', 'data', 'within each run, "Total scanned" equals the number of distinct sectors visited')
def _data_total(o, p):
    msgs = []
    for r in (o, p):
        t = (r.step('data_total') or {}).get('text', '')
        m = re.search(r'Total scanned: (\d+)', t)
        vis = len(r.facts.get('visited', {}))
        if not m or int(m.group(1)) != vis:
            msgs.append('%s: Total scanned %s, visited %d\n%s' % (r.side, m and m.group(1), vis, _excerpt(t, 400)))
    if msgs:
        raise Diff('\n'.join(msgs))


# ---------------------------------------------------------------------------------------------------------
# scripts and bots
# ---------------------------------------------------------------------------------------------------------
register_steps('scripts', lambda r: [s['name'] for s in r.steps if s['name'].startswith(('missing_', 'ztm_', 'query_', 'manifest_'))])
register_steps('bots', lambda r: [s['name'] for s in r.steps if s['name'].startswith(('zbot_', 'mombot_'))], relogin=True)


@check('bots:relogin_after_zbot', 'bots', 'after Zedbot the player is back at the TWGS login (the bot logged out and its re-login failed: no login name/password in the proxy database): same character-creation dialogue (shape), re-entering at a random sector')
def _relogin(o, p):
    msgs = []
    for r in (o, p):
        st = r.step('relogin_after_zbot')
        if not st or st.get('error'):
            msgs.append('%s: relogin failed: %s' % (r.side, st and st.get('error')))
    if msgs:
        raise Diff('\n'.join(msgs))

    def tail(r):
        t = r.step('relogin_after_zbot')['text']
        i = t.find('start a new character')
        return t[i:] if i >= 0 else t
    a = shape(tail(o), o.facts.get('relogin_sector'), o.step('relogin_after_zbot')['raw'], 'oracle')
    b = shape(tail(p), p.facts.get('relogin_sector'), p.step('relogin_after_zbot')['raw'], 'port')
    if a != b:
        raise Diff(C.udiff(a, b))
CHECKS.append(('quit', 'quit', 'leave the game and TWGS cleanly', lambda o, p: cmp_step(o, p, 'quit_game')))


# ---------------------------------------------------------------------------------------------------------
# what each proxy sent upstream (recording tap)
# ---------------------------------------------------------------------------------------------------------
def _p2s_by_step(r):
    """Bytes the proxy sent to the game, assigned to the step during which they were sent (wall-clock based)."""
    t0 = r.facts.get('t0_epoch')
    files = sorted(r.dir.glob('upstream-*.srv.jsonl'))
    if not files or t0 is None:
        return None
    starts = [(s['t'] + t0, s['name']) for s in r.steps]
    out = {}
    for f in files:
        ev = [json.loads(ln) for ln in f.read_text().splitlines()[1:]]
        last_t = max([e['t'] for e in ev] or [0])
        base = (r.facts.get('upstream_accept_epoch') or {}).get(f.name, f.stat().st_mtime - last_t)   # accept time of this connection
        for e in ev:
            if e.get('dir') != 'p2s' or 'hex' not in e:
                continue
            t = base + e['t']
            name = None
            for st, nm in starts:
                if st <= t + 0.3:                  # steps are stamped when they start; allow the clock skew of the tap
                    name = nm
            out.setdefault(name, bytearray()).extend(bytes.fromhex(e['hex']))
    return out


def _both_windows(o, p, uo, up):
    def win(r, u):
        names = [s['name'] for s in r.steps]
        a, b = names.index('zbot_load'), names.index('quit_game')
        return b''.join(bytes(u.get(n, b'')) for n in names[a:b])
    return win(o, uo) == win(p, up)


@check('upstream-script-windows', 'upstream', 'bytes each proxy sent to the game while each script ran (terminal keys + script `send`s), from the recording tap')
def _upstream(o, p):
    uo, up = _p2s_by_step(o), _p2s_by_step(p)
    if uo is None or up is None:
        raise Diff('no upstream capture: oracle=%s port=%s' % (uo is not None, up is not None))
    groups = {'ztm': ('ztm_load', 'query_load'), 'query': ('query_load', 'manifest_load'), 'manifest': ('manifest_load', 'zbot_load'),
              'zbot': ('zbot_load', 'mombot_load'), 'mombot': ('mombot_load', 'quit_game')}
    msgs = []
    for g, (a, b) in groups.items():
        def win(r, u):
            names = [s['name'] for s in r.steps]
            if a not in names or b not in names:
                return None
            seg = names[names.index(a):names.index(b)]
            return b''.join(bytes(u.get(n, b'')) for n in seg)
        wo, wp = win(o, uo), win(p, up)
        if wo is None or wp is None:
            msgs.append('%s: window missing' % g)
        elif wo != wp and g in ('zbot', 'mombot') and _both_windows(o, p, uo, up) is True:
            C.hit('READ_BOUNDARY')
        elif wo != wp:
            msgs.append('%s: oracle sent %d bytes, port %d bytes\n%s' % (g, len(wo), len(wp), C.udiff(repr(wo), repr(wp))))
    if msgs:
        raise Diff('\n'.join(msgs))


# ---------------------------------------------------------------------------------------------------------
# database and files after the session
# ---------------------------------------------------------------------------------------------------------
def _xdb(r):
    import xdbdump
    f = None
    for cand in (r.dir / 'data' / 'data' / 'test.xdb', r.dir / 'data' / 'test.xdb'):
        if cand.exists():
            f = cand
            break
    if f is None:
        raise Diff('%s: no test.xdb copied out under %s' % (r.side, r.dir / 'data'))
    return xdbdump.dump(f.read_bytes())


def _kinds(s):
    k = set()
    if s['warp'][0]:
        k.add('warps')
    if s['port']['name']:
        k.add('port')
    if s['port']['update'] != '0' * 16:
        k.add('port_report')
    if s['constellation']:
        k.add('constellation')
    if s['beacon']:
        k.add('beacon')
    if s['update'] != '0' * 16:
        k.add('updated')
    if s['density'] != -1:
        k.add('density')
    if s['explored']:
        k.add('explored')
    for f in ('planets', 'traders', 'ships', 'vars'):
        if s[f]:
            k.add(f)
    if s['figs']['quantity'] or s['figs']['owner']:
        k.add('figs')
    return k


STATIC_FIELDS = ['warp', 'warps', 'constellation', 'beacon', 'navhaz', 'anomaly']


@check('xdb-header', 'xdb', 'database header identical except documented exceptions (last_port_cim is a timestamp)')
def _xdb_header(o, p):
    ho, hp = _xdb(o)['header'], _xdb(p)['header']
    diffs = {k: (ho[k], hp[k]) for k in ho if ho[k] != hp[k] and k != 'last_port_cim'}
    C.hit('CLOCK', 1 if ho['last_port_cim'] != hp['last_port_cim'] else 0)
    mo, mp = _model(o), _model(p)
    for k in ('stardock', 'alpha_centauri', 'rylos'):
        # HEADER_OWN_SERVER: a special sector only one side's random walk reached (the two servers showed different
        # things): that side's value is checked against its own server in xdb-own-server instead
        if k in diffs and mo.header[k] != mp.header[k]:
            C.hit('HEADER_OWN_SERVER')
            del diffs[k]
    if diffs:
        raise Diff('header fields differ (oracle, port): %r' % diffs)


@check('xdb-static-data-common-sectors', 'xdb', 'sectors visited by BOTH runs: warps, constellation, beacon, navhaz, anomaly, port name/class/products identical')
def _xdb_static(o, p):
    do, dp = _xdb(o), _xdb(p)
    common = _common_sectors(o, p)
    msgs = []
    for n in sorted(common):
        so, sp = do['sectors'][n - 1], dp['sectors'][n - 1]
        for f in STATIC_FIELDS:
            a_, b_ = so[f], sp[f]
            if f == 'constellation':
                a_, b_ = a_.replace(' (unexplored)', ''), b_.replace(' (unexplored)', '')      # VISITED_MARK
            if a_ != b_:
                msgs.append('sector %d %s: oracle %r port %r' % (n, f, so[f], sp[f]))
        for f in ('name', 'dead', 'class_index', 'buy_product'):
            if so['port'][f] != sp['port'][f]:
                msgs.append('sector %d port.%s: oracle %r port %r' % (n, f, so['port'][f], sp['port'][f]))
    if not common:
        msgs.append('no sectors visited by both runs')
    if msgs:
        raise Diff('%d differences over %d common sectors %s:\n%s' % (len(msgs), len(common), sorted(common), '\n'.join(msgs[:40])))


@check('xdb-visit-dependent-common-sectors', 'xdb', 'sectors visited by BOTH runs: port amounts/percent, explored, density, planets/traders/ships/figs (not time stamps)')
def _xdb_dyn(o, p):
    do, dp = _xdb(o), _xdb(p)
    msgs = []
    relog = {o.facts.get('relogin_sector'), p.facts.get('relogin_sector')} - {None}
    for n in sorted(_common_sectors(o, p)):
        so, sp = do['sectors'][n - 1], dp['sectors'][n - 1]
        for f in ('explored', 'density', 'planets', 'traders', 'ships', 'figs'):
            if f == 'planets' and n in relog and so[f] != sp[f]:
                # RELOGIN: the bot's re-login made a new character whose home planet sits in that side's random
                # re-login sector (dbhdr-live-2: port re-login sector 760, also visited by both walks); checked per side
                # in xdb-own-server
                C.hit('RELOGIN')
                continue
            if so[f] != sp[f]:
                msgs.append('sector %d %s: oracle %r port %r' % (n, f, so[f], sp[f]))
        if so['port']['product_percent'] != sp['port']['product_percent']:
            msgs.append('sector %d port.product_percent: oracle %r port %r' % (n, so['port']['product_percent'], sp['port']['product_percent']))
        for i_ in range(3):                                                 # PORT_REGEN: only ports that are not full
            if so['port']['product_percent'][i_] >= 100 and so['port']['product_amount'][i_] != sp['port']['product_amount'][i_]:
                msgs.append('sector %d port.product_amount[%d]: oracle %r port %r' % (n, i_, so['port']['product_amount'], sp['port']['product_amount']))
    if msgs:
        raise Diff('\n'.join(msgs[:40]))


@check('xdb-field-kinds', 'xdb', 'the set of field kinds populated over all visited sectors is the same, and every visited sector in each run has warps and an update time')
def _xdb_kinds(o, p):
    msgs = []
    ks = {}
    for r in (o, p):
        d = _xdb(r)
        vis = [int(k) for k in r.facts.get('visited', {})]
        allk = set()
        for n in vis:
            s = d['sectors'][n - 1]
            k = _kinds(s)
            allk |= k
            for need in ('warps', 'updated'):
                if need not in k:
                    msgs.append('%s sector %d lacks %s' % (r.side, n, need))
        ks[r.side] = allk
    if ks['oracle'] != ks['port']:
        msgs.append('kinds only in oracle: %s; only in port: %s' % (sorted(ks['oracle'] - ks['port']), sorted(ks['port'] - ks['oracle'])))
    if msgs:
        raise Diff('\n'.join(msgs[:30]))


@check('xdb-nothing-else-populated', 'xdb', 'no sector carries data without having been visited, except the sector where the bot-triggered re-login (a second new character) started')
def _xdb_extra(o, p):
    info = {}
    for r in (o, p):
        d = _xdb(r)
        vis = {int(k) for k in r.facts.get('visited', {})} | {r.facts.get('relogin_sector')}
        info[r.side] = {s['index']: sorted(_kinds(s) - {'density'}) for s in d['sectors']
                        if s['index'] not in vis and (_kinds(s) - {'density'})}
    if info['oracle'] or info['port']:
        raise Diff('sectors populated without being visited (and not the bot re-login sector): oracle %r port %r' % (info['oracle'], info['port']))


_MODELS: dict = {}


def _model(r):
    """xdbmodel replay of the side's own server bytes (recording tap)."""
    import xdbmodel
    if r.side not in _MODELS or _MODELS[r.side][0] is not r:
        if not list(r.dir.glob('upstream-*.srv.jsonl')):
            raise Diff('%s: no upstream capture to model the database from' % r.side)
        _MODELS[r.side] = (r, xdbmodel.replay(r.dir))
    return _MODELS[r.side][1]


@check('xdb-own-server', 'xdb', 'per side, for EVERY sector: the database holds exactly what that side\'s own game server showed (tests/harness/xdbmodel.py replays the side\'s server bytes from the recording tap through an independent model of the original\'s extractor): warps, explored, density/anomaly/navhaz wherever a density scan showed them, port name/class/products/percentages/amounts, fighters, mines, planets, traders, ships, beacon, constellation, time stamps set or not; sectors the server never described blank; header StarDock/Alpha Centauri/Rylos and port-CIM stamp')
def _xdb_own(o, p):
    import xdbmodel
    msgs = []
    for r in (o, p):
        diffs = xdbmodel.compare(_model(r), _xdb(r))
        if diffs:
            msgs.append('%s: %d field(s) differ from what its own game server showed (sector, field, server says, database holds):\n  %s' % (
                r.side, len(diffs), '\n  '.join('%s %s: %r / %r' % d for d in diffs[:25])))
    if msgs:
        raise Diff('\n'.join(msgs))


@check('xdb-same-server-data', 'xdb', 'every sector whose server-shown data (xdbmodel observations: display lines, density rows, port reports, CIM rows, plotted warps) was the same on both sides: every stored field equal across sides, sector variables included (time stamps only set / not set)')
def _xdb_same(o, p):
    import xdbmodel
    do, dp = _xdb(o), _xdb(p)
    mo, mp = _model(o), _model(p)
    msgs, same = [], 0
    for a, b in zip(do['sectors'], dp['sectors']):
        i = a['index']
        if xdbmodel.observations(mo, i) != xdbmodel.observations(mp, i):
            continue
        same += 1
        fa, fb = xdbmodel.flat(xdbmodel.canon_db(a)), xdbmodel.flat(xdbmodel.canon_db(b))
        fa['vars'], fb['vars'] = a['vars'], b['vars']
        dd = {k: (fa[k], fb[k]) for k in fa if fa[k] != fb[k]}
        if dd:
            msgs.append('sector %d: %s' % (i, json.dumps(dd)[:300]))
    if same < 900:
        msgs.append('only %d sectors had the same server data on both sides (expected nearly all of 1000)' % same)
    if msgs:
        raise Diff('\n'.join(msgs[:30]))


def _file(r, *cands):
    for rel in cands:
        f = r.dir / 'data' / rel
        if f.exists():
            return f
    return None


@check('files-script-output', 'files', 'files the scripts wrote (LS_test_Mainfest.txt by ls_ShipManifest) exist and are byte-identical')
def _files(o, p):
    msgs = []
    for nm in ('LS_test_Mainfest.txt',):
        fo, fp = _file(o, nm), _file(p, nm)
        if not fo or not fp:
            msgs.append('%s: oracle=%s port=%s' % (nm, bool(fo), bool(fp)))
        elif fo.read_bytes() != fp.read_bytes():
            msgs.append('%s differs:\n%s' % (nm, C.udiff(fo.read_text(errors='replace'), fp.read_text(errors='replace'))))
    if msgs:
        raise Diff('\n'.join(msgs))


@check('files-script-vars', 'files', 'the script variable file (data/test.cfg written by saveVar) has the same sections and variable names; values equal')
def _cfg(o, p):
    fo, fp = _file(o, 'data/test.cfg', 'test.cfg'), _file(p, 'data/test.cfg', 'test.cfg')
    if not fo or not fp:
        raise Diff('test.cfg: oracle=%s port=%s' % (bool(fo), bool(fp)))
    a, b = fo.read_text(errors='replace'), fp.read_text(errors='replace')
    if a != b:
        raise Diff(C.udiff(a, b))


@check('files-log', 'files', 'proxy log (logs/<date> test.log): the connection preamble up to "Telnet connection detected", and the character-creation dialogue (shape); the whole log is compared in files-log-whole and, per side, against the side\'s own server in files-log-own-server')
def _log(o, p):
    def log(r):
        fs = sorted((r.dir / 'data' / 'logs').glob('*.log')) if (r.dir / 'data' / 'logs').exists() else []
        return fs[0] if fs else None
    fo, fp = log(o), log(p)
    if not fo or not fp:
        raise Diff('log file: oracle=%s port=%s' % (fo, fp))

    def parts(r, f):
        t = f.read_text(errors='replace')
        t = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', t).replace('\r', '')
        i = t.find('Telnet connection detected')
        j = t.find('start a new character')
        k = t.find('Command [TL=', max(j, 0))
        pre = t[:i + 30] if i >= 0 else t[:2000]
        tail = t[j:k] if j >= 0 and k > j else ''
        return n_text(pre, heap=False), C.shape(tail, r.facts.get('start_sector'))
    (po, to), (pp, tp) = parts(o, fo), parts(p, fp)
    msgs = []
    if po != pp:
        msgs.append('log preamble differs:\n' + C.udiff(po, pp))
    if not to or not tp:
        msgs.append('log has no character-creation section: oracle %d chars, port %d chars' % (len(to), len(tp)))
    elif to != tp:
        msgs.append('log character-creation section differs (%d vs %d chars):\n%s' % (len(to), len(tp), C.udiff(to, tp)))
    if msgs:
        raise Diff('\n'.join(msgs))


# ---------------------------------------------------------------------------------------------------------
# each side against what its OWN game server sent (recording tap): what a cross-side normalisation hides is
# verified per side here
# ---------------------------------------------------------------------------------------------------------
_SRV: dict = {}


def _server(r):
    """(text, set of lines): the side's s2p bytes per connection through tnclient.to_text (as the terminal text)."""
    from tnclient import to_text
    if r.side not in _SRV or _SRV[r.side][0] is not r:
        parts = []
        for f in sorted(r.dir.glob('upstream-*.srv.jsonl')):
            b = bytearray()
            for ln in f.read_text().splitlines()[1:]:
                e = json.loads(ln)
                if e.get('dir') == 's2p' and e.get('hex'):
                    b += bytes.fromhex(e['hex'])
            parts.append(to_text(bytes(b)))
        t = '\n'.join(parts)
        _SRV[r.side] = (r, t, set(t.split('\n')))
    return _SRV[r.side][1], _SRV[r.side][2]


GAME_STEPS = ('login', 'display_', 'plot_', 'walk1_', 'walk2_', 'scan_', 'cim_', 'computer_', 'port_report_', 'side_',
              'ship_info', 'game_V', 'quit_game', 'relogin_after_zbot')
PROXY_MSG = re.compile(r'^(Attempting to connect to: \S+ \(\d+\)|Connection accepted\. \(.*\)|Connection lost\. \(.*\)|'
                       r'Telnet connection detected\.|Script terminated: \S.*)$')
C.NORMS['HEADER_OWN_SERVER'] = ('xdb-header: StarDock / Alpha Centauri / Rylos in the database header differ only where the '
                                'two servers showed different things (only one side\'s random start walk reached that sector: '
                                'xdbmodel of each side\'s own server bytes gives different values); each side\'s header is then '
                                'checked against its own server in xdb-own-server; counted')
C.NORMS['PROXY_MSG'] = ('game-text-from-own-server: lines the proxy itself prints into the game stream ("Attempting to '
                        'connect to", "Connection accepted/lost (time)", "Telnet connection detected.", "Script terminated: '
                        '<file>") are not server text; the line after such a message may be the rest of the server line it '
                        'interrupted; counted')


def _from_server(r, nm, text, lines):
    """Lines of a step text that are not server text: every line must be a line the server sent (the first may be the
    end of one, the last the beginning of one, a line next to a proxy message a piece of one)."""
    srv, S = _server(r)
    L = text.split('\n')
    bad = []
    for i, ln in enumerate(L):
        if ln == '':
            continue
        if PROXY_MSG.match(ln):
            C.hit('PROXY_MSG')
            continue
        prev = next((L[k] for k in range(i - 1, -1, -1) if L[k] != ''), None)
        nxt = next((L[k] for k in range(i + 1, len(L)) if L[k] != ''), None)
        first, last = i == 0 or (prev is not None and PROXY_MSG.match(prev)), i == len(L) - 1 or (nxt is not None and PROXY_MSG.match(nxt))
        if ln in S:
            continue
        if first and last and ln in srv:
            continue
        if first and not last and any(x.endswith(ln) for x in S):
            continue
        if last and not first and any(x.startswith(ln) for x in S):
            continue
        bad.append('%s %s line %d: %r' % (r.side, nm, i, ln[:160]))
    return bad


@check('game-text-from-own-server', 'own-server', 'per side, every line the terminal showed during the in-game steps (login, walks, displays, plots, port reports, CIM, computer, ship info, V screen, re-login, quit) is a line that side\'s own game server sent (recording tap), apart from the proxy\'s own connection/script messages (PROXY_MSG): what the cross-side comparison masks there (TURNS, PORT_REGEN, SHAPE, START, VISITED_MARK, the plotted path) is verified against the side\'s own server')
def _game_text(o, p):
    bad = []
    for r in (o, p):
        if not list(r.dir.glob('upstream-*.srv.jsonl')):
            raise Diff('%s: no upstream capture' % r.side)
        for s in r.steps:
            if s['name'].startswith(GAME_STEPS) and not s.get('skipped'):
                bad += _from_server(r, s['name'], s['text'], None)
    if bad:
        raise Diff('%d terminal line(s) of in-game steps are not what the side\'s own server sent:\n  %s' % (len(bad), '\n  '.join(bad[:30])))


@check('explore-walk-path-own-server', 'own-server', 'per side: the course shown by plot_start_to_1 is the course the side\'s own server plotted and the path the walk followed (facts.path_to_1), from the start sector to 1; the walk keys sent upstream are exactly M<hop> for each hop')
def _walk_path(o, p):
    import livelib
    msgs = []
    for r in (o, p):
        s = r.step('plot_start_to_1')
        path = r.facts.get('path_to_1') or []
        try:
            shown = livelib.parse_path(s['text']) if s else None
        except livelib.StepFailed as e:
            shown = 'unparsable: %s' % e
        srv, _ = _server(r)
        m = list(re.finditer(r'The shortest path \([^)]*\) from sector %s to sector 1 is:\s*\n(.*?)(?:\n\s*\n|\Z)' % r.facts.get('start_sector'), srv, re.S))
        served = [int(x) for x in re.findall(r'\d+', m[0].group(1))] if m else None
        if not path or shown != path or served != path or path[0] != r.facts.get('start_sector') or path[-1] != 1:
            msgs.append('%s: plotted (terminal) %s, plotted (own server) %s, walked %s, start %s' % (r.side, shown, served, path, r.facts.get('start_sector')))
        walk = b''.join(b'M%d\r' % h for h in path[1:])
        if _p2s_stream(r).count(walk) != 1:
            msgs.append('%s: the walk keys %r were not sent upstream exactly once' % (r.side, walk))
    if msgs:
        raise Diff('\n'.join(msgs))


def _p2s_stream(r) -> bytes:
    out = bytearray()
    for f in sorted(r.dir.glob('upstream-*.srv.jsonl')):
        for ln in f.read_text().splitlines()[1:]:
            e = json.loads(ln)
            if e.get('dir') == 'p2s' and e.get('hex'):
                out += bytes.fromhex(e['hex'])
        out += b'<NEXT CONNECTION>'
    return bytes(out)


C.NORMS['START_WALK'] = ('upstream-whole-session: the keys of the start walk ("M<hop>\\r" for each hop of the side\'s own '
                         'plotted course from its random start sector to 1, facts.path_to_1) are replaced by <WALK> once per '
                         'side; the path itself is checked in explore-walk-path-own-server')


@check('upstream-whole-session', 'upstream', 'every byte each proxy sent to the game over the whole session (all connections, telnet negotiation included), in order, from the recording tap: identical apart from the start walk (START_WALK); the harness types the same keys on both sides and the scripts send the same')
def _upstream_all(o, p):
    def norm(r):
        s = _p2s_stream(r)
        walk = b''.join(b'M%d\r' % h for h in (r.facts.get('path_to_1') or [])[1:])
        if walk and walk in s:
            s = s.replace(walk, b'<WALK>', 1)
            C.hit('START_WALK')
        return s
    a, b = norm(o), norm(p)
    if not a or not b:
        raise Diff('no upstream capture: oracle %d bytes, port %d bytes' % (len(a), len(b)))
    if a != b:
        i = next((k for k in range(min(len(a), len(b))) if a[k] != b[k]), min(len(a), len(b)))
        raise Diff('bytes sent to the game differ: oracle %d, port %d bytes; first difference at %d\n  oracle: %r\n  port:   %r' % (
            len(a), len(b), i, a[max(0, i - 80):i + 80], b[max(0, i - 80):i + 80]))


# ---- the session log ---------------------------------------------------------------------------------------
_LOG_CLOCK = re.compile(rb'\((\d{1,2}/\d{1,2}/\d{4} \d{1,2}:\d{2}:\d{2} [AP]M)\)')


def _log_file(r):
    d = r.dir / 'data' / 'logs'
    fs = sorted(d.glob('*.log')) if d.exists() else []
    return fs[0] if fs else None


def _log_from_server(r) -> bytes:
    """What the original writes into logs/<date> <db>.log for this side's server bytes (seen in the oracle's log of
    every recorded run): per connection CRLF CRLF, 80 dashes, CRLF, "Connection accepted. (<clock>)" CRLF, the server
    bytes with NULs removed and ANSI stripped the way TWXProcess.StripANSI does (bells too), IAC bytes written as '~',
    then CRLF "Connection lost. (<clock>)"."""
    import xdbmodel
    m = xdbmodel.Model()
    out = bytearray()
    for f in sorted(r.dir.glob('upstream-*.srv.jsonl')):
        body = []
        for ln in f.read_text().splitlines()[1:]:
            e = json.loads(ln)
            if e.get('dir') == 's2p' and e.get('hex'):
                body.append(m.strip_ansi(bytes.fromhex(e['hex']).replace(b'\x00', b'').decode('latin-1')).encode('latin-1'))
        out += b'\r\n\r\n' + b'-' * 80 + b'\r\nConnection accepted. (<CLOCK>)\r\n' + b''.join(body).replace(b'\xff', b'~') + \
            b'\r\nConnection lost. (<CLOCK>)'
    return bytes(out)


C.NORMS['LOG_CLOCK'] = 'files-log-own-server: the wall-clock stamp of the log\'s "Connection accepted. (...)" / "Connection lost. (...)" lines'


@check('files-log-own-server', 'files', 'per side: the session log (logs/<date> test.log) is exactly the side\'s own server bytes as the original logs them (connection header and footer, ANSI stripped, IAC as ~), whole session, byte for byte (LOG_CLOCK)')
def _log_own(o, p):
    import difflib
    msgs = []
    for r in (o, p):
        f = _log_file(r)
        if not f:
            msgs.append('%s: no log file' % r.side)
            continue
        have, n = _LOG_CLOCK.subn(b'(<CLOCK>)', f.read_bytes())
        C.hit('LOG_CLOCK', n)
        want = _log_from_server(r)
        if have == want:
            continue
        a, b = want.decode('cp437').split('\n'), have.decode('cp437').split('\n')
        ops = [x for x in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes() if x[0] != 'equal']
        det = ['  %s: server sent %r / log holds %r' % (x[0], '\n'.join(a[x[1]:x[2]])[:400], '\n'.join(b[x[3]:x[4]])[:400]) for x in ops[:6]]
        msgs.append('%s: the log differs from what its own server sent (%d vs %d bytes, %d places):\n%s' % (
            r.side, len(want), len(have), len(ops), C.norm_common('\n'.join(det))))
    if msgs:
        raise Diff('\n'.join(msgs))


_LOG_ANIM = re.compile(r'(?m)^(?:│[█ ]*│)+ *\n')
C.NORMS['LOG_WARP_ANIM'] = ('files-log: the warp animation frames (WARP_ANIM) are written into the log without the cursor '
                            'movement that separates them on the terminal, so several "│███  │" boxes form one line: such lines '
                            'are removed (blank-line runs then collapse as for WARP_ANIM)')


def _log_regions(r):
    """The whole log as terminal text (tnclient.to_text), cut into the regions the terminal comparison treats alike:
    pre (up to the character creation: equal), login (character creation: SHAPE), walk (start walk to sector 1:
    start dependent, per side only: files-log-own-server, explore-walk-path-own-server), mid (sector 1 to the bot's
    re-login: equal after START and CIM COMMON_ROWS), relogin (the re-login's character creation: SHAPE) and tail
    (RELOGIN)."""
    from tnclient import to_text
    f = _log_file(r)
    raw = f.read_bytes()
    t = to_text(raw)
    a = t.find('start a new character')
    b = t.find('Command [TL=00:00:00]:[1] ', a)
    c = t.find('start a new character', b) if b >= 0 else -1
    e = t.find('Command [TL=', c) if c >= 0 else -1
    if a < 0 or b < 0:
        return None
    # DUP_PROMPT evidence in the log: the game's CR ESC[K before a live event is a lone CR once ANSI is stripped
    log_t = re.sub(rb'\r(?!\n)', b'\r\x1b[K', raw)
    out = {}
    C.redraw_context(log_t, r.side)
    _npc_evidence(r.side)
    try:
        out['pre'] = C.normalise(t[:a])
        out['login'] = C.shape(t[a:t.find('Command [TL=', a)], r.facts.get('start_sector'))
        mid = t[b:c] if c > 0 else t[b:]
        mid, n = _LOG_ANIM.subn('', mid)
        C.hit('LOG_WARP_ANIM', n)
        if n:
            mid = re.sub(r'\n{3,}', '\n\n', mid)
        mid = C.sub_sector(C.normalise(mid), r.facts.get('start_sector'), '<START>')
        out['mid'] = mid
        if c > 0 and e > c:
            out['relogin'] = C.shape(t[c:e], r.facts.get('relogin_sector'))
            out['tail'] = C.sub_sector(C.normalise(t[e:]), r.facts.get('relogin_sector'), '<RELOGIN>')
    finally:
        C.redraw_context(None)
        C.npc_context(None)
    return out


@check('files-log-whole', 'files', 'the whole session log, oracle vs port, with the terminal\'s normalisations: before the character creation equal; character creation and the bot\'s re-login by SHAPE; from the arrival at sector 1 on equal after START/RELOGIN, CIM rows of sectors both visited (COMMON_ROWS) and LOG_WARP_ANIM; the start walk itself only per side (files-log-own-server)')
def _log_whole(o, p):
    ro, rp = _log_regions(o), _log_regions(p)
    if ro is None or rp is None:
        raise Diff('log without the expected structure (character creation, arrival at sector 1): oracle %s, port %s' % (ro is not None, rp is not None))
    common_all = _common_sectors(o, p)
    # the first CIM download after the walk (cim_after_walk1) holds only what both walks had seen by then: the same
    # sector set as the terminal check explore:cim_after_walk1
    common_walk = (set(o.facts.get('path_to_1', [])) & set(p.facts.get('path_to_1', []))) - {o.facts.get('start_sector'), p.facts.get('start_sector')}

    def rows(t):
        out = []
        common = common_walk
        for ln in t.split('\n'):
            if ln.startswith(': ENDINTERROG'):
                common = common_all
            m = re.match(r'\s*(\d+)\s+\S', ln)
            if m and re.fullmatch(r'[\s\d%-]+', ln):
                if int(m.group(1)) not in common:
                    continue
                ln = C.cim_amounts(' '.join(ln.split()))
            out.append(ln)
        C.hit('COMMON_ROWS')
        return '\n'.join(out)
    for x in (ro, rp):
        x['mid'] = rows(x['mid'])
    msgs = []
    for k in ('pre', 'login', 'mid', 'relogin', 'tail'):
        if ro.get(k) != rp.get(k):
            msgs.append('log region %s differs:\n%s' % (k, C.udiff(ro.get(k) or '', rp.get(k) or '', limit=40)))
    if msgs:
        raise Diff('\n'.join(msgs))


# ---- settings files after the proxy exited (`$` `x`, stage exit) ------------------------------------------------
C.NORMS['ORACLE_NO_EXIT_SAVE'] = ('files-settings-dat: the original under Wine often does not write TWX2401.dat at exit '
                                  '(docs/decisions.md 2026-11-28; at `$ x` it saved in 1 of 3 fresh runs, dbstrong-live-3, '
                                  'and then the two files were byte-identical; in dbstrong-live-1/-4 its file kept the image-build '
                                  'time): when the oracle\'s file predates the session start and the port\'s does not, only the '
                                  'port\'s file is checked (size field, checksum, parse); counted')
C.NORMS['STARTUP_SCRIPTS_GARBAGE'] = ('TWX2401.dat: the original under Wine streams TModGUI.StartupScripts from freed memory at '
                                      '`$ x` and so may write a garbage "StartupScripts.Strings" list; the port clears the field '
                                      'and never writes it (docs/decisions.md 2026-11-28, docs/file-formats.md 4.6): that one '
                                      'property, on the oracle side only, in TModGUI, is not compared; counted')


def _settings(r):
    import settingsfile
    f = r.dir / 'data' / 'TWX2401.dat'
    return settingsfile.parse(f.read_bytes()) if f.exists() else None


@check('files-settings-dat', 'files', 'TWX2401.dat written when the proxy exited (`$` `x`): file size field and checksum valid, the same modules in the same order with the same properties in the same order and the same values on both sides (STARTUP_SCRIPTS_GARBAGE); the bytes identical whenever the original wrote no garbage list')
def _settings_dat(o, p):
    so, sp = _settings(o), _settings(p)
    if so is None or sp is None:
        raise Diff('TWX2401.dat: oracle %s, port %s' % (so is not None, sp is not None))
    msgs = []
    for r, s in (('oracle', so), ('port', sp)):
        if not s['size_ok'] or not s['checksum_ok'] or s['error']:
            msgs.append('%s: size ok %s, checksum ok %s, parse error %s' % (r, s['size_ok'], s['checksum_ok'], s['error']))
    t0 = o.facts.get('t0_epoch')
    fo, fp = o.dir / 'data' / 'TWX2401.dat', p.dir / 'data' / 'TWX2401.dat'
    if t0 and fo.stat().st_mtime < t0 and fp.stat().st_mtime >= (p.facts.get('t0_epoch') or 0):
        # ORACLE_NO_EXIT_SAVE: the original under Wine did not save at `$ x` (its file is still the one from before
        # the session): there is nothing of the oracle's to compare with; only the port's file is checked (above)
        C.hit('ORACLE_NO_EXIT_SAVE')
        if msgs:
            raise Diff('\n'.join(msgs))
        return
    mo = []
    for cls, props in so['modules']:
        keep = []
        for k, v in props:
            if cls == 'TModGUI' and k == 'StartupScripts.Strings':
                C.hit('STARTUP_SCRIPTS_GARBAGE')
                continue
            keep.append((k, v))
        mo.append((cls, keep))
    mp = sp['modules']
    if [c for c, _ in mo] != [c for c, _ in mp]:
        msgs.append('modules: oracle %s, port %s' % ([c for c, _ in mo], [c for c, _ in mp]))
    for (ca, pa), (cb, pb) in zip(mo, mp):
        if pa != pb:
            da, db = dict(pa), dict(pb)
            det = ['%s.%s: oracle %r, port %r' % (ca, k, da.get(k), db.get(k)) for k in list(da) + [k for k in db if k not in da] if da.get(k) != db.get(k)]
            if [k for k, _ in pa] != [k for k, _ in pb]:
                det.append('%s property order: oracle %s, port %s' % (ca, [k for k, _ in pa], [k for k, _ in pb]))
            msgs.append('; '.join(det))
    if not msgs and not any(k == 'StartupScripts.Strings' for c, ps in so['modules'] for k, _ in ps):
        if (o.dir / 'data' / 'TWX2401.dat').read_bytes() != (p.dir / 'data' / 'TWX2401.dat').read_bytes():
            msgs.append('same fields but different bytes')
    if msgs:
        t0 = min(r.facts.get('t0_epoch') or 0 for r in (o, p))
        for r in (o, p):
            f = r.dir / 'data' / 'TWX2401.dat'
            if t0 and f.stat().st_mtime < t0:
                msgs.append('note: %s did not rewrite TWX2401.dat during the session (file time %s is before the session '
                            'start): its file is the one it saved before, not an exit save' % (
                                r.side, time.strftime('%H:%M:%S', time.localtime(f.stat().st_mtime))))
        raise Diff('\n'.join(msgs))


@check('files-twxp-cfg', 'files', 'twxp.cfg after the proxy exited: the same sections with the same keys in the same order and the same values, and the same bytes')
def _twxp_cfg(o, p):
    fo, fp = o.dir / 'data' / 'twxp.cfg', p.dir / 'data' / 'twxp.cfg'
    if not fo.exists() or not fp.exists():
        raise Diff('twxp.cfg: oracle %s, port %s' % (fo.exists(), fp.exists()))
    a, b = fo.read_bytes(), fp.read_bytes()
    if a != b:
        raise Diff('twxp.cfg differs (%d vs %d bytes):\n%s' % (len(a), len(b), C.udiff(a.decode('latin-1').replace('\r', ''), b.decode('latin-1').replace('\r', ''))))


CHECKS.append(('exit', 'quit', '`$` `x`: the proxy says goodbye and closes the connection; text equal', lambda o, p: cmp_step(o, p, 'proxy_exit')))


# ---------------------------------------------------------------------------------------------------------
@pytest.fixture(scope='module')
def runs():
    return load()


@pytest.mark.parametrize('name,group,what,fn', CHECKS, ids=[c[0] for c in CHECKS])
def test_check(runs, name, group, what, fn):
    o, p = runs
    try:
        fn(o, p)
    except Diff as e:
        RESULTS.append({'name': name, 'group': group, 'what': what, 'status': 'FAIL', 'detail': str(e)})
        pytest.fail(str(e)[:3000], pytrace=False)
    except Exception as e:      # a harness bug is a failure too, and says so
        RESULTS.append({'name': name, 'group': group, 'what': what, 'status': 'FAIL',
                        'detail': 'HARNESS EXCEPTION %s: %s' % (type(e).__name__, e)})
        raise
    RESULTS.append({'name': name, 'group': group, 'what': what, 'status': 'PASS', 'detail': ''})


@pytest.fixture(scope='module', autouse=True)
def _report():
    yield
    try:
        o, p = C.Run('oracle'), C.Run('port')
    except Exception:
        o = p = None
    n_pass = sum(1 for r in RESULTS if r['status'] == 'PASS')
    summary = {'checks': len(RESULTS), 'passed': n_pass, 'failed': len(RESULTS) - n_pass,
               'results': [{k: r[k] for k in ('name', 'group', 'status')} for r in RESULTS],
               'normalisations': {k: {'description': v, 'applied': C.HITS.get(k, 0)} for k, v in C.NORMS.items()}}
    if o and p:
        summary['sessions'] = {r.side: {'steps': len(r.steps), 'steps_failed': sum(1 for s in r.steps if s.get('error')),
                                        'duration_s': r.facts.get('duration_s'), 'start_sector': r.facts.get('start_sector')}
                               for r in (o, p)}
    (LIVE / 'summary.json').write_text(json.dumps(summary, indent=1) + '\n')
    lines = ['# T7 live comparison: oracle vs port', '',
             '%d checks: %d passed, %d failed.' % (len(RESULTS), n_pass, len(RESULTS) - n_pass), '']
    bf = LIVE / 'port-build.txt'
    if bf.exists():
        lines += ['Port build: `%s`' % bf.read_text().replace('\n', ' | '), '']
    lines += ['## Normalisations (named; every other difference is a failure)', '']
    for k, v in C.NORMS.items():
        lines.append('- **%s** (applied %d times): %s' % (k, C.HITS.get(k, 0), v))
    lines += ['', '## Checks', '', '| check | group | result |', '|---|---|---|']
    for r in sorted(RESULTS, key=lambda r: (r['group'], r['name'])):
        lines.append('| %s | %s | %s |' % (r['name'], r['group'], r['status']))
    lines += ['', '## Failures', '']
    for r in sorted(RESULTS, key=lambda r: (r['group'], r['name'])):
        if r['status'] == 'FAIL':
            lines += ['### %s' % r['name'], '', r['what'], '', '```', r['detail'][:4000], '```', '']
    (LIVE / 'report.md').write_text('\n'.join(lines) + '\n')
