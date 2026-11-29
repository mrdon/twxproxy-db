"""Comparison of one scenario script case: the oracle's run against the port's run (stdlib only).

Input: <case dir>/{oracle,port}/ with steps.json, terminal.transcript.txt, upstream-NN.srv.jsonl (the recording tap),
proxy/ (files the proxy and the script wrote, copied out) and session.log. Output: a summary dict with one named check
per aspect (see CHECK_DOC), the normalisations that fired (named, counted) and the first differences with excerpts
from BOTH sides. Every tolerated difference is a named normalisation (livecmp.NORMS + SNORMS below); anything else is
a failure. Modes (script_cases.Case.mode): `exact` (bytes/text equal) and `structural` (random game: shape equal).

Checks:
  health-session   both sessions ran to the end: no failed step, no harness error, the proxy still connected
  health-errors    run-time error / compilation error / Unknown command / NOT PORTED / crash texts: same on both sides,
                   and the port's stdout/stderr hold nothing but the documented headless notes
  terminal         the terminal text after the login up to the cut point
  upstream         what the proxy sent to the game (recording tap), whole connection(s) up to the cut point
  dumps            script menu dumps taken at defined points (active list, trigger dump, variable dump)
  files            files the script wrote (names; contents)
  database         the .xdb after the run (canonical dump)
"""
from __future__ import annotations

import base64
import difflib
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 't2'))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'replay'))
import livecmp as C  # noqa: E402
import recfmt  # noqa: E402

SNORMS = {
    'STEAL_OUTCOME': 'the game decides each steal at random (Success! or Suddenly you\'re Busted!): both outcome texts are replaced by <STEAL_RESULT> and the run is cut at the first attempt',
    'FERRENGI': 'roaming scripts: lines about Ferrengi fighters/mines (an NPC the game moves around on its own clock) are dropped',
    'READ_BOUNDARY': 'a script menu dump whose text moved into the neighbouring dump step (the terminal read ended at a different place): tolerated only when the merged text of all dump steps of that point is identical',
    'DB_PARTIAL_WARPS': 'structural mode: a sector one run only saw from a neighbour (one warp known) and the other saw itself (all warps) are consistent when the shorter list is a subset of the longer',
    'ROAM_SCAN_MOVE': 'roaming scripts choose density scan, holo scan and fighter commands before each move at random: key tokens made of the letters s d h f followed by a sector number are one token <scan+move>',
    'RANDOM_BOT_CODE': 'Zedbot picks a random numeric authentication code per start (it appears in its trigger texts, e.g. 847073[Z]ATTENTION[Z]847073): digits next to [Z] replaced by #',
    'RANDOM_MOTTO': 'Zedbot announces a random motto from its list: replaced by <MOTTO>',
    'ROAM_ABSTRACT': 'roaming scripts (random next sector): sector/port/planet descriptions, port tables and density rows are replaced by fixed tokens before the shape is taken',
    'RARE_SHAPES': 'roaming/random scripts take random branches: a line shape or key token seen fewer than 3 times in BOTH runs is not compared; one that recurs (>= 3) in one run must occur at least once in the other, and the order of a random walk is not compared',
    'SCRIPTS_DIR_CASE': 'the original\'s installed script directory is called Scripts, the port\'s scripts: the first path component of files scripts wrote there is compared case-folded',
    'DB_DISCOVERED_HEADER': 'structural mode: StarDock/Alpha Centauri/Rylos in the database header depend on which sectors a randomly roaming script visited: not compared; sectors known on only one side are not compared either',
    'DUMP_OWN_LINES': 'structural mode, script still running: a script menu dump is compared by its own lines only (active list, trigger group headers, variable names), not the individual triggers (which ones are armed depends on where the script is when the dump is taken) nor the game output that arrives meanwhile',
    'DBTIME': 'time stamps in the database (sector/port update, header last_port_cim) are wall-clock: compared only as zero / not zero',
    'DB_OFFSETS': 'record offsets inside the file (ships/traders/planets/vars lists) depend on write order: dropped, the lists themselves are compared',
    'PORT_REGEN_DB': 'product amounts of ports that are not at 100% regenerate with game time: only amounts of full products are compared',
    'FILE_CLOCK': 'wall-clock times and dates inside files the scripts wrote',
    'TELNET_NEG': 'IAC negotiation bytes in the upstream stream are compared as a set at the start of the connection, not by position',
    'RANDOM_GAME': 'structural mode: numbers are replaced by # and repeated tokens collapsed; only the order of first appearance is compared',
    'CUT': 'both runs are cut at the Nth match of the case\'s marker in the game\'s output: a stop request arrives at different points of each proxy\'s in-flight commands',
}
SNORMS['HAGGLE_REPLY'] = 'structural mode: the port\'s one-line answer after "Your offer [#] ?" (accepts, counter-offers, scolding: picked at random by the game) is replaced by <PORT_REPLY>'
SNORMS['LONE_ESC_POS'] = ('a lone ESC byte sent upstream between two paced keys (Zedbot pages through the game\'s ship list one key per ~150 ms; one extra ESC arrives on its own clock, '
                          'about 2-2.6 s after the preceding ESC burst) lands after a different key on each run: it is moved to the end of its CR-terminated chunk as <ESC1>, so the count per chunk is still compared, the position inside the chunk is not')
SHITS: dict[str, int] = {}
CASE_NORMS: list = []        # [(name, regex, replacement)] of the case being compared (set by compare_case)


def shit(name, n=1):
    SHITS[name] = SHITS.get(name, 0) + n


ERROR_PATTERNS = ['NOT PORTED', 'Unknown command', 'run-time error', 'Run-time error', 'Runtime error', 'Access violation', 'access violation',
                  'Script compilation error', 'Exception', 'EAccessViolation', 'Segmentation', 'Stack overflow', 'out of memory']
# the headless port prints these at startup by design (docs/not-ported.md): GUI-only things
PORT_OUT_OK = ('GUI form (main)', 'GUI tray', 'GUI script menu')
# NotPorted stubs of the headless program that scripts reach by design (docs/not-ported.md "script window ..."): tolerated and counted
SNORMS['HEADLESS_WINDOW'] = 'twxpd prints "NOT PORTED: script window (...)" for script window commands (setWindowContents etc.): headless has no script windows, documented in docs/not-ported.md; counted per line'
HEADLESS_OK = re.compile(r'\*\*\* NOT PORTED: (script window \(|GUI history window)')
SNORMS['HEADLESS_HISTORY'] = 'twxpd prints "NOT PORTED: GUI history window" when fighter/computer/message history would be added to the main form\'s history window: documented headless stub (docs/not-ported.md); counted with HEADLESS_WINDOW'
SNORMS['HEADLESS_SOUND'] = 'twxpd prints "NOT PORTED: script sound (PlaySound)" when a script uses the sound command (z-login/z-bot play sounds): headless has no sound backend, documented in docs/not-ported.md; counted per line'
HEADLESS_SOUND_RX = re.compile(r'\*\*\* NOT PORTED: script sound \(PlaySound\)')


class Side:
    def __init__(self, d: Path, name: str):
        self.dir, self.name = d, name
        sj = d / 'steps.json'
        self.ok = sj.exists()
        self.facts, self.steps = {}, []
        if self.ok:
            j = json.loads(sj.read_text())
            self.facts, self.steps = j['facts'], j['steps']
            for s in self.steps:
                s['raw'] = base64.b64decode(s['raw'])
                s['sent'] = base64.b64decode(s['sent'])
        self.by_name = {s['name']: s for s in self.steps}
        t = d / 'terminal.transcript.txt'
        self.transcript = t.read_text(encoding='utf-8', errors='replace') if t.exists() else ''
        self.session_log = (d / 'session.log').read_text(errors='replace') if (d / 'session.log').exists() else ''

    def step(self, n):
        return self.by_name.get(n)

    def post_login_text(self):
        """Terminal text after the login step (the stream is cut where the login step ended)."""
        i = 0
        for s in self.steps:
            i += len(s['text'])
            if s['name'] == 'login':
                break
        else:
            return self.transcript
        # steps.text is to_text() of each slice of the raw stream; the transcript is to_text() of the whole: equal
        # as long as no escape sequence straddles a step boundary, which the cut of 'login' (a prompt) avoids
        return self.transcript[i:]

    def upstream(self):
        """[(dir, bytes)] of all tap files of this case in connection order."""
        evs = []
        for f in sorted(self.dir.glob('upstream-*.srv.jsonl')):
            rec = recfmt.load_server(f)
            evs.append([(e.dir, e.data) for e in rec.events if not e.close])
        return evs


class Diff(Exception):
    pass


def excerpt(t, n=700):
    t = t or ''
    return t if len(t) <= n else t[:n] + '...[%d more chars]' % (len(t) - n)


def udiff(a, b, limit=50, n=2):
    d = list(difflib.unified_diff(a.split('\n'), b.split('\n'), 'oracle', 'port', lineterm='', n=n))
    if len(d) > limit:
        d = d[:limit] + ['... (%d more diff lines)' % (len(d) - limit)]
    return '\n'.join(d)


# ---------------------------------------------------------------------------------------------------------------
# cut points
# ---------------------------------------------------------------------------------------------------------------
def cut_text(t: str, cut):
    """Text up to the end of the Nth match of cut[0]."""
    if not cut:
        return t
    rx, n = cut
    ms = list(re.finditer(rx, t, re.S))
    if len(ms) < n:
        return None
    shit('CUT')
    return t[:ms[n - 1].end()]


def upstream_p2s(conns, cut, start_after_login=False):
    """p2s bytes of all connections (concatenated in order); with `cut`: only what was sent before the game output
    that completed the Nth match of the marker (counted over the s2p stream of all connections)."""
    out = bytearray()
    seen_n = 0
    cut_done = False
    for ev in conns:
        if cut_done:
            break
        if cut:
            rx, n = cut
            raw = b''.join(d for dr, d in ev if dr == 's2p')
            stripped, idx = _strip_map(raw)
            txt = stripped.decode('cp437', 'replace')
            ms = list(re.finditer(rx, txt, re.S))
            need = n - seen_n
            if len(ms) >= need:
                end_raw = idx[min(ms[need - 1].end(), len(idx)) - 1] + 1 if ms[need - 1].end() > 0 else 0
                acc = 0
                for dr, d in ev:
                    if dr == 's2p':
                        acc += len(d)
                        if acc >= end_raw:
                            cut_done = True
                            break
                    else:
                        out += d
                shit('CUT')
                break
            seen_n += len(ms)
        out += b''.join(d for dr, d in ev if dr == 'p2s')
    return bytes(out), (cut_done if cut else True)


_ANSI = re.compile(rb'\x1b\[[0-9;?]*[A-Za-z]|\xff[\xfb-\xfe].|\x00')


def _strip_map(raw: bytes):
    """ANSI/telnet/NUL stripped copy of `raw` and, for each stripped byte, its index in `raw`."""
    out = bytearray()
    idx = []
    pos = 0
    for m in _ANSI.finditer(raw):
        out += raw[pos:m.start()]
        idx.extend(range(pos, m.start()))
        pos = m.end()
    out += raw[pos:]
    idx.extend(range(pos, len(raw)))
    return bytes(out), idx


# ---------------------------------------------------------------------------------------------------------------
# normalisation and shapes
# ---------------------------------------------------------------------------------------------------------------
def norm(t: str, side: Side) -> str:
    return case_norm(C.normalise(t))


def case_norm(t: str) -> str:
    for name, rx, rep in CASE_NORMS:
        t, n = re.subn(rx, rep, t)
        shit(name, n)
    return t


_ROAM = [(re.compile(r'^Sector\s*:.*'), 'Sector : <D>'), (re.compile(r'^Ports\s*:.*'), 'Ports : <P>'), (re.compile(r'^Planets\s*:.*'), 'Planets : <P>'),
         (re.compile(r'^Traders\s*:.*'), 'Traders : <T>'), (re.compile(r'^Beacon\s*:.*'), 'Beacon : <B>'), (re.compile(r'^Warps to Sector\(s\)\s*:.*'), 'Warps : <W>'),
         (re.compile(r'^Commerce report for .*'), 'Commerce report'), (re.compile(r'^Sector \(?\s*#\)? +==>.*'), 'Density row'),
         (re.compile(r'^(Fuel Ore|Organics|Equipment) +(Buying|Selling).*'), r'\1 <port row>'), (re.compile(r'^Warping to Sector.*'), 'Warping'),
         (re.compile(r'^(Select \(H\)olo Scan or \(D\)ensity Scan or \(Q\)uit\? \[D\] [DH]|One turn deducted.*)'), 'Scan select'),
         (re.compile(r'^How many holds of (Fuel Ore|Organics|Equipment) do you want to (buy|sell).*'), r'How many holds <P> \2'),
         (re.compile(r'^Command \[TL=[^\]]*\]:\[#\] \(\?=Help\)\? : .+'), 'Command prompt + typed'), (re.compile(r'^Docking Log.*|^-=-=-.*|.* just left\.$|.* docked .* ago\.$|^No current ship docking log on file\.|^For finding this unused port.*'), 'Docking log')]


def shape_tokens(t: str, roam=False) -> list[str]:
    """Structural view of a text: lines with digits -> #, runs of blanks collapsed, repeats collapsed (RANDOM_GAME)."""
    lines = []
    after_offer = False
    for ln in case_norm(C.normalise(t)).split('\n'):
        ln = re.sub(r'\d+(?:,\d{3})*', '#', ln.strip())
        ln = re.sub(r'\s+', ' ', ln)
        if not ln:
            continue
        if roam and re.search(r'\(the Ferrengi\)', ln):
            shit('FERRENGI')
            continue
        if roam:
            for rx, rep in _ROAM:
                if rx.match(ln):
                    ln = rx.sub(rep, ln)
                    shit('ROAM_ABSTRACT')
                    break
        if after_offer and not re.match(r'(Command|Computer command|You have|We are |How many|Your offer|Items|Fuel|Organics|Equipment|\(R\)|Which product)', ln):
            shit('HAGGLE_REPLY')
            ln = '<PORT_REPLY>'
        after_offer = bool(re.match(r'Your offer \[#\] \?', ln))
        lines.append(ln)
    out = []
    for ln in lines:
        if not out or out[-1] != ln:
            out.append(ln)
    shit('RANDOM_GAME')
    return out


def core_first_seen(tokens: list[str], k=3) -> list[str]:
    """Roaming/random scripts: the SET of line shapes that recur (>= k times), sorted: the order of a random walk is not compared."""
    from collections import Counter
    cnt = Counter(tokens)
    out = sorted(t for t in set(tokens) if cnt[t] >= k)
    shit('RARE_SHAPES', len(set(tokens)) - len(out))
    return out


def roam_equal(ta: list[str], tb: list[str], k=3):
    """Mutual rule for random walks: every shape that recurs (>= k times) in one run must occur at least once in the other.
    Returns (only_a, only_b) violations."""
    from collections import Counter
    ca, cb = Counter(ta), Counter(tb)
    shit('RARE_SHAPES', len([t for t in set(ta) | set(tb) if ca[t] < k and cb[t] < k]))
    return sorted(t for t in ca if ca[t] >= k and cb[t] == 0), sorted(t for t in cb if cb[t] >= k and ca[t] == 0)


def first_seen(tokens: list[str]) -> list[str]:
    seen, out = set(), []
    for t in tokens:
        if t not in seen:
            seen.add(t)
            out.append(t)
    return out


def p2s_tokens(b: bytes, roam=False) -> list[str]:
    """Keys the proxy sent upstream as readable tokens: split after CR, digits -> #, repeats collapsed."""
    s = case_norm(b.decode('latin-1'))
    toks = [re.sub(r'\d+', '#', x.replace('\x00', '')) + '\r' for x in s.split('\r')[:-1]] + [re.sub(r'\d+', '#', s.split('\r')[-1])]
    out = []
    for t in toks:
        if roam and re.fullmatch(r'(ct#\.)?[sdhf]+#\r', t):
            t = '<scan+move>\r'
            shit('ROAM_SCAN_MOVE')
        if t and (not out or out[-1] != t):
            out.append(t)
    shit('RANDOM_GAME')
    return out


# ---------------------------------------------------------------------------------------------------------------
# the checks
# ---------------------------------------------------------------------------------------------------------------
def check_health_session(case, o: Side, p: Side):
    msgs = []
    for sd in (o, p):
        if not sd.ok:
            msgs.append('%s: no steps.json (session did not run or crashed): %s' % (sd.name, excerpt(sd.session_log, 500)))
            continue
        for s in sd.steps:
            if s.get('error'):
                msgs.append('%s step %s: %s' % (sd.name, s['name'], s['error'].splitlines()[0][:260]))
            elif s.get('skipped'):
                msgs.append('%s step %s skipped: %s' % (sd.name, s['name'], s['skipped']))
        for k, v in sd.facts.items():
            if k.startswith('drive_') and isinstance(v, dict) and v.get('reason') in ('stall', 'limit', 'closed'):
                msgs.append('%s drive %s ended by %s after %ss (%s answers sent, until hits %s)' % (
                    sd.name, k[6:], v['reason'], v.get('seconds'), len(v.get('answers', [])), v.get('until_hits')))
    if msgs:
        raise Diff('\n'.join(msgs[:40]))


def _errors(text):
    return sorted({ln.strip() for ln in (text or '').split('\n') if any(k in ln for k in ERROR_PATTERNS)})


def check_health_errors(case, o: Side, p: Side):
    msgs = []
    a, b = _errors(C.normalise(o.transcript)), _errors(C.normalise(p.transcript))
    if a != b:
        msgs.append('error texts in the terminal output differ:\n  oracle only: %s\n  port only:   %s' % (
            [x for x in a if x not in b][:8], [x for x in b if x not in a][:8]))
    for f in ('twxpd.stdout', 'twxpd.stderr'):
        fp = p.dir / 'proxy' / f
        if fp.exists():
            lines = [ln for ln in fp.read_text(errors='replace').splitlines() if ln.strip() and not any(k in ln for k in PORT_OUT_OK)]
            shit('HEADLESS_WINDOW', sum(1 for ln in lines if HEADLESS_OK.search(ln)))
            shit('HEADLESS_SOUND', sum(1 for ln in lines if HEADLESS_SOUND_RX.search(ln)))
            bad = [ln for ln in lines if not HEADLESS_OK.search(ln) and not HEADLESS_SOUND_RX.search(ln)]
            if bad:
                msgs.append('twxpd %s printed:\n  %s' % (f, '\n  '.join(bad[:15])))
    for sd in (o, p):
        if sd.ok and not sd.facts.get('end_epoch'):
            msgs.append('%s: the session did not finish (no end marker)' % sd.name)
    if msgs:
        raise Diff('\n'.join(msgs))


def check_terminal(case, o: Side, p: Side):
    ta, tb = o.post_login_text(), p.post_login_text()
    if case.cut:
        ca, cb = cut_text(ta, case.cut), cut_text(tb, case.cut)
        if ca is None or cb is None:
            raise Diff('cut marker %r (x%d) not reached: oracle %s, port %s' % (case.cut[0], case.cut[1], ca is not None, cb is not None))
        ta, tb = ca, cb
    if case.mode == 'exact':
        a, b = norm(ta, o), norm(tb, p)
        if a != b:
            raise Diff('terminal text differs after normalisation (%d vs %d chars):\n%s' % (len(a), len(b), udiff(a, b)))
    else:
        if getattr(case, 'roam', False):
            xa, xb = roam_equal(shape_tokens(ta, True), shape_tokens(tb, True))
            if xa or xb:
                raise Diff('terminal vocabulary differs (a line shape that recurs >= 3 times in one run never occurs in the other):\n  only oracle: %s\n  only port:   %s' % (xa[:15], xb[:15]))
            return
        a, b = first_seen(shape_tokens(ta)), first_seen(shape_tokens(tb))
        if a != b:
            only_a = [x for x in a if x not in set(b)]
            only_b = [x for x in b if x not in set(a)]
            raise Diff('terminal shape differs (first-seen lines; %d vs %d distinct):\n  only oracle: %s\n  only port:   %s\n%s' % (
                len(a), len(b), only_a[:12], only_b[:12], udiff('\n'.join(a), '\n'.join(b))))


def check_upstream(case, o: Side, p: Side):
    uo, up = o.upstream(), p.upstream()
    if not uo or not up:
        raise Diff('no upstream capture: oracle %s, port %s' % (bool(uo), bool(up)))
    (a, ca), (b, cb) = upstream_p2s(uo, case.cut), upstream_p2s(up, case.cut)
    if case.cut and not (ca and cb):
        raise Diff('cut marker not reached in the upstream stream: oracle %s, port %s' % (ca, cb))
    if case.mode == 'exact':
        if a != b:
            i = next((k for k in range(min(len(a), len(b))) if a[k] != b[k]), min(len(a), len(b)))
            raise Diff('bytes sent to the game differ: oracle %d bytes, port %d bytes, first difference at offset %d\n  oracle: %r\n  port:   %r\n%s' % (
                len(a), len(b), i, a[max(0, i - 60):i + 80], b[max(0, i - 60):i + 80],
                udiff('\n'.join(p2s_tokens(a)), '\n'.join(p2s_tokens(b)), limit=30)))
    else:
        if getattr(case, 'roam', False):
            xa, xb = roam_equal(p2s_tokens(a, True), p2s_tokens(b, True))
            if xa or xb:
                raise Diff('command vocabulary sent to the game differs (a token that recurs >= 3 times in one run never occurs in the other):\n  only oracle: %s\n  only port:   %s' % (xa[:15], xb[:15]))
            return
        ta, tb = first_seen(p2s_tokens(a)), first_seen(p2s_tokens(b))
        if ta != tb:
            raise Diff('command shape sent to the game differs (first-seen tokens, %d vs %d):\n  only oracle: %s\n  only port:   %s' % (
                len(ta), len(tb), [x for x in ta if x not in set(tb)][:15], [x for x in tb if x not in set(ta)][:15]))


DUMP_STEP = re.compile(r'.*_(active|triggers|variables)$')


def check_dumps(case, o: Side, p: Side):
    names = [s['name'] for s in o.steps if DUMP_STEP.match(s['name'])]
    if not names:
        raise Diff('the case took no script menu dumps')
    msgs = []
    for n in names:
        so, sp = o.step(n), p.step(n)
        if not sp:
            msgs.append('%s: missing on the port side' % n)
            continue
        a, b = norm(so['text'], o), norm(sp['text'], p)
        if a != b:                       # a read boundary can move a dump's text into the neighbouring dump step: compare the merged dumps
            grp = n.rsplit('_', 1)[0]
            ma = norm(''.join(s_['text'] for s_ in o.steps if s_['name'].startswith(grp + '_') and DUMP_STEP.match(s_['name'])), o)
            mb = norm(''.join(s_['text'] for s_ in p.steps if s_['name'].startswith(grp + '_') and DUMP_STEP.match(s_['name'])), p)
            if ma == mb and case.mode == 'exact':
                shit('READ_BOUNDARY')
                continue
            if case.mode == 'structural':
                a, b = ma, mb
        if case.mode == 'structural':
            # a still-running script keeps printing game output into the dump step: keep only the dump's own lines
            if n.endswith('_variables'):
                a, b = ('\n'.join(sorted(set(re.findall(r'^"([^"]*)" =', a, re.M)))),
                        '\n'.join(sorted(set(re.findall(r'^"([^"]*)" =', b, re.M)))))
            else:
                keep = lambda t: '\n'.join(ln for ln in t.split('\n') if re.match(r'(\d+\t|No scripts are active|Trigger dump for script|  [A-Za-z-]+ Triggers:)', ln))
                a, b = keep(a), keep(b)
            shit('DUMP_OWN_LINES')
        if a != b:
            msgs.append('%s differs:\n%s' % (n, udiff(a, b, limit=24)))
    if msgs:
        raise Diff('\n'.join(msgs[:6]))


BORING = ('data/test.xdb', 'twxp.cfg', 'twxpd.stdout', 'twxpd.stderr', 'twxp-wine.log', 'TWX2401.dat')


def written_files(sd: Side):
    base = sd.dir / 'proxy'
    out = {}
    if not base.exists():
        return out
    for f in sorted(base.rglob('*')):
        if f.is_file():
            rel = f.relative_to(base).as_posix()
            if rel.startswith('./'):
                rel = rel[2:]
            if rel.startswith('Scripts/'):
                rel = 'scripts/' + rel[8:]
                shit('SCRIPTS_DIR_CASE')
            if rel in BORING or rel.startswith('logs/') or rel.endswith('.xdb') or rel.endswith('.cts'):
                continue
            out[rel] = f.read_bytes()
    return out


def _file_norm(b: bytes) -> str:
    t = b.decode('latin-1').replace('\r\n', '\n')
    t, n = re.subn(r'\b\d{1,2}:\d{2}(:\d{2})? ?[AP]M\b|\b\d{1,2}/\d{1,2}/\d{2,4}\b|\b\d{4}-\d{2}-\d{2}\b|\b\d{2}:\d{2}:\d{2}\b', '<TIME>', t)
    shit('FILE_CLOCK', n)
    return C.normalise(t)


def check_files(case, o: Side, p: Side):
    fo, fp = written_files(o), written_files(p)
    msgs = []
    if sorted(fo) != sorted(fp):
        msgs.append('files written differ: only oracle %s, only port %s' % (sorted(set(fo) - set(fp)), sorted(set(fp) - set(fo))))
    for n in sorted(set(fo) & set(fp)):
        if case.mode == 'exact':
            if fo[n] != fp[n] and _file_norm(fo[n]) != _file_norm(fp[n]):
                msgs.append('file %s differs (%d vs %d bytes):\n%s' % (n, len(fo[n]), len(fp[n]),
                                                                       udiff(_file_norm(fo[n]), _file_norm(fp[n]), limit=24)))
        else:
            a, b = first_seen(shape_tokens(fo[n].decode('latin-1'))), first_seen(shape_tokens(fp[n].decode('latin-1')))
            if getattr(case, 'roam', False):
                xa, xb = roam_equal(shape_tokens(fo[n].decode('latin-1')), shape_tokens(fp[n].decode('latin-1')), 2)
                a = b = []
                if xa or xb:
                    a, b = xa, xb
            if a != b:
                msgs.append('file %s: structure differs: only oracle %s, only port %s' % (n, [x for x in a if x not in b][:6], [x for x in b if x not in a][:6]))
    if not fo and not fp:
        shit('NO_FILES')
    if msgs:
        raise Diff('\n'.join(msgs[:8]))
    return {'files': sorted(fo)}


def load_xdb(sd: Side):
    import xdbdump
    f = sd.dir / 'proxy' / 'data' / 'test.xdb'
    if not f.exists():
        raise Diff('%s: no data/test.xdb copied out' % sd.name)
    return xdbdump.dump(f.read_bytes())


def _canon_sector(s, full_check=True):
    s = json.loads(json.dumps(s))
    for k in ('ships_ofs', 'traders_ofs', 'planets_ofs', 'vars_ofs'):
        s.pop(k, None)
        shit('DB_OFFSETS')
    for path in (('update',), ('port', 'update')):
        d = s
        for k in path[:-1]:
            d = d[k]
        v = d[path[-1]]
        d[path[-1]] = '0' if v == '0' * 16 else 'T'
        shit('DBTIME')
    pp = s['port']
    for i in range(3):
        if pp['product_percent'][i] < 100:
            pp['product_amount'][i] = -1
            shit('PORT_REGEN_DB')

    def clean(x):
        if isinstance(x, dict):
            return {k: clean(v) for k, v in x.items() if k not in ('update', 'time', 'timestamp') or not isinstance(v, str)}
        if isinstance(x, list):
            return [clean(v) for v in x]
        return x
    s['planets'], s['traders'], s['ships'] = clean(s['planets']), clean(s['traders']), clean(s['ships'])
    s.pop('warps_in', None)
    return s


def check_database(case, o: Side, p: Side):
    do, dp = load_xdb(o), load_xdb(p)
    ho, hp = dict(do['header']), dict(dp['header'])
    msgs = []
    for k in ho:
        if not case.db_exact and k in ('stardock', 'alpha_centauri', 'rylos'):
            shit('DB_DISCOVERED_HEADER')      # which special sectors a random roaming script found
            continue
        if k == 'last_port_cim':
            shit('DBTIME')
            if (ho[k] == '0' * 16) != (hp[k] == '0' * 16):
                msgs.append('header last_port_cim set on one side only: oracle %s port %s' % (ho[k], hp[k]))
        elif ho[k] != hp[k]:
            msgs.append('header %s: oracle %r port %r' % (k, ho[k], hp[k]))
    diffs = []
    if case.db_exact:
        for a, b in zip(do['sectors'], dp['sectors']):
            ca, cb = _canon_sector(a), _canon_sector(b)
            if ca != cb:
                dd = {k: (ca[k], cb[k]) for k in ca if ca[k] != cb.get(k)}
                diffs.append('sector %d: %s' % (a['index'], json.dumps(dd)[:300]))
    else:
        def kinds(s):
            k = []
            if s['warps']:
                k.append('warps')
            if s['port']['name']:
                k.append('port')
            if s['density'] != -1:
                k.append('density')
            if s['explored']:
                k.append('explored')
            for f in ('planets', 'traders', 'ships', 'vars'):
                if s[f]:
                    k.append(f)
            return k
        for a, b in zip(do['sectors'], dp['sectors']):
            ca, cb = _canon_sector(a), _canon_sector(b)
            # structural: warps and port identity wherever both sides know them; kinds of data otherwise
            wa, wb = {w for w in ca['warp'] if w}, {w for w in cb['warp'] if w}
            if wa and wb and not (wa <= wb or wb <= wa):
                diffs.append('sector %d warps: oracle %s port %s' % (a['index'], ca['warp'], cb['warp']))
            elif wa and wb and wa != wb:
                shit('DB_PARTIAL_WARPS')
            if a['port']['name'] and b['port']['name'] and (a['port']['name'], a['port']['class_index']) != (b['port']['name'], b['port']['class_index']):
                diffs.append('sector %d port: oracle %r port %r' % (a['index'], a['port']['name'], b['port']['name']))
    if diffs:
        msgs.append('%d sector differences:\n  %s' % (len(diffs), '\n  '.join(diffs[:20])))
    if msgs:
        raise Diff('\n'.join(msgs))
    known = sum(1 for s in do['sectors'] if s['warps'])
    return {'sectors_with_warps_oracle': known, 'sectors_with_warps_port': sum(1 for s in dp['sectors'] if s['warps'])}


CHECKS = [('health-session', check_health_session), ('health-errors', check_health_errors), ('terminal', check_terminal),
          ('upstream', check_upstream), ('dumps', check_dumps), ('files', check_files), ('database', check_database)]


def compare_case(case, d: Path) -> dict:
    C.HITS.clear()
    SHITS.clear()
    CASE_NORMS[:] = list(getattr(case, 'norms', []))
    o, p = Side(d / 'oracle', 'oracle'), Side(d / 'port', 'port')
    res = []
    for name, fn in CHECKS:
        if name == 'files' and not case.files_compare and False:
            continue
        try:
            extra = fn(case, o, p)
            res.append({'check': name, 'status': 'PASS', 'info': extra or {}})
        except Diff as e:
            res.append({'check': name, 'status': 'FAIL', 'detail': str(e)[:6000]})
        except Exception as e:      # noqa: BLE001 - a harness bug is a failure and says so
            import traceback
            res.append({'check': name, 'status': 'FAIL', 'detail': 'HARNESS EXCEPTION %r\n%s' % (e, traceback.format_exc()[-1200:])})
    norms = {k: {'applied': v, 'what': C.NORMS.get(k, SNORMS.get(k, ''))} for k, v in {**C.HITS, **SHITS}.items() if v}
    status = 'PASS' if all(r['status'] == 'PASS' for r in res) else 'FAIL'
    return {'case': '%s/%s' % (case.scenario, case.name), 'title': case.title, 'mode': case.mode, 'status': status,
            'checks': res, 'normalisations': norms,
            'durations': {s.name: s.facts.get('duration_s') for s in (o, p)}}
