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
import script_sync as S  # noqa: E402

SNORMS = {
    'STEAL_OUTCOME': 'the game decides each steal at random (Success! or Suddenly you\'re Busted!): both outcome texts are replaced by <STEAL_RESULT> and the run is cut at the first attempt',
    'FERRENGI': 'roaming scripts: lines about Ferrengi fighters/mines (an NPC the game moves around on its own clock) are dropped',
    'READ_BOUNDARY': 'a script menu dump whose text moved into the neighbouring dump step (the terminal read ended at a different place): tolerated only when the merged text of all dump steps of that point is identical',
    'DB_PARTIAL_WARPS': 'structural mode: a sector one run only saw from a neighbour (one warp known) and the other saw itself (all warps) are consistent when the shorter list is a subset of the longer',
    'ROAM_SCAN_MOVE': 'roaming scripts choose density scan, holo scan and fighter commands before each move at random: key tokens made of the letters s d h f followed by a sector number are one token <scan+move>',
    'RANDOM_BOT_CODE': 'Zedbot picks a random numeric authentication code per start (it appears in its trigger texts, e.g. 847073[Z]ATTENTION[Z]847073): digits next to [Z] replaced by #',
    'RANDOM_MOTTO': 'Zedbot announces a random motto from its list: replaced by <MOTTO>',
    'CLOCK_HHMM': 'Zedbot writes the wall-clock minute after the date into its log lines and variables ("<DATE>  13:31"): replaced by <HHMM>',
    'CLOCK_VAR': 'script variables that hold a wall-clock value the script read when it started or checked (Zedbot $TIMECHECKHOUR/$TIMECHECKMINS and the [hh:mm] of $TIMECHECKDD, pro_ZTM4 $STTIME "Start time: h:mm:ss"): the two sides run at different moments, so the values are replaced by <CLOCK>',
    'CONSISTENCY_BOTH_SENT': 'check consistency: a number that both proxies sent as a reply is not reported as one-sided when only one side\'s own game server showed it elsewhere in the session (key digits run together such as "st3" + "49" = 349); counted',
    'RANDOM_BOT_VARS': 'Zedbot keeps random numbers in the variables $RND and $Z_CODE (its authentication code): their values in a variable dump are replaced by #',
    'ROAM_ABSTRACT': 'roaming scripts (random next sector): sector/port/planet descriptions, port tables and density rows are replaced by fixed tokens before the shape is taken',
    'RARE_SHAPES': 'roaming/random scripts take random branches: a line shape or key token seen in BOTH runs but fewer than 3 times in each is not compared by count; one that recurs (>= 3) in one run must occur at least once in the other; one seen in ONE run only must be a named random event of the case (case.one_sided, counted by name); the order of a random walk is not compared',
    'AFTER_SCRIPT_END': 'cases bounded by time or quiet (no cut marker): a line shape that one side shows only after the harness ended the run (script_end mark: dumps of a still-running script, stop, quit) is not compared',
    'STOP_TAIL': 'cases bounded by time or quiet (no cut marker): the last 3 key tokens of a side may be one-sided (a macro cut short by the stop request, the harness\'s quit keys)',
    'SCRIPTS_DIR_CASE': 'the original\'s installed script directory is called Scripts, the port\'s scripts: the first path component of files scripts wrote there is compared case-folded',
    'DB_DISCOVERED_HEADER': 'structural mode: StarDock/Alpha Centauri/Rylos in the database header depend on which sectors a randomly roaming script visited: not compared; sectors known on only one side are not compared either',
    'DUMP_OWN_LINES': 'structural mode, script still running: a script menu dump is compared by its own lines only (active list, trigger group headers, variable names), not the individual triggers (which ones are armed depends on where the script is when the dump is taken) nor the game output that arrives meanwhile',
    'DB_SAME_SERVER_DATA': 'database: sectors whose server-shown data (xdbmodel observations: display lines, density rows, port reports, CIM rows, plotted warps) was the same on both sides: every stored field compared across sides (not a tolerance: the count of sectors under the strict rule)',
    'DB_OWN_SERVER_DATA': 'database: sectors whose server-shown data differed between the sides (a random walk went elsewhere, port stock regenerated): compared only against what the side\'s OWN server showed (check database-own, which covers every sector of both sides anyway); counted',
    'DBTIME': 'time stamps in the database (sector/port update, header last_port_cim) are wall-clock: compared only as zero / not zero',
    'DB_OFFSETS': 'record offsets inside the file (ships/traders/planets/vars lists) depend on write order: dropped, the lists themselves are compared',
    'PORT_REGEN_DB': 'product amounts of ports that are not at 100% regenerate with game time: only amounts of full products are compared',
    'FILE_CLOCK': 'wall-clock times and dates inside files the scripts wrote',
    'TELNET_NEG': 'IAC negotiation bytes in the upstream stream are compared as a set at the start of the connection, not by position',
    'RANDOM_GAME': 'structural mode: numbers are replaced by # and repeated tokens collapsed; only the order of first appearance is compared',
    'CUT': 'both runs are cut at the Nth match of the case\'s marker in the game\'s output: a stop request arrives at different points of each proxy\'s in-flight commands',
}
SNORMS['TRADES_AT_RANDOM'] = 'random-walk trading (1_Trade): how many ports the walk meets, and so how many trades it starts, is chance (4-13 in 24 moves in the recorded runs); the total key count is replaced by keys per trade and per-class counts (case.totals per_unit)'
SNORMS['ROAM_ALIENS'] = 'roam mode: the alien list of a sector display ("Aliens : NAME, w/ N ftrs," and its continuation lines up to the blank line) is abstracted to "Aliens : <A>" / <ALIEN_ROW>; the aliens (names, ships) are fixed per sector in the game and the two random walks visit different sectors'
SNORMS['HAGGLE_REPLY'] = 'structural mode: the port\'s one-line answer after "Your offer [#] ?" (accepts, counter-offers, scolding: picked at random by the game) is replaced by <PORT_REPLY>'
SNORMS['LONE_ESC_POS'] = ('a lone ESC byte sent upstream between two paced keys (Zedbot pages through the game\'s ship list one key per ~150 ms; one extra ESC arrives on its own clock, '
                          'about 2-2.6 s after the preceding ESC burst) lands after a different key on each run: it is moved to the end of its CR-terminated chunk as <ESC1>, so the count per chunk is still compared, the position inside the chunk is not')
SNORMS.update(S.SYNC_NORMS)
import script_cases as _SC  # noqa: E402
SNORMS.update(_SC.ONE_SIDED_DOC)
SHITS: dict[str, int] = {}
CASE_NORMS: list = []        # [(name, regex, replacement)] of the case being compared (set by compare_case)


def shit(name, n=1):
    SHITS[name] = SHITS.get(name, 0) + n


ERROR_PATTERNS = ['NOT PORTED', 'Unknown command', 'run-time error', 'Run-time error', 'Runtime error', 'Access violation', 'access violation',
                  'Script compilation error', 'Exception', 'EAccessViolation', 'Segmentation', 'Stack overflow', 'out of memory']
# the headless port prints these at startup by design (docs/not-ported.md): GUI-only things
PORT_OUT_OK = ('GUI form (main)', 'GUI tray', 'GUI script menu')
# NotPorted stubs of the headless program that scripts reach by design (docs/not-ported.md "script window ..."): tolerated and counted
SNORMS['HEADLESS_WINDOW'] = 'twxpd prints "NOT PORTED: script window (...)" (older builds) or "NOT PORTED: script window position|style|font|image|draw: headless logs the text only" for the visual script window commands: headless has no script windows, documented in docs/not-ported.md; counted per line'
HEADLESS_OK = re.compile(r'\*\*\* NOT PORTED: (script window \(|script window (?:position|style|font|image|draw): headless logs the text only|GUI history window)')
SNORMS['HEADLESS_HISTORY'] = 'twxpd prints "NOT PORTED: GUI history window" when fighter/computer/message history would be added to the main form\'s history window: documented headless stub (docs/not-ported.md); counted with HEADLESS_WINDOW'
SNORMS['HEADLESS_SOUND'] = 'twxpd prints "NOT PORTED: script sound (PlaySound)" when a script uses the sound command (z-login/z-bot play sounds): headless has no sound backend, documented in docs/not-ported.md; counted per line'
HEADLESS_SOUND_RX = re.compile(r'\*\*\* NOT PORTED: script sound \(PlaySound\)')
SNORMS['HEADLESS_WINDOW_LOG'] = ('twxpd logs a script window to stderr instead of showing it (headless, docs/not-ported.md, core/TWXGUIIntf.pas '
                                 'TLogScriptWindow): exactly the lines "twxpd: script window "NAME" shown: "CAPTION", WxH", "... text (N lines):", '
                                 '"twxpd:   | <text line>", "... caption: "CAPTION"" and "... closed"; counted per line')
HEADLESS_WINDOW_LOG_RX = re.compile(r'^twxpd: script window "[^"]*" (?:shown: ".*", \d+x\d+|text \(\d+ lines\):|caption: ".*"|closed)$|^twxpd:   \| ')
# GUI port (PORT_KIND=gui, make verify-gui-scripts): Qt's one start-up warning on stderr (evidence: the same line in every GUI run, 0 in
# headless; cause: the tray icon is shown before a database is open and has an icon, docs/not-ported.md "status item ... shown only once")
SNORMS['QT_TRAY_NOICON'] = ('GUI port only: the toolkit prints exactly "QSystemTrayIcon::setVisible: No Icon set" on stderr once at start (the tray icon is shown only after '
                            'a database is opened; the original shows the exe icon from the start; docs/not-ported.md). No protocol, file or terminal behaviour; only that exact line '
                            'is tolerated, any other stderr line of the GUI still fails health-errors; counted per line')
QT_TRAY_NOICON_RX = re.compile(r'^QSystemTrayIcon::setVisible: No Icon set$')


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
        self.transcript = late_prompt(self.transcript, self)
        self.session_log = (d / 'session.log').read_text(errors='replace') if (d / 'session.log').exists() else ''
        r = d / 'terminal.recv.raw'
        self.terminal_raw = r.read_bytes() if r.exists() else None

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

    def text_before_mark(self, name: str) -> str:
        """Post-login terminal text received before the named mark (scriptlib.Ctx.mark: raw received length)."""
        m = next((x for x in self.facts.get('marks', []) if x['name'] == name), None)
        f = self.dir / 'terminal.recv.raw'
        if not m or not f.exists():
            return self.post_login_text()
        raw = re.sub(rb'\xff[\xfb-\xfe].|\xff[\xf0-\xfa]', b'', f.read_bytes()[:m['recv']])
        from tnclient import to_text
        n = len(to_text(raw))
        start = len(self.transcript) - len(self.post_login_text())
        return self.transcript[start:max(start, n)]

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
SNORMS['SCRIPT_ECHO_SPLIT'] = ('a script\'s echo line (e.g. Mombot\'s "{mombot} - No EP Haggle is running ...") reaches the '
                              'terminal while the game server is in the middle of sending a command prompt: the echo then sits '
                              'inside the prompt ("Command [TL=" + echo + "00:00:00]:[543] (?=Help)? : "); it is moved behind '
                              'the prompt ONLY when that side\'s own recording tap shows the server sent that prompt in two '
                              'pieces split exactly where the echo was inserted (a budget per prompt prefix, like DUP_PROMPT); '
                              'server packetisation, not proxy behaviour (seen in mombot-main bot-base/mombot_running: the '
                              'oracle\'s TWGS sent "Command [TL=" and the rest 10 ms apart, the port\'s in one piece); counted '
                              'per side (SCRIPT_ECHO_SPLIT@oracle, SCRIPT_ECHO_SPLIT@port)')
SNORMS['SCRIPT_ECHO_SPLIT@oracle'] = 'SCRIPT_ECHO_SPLIT moves on the oracle side'
SNORMS['SCRIPT_ECHO_SPLIT@port'] = 'SCRIPT_ECHO_SPLIT moves on the port side'
_PROMPT_RX = re.compile(C._GAME_PROMPT)


def split_prompts(sd: Side) -> dict:
    """{prompt prefix: n}: game prompts that this side's server sent in two (or more) tap events, keyed by the text of
    the prompt before each event boundary inside it (SCRIPT_ECHO_SPLIT evidence)."""
    if getattr(sd, '_split', None) is None:
        out = {}
        if list(sd.dir.glob('upstream-*.srv.jsonl')):
            s = S.Stream(sd.dir, lambda x: x)
            for m in _PROMPT_RX.finditer(s.text):
                for k in range(m.start() + 1, m.end()):
                    if s.cmap[k] != s.cmap[k - 1]:
                        pre = s.text[m.start():k]
                        out[pre] = out.get(pre, 0) + 1
        sd._split = out
    return sd._split


def echo_split(t: str, sd: Side | None) -> str:
    """SCRIPT_ECHO_SPLIT (see SNORMS): prompt prefix + echo line + rest of the prompt -> prompt + echo line, only as
    often as the side's tap shows that prompt split after that prefix."""
    if sd is None:
        return t
    budget = dict(split_prompts(sd))
    if not budget:
        return t

    for pre in sorted(budget, key=len, reverse=True):
        rx = re.compile(r'(?m)^' + re.escape(pre) + r'(\S[^\n]*\n)([^\n]*)')

        def rep(m, pre=pre):
            echo, rest = m.group(1), m.group(2)
            if budget[pre] > 0 and _PROMPT_RX.fullmatch(pre + rest):
                budget[pre] -= 1
                shit('SCRIPT_ECHO_SPLIT')
                shit('SCRIPT_ECHO_SPLIT@' + sd.name)
                return pre + rest + echo
            return m.group(0)
        t = rx.sub(rep, t)
    return t


SNORMS['LATE_PROMPT_SPLIT'] = ('the game\'s last line before a prompt reaches the proxy in separate packets ("...1000\\r" | "\\n" | "Clear Avoids? ", or "...\\r\\n" | '
                               '"Clear Avoids? "), and the proxy\'s own "Script terminated: ..." message, triggered by that line, lands between the line and the prompt '
                               '("line, Script terminated, prompt") instead of behind the prompt ("line, prompt, Script terminated") as when the same bytes arrive in one packet '
                               '(seen in explorer/1_ZTM: the oracle\'s TWGS sent 3 packets, the port\'s one). It is moved behind the prompt ONLY on the side whose own '
                               'recording tap shows that very prompt as the start of a packet that follows a packet ending in CR (LF) (a budget per prompt text and '
                               'shape); server packetisation, not proxy behaviour; counted per side (LATE_PROMPT_SPLIT@oracle, LATE_PROMPT_SPLIT@port)')
SNORMS['LATE_PROMPT_SPLIT@oracle'] = 'LATE_PROMPT_SPLIT moves on the oracle side'
SNORMS['LATE_PROMPT_SPLIT@port'] = 'LATE_PROMPT_SPLIT moves on the port side'
SNORMS['ANSI_SPLIT'] = ('the game sends an ANSI sequence (ESC [ 0;33 m) in two packets and the proxy prints its own output (a "Script> " menu prompt, its redraw of the '
                        'partial line) between the pieces, so the terminal text holds the dangling start of the sequence at a line end and its rest at the start of a '
                        'later line (seen in planet-builder/2_MassUpgrade: ~10% of the game\'s packets end inside a sequence on BOTH sides, so which line it breaks '
                        'differs per run). Repaired ONLY for sequences that this side\'s own recording tap shows split at exactly that point: the start is removed '
                        'from the line end, the rest from the line start (ANSI_SPLIT), the proxy lines between move behind the completed line when it was a '
                        'prompt line (a budget per sequence), and a redraw of the same partial line between only proxy-owned lines is dropped (ANSI_SPLIT_REDRAW); '
                        'counted per side (ANSI_SPLIT@oracle, ANSI_SPLIT@port)')
SNORMS['ANSI_SPLIT@oracle'] = 'ANSI_SPLIT repairs on the oracle side'
SNORMS['ANSI_SPLIT@port'] = 'ANSI_SPLIT repairs on the port side'
SNORMS['ANSI_SPLIT_REDRAW'] = 'a redraw of an ANSI_SPLIT partial line dropped (see ANSI_SPLIT)'


def _s2p_events(d: Path) -> list:
    """The bytes of the server's packets (tap events s2p) of a side, all connections in order."""
    out = []
    for f in sorted(d.glob('upstream-*.srv.jsonl')):
        with open(f) as fh:
            fh.readline()
            for ln in fh:
                o = json.loads(ln)
                if o.get('dir') == 's2p' and o.get('hex'):
                    out.append(bytes.fromhex(o['hex']))
    return out


def late_prompt(t: str, sd: 'Side') -> str:
    """LATE_PROMPT_SPLIT (see SNORMS)."""
    ev = _s2p_events(sd.dir)
    budget: dict = {}
    for i in range(len(ev) - 1):
        a = ev[i]
        if a.endswith(b'\r\n'):
            j, nl = i + 1, False
        elif a.endswith(b'\r') and i + 2 < len(ev) and ev[i + 1] == b'\n':
            j, nl = i + 2, True
        else:
            continue
        m = re.match(rb'[^\r\n\x1b\x00]{2,80}', ev[j])
        if m and m.group(0).endswith(b' ') and re.search(rb'[A-Za-z]', m.group(0)):
            k = (m.group(0).decode('cp437'), nl)
            budget[k] = budget.get(k, 0) + 1
    for (pr, nl), n in budget.items():
        rx = re.compile(r'(?<=\n)(\nScript terminated: [^\n]*\n\n)' + (r'\n' if nl else '') + re.escape(pr))

        def rep(m, pr=pr):
            nonlocal n
            if n <= 0:
                return m.group(0)
            n -= 1
            shit('LATE_PROMPT_SPLIT')
            shit('LATE_PROMPT_SPLIT@' + sd.name)
            return pr + m.group(1)
        t = rx.sub(rep, t)
    return t


_ESC_FRAG = re.compile(rb'\x1b(?:\[[0-9;?]*)?$')
_ESC_REST = re.compile(rb'[0-9;?]*[A-Za-z]')
_PROXY_LINE = r'(?:(?:Script|Main)> ?|Stopping all non-system scripts)?'


def ansi_splits(sd: 'Side') -> dict:
    """{(start, rest): n}: ANSI sequences this side's server sent split in two packets, as text (ESC included in start)."""
    if getattr(sd, '_ansi', None) is None:
        ev = _s2p_events(sd.dir)
        out: dict = {}
        for a, b in zip(ev, ev[1:]):
            f = _ESC_FRAG.search(a)
            r = _ESC_REST.match(b)
            if f and r:
                k = (f.group(0).decode('latin-1'), r.group(0).decode('latin-1'))
                out[k] = out.get(k, 0) + 1
        sd._ansi = out
    return sd._ansi


def ansi_split(t: str, sd: 'Side | None') -> str:
    """ANSI_SPLIT / ANSI_SPLIT_REDRAW (see SNORMS)."""
    if sd is None or '\x1b' not in t:
        return t
    budget = dict(ansi_splits(sd))
    if not budget:
        return t
    frags = {k[0] for k in budget}
    rests: dict = {}
    for f, r in budget:
        rests.setdefault(f, []).append(r)

    def hit():
        shit('ANSI_SPLIT')
        shit('ANSI_SPLIT@' + sd.name)
    # 1. start at a line end, proxy-owned lines, rest at the start of a line followed by the rest of that line:
    #    join (the proxy lines move behind the completed line)
    for f in sorted(frags, key=len, reverse=True):
        for r in rests[f]:
            rx = re.compile(re.escape(f) + r'\n((?:' + _PROXY_LINE + r'\n)*?)' + re.escape(r) + r'([^\n]*)\n')

            def rep(m, f=f, r=r):
                if budget.get((f, r), 0) <= 0:
                    return m.group(0)
                budget[(f, r)] -= 1
                hit()
                return m.group(2) + '\n' + m.group(1)
            t = rx.sub(rep, t)
    # 2. dangling starts left (the rest comes much later): remove them; the same partial line redrawn between only
    #    proxy-owned lines is dropped
    lines = t.split('\n')
    out, last, since_ok = [], None, False
    drop = {}
    for ln in lines:
        m = re.fullmatch(r'(.*?)(' + '|'.join(re.escape(f) for f in sorted(frags, key=len, reverse=True)) + r')', ln, re.S)
        if m:
            if last is not None and since_ok and m.group(1) == last:
                shit('ANSI_SPLIT_REDRAW')
                continue
            last, since_ok = m.group(1), True
            hit()
            drop[m.group(2)] = drop.get(m.group(2), 0) + 1
            out.append(m.group(1))
            continue
        if not re.fullmatch(_PROXY_LINE, ln):
            last, since_ok = None, False
        out.append(ln)
    t = '\n'.join(out)
    # 3. the rest of a removed start at a line start: remove it (once per recorded split)
    for f in drop:
        for r in rests[f]:
            rx = re.compile(r'(?m)^' + re.escape(r))

            def rep3(m, f=f, r=r):
                if budget.get((f, r), 0) <= 0:
                    return m.group(0)
                budget[(f, r)] -= 1
                hit()
                return ''
            t = rx.sub(rep3, t)
    return t


def wire_repairs(t: str, sd: 'Side | None') -> str:
    """The server-packetisation repairs of a side's terminal text: ANSI_SPLIT, then SCRIPT_ECHO_SPLIT."""
    return echo_split(ansi_split(t, sd), sd)


def norm(t: str, side: Side, raw: bytes | None = None, post_login: bool = False) -> str:
    """Exact-mode normalisation. MENU_REDRAW evidence: `raw` (the bytes `t` was made from, e.g. a step's raw) or, for
    a text that starts at the side's post-login position (post_login=True), the side's whole terminal raw stream."""
    if raw is not None:
        C.redraw_context(raw, side.name)
    elif post_login and side.terminal_raw is not None:
        start = len(side.transcript) - len(side.post_login_text())
        C.redraw_context(side.terminal_raw, side.name, C.menu_prompt_counts(side.transcript[:start]))
    else:
        C.redraw_context(None)
    try:
        return case_norm(C.normalise(wire_repairs(t, side)))
    finally:
        C.redraw_context(None)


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


SNORMS['DENSITY_ROW_SPLIT'] = ('a density-scan row is cut by the game server\'s 1024-byte packets right after the density value ("Sector 840 ==> 0" | "  Warps : 1 NavHaz ..."); '
                               'when a script menu is open the proxy prints its own "Script> " prompt between the pieces, so the rest of the row stands on a line of its own '
                               'in the terminal text. That line ("Warps : N NavHaz ...") is dropped from the line shapes ONLY as often as the side\'s OWN recording tap shows a '
                               'packet that ends right after a density value and is followed by a packet starting with "Warps" (a budget); the server\'s packetisation, not the '
                               'proxy\'s; counted per side (DENSITY_ROW_SPLIT@oracle, DENSITY_ROW_SPLIT@port). Seen in planet-builder/2_MassUpgrade with the GUI (4 such packets on the port, 2 on the oracle)')
SNORMS['DENSITY_ROW_SPLIT@oracle'] = 'DENSITY_ROW_SPLIT drops on the oracle side'
SNORMS['DENSITY_ROW_SPLIT@port'] = 'DENSITY_ROW_SPLIT drops on the port side'


def density_row_splits(sd: Side) -> int:
    """Server packets of the side's tap that end right after the density value of a density row and are followed by a
    packet that starts with the rest of the row (DENSITY_ROW_SPLIT evidence)."""
    ev = _s2p_events(sd.dir)
    ansi = re.compile(rb'\x1b\[[0-9;]*[A-Za-z]')
    n = 0
    for i in range(len(ev) - 1):
        if re.search(rb'==>\s+\d+\s*$', ansi.sub(b'', ev[i])) and re.match(rb'\s*Warps\b', ansi.sub(b'', ev[i + 1])):
            n += 1
    return n


def shape_tokens(t: str, roam=False, side: Side | None = None) -> list[str]:
    """Structural view of a text: lines with digits -> #, runs of blanks collapsed, repeats collapsed (RANDOM_GAME).
    `side`: the side the text is from (SCRIPT_ECHO_SPLIT evidence)."""
    lines = []
    after_offer = False
    in_aliens = False
    split_budget = density_row_splits(side) if side is not None else 0
    for ln in case_norm(C.normalise(wire_repairs(t, side))).split('\n'):
        raw_ln = ln
        ln = re.sub(r'\d+(?:,\d{3})*', '#', ln.strip())
        ln = re.sub(r'\s+', ' ', ln)
        if not ln:
            in_aliens = False
            continue
        if split_budget and re.match(r'Warps : \d+\s+NavHaz', raw_ln.strip()) and not raw_ln.strip().startswith('Sector'):
            # the rest of a density row whose first piece ended a server packet right after the density value
            split_budget -= 1
            shit('DENSITY_ROW_SPLIT')
            shit('DENSITY_ROW_SPLIT@' + side.name)
            continue
        if roam and re.match(r'Aliens\s*:', raw_ln):
            # the sector display's alien list (names, fighters, ship types are generated per game and sit in fixed sectors; the walks visit others)
            in_aliens = True
            shit('ROAM_ALIENS')
            lines.append('Aliens : <A>')
            continue
        if roam and in_aliens:
            shit('ROAM_ALIENS')
            lines.append('<ALIEN_ROW>')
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


def roam_equal(ta: list[str], tb: list[str], k=3, case=None, kind='', tail=(set(), set())):
    """Mutual rule for random walks: every shape that recurs (>= k times) in one run must occur at least once in the
    other, and every shape that occurs in ONE run only (however rarely) must be a named random event of the case
    (case.one_sided, counted per name) or, for `tail`, lie after the harness bounded the run (AFTER_SCRIPT_END /
    STOP_TAIL). Shapes seen fewer than k times in BOTH runs are not compared by count (RARE_SHAPES).
    Returns (only_a, only_b) violations."""
    from collections import Counter
    ca, cb = Counter(ta), Counter(tb)
    shit('RARE_SHAPES', len([t for t in set(ta) & set(tb) if ca[t] < k and cb[t] < k]))
    allow = [(n, re.compile(rx)) for n, kd, rx in getattr(case, 'one_sided', ()) if kd in (kind, '*')]

    def explained(t, tail_side):
        if t in tail_side:
            shit('AFTER_SCRIPT_END' if kind == 'terminal' else 'STOP_TAIL')
            return True
        for n, rx in allow:
            if rx.search(t):
                shit(n)
                return True
        return False
    xa = sorted(t for t in ca if cb[t] == 0 and (ca[t] >= k or not explained(t, tail[0])))
    xb = sorted(t for t in cb if ca[t] == 0 and (cb[t] >= k or not explained(t, tail[1])))
    return xa, xb


def drop_one_sided(a: list[str], b: list[str], case, kind: str):
    """Structural (non-roam) cases: a shape that occurs in ONE run only and is a named random event of the case
    (case.one_sided, counted per name) is taken out of both first-seen lists before they are compared."""
    allow = [(n, re.compile(rx)) for n, kd, rx in getattr(case, 'one_sided', ()) if kd in (kind, '*')]
    if not allow:
        return a, b
    sa, sb = set(a), set(b)

    def keep(t, other):
        if t in other:
            return True
        for n, rx in allow:
            if rx.search(t):
                shit(n)
                return False
        return True
    return [t for t in a if keep(t, sb)], [t for t in b if keep(t, sa)]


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
            shit('HEADLESS_WINDOW_LOG', sum(1 for ln in lines if HEADLESS_WINDOW_LOG_RX.search(ln)))
            shit('QT_TRAY_NOICON', sum(1 for ln in lines if QT_TRAY_NOICON_RX.search(ln.strip())))
            bad = [ln for ln in lines if not HEADLESS_OK.search(ln) and not HEADLESS_SOUND_RX.search(ln) and not HEADLESS_WINDOW_LOG_RX.search(ln)
                   and not QT_TRAY_NOICON_RX.search(ln.strip())]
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
        a, b = norm(ta, o, post_login=True), norm(tb, p, post_login=True)
        if a != b:
            raise Diff('terminal text differs after normalisation (%d vs %d chars):\n%s' % (len(a), len(b), udiff(a, b)))
    else:
        if getattr(case, 'roam', False):
            sa, sb = shape_tokens(ta, True, o), shape_tokens(tb, True, p)
            tail = (set(), set())
            if not case.cut:      # no cut: the text after the harness bounded the run (dumps, stop, quit) is in the window
                tail = tuple(set(s_) - set(shape_tokens(pre, True, sd)) for s_, pre, sd in ((sa, o.text_before_mark('script_end'), o), (sb, p.text_before_mark('script_end'), p)))
            xa, xb = roam_equal(sa, sb, case=case, kind='terminal', tail=tail)
            if xa or xb:
                raise Diff('terminal vocabulary differs (a line shape that recurs >= 3 times in one run never occurs in the other, or one that occurs in one run only and is no named random event of the case):\n  only oracle: %s\n  only port:   %s' % (xa[:15], xb[:15]))
            return
        a, b = drop_one_sided(first_seen(shape_tokens(ta, side=o)), first_seen(shape_tokens(tb, side=p)), case, 'terminal')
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
            pa, pb = p2s_tokens(a, True), p2s_tokens(b, True)
            tail = (set(), set())
            if not case.cut:      # no cut: the last keys of the window were cut short by the harness's stop and quit
                tail = (set(pa[-3:]), set(pb[-3:]))
            xa, xb = roam_equal(pa, pb, case=case, kind='upstream', tail=tail)
            if xa or xb:
                raise Diff('command vocabulary sent to the game differs (a token that recurs >= 3 times in one run never occurs in the other, or one sent in one run only that is no named random event of the case):\n  only oracle: %s\n  only port:   %s' % (xa[:15], xb[:15]))
            return
        ta, tb = first_seen(p2s_tokens(a)), first_seen(p2s_tokens(b))
        if ta != tb:
            raise Diff('command shape sent to the game differs (first-seen tokens, %d vs %d):\n  only oracle: %s\n  only port:   %s' % (
                len(ta), len(tb), [x for x in ta if x not in set(tb)][:15], [x for x in tb if x not in set(ta)][:15]))


_PLANET_ROW = re.compile(r'(?m)^((?:Fuel Ore|Organics|Equipment)\s+[\d,]+\s+[\d,]+\s+[\d,]+\s+)[\d,]+')


def sync_term_norm(t: str) -> str:
    """The server-side normalisations script_sync used to extend the exact part, applied to the terminal text too."""
    t, n = _PLANET_ROW.subn(r'\1<AMT>', t)
    shit('PLANET_REGEN', n)
    return t


def check_sync(case, o: Side, p: Side):
    """Exact comparison up to the first point where the two game servers' output differs (script_sync.py): keys
    sent upstream byte for byte, then the terminal text after the login up to where that point was shown."""
    r = S.sync(case, o.dir.parent, case_norm, shit)
    if r.fail:
        raise Diff('upstream: ' + r.fail)
    info = dict(r.info)
    so, sp = r.streams
    ta, tb = o.post_login_text(), p.post_login_text()
    if r.reason == 'cut':
        wa, wb = cut_text(ta, case.cut), cut_text(tb, case.cut)
        if wa is None or wb is None:
            raise Diff('terminal: cut marker %r (x%d) reached in the server stream but not in the terminal text: oracle %s, port %s' % (
                case.cut[0], case.cut[1], wa is not None, wb is not None))
    else:
        eo, ep = S.terminal_end(so, o.transcript, r.end_o), S.terminal_end(sp, p.transcript, r.end_p)
        if eo is None or ep is None:
            raise Diff('terminal: the terminal position of the sync end (last server line before it) was not found: oracle %s, port %s' % (eo, ep))
        lo, lp = len(o.transcript) - len(ta), len(p.transcript) - len(tb)
        wa, wb = o.transcript[lo:max(lo, eo)], p.transcript[lp:max(lp, ep)]
    a, b = sync_term_norm(norm(wa, o, post_login=True)), sync_term_norm(norm(wb, p, post_login=True))
    info['terminal_chars_exact'] = {'oracle': len(a), 'port': len(b), 'oracle_post_login': len(ta), 'port_post_login': len(tb)}
    if a != b:
        raise Diff('terminal text differs before the servers\' output did (sync end: %s; %d vs %d chars):\n%s' % (
            r.reason, len(a), len(b), udiff(a, b)))
    return info


# ---- totals ------------------------------------------------------------------------------------------------
def _ratio_ok(a, b, tol, slack=2):
    return abs(a - b) <= max(slack, tol * max(a, b))


def key_tokens(b: bytes, roam=False) -> list[str]:
    """p2s_tokens without collapsing repeats (for counting)."""
    s = case_norm(b.decode('latin-1'))
    parts = s.split('\r')
    toks = [re.sub(r'\d+', '#', x.replace('\x00', '')) + '\r' for x in parts[:-1]] + ([re.sub(r'\d+', '#', parts[-1])] if parts[-1] else [])
    if roam:
        toks = ['<scan+move>\r' if re.fullmatch(r'(ct#\.)?[sdhf]+#\r', t) else t for t in toks]
    return [t for t in toks if t]


# defaults per mode: relative tolerance (with an absolute slack) on whole-session lengths ('term': terminal text and
# server output) and on key tokens in the compared window ('keys': all tokens, 'class': per token class; roam mode
# compares only the classes the case names as 'anchors')
TOTALS_DEFAULT = {'exact': dict(term=0.05, keys=0.0, cls=0.0, slack=1),
                  'structural': dict(term=0.15, keys=0.05, cls=0.05, slack=1),
                  'roam': dict(term=0.15, keys=0.10, cls=0.10, slack=2)}


def check_totals(case, o: Side, p: Side):
    """How much each side did: the whole post-login terminal text, the whole server output, and the keys sent in the
    compared window (count per token class), each within a tolerance justified per case (case.totals)."""
    from collections import Counter
    tot = dict(TOTALS_DEFAULT['exact' if case.mode == 'exact' else ('roam' if case.roam else 'structural')])
    tot.update(getattr(case, 'totals', {}) or {})
    msgs, info = [], {}
    ta, tb = norm(o.post_login_text(), o, post_login=True), norm(p.post_login_text(), p, post_login=True)
    info['terminal_chars'] = (len(ta), len(tb))
    if not _ratio_ok(len(ta), len(tb), tot['term'], 50) or not _ratio_ok(ta.count('\n'), tb.count('\n'), tot['term'], 5):
        msgs.append('terminal text after the login: oracle %d chars / %d lines, port %d chars / %d lines (tolerance %.0f%%)' % (
            len(ta), ta.count('\n'), len(tb), tb.count('\n'), 100 * tot['term']))
    uo, up = o.upstream(), p.upstream()
    # the game server's text, intro animation and rotating tip collapsed (they differ in length per login)
    so, sp = (sum(len(t) for t, _ in S.norm_lines(S.Stream(sd.dir, case_norm).lines, case_norm, lambda *a: None)) for sd in (o, p))
    info['server_chars'] = (so, sp)
    if not _ratio_ok(so, sp, tot['term'], 200):
        msgs.append('game server output (text): oracle %d chars, port %d chars (tolerance %.0f%%)' % (so, sp, 100 * tot['term']))
    (a, _), (b, _) = upstream_p2s(uo, case.cut), upstream_p2s(up, case.cut)
    ka, kb = key_tokens(a, case.roam), key_tokens(b, case.roam)
    info['key_tokens'] = (len(ka), len(kb))
    ca, cb = Counter(ka), Counter(kb)
    unit = tot.get('per_unit')
    if unit:
        # a random walk: how many ports it meets (and so how many trades it starts, the `unit` token) is chance, and almost every key
        # of a trade is a CR for its prompts, so the total count says nothing about the port. Instead the keys per unit are compared
        # (the `per_unit` classes: e.g. 5.0 CRs per trade on both sides in every recorded run), every other class by count, and
        # each side must have started at least one unit. The unit counts themselves are not compared (TRADES_AT_RANDOM)
        shit('TRADES_AT_RANDOM')
        ut, per = unit[0], list(unit[1])
        if ca[ut] < 1 or cb[ut] < 1:
            msgs.append('no %r sent in the compared window: oracle %d, port %d' % (ut, ca[ut], cb[ut]))
        else:
            for k in per:
                ra, rb = ca[k] / ca[ut], cb[k] / cb[ut]
                if abs(ra - rb) > max(0.5, tot['cls'] * max(ra, rb)):
                    msgs.append('key token %r per %r: oracle %d/%d = %.2f, port %d/%d = %.2f (tolerance %.0f%%, at least 0.5)' % (
                        k, ut, ca[k], ca[ut], ra, cb[k], cb[ut], rb, 100 * tot['cls']))
        rest = [k for k in set(ca) | set(cb) if k != ut and k not in per]
        oa, ob = sum(ca[k] for k in rest if k not in tot.get('anchors', ())), sum(cb[k] for k in rest if k not in tot.get('anchors', ()))
        info['other_key_tokens'] = (oa, ob)
        if not _ratio_ok(oa, ob, tot['cls'], tot['slack']):
            msgs.append('key tokens other than the per-%r classes, the %r anchors and %r: oracle %d, port %d (tolerance %.0f%%, at least %d)' % (
                ut, ut, ut, oa, ob, 100 * tot['cls'], tot['slack']))
        info['units'] = (ca[ut], cb[ut])
    elif not _ratio_ok(len(ka), len(kb), tot['keys'], tot['slack']):
        msgs.append('key tokens sent to the game in the compared window: oracle %d, port %d (tolerance %.0f%%, at least %d)' % (
            len(ka), len(kb), 100 * tot['keys'], tot['slack']))
    classes = set(tot.get('anchors', ())) if case.roam else set(ca) | set(cb)
    for k in sorted(classes):
        if not _ratio_ok(ca[k], cb[k], tot['cls'], tot['slack']):
            msgs.append('key token %r sent %d times by the oracle, %d times by the port (tolerance %.0f%%, at least %d)' % (
                k, ca[k], cb[k], 100 * tot['cls'], tot['slack']))
    # the proxy's own menu prompts in the compared window, those it erased for incoming server data (MENU_REDRAW
    # evidence, livecmp.redraw_context) not counted: the number each side printed must be the same
    wa, wb = o.post_login_text(), p.post_login_text()
    if case.cut:
        wa, wb = cut_text(wa, case.cut) or wa, cut_text(wb, case.cut) or wb
    ma, mb = own_menu_prompts(o, wa), own_menu_prompts(p, wb)
    info['own_menu_prompts'] = (ma, mb)
    if ma != mb:
        msgs.append('menu prompts the proxy printed itself (not redrawn for server data) in the compared window: oracle %s, port %s' % (ma, mb))
    if msgs:
        raise Diff('\n'.join(msgs[:12]))
    return info


def own_menu_prompts(sd: Side, window: str) -> dict:
    """{prompt: count} of menu prompt lines in `window` (a post-login slice of the transcript) minus those the raw
    terminal stream shows erased for server data."""
    start = len(sd.transcript) - len(sd.post_login_text())
    skip = C.menu_prompt_counts(sd.transcript[:start])
    have = C.menu_prompt_counts(window)
    C.redraw_context(sd.terminal_raw, None, skip)
    flags = C.REDRAW_CTX['flags'] or {}
    C.redraw_context(None)
    return {k: n - sum(flags.get(k, [])[:n]) for k, n in sorted(have.items())}


# ---- per-side consistency ---------------------------------------------------------------------------------------
_NUM = re.compile(r'(?<![\d,])\d{1,3}(?:,\d{3})+(?![\d,])|\d+')
_STRIP_S = re.compile(rb'\x1b\[[0-9;?]*[A-Za-z]|\xff[\xfb-\xfe].|\xff[\xf0-\xfa]|\x00')
_IAC_B = re.compile(rb'\xff[\xfb-\xfe].|\xff[\xf0-\xfa]')


def _nums(txt: str) -> set:
    return {m.replace(',', '').lstrip('0') or '0' for m in _NUM.findall(txt)}


def unseen_numbers(sd: Side, cut, sent_out: set | None = None) -> set:
    """Numbers the proxy sent as a reply (a number ending in CR or '.') in the compared window that its own game
    server never showed in the session and the harness never typed: values a script computed or holds as constants."""
    seen = set()
    t = sd.dir / 'terminal.sent.raw'
    if t.exists():
        seen |= _nums(t.read_bytes().decode('latin-1'))
    for ev in sd.upstream():
        seen |= _nums(_STRIP_S.sub(b'', b''.join(d for dr, d in ev if dr == 's2p')).decode('latin-1'))
    keys, _ = upstream_p2s(sd.upstream(), cut)
    sent = {n.decode().lstrip('0') or '0' for n in re.findall(rb'(\d+)[\r.]', _IAC_B.sub(b'', keys))}
    if sent_out is not None:
        sent_out |= sent
    return sent - seen


def check_consistency(case, o: Side, p: Side):
    """Per side: every number a proxy sends as a reply in the compared window is either shown by ITS OWN game server
    (a sector of a warp list, a quantity offered, ...) or typed by the harness; the numbers that are neither (script
    constants and computed values) must be the same set on both sides."""
    so, sp = set(), set()
    a, b = unseen_numbers(o, case.cut, so), unseen_numbers(p, case.cut, sp)
    # a number BOTH proxies sent is not a difference even when only one game server happened to show it elsewhere in
    # the session (key digits run together, "st3" + a computed "49" read as 349, next to a sector 349 in the oracle's
    # server text: evil-sst/2_WorldSSM); the keys themselves are compared byte for byte by `sync`
    both = so & sp
    shit('CONSISTENCY_BOTH_SENT', len((a ^ b) & both))
    a, b = a - both, b - both
    if a != b:
        raise Diff('numbers sent to the game that the side\'s own server had not shown (nor the harness typed) differ:\n  oracle only: %s\n  port only:   %s' % (
            sorted(a - b, key=lambda x: (len(x), x))[:20], sorted(b - a, key=lambda x: (len(x), x))[:20]))
    return {'computed_numbers': len(a)}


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
        a, b = norm(so['text'], o, raw=so['raw']), norm(sp['text'], p, raw=sp['raw'])
        if a != b:                       # a read boundary can move a dump's text into the neighbouring dump step: compare the merged dumps
            grp = n.rsplit('_', 1)[0]
            grp_steps = lambda sd: [s_ for s_ in sd.steps if s_['name'].startswith(grp + '_') and DUMP_STEP.match(s_['name'])]
            ma = norm(''.join(s_['text'] for s_ in grp_steps(o)), o, raw=b''.join(s_['raw'] for s_ in grp_steps(o)))
            mb = norm(''.join(s_['text'] for s_ in grp_steps(p)), p, raw=b''.join(s_['raw'] for s_ in grp_steps(p)))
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
    # a file a script writes only after a random game event (case.random_files: name, file, event regex): present on
    # one side only when exactly that side's terminal shows the event
    for name, fn, rx in getattr(case, 'random_files', ()):
        ea, eb = bool(re.search(rx, o.transcript)), bool(re.search(rx, p.transcript))
        if (fn in fo) != (fn in fp) and (fn in fo) == ea and (fn in fp) == eb:
            shit(name)
            fo.pop(fn, None)
            fp.pop(fn, None)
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
                xa, xb = roam_equal(shape_tokens(fo[n].decode('latin-1')), shape_tokens(fp[n].decode('latin-1')), 2, case=case, kind='file')
                a = b = []
                if xa or xb:
                    a, b = xa, xb
            else:
                a, b = drop_one_sided(a, b, case, 'file')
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


def _model(sd: Side):
    import xdbmodel
    if not list(sd.dir.glob('upstream-*.srv.jsonl')):
        raise Diff('%s: no upstream capture to model the database from' % sd.name)
    return xdbmodel.replay(sd.dir)


def check_database_own(case, o: Side, p: Side):
    """Per side: the .xdb holds exactly what that side's OWN game server showed (tests/harness/xdbmodel.py replays the
    side's server bytes from the recording tap through an independent model of the original's extractor): every field of
    every sector (a sector the server never described must be blank), the StarDock / Alpha Centauri / Rylos header
    fields and whether a port CIM happened; not modelled: sector variables (compared across sides in `database`), the
    values of time stamps (set / not set is compared, DBTIME)."""
    import xdbmodel
    msgs, info = [], {}
    for sd in (o, p):
        m = _model(sd)
        diffs = xdbmodel.compare(m, load_xdb(sd))
        shit('DBTIME')
        info['sectors_described_' + sd.name] = len(m.db)
        if diffs:
            msgs.append('%s: %d field(s) differ from what its own game server showed (sector, field, server says, database holds):\n  %s' % (
                sd.name, len(diffs), '\n  '.join('%s %s: %r / %r' % d for d in diffs[:25])))
    if msgs:
        raise Diff('\n'.join(msgs))
    return info


def check_database(case, o: Side, p: Side):
    do, dp = load_xdb(o), load_xdb(p)
    import xdbmodel
    mo, mp = _model(o), _model(p)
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
    # sectors whose server-shown data was the same on both sides: every stored field equal (time stamps only as set /
    # not set, record offsets dropped; port amounts too, the servers showed the same ones), sector variables included
    same = 0
    for a, b in zip(do['sectors'], dp['sectors']):
        i = a['index']
        if xdbmodel.observations(mo, i) != xdbmodel.observations(mp, i):
            continue
        same += 1
        fa, fb = xdbmodel.flat(xdbmodel.canon_db(a)), xdbmodel.flat(xdbmodel.canon_db(b))
        fa['vars'], fb['vars'] = a['vars'], b['vars']
        dd = {k: (fa[k], fb[k]) for k in fa if fa[k] != fb[k]}
        if dd:
            diffs.append('sector %d (same server data on both sides): %s' % (i, json.dumps(dd)[:300]))
    shit('DB_SAME_SERVER_DATA', same)
    shit('DB_OWN_SERVER_DATA', len(do['sectors']) - same)
    if case.db_exact:
        for a, b in zip(do['sectors'], dp['sectors']):
            ca, cb = _canon_sector(a), _canon_sector(b)
            if ca != cb:
                dd = {k: (ca[k], cb[k]) for k in ca if ca[k] != cb.get(k)}
                diffs.append('sector %d: %s' % (a['index'], json.dumps(dd)[:300]))
    else:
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
    return {'sectors_with_warps_oracle': known, 'sectors_with_warps_port': sum(1 for s in dp['sectors'] if s['warps']),
            'sectors_same_server_data': same, 'rule': 'db_exact' if case.db_exact else 'same-server-data + own-server'}


CHECKS = [('health-session', check_health_session), ('health-errors', check_health_errors), ('terminal', check_terminal),
          ('upstream', check_upstream), ('sync', check_sync), ('totals', check_totals), ('consistency', check_consistency), ('dumps', check_dumps), ('files', check_files),
          ('database', check_database), ('database-own', check_database_own)]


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
