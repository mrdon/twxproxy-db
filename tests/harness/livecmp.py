"""Structural comparison of two live sessions (oracle vs port). Stdlib only.

Principles (see tests/harness/test_live_compare.py):
- every difference is either removed by a NAMED normalisation (NORMS, with a counter of how often it fired)
  or reported as a failure. There is no blanket fuzzy matching.
- the game universe is the same in both runs (TWGS is reset to the same snapshot); what differs legitimately
  is the random start sector of the new player, the wall clock and the day's date.
"""
from __future__ import annotations

import base64
import difflib
import json
import re
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
import os
LIVE = Path(os.environ.get('LIVE_DIR', REPO / 'test-results' / 'phase3' / 'live'))

# ---- named normalisations ---------------------------------------------------------------------------------
NORMS = {
    'CLOCK': 'wall-clock times (h:mm:ss AM/PM, h:mm AM/PM), calendar dates and the game-time stamp differ between runs',
    'LOGFILE': 'the log file name in the banner contains the current date',
    'CLIENTIP': 'the terminal address in "Active connection detected from" is the runner container address',
    'TURNS': 'turns left depends on how many hops the (random) walk from the start sector took',
    'START': 'the start sector of the new player is random per login (replaced by <START> in start-dependent steps only)',
    'SHAPE': 'start-dependent sector displays are compared by structure: digits -> #, names -> <N>, warp lists collapsed, optional lines (Ports, Planets, Traders, Ships, Fighters, Beacon) dropped, planet class names generalised, new-planet resource table dropped',
    'LIVE_NPC': 'live game events: Federation NPC ships move ("Federals:" blocks, "X warps into/out of the sector." messages with the prompt they reprint) and the game announces recovered turns; in the live comparison (test_live_compare) an event line is removed only when the side\'s OWN game server sent that line (recording tap), see LIVE_NPC_NO_EVIDENCE',
    'ALIEN_ONE_SIDED': 'a live alien trader (a roaming NPC, "Aliens :" block of a sector display) that only ONE side\'s own game server showed: the block is dropped only where the side\'s own recording tap shows its server sent that "Aliens :" line and the other side\'s server never sent that line anywhere; an Aliens line both servers sent is compared like any other text; counted',
    'LIVE_NPC_NO_EVIDENCE': 'LIVE_NPC event lines left in place because the side\'s own server never sent them (they are then compared like any other text); counted',
    'SHIPMAKER': 'the manufacturer name of the new player ship ("Martin Ind", "Provornyy", ...) is random per login',
    'VISITCOUNT': 'sector counts in the data-menu total depend on how many sectors the random start walk visited (checked against the run\'s own visit count instead)',
    'READ_BOUNDARY': 'text that moved across a step boundary (the terminal read ends at the expected prompt, later bytes land in the next step): tolerated only when the merged text of the neighbouring steps is identical',
    'LAG': 'the game prints its own timing statistics (interval lag) on every login',
    'EVENT_LAG': 'the game server prints "Event Lag: N ms", a timing it measures itself (0 vs 1 ms between two runs, like the interval lag); N is replaced by <N>',
    'TIP': 'the game rotates a promotional paragraph (EIS website / classictw forum) shown at login',
    'INTRO': 'the TWGS intro animation after "Use ANSI graphics?" is cursor-drawn and timing dependent',
    'RELOGIN': 'after a bot logs the player out, the existing player re-enters at a (random) sector: replaced by <RELOGIN> in bot steps; in xdb-visit-dependent-common-sectors the planets of a side\'s re-login sector (the new character\'s home planet) are not compared across sides (checked per side in xdb-own-server)',
    'VISITED_MARK': 'parentheses around a warp in "Warps to Sector(s)" mark sectors the player has not visited yet: depends on the random start walk, removed (the warp numbers stay)',
    'PORT_REGEN': 'port stock below 100% regenerates with game time: product amounts of ports that are not full differ by the ticks that passed between the two runs',
    'DUP_PROMPT': 'a game command prompt (Command / Computer command) that the game erased for a live event and printed again ("prompt CR ESC[K <NPC event> ... prompt": once LIVE_NPC has removed the event line the prompt appears twice): one copy is dropped ONLY as often as the raw terminal bytes of the text show that very prompt followed by CR ESC[K; without the raw bytes the rule does not fire; counted per side (DUP_PROMPT@oracle, DUP_PROMPT@port). Seen in live-run6/9/10 port_report_299 ("Captain Wilson warps out of the sector.")',
    'DUP_PROMPT@oracle': 'DUP_PROMPT drops on the oracle side',
    'DUP_PROMPT@port': 'DUP_PROMPT drops on the port side',
    'WARP_ANIM': 'the warp animation frames (box-drawing bars) are cosmetic and timing dependent; removed',
    'PROGDIR': 'each side\'s program directory (oracle C:\\TWX27 under Wine, port /port/prog in file error texts and its logical name \\port\\prog in script names) in an absolute path inside a message is replaced by <PROGDIR> and the separators of that path become "/"; the owner decided the port keeps the native absolute path with the original\'s wording in file error texts (docs/decisions.md 2026-11-29)',
    'START_PAD': 'the game pads its status line to a fixed width, so the trailing blanks of " Sect <N>|Turns ..." depend on how many digits the random sector has: trailing blanks of that line are removed',
    'LIVE_NPC_TAIL': 'a Federation NPC event ("X warps into/out of the sector.") that the side\'s OWN game server sent (the line is in its recording tap) arrived during the step on one or both sides; the proxy redraws its menu prompt around it differently per timing: both texts are compared line by line only up to the first such event line, and after it must still be equal without the event lines and bare menu prompt lines; an event line its own server never sent does not fire the rule (counted per run; it fired 0 times in the 11 recorded honest runs)',
    'CLOCK24': 'wall-clock times without AM/PM (hh:mm:ss, as scripts print them in their own output and variables; the TL=00:00:00 turn clock of the prompt is kept)',
    'NPC_SS': 'a bare "S: " subspace-composer line followed by a blank line is dropped (a Federation NPC move redraws the composer prompt on one side only)',
    'TWGS_REGISTRATION': 'a registered TWGS prints "Server registered to <host>" in its banner: the host is replaced by <REGISTERED> so that no registration detail reaches a report',
    'MENU_REDRAW': 'the proxy redraws its menu prompt when game text (a Federation NPC move, a late prompt) arrives while a menu is open, so a menu prompt line can appear twice on one side: a bare "X> " prompt line directly followed by another line starting with the same prompt is dropped ONLY when the raw terminal bytes show that very prompt was erased for incoming server data (prompt, CR, erase line, cursor up: the proxy\'s data redraw); without the raw bytes of the text the rule does not fire; counted per side (MENU_REDRAW@oracle, MENU_REDRAW@port)',
    'MENU_REDRAW@oracle': 'MENU_REDRAW drops on the oracle side',
    'MENU_REDRAW@port': 'MENU_REDRAW drops on the port side',
    'TRAILING_BLANKS': 'blank lines at the very end of a step text: where a read ends relative to the next prompt\'s line breaks (harness read boundary) is not a behaviour of either proxy',
    'COMMON_ROWS': 'CIM downloads list every visited sector; only rows for sectors visited in BOTH runs are compared',
}
HITS: dict[str, int] = {}


def hit(name: str, n: int = 1):
    HITS[name] = HITS.get(name, 0) + n


_CLOCK = [
    (re.compile(r'\b\d{1,2}:\d{2}:\d{2} ?[AP]M\b'), '<TIME>'),
    (re.compile(r'\b\d{1,2}:\d{2} ?[AP]M\b'), '<TIME>'),
    (re.compile(r'(?<!TL=)(?<!\d)\d{2}:\d{2}:\d{2}(?!\d)'), '<TIME24>'),
    (re.compile(r'\b(Mon|Tue|Wed|Thu|Fri|Sat|Sun) (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{1,2}, \d{4}\b'), '<DATE>'),
    (re.compile(r'\b\d{1,2}/\d{1,2}/\d{2,4}\b'), '<DATE>'),
    (re.compile(r'\b\d{1,2}-\d{1,2}-\d{4}\b'), '<DATE>'),
]


def norm_clock(t: str) -> str:
    for rx, rep in _CLOCK:
        t, n = rx.subn(rep, t)
        if n:
            hit('CLOCK24' if rep == '<TIME24>' else 'CLOCK', n)
    return t


_PROGDIR = re.compile(r'(?:C:\\TWX27|/port/prog|\\port\\prog)((?:[\\/][^\s"\']*)?)')


def norm_progdir(t: str) -> str:
    """PROGDIR: the program directory prefix of an absolute path (and that path's separators), nothing else."""
    t, n = _PROGDIR.subn(lambda m: '<PROGDIR>' + m.group(1).replace('\\', '/'), t)
    hit('PROGDIR', n)
    return t


def norm_common(t: str) -> str:
    t = norm_progdir(t)
    t, n = re.subn(r'([Ss]erver registered to|[Rr]egistered to) [^\s\r\n.]+(\.[A-Za-z0-9-]+)*', r'\1 <REGISTERED>', t)
    hit('TWGS_REGISTRATION', n)
    t, n = re.subn(r'Active connection detected from: [\d.]+', 'Active connection detected from: <IP>', t)
    hit('CLIENTIP', n)
    t, n = re.subn(r'You are logging to file: logs\\<DATE> ', 'You are logging to file: logs\\<LOGDATE> ', t)
    hit('LOGFILE', n)
    def _unparen(m):
        return re.sub(r'\((\d+)\)', r'\1', m.group(0))
    t, n = re.subn(r'^(?:Warps to Sector\(s\)\s*:)[^\n]*$', _unparen, t, flags=re.M)
    hit('VISITED_MARK', n)
    t, n = re.subn(r'^(Sector\s+:\s+\d+ in [^\n]*?) \(unexplored\)\.', r'\1.', t, flags=re.M)
    hit('VISITED_MARK', n)
    t, n = re.subn(r'^(\d+ > .*)$', lambda m: re.sub(r'\((\d+)\)', r'\1', m.group(0)), t, flags=re.M)   # course plotter path
    hit('VISITED_MARK', n)
    t, n = re.subn(r'((?:Buying|Selling)\s+)\d+(\s+(?:\d|[1-9]\d)%)', r'\1<AMT>\2', t)
    hit('PORT_REGEN', n)
    t, n = re.subn(r'(?m)^(Fuel Ore|Organics|Equipment)(\s+)(Buying|Selling)(\s+)(\d+)(\s+)(\d{1,2})%', lambda m: m.group(0), t)
    t, n = re.subn(r'(Turns left\s*:\s*)\d+', r'\1<N>', t)
    hit('TURNS', n)
    t, n = re.subn(r'(Sect \d+\W+Turns )\d+', r'\1<N>', t)
    hit('TURNS', n)
    t, n = re.subn(r'((?:Average|Maximum) Interval Lag:\s+)\d+ ms \(\d+%\)', r'\1<N> ms (<P>%)', t)
    hit('LAG', n)
    t, n = re.subn(r'(Event Lag:\s+)\d+( ms)', r'\1<N>\2', t)
    hit('EVENT_LAG', n)
    t, n = re.subn(r'(This copy of TW2002 is Registered to [^\n]*\n)(?:.*?\n)*?(\[Pause\])', r'\1<TIP>\n\2', t)
    hit('TIP', n)
    t, n = re.subn(r'(Use ANSI graphics\? Yes\n)(?:.*?\n)*?(\[Pause\])', r'\1<INTRO>\n\2', t)
    hit('INTRO', n)
    t, n = re.subn(r'(module now loading\.\n)(?:(?!Use ANSI graphics)[^\n]*\n)*?(Enter your choice:)', r'\1<INTRO>\n\2', t)
    hit('INTRO', n)
    return t


_NPC_EVENT = re.compile(r'\n*[^\n]*\b(warps into|warps out of|enters|leaves) the sector\.\n+Command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? : ')
_FED_BLOCK = re.compile(r'^Federals: [^\n]*\n(?:[ ]{5,}[^\n]*\n)*', re.M)


NPC_CTX: dict = {'srv': None, 'other': None}


def npc_context(server_lines: set | None, other_lines: set | None = None):
    """LIVE_NPC evidence for the next normalise() calls: the lines of the side's own server text (an event line is
    removed only when that server sent it), or None (no evidence available: the rule fires as before)."""
    NPC_CTX['srv'] = {x.strip() for x in server_lines} if server_lines is not None else None
    NPC_CTX['other'] = {x.strip() for x in other_lines} if other_lines is not None else None


def _npc_sub(rx, rep, t, line_of):
    """re.sub that leaves a match alone when its event line is not in the side's server text (NPC_CTX)."""
    srv = NPC_CTX['srv']
    n = 0

    def f(m):
        nonlocal n
        if srv is not None and line_of(m).strip() not in srv:
            hit('LIVE_NPC_NO_EVIDENCE')
            return m.group(0)
        n += 1
        return m.expand(rep)
    return rx.sub(f, t), n


_NPC_LINE_RX = re.compile(r'\n?([^\n]*\b(?:warps into|warps out of) the sector\.)\n\n?')
_NPC_RECOVER = re.compile(r'\n(You recover \d+ of your turns\.)\n(?:\n(?:Command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? : )?)?')
_NPC_ANIM = re.compile(r'(│[█ ]*│)\n([^\n]*\b(?:warps into|warps out of) the sector\.)\n\n\n\1')


_ALIEN_BLOCK = re.compile(r'^(Aliens\s*:[^\n]*)\n(?:[ ]{5,}[^\n]*\n)*', re.M)


def _alien_sub(t: str):
    """ALIEN_ONE_SIDED: the "Aliens :" block of a sector display is dropped only when the side's OWN server sent its first
    line and the other side's server never did (NPC_CTX); without evidence for both sides it is left alone."""
    srv, other = NPC_CTX['srv'], NPC_CTX['other']
    n = 0

    def f(m):
        nonlocal n
        if srv is None or other is None or m.group(1).strip() not in srv or m.group(1).strip() in other:
            return m.group(0)
        n += 1
        return ''
    return _ALIEN_BLOCK.sub(f, t), n


def norm_npc(t: str) -> str:
    t, n = _npc_sub(_NPC_EVENT, '', t, lambda m: m.group(0).strip('\n').split('\n')[0])
    hit('LIVE_NPC', n)
    t, n = _npc_sub(_NPC_LINE_RX, '\n', t, lambda m: m.group(1))
    hit('LIVE_NPC', n)
    t, n = _npc_sub(_NPC_RECOVER, '\n', t, lambda m: m.group(1))
    hit('LIVE_NPC', n)
    t, n2 = _npc_sub(_NPC_ANIM, r'\1', t, lambda m: m.group(2))
    hit('LIVE_NPC', n2)
    t, n = _npc_sub(_FED_BLOCK, '', t, lambda m: m.group(0).split('\n')[0])
    hit('LIVE_NPC', n)
    t, n = _alien_sub(t)
    hit('ALIEN_ONE_SIDED', n)
    t, n = re.subn(r'(Ship Info\s*:\s*)[^\n]*?( Merchant Cruiser Ported)', r'\1<MAKER>\2', t)
    hit('SHIPMAKER', n)
    t, n = re.subn(r'(christen your new )[^\n]*?( Merchant Cruiser)', r'\1<MAKER>\2', t)
    hit('SHIPMAKER', n)
    return t


_ANIM = re.compile(r'^│[█ ]*│ *\n', re.M)
_DUP = re.compile(r'^((?:Computer command|Command) \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? ?:? ?)\n(?=\1)', re.M)


_MENUS = 'Main|Data|Script|Port|Setup|Sector|Density|Explored|Figs|Planets|Kill|Load Script'
_MENU_DUP = re.compile(r'(?m)^((%s)> ?)\n(?=\1)' % _MENUS)
_MENU_LINE = re.compile(r'(?m)^(%s)>' % _MENUS)
_RAW_MENU = re.compile(rb'(?:\x1b\[[0-9;]*m)*(' + _MENUS.encode() + rb')(?:\x1b\[[0-9;]*m)*> (?:\x1b\[[0-9;]*m)*(\r\x1b\[K\x1b\[1A)?')
REDRAW_CTX: dict = {'flags': None, 'side': None, 'erased': None}
_GAME_PROMPT = r'(?:Computer command|Command) \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? ?:? ?'
_RAW_ERASED = re.compile(r'(%s)\r\x00K' % _GAME_PROMPT)


def erased_game_prompts(raw: bytes) -> dict:
    """{prompt text: n}: game command prompts that the raw bytes show erased by the game (prompt, CR, ESC[K: the
    server rewrites the line for a live event and then prints the prompt again)."""
    t = raw.replace(b'\x1b[K', b'\x00K')
    t = re.sub(rb'\x1b\[[0-9;?]*[A-Za-z]', b'', t).decode('cp437', 'replace')
    out: dict = {}
    for m in _RAW_ERASED.finditer(t):
        out[m.group(1)] = out.get(m.group(1), 0) + 1
    return out


def redraw_context(raw: bytes | None, side: str | None = None, skip: dict | None = None):
    """MENU_REDRAW and DUP_PROMPT evidence for the next normalise() calls: the raw terminal bytes the text was made
    from (or None: neither rule fires). For each menu prompt, in order, whether the proxy erased it for incoming server
    data; for each game command prompt text, how often the game erased it (DUP_PROMPT budget).
    `skip`: prompts of each kind that precede the text in `raw` (the text is a slice that starts later)."""
    if raw is None:
        REDRAW_CTX.update(flags=None, side=side, erased=None)
        return
    flags: dict = {}
    for m in _RAW_MENU.finditer(raw):
        flags.setdefault(m.group(1).decode(), []).append(bool(m.group(2)))
    for k, n in (skip or {}).items():
        flags[k] = flags.get(k, [])[n:]
    REDRAW_CTX.update(flags=flags, side=side, erased=erased_game_prompts(raw))


def menu_prompt_counts(t: str) -> dict:
    out: dict = {}
    for m in _MENU_LINE.finditer(t.replace('\r', '\n')):
        out[m.group(1)] = out.get(m.group(1), 0) + 1
    return out


def _menu_redraw(t: str) -> str:
    flags = REDRAW_CTX['flags']
    if flags is None:
        return t
    out = []
    pos = 0
    for m in _MENU_DUP.finditer(t):
        k = len([x for x in _MENU_LINE.finditer(t, 0, m.start()) if x.group(1) == m.group(2)])
        fl = flags.get(m.group(2), [])
        if k < len(fl) and fl[k]:
            out.append(t[pos:m.start()])
            pos = m.end()
            hit('MENU_REDRAW')
            if REDRAW_CTX['side']:
                hit('MENU_REDRAW@' + REDRAW_CTX['side'])
    out.append(t[pos:])
    return ''.join(out)


def norm_misc(t: str) -> str:
    t = _menu_redraw(t)
    t2 = t.rstrip('\n') + ('\n' if t.endswith('\n') else '')
    if t2 != t:
        hit('TRAILING_BLANKS')
        t = t2
    t, n = re.subn(r'(?m)^S: \n\n', '', t)
    hit('NPC_SS', n)
    t, n = _ANIM.subn('', t)
    if n:
        t = re.sub(r'\n{3,}', '\n\n', t)
    hit('WARP_ANIM', n)
    t = _dup_prompt(t)
    return t


def _dup_prompt(t: str) -> str:
    """DUP_PROMPT: a doubled game prompt line is dropped only as often as the raw bytes show the game erasing that very
    prompt (REDRAW_CTX['erased']); without raw bytes the rule does not fire."""
    budget = REDRAW_CTX.get('erased')
    if not budget:
        return t
    budget = dict(budget)

    def rep(m):
        if budget.get(m.group(1), 0) > 0:
            budget[m.group(1)] -= 1
            hit('DUP_PROMPT')
            if REDRAW_CTX['side']:
                hit('DUP_PROMPT@' + REDRAW_CTX['side'])
            return ''
        return m.group(0)
    return _DUP.sub(rep, t)


def sub_sector(t: str, n, name: str) -> str:
    """Replace the sector number `n` by `name` only where it is a sector reference ([N], Sect N, sector N), never in
    unrelated numbers (a setting value that happens to equal it)."""
    if n is None:
        return t
    t, k = re.subn(r'(\[|Sect |[Ss]ector\s*:?\s*)%d\b' % n, r'\g<1>' + name, t)
    hit('START', k)
    t, k = re.subn(r'(?m)^( Sect %s\W[^\n]*?) +$' % re.escape(name), r'\1', t)
    hit('START_PAD', k)
    return t


def normalise(t: str) -> str:
    return norm_misc(norm_npc(norm_common(norm_clock(t.replace('\r', '')))))


def cim_amounts(row: str) -> str:
    """CIM port row: "sector  oreAmt ore%  orgAmt org%  equAmt equ%" -> amounts of non-full products replaced."""
    n = 0
    def sub(m):
        nonlocal n
        n += 1
        return '<AMT> %s%%' % m.group(1)
    out = re.sub(r'(?<![\d%])\d+ (\d|[1-9]\d)%', sub, row)
    hit('PORT_REGEN', n)
    return out


def shape(t: str, start: int | None = None, raw: bytes | None = None, side: str | None = None) -> str:
    """Structure of a start-dependent game text: see NORMS['SHAPE']. `raw`: the bytes the text was made from
    (MENU_REDRAW / DUP_PROMPT evidence)."""
    if raw is not None:
        redraw_context(raw, side)
    try:
        t = normalise(t)
    finally:
        if raw is not None:
            redraw_context(None)
    t = sub_sector(t, start, '<START>')
    lines = []
    for ln in t.split('\n'):
        ln = ln.rstrip()
        ln = re.sub(r'(Sector\s+:\s+)#?\S* in [^\n]*', r'\1# in <N>.', ln)
        if re.match(r'^(Fuel Ore|Organics|Equipment|Fighters)\s{2,}', ln):
            continue            # the new-planet table depends on the random planet class
        if re.match(r'^(Ports|Planets|Traders|Ships|Fighters|Beacon|Navhaz|NavHaz)\s*:', ln):
            continue            # optional lines: whether the random start sector has them is not comparable
        ln = re.sub(r'^(Warps to Sector\(s\)\s*:\s*)(.*)$', r'\1<WARPS>', ln)
        ln = re.sub(r'Class [A-Z],[^)\n]*', 'Class <C>', ln)
        ln = re.sub(r'^\(([A-Z])\) ', '(<C>) ', ln)
        ln = re.sub(r'\d+', '#', ln)
        ln = re.sub(r'  +', ' ', ln)
        ln = re.sub(r'#(?:,#)+', '#', ln)
        lines.append(ln)
    hit('SHAPE')
    return '\n'.join(lines)


# ---- loading ------------------------------------------------------------------------------------------------
class Run:
    def __init__(self, side: str):
        self.side = side
        self.dir = LIVE / side
        j = json.loads((self.dir / 'steps.json').read_text())
        self.facts = j['facts']
        self.steps = j['steps']
        for s in self.steps:
            s['raw'] = base64.b64decode(s['raw'])
            s['sent'] = base64.b64decode(s['sent'])
        self.by_name = {s['name']: s for s in self.steps}

    def step(self, name):
        return self.by_name.get(name)

    def text(self, name):
        s = self.by_name.get(name)
        return s['text'] if s else None

    def names(self, prefix):
        return [s['name'] for s in self.steps if s['name'].startswith(prefix)]


def udiff(a: str, b: str, na='oracle', nb='port', n=3, limit=60) -> str:
    d = list(difflib.unified_diff(a.split('\n'), b.split('\n'), na, nb, lineterm='', n=n))
    if len(d) > limit:
        d = d[:limit] + ['... (%d more diff lines)' % (len(d) - limit)]
    return '\n'.join(d)


def first_line(s: str) -> str:
    return (s or '').strip().splitlines()[0] if (s or '').strip() else ''


_NPC_LINE = re.compile(r'\b(warps into|warps out of) the sector\.')


_MENU_PROMPT_LINE = re.compile(r'^(%s)> ?$' % _MENUS)


def cut_at_npc(a: str, b: str, srv_a: set | None = None, srv_b: set | None = None):
    """LIVE_NPC_TAIL: if either text holds an NPC move line that the side's OWN game server sent (srv_a / srv_b: the
    lines of the side's server text; without them the rule does not fire), the texts are compared line by line only
    before the earlier such line; after it, both tails must still be equal once the NPC move lines and bare menu
    prompt lines (the proxy's redraws around the event) are left out."""
    la, lb = a.split('\n'), b.split('\n')
    if srv_a is None or srv_b is None:
        return a, b

    def first(ls, srv):
        return next((i for i, ln in enumerate(ls) if _NPC_LINE.search(ln) and ln.strip() in srv), None)
    sa, sb = {x.strip() for x in srv_a}, {x.strip() for x in srv_b}
    fa, fb = first(la, sa), first(lb, sb)
    ks = [k for k in (fa, fb) if k is not None]
    if not ks:
        return a, b
    k = min(ks)
    hit('LIVE_NPC_TAIL')

    def rest(ls):
        return [ln for ln in ls[k:] if ln.strip() and not _NPC_LINE.search(ln) and not _MENU_PROMPT_LINE.match(ln)]
    if rest(la) != rest(lb):
        return a, b
    return '\n'.join(la[:k]), '\n'.join(lb[:k])
