"""Independent model of what TWX 2.7 stores in its database from the game server's text (stdlib only).

A re-statement in Python of the database side of the original's extractor (Source/TWX27/core/TWXProcess.pas:
ProcessInBound, ProcessLine, ProcessPrompt, ProcessSectorLine, ProcessPortLine, ProcessCIMLine, ProcessWarpLine,
AddWarp, SectorCompleted, ProcessFigScanLine; Database.pas: SaveSector, NULLSector), fed with the bytes ONE side's
game server sent (the recording tap, upstream-*.srv.jsonl). It never looks at either proxy's output, so it can tell for
each side whether its database holds what its own server showed:

  model = replay(side_dir)            # {sector: record} for every sector the server text touched, + header specials
  diffs = compare(model, xdbdump)     # field by field, in the canonical form of canon() below

Not modelled (and therefore never compared through this module): sector variables (scripts' setSectorParameter),
time stamps (only zero / not zero), and the exact packet boundaries of the proxy's reads: ProcessPrompt runs on the
unfinished line at the end of each tap event (the tap reads what the server sent in the same pieces the proxy then
receives, except when TCP merges two of them; a prompt that waits for input always ends a piece on both).
"""
from __future__ import annotations

import copy
import json
import re
from pathlib import Path

ANSI_9 = '\x1b[34;1m'
ET_NO, ET_CALC, ET_DENSITY, ET_HOLO = 0, 1, 2, 3
FT_TOLL, FT_DEFENSIVE, FT_OFFENSIVE, FT_NONE = 0, 1, 2, 3
_IAC = re.compile(rb'\xff[\xfb-\xfe].|\xff[\xf0-\xfa]', re.S)


# ---- Delphi helpers (Utility.pas) ---------------------------------------------------------------------------
def copy_(s: str, i: int, n: int) -> str:
    """Delphi Copy(S, Index, Count), 1-based."""
    if i < 1:
        i = 1
    if n <= 0 or i > len(s):
        return ''
    return s[i - 1:i - 1 + n]


def pos(sub: str, s: str) -> int:
    return s.find(sub) + 1


def get_parameter(s: str, n: int) -> str:
    if s == '':
        return ''
    p, last, out = 1, ' ', []
    for ch in s:
        if p == n and ch not in ' \t':
            out.append(ch)
        if ch in ' \t' and last not in ' \t':
            p += 1
            if p > n:
                break
        last = ch
    return ''.join(out)


def get_parameter_pos(s: str, n: int) -> int:
    p, last = 1, ' '
    i = 0
    for i, ch in enumerate(s, 1):
        if ch == ' ' and last != ' ':
            p += 1
        if p == n:
            return i + 1
        last = ch
    return i + 1


def str_to_int_safe(s: str) -> int:
    """Delphi Val: leading blanks allowed, optional sign, decimal digits (or $hex); anything else -> 0."""
    t = s.lstrip(' \t')
    m = re.fullmatch(r'([+-]?)(\d+)', t) or re.fullmatch(r'([+-]?)\$([0-9A-Fa-f]+)', t)
    if not m:
        return 0
    v = int(m.group(2), 16 if '$' in t else 10)
    v = -v if m.group(1) == '-' else v
    return ((v + 2 ** 31) % 2 ** 32) - 2 ** 31


def strip_char(s: str, c: str) -> str:
    return s.replace(c, '')


def extract_strings(s: str, seps: str) -> list:
    return [x for x in re.split('[%s]' % re.escape(seps), s) if x != '']


def sstr(s: str, n: int = 40) -> str:
    """Assignment to a ShortString of n characters truncates."""
    return s[:n]


def byte(v: int) -> int:
    return v % 256


def word(v: int) -> int:
    return v % 65536


# ---- records -------------------------------------------------------------------------------------------------
def null_space():
    return {'quantity': 0, 'owner': '', 'type': 0}


def null_sector():
    return {'warp': [0] * 6, 'warps': 0,
            'port': {'name': '', 'dead': 0, 'build_time': 0, 'class_index': 0, 'buy_product': [0, 0, 0],
                     'product_percent': [0, 0, 0], 'product_amount': [0, 0, 0], 'update': False},
            'navhaz': 0, 'figs': null_space(), 'mines_armid': null_space(), 'mines_limpet': null_space(),
            'constellation': '', 'beacon': '', 'update': False, 'anomaly': 0, 'density': -1, 'explored': 0,
            'planets': [], 'traders': [], 'ships': []}


class Model:
    def __init__(self, sectors: int = 1000):
        self.n = sectors
        self.db: dict = {}                     # sector -> record (only those written)
        self.header = {'stardock': 0, 'alpha_centauri': 0, 'rylos': 0, 'last_port_cim': False}
        # the header as on disk: Database.pas keeps TDataHeader in memory and writes it (WriteHeader) only from
        # SaveSector, when a sector is first saved as the StarDock (class 9) or a class-0 port named Alpha Centauri or
        # Rylos is saved; SetLastPortCIM and CloseDataBase do not write it. So a port-CIM stamp reaches the file only if
        # such a save follows it (both programs: the same code)
        self.disk_header = dict(self.header)
        self.events: dict = {}                 # sector -> [observation strings] (what the server text said about it)
        self.cur_line = ''
        self.in_ansi = False
        self.display = 'none'
        self.sector_saved = False
        self.cur_index = 0
        self.port_index = 0
        self.cur = null_sector()
        self.ships, self.traders, self.planets = [], [], []
        self.cur_trader = {'name': '', 'figs': 0}
        self.cur_ship = {'name': '', 'owner': '', 'figs': 0}
        self.sector_pos = 'normal'
        self.last_warp = 0
        self.message = ''

    # -- database ----------------------------------------------------------------------------------------------
    def load(self, i):
        return copy.deepcopy(self.db.get(i) or null_sector())

    def observe(self, i, what):
        self.events.setdefault(i, []).append(what)

    def save(self, s, i, ships=None, traders=None, planets=None):
        if i < 1 or i > self.n or any(w > self.n for w in s['warp']):
            return
        s = copy.deepcopy(s)
        old = self.load(i)
        if s['warp'][0] == 0 and old['warp'][0] != 0:
            s['warp'] = list(old['warp'])
        if s['density'] == -1:
            s['density'], s['anomaly'] = old['density'], old['anomaly']
        if not s['port']['update']:
            s['port']['update'] = old['port']['update']
            s['port']['product_amount'] = list(old['port']['product_amount'])
            s['port']['product_percent'] = list(old['port']['product_percent'])
        if s['port']['class_index'] == 9 and old['port']['class_index'] != 9:
            self.header['stardock'] = i
            self.disk_header = dict(self.header)
        if s['port']['class_index'] == 0:
            if s['port']['name'] == 'Alpha Centauri':
                self.header['alpha_centauri'] = i
                self.disk_header = dict(self.header)
            elif s['port']['name'] == 'Rylos':
                self.header['rylos'] = i
                self.disk_header = dict(self.header)
        s['warps'] = 6
        for k in range(6):
            if s['warp'][k] == 0:
                s['warps'] = k
                break
        s['ships'] = copy.deepcopy(ships) if ships is not None else old['ships']
        s['traders'] = copy.deepcopy(traders) if traders is not None else old['traders']
        s['planets'] = copy.deepcopy(planets) if planets is not None else old['planets']
        self.db[i] = s

    def reset_lists(self):
        self.ships, self.traders, self.planets = [], [], []

    def sector_completed(self):
        if self.cur_index == 0:
            return
        self.cur['update'] = True
        self.cur['explored'] = ET_HOLO
        self.sector_saved = True
        self.save(self.cur, self.cur_index, self.ships, self.traders, self.planets)
        self.reset_lists()

    # -- input -------------------------------------------------------------------------------------------------
    def reset(self):
        self.cur_line = ''
        self.in_ansi = False
        self.reset_lists()

    def strip_ansi(self, s: str) -> str:
        s = s.replace('\x07', '')
        out = []
        for ch in s:
            if ch == '\x1b':
                self.in_ansi = True
            if not self.in_ansi:
                out.append(ch)
            if ('A' <= ch <= 'Z') or ('a' <= ch <= 'z'):
                self.in_ansi = False
        return ''.join(out)

    def inbound(self, data: bytes):
        s = data.replace(b'\x00', b'').decode('latin-1')
        s = self.strip_ansi(s).replace('\n', '')
        line = self.cur_line + s
        while '\r' in line:
            k = line.index('\r')
            self.cur_line = line[:k]
            self.process_line(self.cur_line)
            line = line[k + 1:]
        self.cur_line = line
        self.process_prompt(self.cur_line)

    # -- ProcessPrompt -------------------------------------------------------------------------------------------
    def process_prompt(self, line: str):
        if copy_(line, 1, 12) == 'Command [TL=':
            if not self.sector_saved:
                self.sector_completed()
            self.cur_index = str_to_int_safe(copy_(line, 24, pos('(', line) - 26))
            self.display = 'none'
            self.last_warp = 0
        elif copy_(line, 1, 23) == 'Probe entering sector :' or copy_(line, 1, 20) == 'Probe Self Destructs':
            if not self.sector_saved:
                self.sector_completed()
            self.display = 'none'
        elif copy_(line, 1, 21) == 'Computer command [TL=':
            self.display = 'none'
            self.last_warp = 0
            self.cur_index = str_to_int_safe(copy_(line, 33, pos('(', line) - 35))
        elif copy_(line, 1, 25) == 'Citadel treasury contains':
            if not self.sector_saved:
                self.sector_completed()
            self.display = 'none'
        elif copy_(line, 1, 19) == 'Stop in this sector' or copy_(line, 1, 21) == 'Engage the Autopilot?':
            if not self.sector_saved:
                self.sector_completed()
            self.display = 'none'
        elif copy_(line, 1, 2) == ': ':
            if self.display != 'cim':
                self.display = 'none'
            self.last_warp = 0

    # -- ProcessLine -----------------------------------------------------------------------------------------------
    def process_line(self, line: str):
        if self.message != '':
            if line != '':
                self.message = ''
        elif copy_(line, 1, 2) in ('R ', 'F ', 'P '):
            pass
        elif copy_(line, 1, 26) == 'Incoming transmission from' or copy_(line, 1, 28) == 'Continuing transmission from':
            self.message = 'x'
        elif copy_(line, 1, 31) == 'Deployed Fighters Report Sector' or copy_(line, 1, 20) == 'Shipboard Computers ':
            pass
        elif copy_(line, 14, 8) == 'StarDock' and copy_(line, 37, 6) == 'sector':
            i = str_to_int_safe(copy_(line, 44, pos('.', line) - 44))
            if 0 < i <= self.n and self.header['stardock'] in (0, 65535):
                s = self.load(i)
                s['port'].update(dead=0, build_time=0, name='Stargate Alpha I', class_index=9)
                s['explored'] = ET_CALC
                s['update'] = True
                self.observe(i, 'V:' + line)
                self.save(s, i)
        elif copy_(line, 1, 19) == 'The shortest path (' or copy_(line, 1, 7) == '  TO > ':
            self.display = 'lane'
            self.last_warp = 0
        elif self.display == 'lane':
            self.warp_line(line)
        elif self.display in ('warpcim', 'portcim'):
            self.cim_line(line)
        elif self.display == 'cim':
            if len(line) > 2:
                if line[-2] == '%':
                    self.header['last_port_cim'] = True
                    self.display = 'portcim'
                else:
                    self.display = 'warpcim'
                self.cim_line(line)
        elif '\xb3' in line or copy_(line, 1, 5) == ' Ship':
            self.quick_stats(line)
        elif copy_(line, 1, 10) == 'Sector  : ':
            if not self.sector_saved:
                self.sector_completed()
            self.display = 'sector'
            self.sector_saved = False
            self.cur = null_sector()
            self.cur_index = str_to_int_safe(get_parameter(line, 3))
            i = get_parameter_pos(line, 5)
            self.cur['constellation'] = sstr(copy_(line, i, len(line) - i + 1))
            self.observe(self.cur_index, 'D:' + line)
        elif self.display == 'sector':
            self.observe(self.cur_index, 'D:' + line)
            self.sector_line(line)
        elif self.display == 'port':
            self.observe(self.port_index, 'P:' + line)
            self.port_line(line)
        elif copy_(line, 1, 10) == 'Docking...':
            if not self.sector_saved:
                self.sector_completed()
            self.display = 'port'
            self.port_index = self.cur_index
            self.cur = self.load(self.port_index)
            self.sector_saved = False
            self.observe(self.port_index, 'P:' + line)
        elif self.display == 'portcr':
            self.observe(self.port_index, 'P:' + line)
            self.port_line(line)
        elif copy_(line, 1, 28) == 'What sector is the port in? ':
            self.display = 'portcr'
            i = pos(']', line)
            self.port_index = str_to_int_safe(copy_(line, i + 1, len(line) - i)) if len(line) != i + 1 else self.cur_index
            if 1 <= self.port_index <= self.n:
                self.cur = self.load(self.port_index)
            self.observe(self.port_index, 'P:' + line)
        elif copy_(line, 27, 16) == 'Relative Density':
            self.display = 'density'
        elif self.display == 'density' and copy_(line, 1, 6) == 'Sector':
            x = strip_char(strip_char(line, '('), ')')
            i = str_to_int_safe(get_parameter(x, 2))
            if 1 <= i <= self.n:
                self.observe(i, 'S:' + line)
                s = self.load(i)
                s['density'] = str_to_int_safe(strip_char(get_parameter(x, 4), ','))
                s['anomaly'] = 1 if get_parameter(x, 13) == 'Yes' else 0
                p = get_parameter(x, 10)
                s['navhaz'] = byte(str_to_int_safe(copy_(p, 1, len(p) - 1)))
                if s['explored'] in (ET_NO, ET_CALC):
                    s['constellation'] = sstr('???' + ANSI_9 + ' (Density only)')
                    s['explored'] = ET_DENSITY
                    s['update'] = True
                self.save(s, i)
        elif copy_(line, 1, 2) == ': ':
            self.display = 'cim'
        elif copy_(line, 18, 23) == 'Deployed  Fighter  Scan':
            self.display = 'figscan'
        elif self.display == 'figscan':
            self.fig_scan_line(line)
        self.process_prompt(line)

    def quick_stats(self, line):
        if copy_(line, 1, 1) != ' ':
            return
        for v in extract_strings(copy_(line, 2, len(line) - 1), '\xb3'):
            parts = extract_strings(v, ' ')
            if len(parts) == 2 and parts[0] == 'Sect':
                if not self.sector_saved:
                    self.sector_completed()
                self.cur_index = str_to_int_safe(parts[1].replace(',', ''))
                self.port_index = self.cur_index
                if 1 <= self.cur_index <= self.n:
                    self.cur = self.load(self.port_index)

    def add_warp(self, sect, warp):
        s = self.load(sect)
        if warp in s['warp']:
            return
        p = 7
        for i in range(1, 7):
            if s['warp'][i - 1] > warp or s['warp'][i - 1] == 0:
                p = i
                break
        x = 2 if p == 1 else p
        if p < 6:
            for i in range(6, x - 1, -1):
                s['warp'][i - 1] = s['warp'][i - 2]
        if p < 7:
            s['warp'][p - 1] = warp
        if s['explored'] == ET_NO:
            s['constellation'] = sstr('???' + ANSI_9 + ' (warp calc only)')
            s['explored'] = ET_CALC
            s['update'] = True
        self.save(s, sect)

    def warp_line(self, line):
        last = self.last_warp
        line = strip_char(strip_char(line, ')'), '(')
        for tok in extract_strings(line, ' >'):
            cur = str_to_int_safe(tok)
            if cur < 1 or cur > self.n:
                return
            if last > 0:
                self.observe(last, 'L:%d>%d' % (last, cur))
                self.add_warp(last, cur)
            last = cur
            self.last_warp = cur

    def cim_line(self, line):
        def val(m, k):
            s = get_parameter(m, k)
            if s == '':
                return 0
            return int(s) if re.fullmatch(r'[+-]?\d+', s) else -1
        if self.display == 'warpcim':
            sect = val(line, 1)
            if sect <= 0 or sect > self.n:
                self.display = 'none'
                return
            s = self.load(sect)
            for i in range(6):
                x = val(line, i + 2)
                if x < 0 or x > self.n:
                    self.display = 'none'
                    return
                s['warp'][i] = x
            if s['explored'] == ET_NO:
                s['constellation'] = sstr('???' + ANSI_9 + ' (warp calc only)')
                s['explored'] = ET_CALC
                s['update'] = True
            self.observe(sect, 'W:' + line)
            self.save(s, sect)
        else:
            sect = val(line, 1)
            ln = len(str(self.n))
            if sect <= 0 or sect > self.n or len(line) < ln + 36:
                self.display = 'none'
                return
            m = line.replace('-', '').replace('%', '')
            s = self.load(sect)
            ore, org, equ, pore, porg, pequ = (val(m, k) for k in (2, 4, 6, 3, 5, 7))
            if ore < 0 or org < 0 or equ < 0 or not (0 <= pore <= 100) or not (0 <= porg <= 100) or not (0 <= pequ <= 100):
                self.display = 'none'
                return
            self.observe(sect, 'C:' + line)
            pp = s['port']
            pp['product_amount'] = [word(ore), word(org), word(equ)]
            pp['product_percent'] = [pore, porg, pequ]
            pp['update'] = True
            if pp['name'] == '':
                b = [1 if line[ln + k - 1] == '-' else 0 for k in (2, 14, 26)]
                pp['buy_product'] = b
                pp['class_index'] = {(1, 1, 1): 8, (1, 1, 0): 1, (1, 0, 1): 2, (0, 1, 1): 3, (0, 0, 1): 4, (0, 1, 0): 5,
                                     (1, 0, 0): 6, (0, 0, 0): 7}[tuple(b)]
                pp['name'] = '???'
            if s['explored'] == ET_NO:
                s['constellation'] = sstr('???' + ANSI_9 + ' (port data/calc only)')
                s['explored'] = ET_CALC
                s['update'] = True
            self.save(s, sect)

    def sector_line(self, line):
        c = self.cur
        if copy_(line, 1, 10) == 'Beacon  : ':
            c['beacon'] = sstr(copy_(line, 11, len(line) - 10))
        elif copy_(line, 1, 10) == 'Ports   : ':
            pp = c['port']
            if pos('<=-DANGER-=>', line) > 0:
                pp['dead'] = 1
            else:
                pp['dead'] = 0
                pp['build_time'] = 0
                pp['name'] = sstr(copy_(line, 11, pos(', Class', line) - 11))
                pp['class_index'] = byte(str_to_int_safe(copy_(line, pos(', Class', line) + 8, 1)))
                pp['buy_product'] = [1 if len(line) >= k and line[len(line) - k] == 'B' else 0 for k in (4, 3, 2)]
            self.sector_pos = 'ports'
        elif copy_(line, 1, 10) == 'Planets : ':
            self.planets.append({'name': sstr(copy_(line, 11, len(line) - 10))})
            self.sector_pos = 'planets'
        elif copy_(line, 1, 10) == 'Traders : ':
            i = pos(', w/', line)
            self.cur_trader = {'name': sstr(copy_(line, 11, i - 11)),
                               'figs': str_to_int_safe(strip_char(copy_(line, i + 5, pos(' ftrs', line) - i - 5), ','))}
            self.sector_pos = 'traders'
        elif copy_(line, 1, 10) == 'Ships   : ':
            self.new_ship(line)
            self.sector_pos = 'ships'
        elif copy_(line, 1, 10) == 'Fighters: ':
            f = c['figs']
            f['quantity'] = str_to_int_safe(strip_char(get_parameter(line, 2), ','))
            i = get_parameter_pos(line, 3) + 1
            f['owner'] = sstr(copy_(line, i, pos(')', line) - i))
            if copy_(line, len(line) - 5, 6) == '[Toll]':
                f['type'] = FT_TOLL
            elif copy_(line, len(line) - 10, 11) == '[Defensive]':
                f['type'] = FT_DEFENSIVE
            else:
                f['type'] = FT_OFFENSIVE
        elif copy_(line, 1, 10) == 'NavHaz  : ':
            s = get_parameter(line, 3)
            c['navhaz'] = byte(str_to_int_safe(copy_(s, 1, len(s) - 1)))
        elif copy_(line, 1, 10) == 'Mines   : ':
            self.sector_pos = 'mines'
            i = get_parameter_pos(line, 7) + 1
            s = copy_(line, i, len(line) - i)
            if get_parameter(line, 6) == 'Armid)':
                c['mines_armid']['quantity'] = str_to_int_safe(get_parameter(line, 3))
                c['mines_armid']['owner'] = sstr(s)
            else:
                c['mines_limpet']['quantity'] = str_to_int_safe(get_parameter(line, 3))
                c['mines_limpet']['owner'] = sstr(s)
        elif copy_(line, 1, 8) == '        ':
            sp = self.sector_pos
            if sp == 'mines':
                i = get_parameter_pos(line, 6) + 1
                c['mines_limpet']['quantity'] = str_to_int_safe(get_parameter(line, 2))
                c['mines_limpet']['owner'] = sstr(copy_(line, i, len(line) - i))
            elif sp == 'ports':
                c['port']['build_time'] = byte(str_to_int_safe(get_parameter(line, 4)))
            elif sp == 'planets':
                self.planets.append({'name': sstr(copy_(line, 11, len(line) - 10))})
            elif sp == 'traders':
                if get_parameter(line, 1) == 'in':
                    i = get_parameter_pos(line, 2)
                    ship_name = sstr(copy_(line, i, pos('(', line) - i - 1))
                    i = pos('(', line)
                    ship_type = sstr(copy_(line, i + 1, pos(')', line) - i - 1))
                    self.traders.append({'name': self.cur_trader['name'], 'ship_type': ship_type, 'ship_name': ship_name,
                                         'figs': self.cur_trader['figs']})
                else:
                    i = pos(', w/', line)
                    self.cur_trader = {'name': sstr(copy_(line, 11, i - 11)),
                                       'figs': str_to_int_safe(strip_char(copy_(line, i + 5, pos(' ftrs', line) - i - 5), ','))}
            elif sp == 'ships':
                if copy_(line, 12, 1) == '(':
                    self.ships.append({'name': self.cur_ship['name'], 'owner': self.cur_ship['owner'],
                                       'ship_type': sstr(copy_(line, 13, pos(')', line) - 13)), 'figs': self.cur_ship['figs']})
                else:
                    self.new_ship(line)
        elif copy_(line, 9, 1) == ':':
            self.sector_pos = 'normal'
        elif copy_(line, 1, 20) == 'Warps to Sector(s) :':
            x = strip_char(strip_char(line, '('), ')')
            c['warp'] = [word(str_to_int_safe(get_parameter(x, k))) for k in (5, 7, 9, 11, 13, 15)]
            if not self.sector_saved:
                self.sector_completed()
            self.display = 'none'
            self.sector_pos = 'normal'

    def new_ship(self, line):
        i = pos('[Owned by]', line)
        name = sstr(copy_(line, 11, i - 12))
        owner = sstr(copy_(line, i + 11, pos(', w/', line) - i - 11))
        i = pos(', w/', line)
        figs = str_to_int_safe(strip_char(copy_(line, i + 5, pos(' ftrs,', line) - i - 5), ','))
        self.cur_ship = {'name': name, 'owner': owner, 'figs': figs}

    def port_line(self, line):
        c = self.cur
        pp = c['port']
        if copy_(line, 1, 20) == 'Commerce report for ':
            pp['name'] = sstr(copy_(line, 21, pos(':', line) - 21))
            return
        for k, (label, n) in enumerate((('Fuel Ore', 8), ('Organics', 8), ('Equipment', 9))):
            if copy_(line, 1, n) == label and copy_(line, 33, 1) == '%':
                x = line.replace('%', '')
                off = 1 if k == 0 else 0
                pp['buy_product'][k] = 1 if get_parameter(x, 2 + off) == 'Buying' else 0
                pp['product_amount'][k] = word(str_to_int_safe(get_parameter(x, 3 + off)))
                pp['product_percent'][k] = byte(str_to_int_safe(get_parameter(x, 4 + off)))
                if k == 2:
                    pp['update'] = True
                    if not pp['class_index'] > 0:
                        cls = ''.join('B' if b else 'S' for b in pp['buy_product'])
                        pp['class_index'] = {'BBS': 1, 'BSB': 2, 'SBB': 3, 'SSB': 4, 'SBS': 5, 'BSS': 6, 'SSS': 7, 'BBB': 8}.get(cls, pp['class_index'])
                    if c['explored'] == ET_NO:
                        c['constellation'] = sstr('???' + ANSI_9 + ' (port data/calc only)')
                        c['explored'] = ET_CALC
                    self.save(c, self.port_index)
                return

    def fig_scan_line(self, line):
        if copy_(line, 1, 20) == 'No fighters deployed':
            for i in range(11, self.n + 1):
                if i != self.header['stardock'] and i in self.db:
                    s = self.load(i)
                    s['figs']['quantity'] = 0
                    if s['figs']['owner'] in ('yours', 'belong to your Corp'):
                        s['figs'] = {'quantity': 0, 'owner': '', 'type': FT_NONE}
                        self.save(s, i)
        p1 = get_parameter(line, 1)
        if not re.fullmatch(r'\s*[+-]?\d+', p1 or 'x'):
            return
        i = int(p1)
        if not 1 <= i <= self.n:
            return
        self.observe(i, 'G:' + line)
        s = self.load(i)
        s['figs']['owner'] = 'yours' if get_parameter(line, 3) == 'Personal' else 'belong to your Corp'
        amt = get_parameter(line, 2)
        m = re.match(r'(\d*)(.?)', amt)
        if m.group(2) == '' and m.group(1):
            s['figs']['quantity'] = int(m.group(1))
        else:
            mult = {'T': 1000, 'M': 1000000, 'B': 1000000000}.get(m.group(2), 0)
            q = int(m.group(1) or 0) * mult
            if s['figs']['quantity'] < q - mult // 2 or s['figs']['quantity'] > q + mult // 2:
                s['figs']['quantity'] = q
        t = get_parameter(line, 4)
        s['figs']['type'] = FT_DEFENSIVE if t == 'Defensive' else FT_TOLL if t == 'Toll' else FT_OFFENSIVE
        self.save(s, i)


def replay(side_dir: Path, sectors: int = 1000) -> Model:
    """Feed one side's server bytes (all tap files, in connection order) through the model."""
    m = Model(sectors)
    for f in sorted(Path(side_dir).glob('upstream-*.srv.jsonl')):
        m.reset()
        with open(f) as fh:
            fh.readline()
            buf = b''
            for ln in fh:
                e = json.loads(ln)
                if e.get('dir') != 's2p' or not e.get('hex'):
                    continue
                b = buf + bytes.fromhex(e['hex'])
                buf = b''
                # a telnet command split over two tap events is completed with the next one
                k = b.rfind(b'\xff')
                if k >= 0 and len(b) - k < 3 and not (len(b) - k == 2 and b[k + 1] in range(0xf0, 0xfb)):
                    b, buf = b[:k], b[k:]
                b = _IAC.sub(b'', b).replace(b'\xff\xff', b'\xff')
                if b:
                    m.inbound(b)
    return m


# ---- comparison -----------------------------------------------------------------------------------------------
_OBS_CLOCK = re.compile(r'\b\d{1,2}:\d{2}:\d{2} ?[AP]M\b|\b(Mon|Tue|Wed|Thu|Fri|Sat|Sun) (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{1,2}, \d{4}\b')


def observations(m: Model, i: int) -> list:
    """What the side's own server showed about sector i (sector display lines, density rows, port report lines, CIM
    rows, plotted warps, fighter scan rows, the V screen's StarDock line), in order; the wall clock and date of a
    commerce report are replaced (they differ between any two runs and are not stored)."""
    return [_OBS_CLOCK.sub('<CLOCK>', e) for e in m.events.get(i, [])]


def canon_db(s: dict) -> dict:
    """An xdbdump sector in the model's form (stamps as set / not set, offsets and the warp-in cache dropped)."""
    return {'warp': list(s['warp']), 'warps': s['warps'],
            'port': {'name': s['port']['name'], 'dead': s['port']['dead'], 'build_time': s['port']['build_time'],
                     'class_index': s['port']['class_index'], 'buy_product': list(s['port']['buy_product']),
                     'product_percent': list(s['port']['product_percent']),
                     'product_amount': list(s['port']['product_amount']), 'update': s['port']['update'] != '0' * 16},
            'navhaz': s['navhaz'], 'figs': dict(s['figs']), 'mines_armid': dict(s['mines_armid']),
            'mines_limpet': dict(s['mines_limpet']), 'constellation': s['constellation'], 'beacon': s['beacon'],
            'update': s['update'] != '0' * 16, 'anomaly': s['anomaly'], 'density': s['density'], 'explored': s['explored'],
            'planets': [{'name': p['name']} for p in s['planets']],
            'traders': [{k: t[k] for k in ('name', 'ship_type', 'ship_name', 'figs')} for t in s['traders']],
            'ships': [{k: t[k] for k in ('name', 'owner', 'ship_type', 'figs')} for t in s['ships']]}


def flat(d, pre=''):
    out = {}
    for k, v in d.items():
        if isinstance(v, dict):
            out.update(flat(v, pre + k + '.'))
        else:
            out[pre + k] = v
    return out


def compare(model: Model, dump: dict) -> list:
    """[(sector, field, model value, database value)] for every sector of the database (a sector the model never
    wrote must be blank)."""
    out = []
    for s in dump['sectors']:
        i = s['index']
        want = flat(model.db.get(i) or null_sector())
        have = flat(canon_db(s))
        for k in want:
            if want[k] != have[k]:
                out.append((i, k, want[k], have[k]))
    h = model.disk_header          # the file holds the header as last written (see Model.__init__)
    for k in ('stardock', 'alpha_centauri', 'rylos'):
        if h[k] != dump['header'][k] and not (h[k] == 0 and dump['header'][k] in (0, 65535)):
            out.append((0, 'header.' + k, h[k], dump['header'][k]))
    if h['last_port_cim'] != (dump['header']['last_port_cim'] != '0' * 16):
        out.append((0, 'header.last_port_cim', h['last_port_cim'], dump['header']['last_port_cim'] != '0' * 16))
    return out
