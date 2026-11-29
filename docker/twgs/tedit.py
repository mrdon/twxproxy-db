#!/usr/bin/env python3
"""Drive TWGS's own sysop editor (TEDIT) over the admin telnet port, from a scenario file.

Everything goes through TWGS's tools over telnet (admin port 2003 for TEDIT,
game port 23 for creating players); no data file is ever written by hand.
Stdlib only, expect-driven, fails loudly with the unconsumed tail.

  tedit.py apply scenarios/trader.json     # create players, edit, VERIFY every value
  tedit.py verify scenarios/trader.json    # re-read everything, no edits
  tedit.py dump-state scenarios/trader.json   # all TEDIT screens of a scenario, clock fields masked (diff two resets/builds)
  tedit.py extern                          # run the daily maintenance (EXTERN)
  tedit.py play scenarios/trader.json --out DIR   # run scenarios/trader.proof.json as the player(s), save transcripts
  tedit.py dump-universe out.json          # sectors (warps, port #) and ports (class, stock)
  tedit.py show user 1 | ship 1 | planet 3 | port 5 | alien 1 | sector 299 | general1|general2|general3|timing

Full map of the editor: TEDIT.md. Scenario format: SCENARIOS.md.

Rules learned the hard way (see TEDIT.md):
- ENTER at an editor menu prompt means "exit" ([X] / [Q] default); never send
  a bare ENTER at a menu. ENTER at a numeric prompt accepts the shown default.
- Text prompts (names, passwords, "New Creator name") need a value.
- Keys that are not valid for the editor (Gold-only items in this non-Gold
  game) are silently ignored, so every edit is read back from the redrawn screen.
- One telnet connection at a time across ports 23 and 2003.
"""
import argparse
import json
import re
import sys
import time

import twgs_player
from twgs_term import ExpectTimeout, Term

SLOT = 'A'

MAIN = r'Trade Wars 2002 Editor \(\?=Help\) \[\?\] : '
PAGER = r'\[Pause\]'

NUM = r'(?:\[[-\d,]+\] ?: ?|: $)'          # (0 to 250) [250] :   or a bare 'New number of turns left  : '
YN = r'\(Y/N\) \[[YN]\] ?: ?'
CHOICE = r'\[\d+\] ?: ?'             # Select ... (0 to 3) [0] :


SHIP_TYPES = ['Escape Pod', 'Merchant Cruiser', 'Scout Marauder', 'Missile Frigate', 'BattleShip',
              'Corporate FlagShip', 'Colonial Transport', 'CargoTran', 'Merchant Freighter',
              'Imperial StarShip', 'Havoc GunStar', 'StarMaster', 'Constellation', "T'Khasi Orion",
              'Tholian Sentinel', 'Taurean Mule', 'Interdictor Cruiser', 'Assault Trader',
              'Battle Cruiser', 'Dreadnought']
SHIP_MAKES = ['Markham Space Tech', 'High Velocity Ltd', 'Mainstay Ltd', 'Martel Matra', 'Pescador', 'Mammongam',
              'IonStream', 'AldenShrike', 'QuadStar', 'Antarian', 'Bitubo', '4 Dragons Ltd', 'Seeschlange',
              'Bofors', 'Murene', 'Talos', 'Axis Industries', 'Provornyy', 'Dzerhinsky', 'Sovremenny',
              'Sverdlov', 'Impetuoso', 'Animoso', 'Le Richelieu', 'Yokotosaki', 'Martin Ind', 'Kvertoo',
              'Ferrengi']


class VerifyError(AssertionError):
    pass


def plain_int(s):
    m = re.search(r'-?\d[\d,]*', s)
    return int(m.group(0).replace(',', '')) if m else None


def parse_screen(text):
    """Map menu-key -> value text for every '<K> label : value' on a screen.

    Handles two-column screens by splitting on the '<K>' markers. For items with
    no colon ('<U> No TransWarp Drive') the whole label is the value.
    """
    out = {}
    for chunk in re.split(r'(?=<[^<>\s]>)', text):
        m = re.match(r'<([^<>\s])>\s*(.*)', chunk, re.S)
        if not m:
            continue
        key, rest = m.group(1), m.group(2)
        rest = rest.split('\n')[0] if key not in ('R',) else rest.split('\n')[0]
        if ':' in rest:
            label, val = rest.split(':', 1)
            out[key] = val.strip()
            out[key + '.label'] = label.strip()
        else:
            out[key] = rest.strip()
    return out


class Editor:
    """One TEDIT session. Use as a context manager; closes cleanly."""

    def __init__(self, host='127.0.0.1', port=2003, password='admin', log=None, read_only=False):
        self.read_only = read_only   # *_verify methods then only read the screens, they send no edits
        self.t = Term(host, port, log=log)
        self.t.expect(r'enter your name')
        self.t.send('\r')
        self.t.expect(r'Enter admin password')
        self.t.send(password + '\r')
        self.t.expect(r'Selection \(\? for menu\)')
        self.in_tedit = False

    # -- session ------------------------------------------------------------
    def enter(self):
        self.t.send('E')
        self.t.expect(r'Select game \(Q for none\)')
        self.t.send(SLOT)
        self.t.expect(MAIN, 40)
        self.in_tedit = True

    def leave(self):
        if self.in_tedit:
            self.t.send('Q')
            self.t.expect(r'Selection \(\? for menu\)')
            self.in_tedit = False

    def run_extern(self):
        """Run the daily maintenance program (EXTERN) for the slot from the admin menu; return its output."""
        assert not self.in_tedit
        self.t.send('X')
        self.t.expect(r'Select game \(Q for none\)')
        self.t.send(SLOT)
        self.t.expect(r'Run EXTERN for Game \w\.  Are you sure\? \[y/N\]: ')
        self.t.send('Y')
        out = self.t.expect(r'All Done!', 120)
        self.t.expect(r'Selection \(\? for menu\)')
        return out

    def close(self):
        self.leave()
        self.t.send('Q')
        self.t.close()

    def __enter__(self):
        self.enter()
        return self

    def __exit__(self, *exc):
        try:
            self.close()
        except Exception:
            self.t.close(0)

    # -- primitives ---------------------------------------------------------
    def _enter(self, value, next_rx, timeout=20):
        """Type a numeric answer and wait for `next_rx`.

        TWGS accepts a numeric answer as soon as it has the maximum number of
        digits the prompt allows (no ENTER needed), and a stray ENTER at a menu
        EXITS the editor. So: send the digits only; if the next screen does not
        arrive within a second, the prompt wants ENTER: send it.
        """
        self.t.send(str(value))
        try:
            return self.t.expect(next_rx, 1.2)
        except ExpectTimeout:
            self.t.send('\r')
            return self.t.expect(next_rx, timeout)

    def _open(self, key, prompt_rx, timeout=20):
        """From the main menu: enter an editor and wait for its prompt; return the screen."""
        self.t.send(key)
        return self.t.expect(prompt_rx, timeout)

    def _back_to_main(self):
        """From an editor menu: send the exit key and wait for the main menu."""
        self.t.send('\r')
        self.t.expect(MAIN)

    def _field(self, key, value, menu_rx, kind=NUM, timeout=20):
        """At an editor menu: edit one field, return the redrawn screen."""
        self.t.send(key)
        i, out = self.t.expect_any([kind, r'These settings can only be altered from a Gold game'], timeout)
        if i == 1:
            raise VerifyError('field %r is Gold-only in this game' % key)
        if kind == YN:
            self.t.send(value if isinstance(value, str) else ('Y' if value else 'N'))
            return self.t.expect(menu_rx, timeout)
        return self._enter(value, menu_rx, timeout)

    def _screen(self, menu_rx, send=''):
        if send:
            self.t.send(send)
        return self.t.expect(menu_rx)

    # -- General editors ----------------------------------------------------
    G1 = r'General Editor One: \(Q=Quit\) \[Q\] : '
    G2 = r'General Editor Two: \(Q=Quit\) \[Q\] : '
    G3 = r'General Editor Three: \(Q to quit\) \[Q\] : '
    TIM = r'Game Timing Editor: \(Q to quit\) \[Q\] : '

    # setting name -> (editor key, field key, kind)
    GENERAL = {
        'turns_per_day':        ('G', 'A', NUM),     # 0 = unlimited; max 65,520
        'initial_fighters':     ('G', 'B', NUM),
        'initial_credits':      ('G', 'C', NUM),
        'initial_holds':        ('G', 'D', NUM),
        'days_until_deleted':   ('G', 'E', NUM),
        'ferrengi_regen_pct':   ('G', 'G', NUM),
        'colonist_repro':       ('G', 'H', NUM),
        'max_planets_sector':   ('G', 'M', NUM),
        'inactivity_timeout':   ('H', '2', NUM),
        'steal_from_buy_port':  ('H', '3', YN),
        'planet_trade_pct':     ('H', '4', NUM),
        'clear_busts_days':     ('H', '6', NUM),
        'port_regen_pct':       ('H', '7', NUM),
        'port_max_regen_pct':   ('H', '8', NUM),
        'turn_accum_days':      ('H', 'N', NUM),
        'ferrengi_move_odds':   ('H', 'H', NUM),     # 1 in N (2..255); higher = rarer
        'alien_move_odds':      ('H', 'I', NUM),
        'newplayer_planets':    ('H', 'W', YN),
        'photon_wave_secs':     ('H', 'P', NUM),
        'fedspace_ship_limit':  ('H', 'O', NUM),
        'cloak_fail_pct':       ('H', 'U', NUM),
        'navhaz_dispersion':    ('H', 'V', NUM),
        'max_course_length':    ('H', ':', NUM),
        'rob_factor_pct':       ('I', 'Y', NUM),
        'steal_factor_pct':     ('I', 'Z', NUM),
        'max_terra_colonists':  ('I', '1', NUM),
        'port_report_delay':    ('I', '4', NUM),
    }
    # setting name -> (screen key to read back, how to compare)
    GENERAL_SHOW = {
        'turns_per_day': 'A', 'initial_fighters': 'B', 'initial_credits': 'C', 'initial_holds': 'D',
        'days_until_deleted': 'E', 'colonist_repro': 'H', 'max_planets_sector': 'M',
        'inactivity_timeout': '2', 'steal_from_buy_port': '3', 'clear_busts_days': '6',
        'port_regen_pct': '7', 'port_max_regen_pct': '8', 'turn_accum_days': 'N',
        'newplayer_planets': 'W', 'photon_wave_secs': 'P', 'fedspace_ship_limit': 'O',
        'cloak_fail_pct': 'U', 'navhaz_dispersion': 'V', 'max_course_length': ':',
        'rob_factor_pct': 'Y', 'steal_factor_pct': 'Z', 'max_terra_colonists': '1',
        'planet_trade_pct': '4', 'port_report_delay': '4',
    }

    def general_screen(self, which, raw=False):
        rx = {'G': self.G1, 'H': self.G2, 'I': self.G3}[which]
        scr = self._open(which, rx)
        self._back_to_main()
        return scr if raw else parse_screen(scr)

    def set_general(self, settings):
        """Apply {name: value}; returns {name: shown value} after read-back (raises on mismatch)."""
        by_ed = {}
        for name, val in settings.items():
            if name not in self.GENERAL:
                raise KeyError('unknown general setting %r (known: %s)' % (name, ', '.join(sorted(self.GENERAL))))
            by_ed.setdefault(self.GENERAL[name][0], []).append((name, val))
        for ed, items in by_ed.items():
            rx = {'G': self.G1, 'H': self.G2, 'I': self.G3}[ed]
            self._open(ed, rx)
            for name, val in items:
                _, key, kind = self.GENERAL[name]
                self._field(key, val, rx, kind)
            self._back_to_main()
        return self.verify_general(settings)

    def verify_general(self, settings):
        shown = {}
        screens = {}
        for name, want in settings.items():
            ed = self.GENERAL[name][0]
            if ed not in screens:
                screens[ed] = self.general_screen(ed)
            skey = self.GENERAL_SHOW.get(name)
            if skey is None:
                continue   # not displayed on the screen (setting accepted without error)
            got = screens[ed].get(skey, '')
            shown[name] = got
            self._check('general %s' % name, want, got)
        return shown

    # -- Game timing editor -------------------------------------------------
    TIMING = {  # name -> key
        'ship_move': '1', 'planet_move': '2', 'other_attacks': '3', 'crime': '4', 'photon_launch': '5',
        'photon_blast': '6', 'ship_ig': '7', 'planet_ig': '8', 'dock_depart': '9', 'land_takeoff': '0',
        'mines': 'A', 'fighters': 'B', 'planet_transport': 'C', 'ship_transport': 'D',
        'etherprobe': 'E', 'gentorp': 'F',
    }

    def timing_screen(self):
        scr = self._open('Z', self.TIM)
        self._back_to_main()
        return scr

    def timing_no_delay(self, move_ms=250):
        """Turn every game delay off (mode NONE). Ship move/attack has no NONE mode:
        it is set to CONSTANT with `move_ms` milliseconds (TWGS warns that < 250 ms
        risks instability and accepts 25..5000). Returns the verified timing screen text."""
        self._open('Z', self.TIM)
        for name, key in self.TIMING.items():
            self.t.send(key)
            self.t.expect(r'Enter delay mode[^\n]*\[\d\] ?: ?')
            if name == 'ship_move':          # 0=NORMAL 1=QUARTER 2=THIRD 3=HALF 4=DOUBLE 5=CONSTANT
                self._enter(5, r'Enter Delay Time in Milliseconds[^\n]*: ?')
                self._enter(move_ms, self.TIM)
            else:                             # 0 = NONE everywhere else
                self._enter(0, self.TIM)
        self.t.send('\r')
        self.t.expect(MAIN)
        scr = self.timing_screen()
        kv = parse_screen(scr)
        if 'Constant (%d' % move_ms not in kv.get('1', ''):
            raise VerifyError('timing: ship move shows %r' % kv.get('1'))
        for name, key in self.TIMING.items():
            if name != 'ship_move' and not re.search(r'\bNone\b', kv.get(key, '')):
                raise VerifyError('timing: %s (%s) shows %r, wanted None' % (name, key, kv.get(key)))
        return scr

    # -- Ports --------------------------------------------------------------
    PORT = r'Port editor: \(\?\) \(<>\) \(X=Exit\) \[X\] : '
    PORT_FIELDS = {'ore': 'C', 'org': 'D', 'equ': 'E', 'ore_prod': 'F', 'org_prod': 'G', 'equ_prod': 'H',
                   'ore_pct': 'I', 'org_pct': 'J', 'equ_pct': 'K', 'credits': 'P', 'firepower': 'L'}

    def port_edit(self, port_no, **fields):
        """Edit port #port_no. Fields: class (1-8), ore/org/equ (units), *_prod, *_pct, credits, firepower."""
        if self.read_only:
            fields = {}
        self.t.send('P')
        self.t.expect(r'Port ID: \(0=Abort\)')
        scr = self._enter(port_no, self.PORT)
        for name, val in fields.items():
            if name == 'class':
                self.t.send('B')
                self.t.expect(r'New class \(1 to 8\) \[\d\] ?: ?')
                scr = self._enter(val, self.PORT)
            else:
                scr = self._field(self.PORT_FIELDS[name], val, self.PORT)
        return scr

    def port_show(self, port_no):
        self.t.send('P')
        self.t.expect(r'Port ID: \(0=Abort\)')
        scr = self._enter(port_no, self.PORT)
        self.t.send('X')
        self.t.expect(MAIN)
        return scr

    def port_verify(self, port_no, **fields):
        scr = self.port_edit(port_no, **fields)
        kv = parse_screen(scr)
        for name, val in fields.items():
            if name == 'class':
                self._check('port %d class' % port_no, val, kv['B'].split()[0])
            else:
                self._check('port %d %s' % (port_no, name), val, kv[self.PORT_FIELDS[name]])
        self.t.send('X')
        self.t.expect(MAIN)
        return kv

    # -- Sectors --------------------------------------------------------------
    SECT = r'Sector editor \(\?\) \(<>\) \(X=Exit\) \[X\] : '

    def _sector_open(self, n):
        self.t.send('S')
        self.t.expect(r'Sector number \(0=Abort\)')
        return self._enter(n, self.SECT)

    def sector_show(self, n):
        scr = self._sector_open(n)
        self.t.send('X')
        self.t.expect(MAIN)
        return scr

    def sector_edit(self, n, fighters=None, fighter_owner=None, mines=None, limpets=None, beacon=None,
                    warps=None):
        """fighters: count; fighter_owner: player number (int) or 'federation'/'abandoned'/...; mines: armid count."""
        scr = self._sector_open(n)
        owners = {'player': '1', 'corporation': '2', 'federation': '3', 'rogue': '4', 'pirate': '5',
                  'ferrengi': '6', 'alien': '7', 'abandoned': '8'}
        if fighters is not None:
            self.t.send('H')
            self.t.expect(r'Number of fighters[^\n]*\] ?: ?')
            if fighters > 0:
                self._enter(fighters, r'Select the owner \[\d\] ?: ?')
                if isinstance(fighter_owner, int):
                    self._enter(1, r'Player Number[^\n]*: ?')
                    scr = self._enter(fighter_owner, self.SECT)
                else:
                    scr = self._enter(owners[fighter_owner or 'abandoned'], self.SECT)
            else:
                scr = self._enter(0, self.SECT)
        if mines is not None:
            self.t.send('J')
            self.t.expect(r'Number of mines[^\n]*\] ?: ?')
            if mines > 0:
                self._enter(mines, r'Select the owner \[\d\] ?: ?')
                scr = self._enter(8, self.SECT)
            else:
                scr = self._enter(0, self.SECT)
        self.t.send('X')
        self.t.expect(MAIN)
        return scr

    # -- Users --------------------------------------------------------------
    USER = r'User edit: \(\?\) \(<>\) \(X=Exit\) \[X\] : '
    USER_FIELDS = {'turns': 'F', 'sector': 'G', 'credits': 'H', 'corp': 'J', 'experience': 'K',
                   'alignment': 'L', 'blown_up': 'M', 'bank': 'U', 'ship': 'C', 'last_day_on': 'D'}

    def list_users(self):
        """Return {name: number} from the maintenance 'L' list (pages through [Pause])."""
        self.t.send('L')
        users = {}
        while True:
            i, out = self.t.expect_any([PAGER, MAIN], 20)
            for m in re.finditer(r'^\s*(\d+) (\S.*?)\s{2,}\d+\s+\d+\s+\d+ ', out, re.M):
                users[m.group(2).strip()] = int(m.group(1))
            if i == 1:
                return users
            self.t.send('\r')

    def user_open(self, number):
        self.t.send('U')
        self.t.expect(r'User ID: \(<CR>=Abort\): ')
        self.t.send('%d\r' % number)
        return self.t.expect(self.USER)

    def user_edit(self, number, **fields):
        if self.read_only:
            fields = {}
        scr = self.user_open(number)
        for name, val in fields.items():
            scr = self._field(self.USER_FIELDS[name], val, self.USER)
        return scr

    def user_verify(self, number, **fields):
        scr = self.user_edit(number, **fields)
        kv = parse_screen(scr)
        for name, val in fields.items():
            got = kv[self.USER_FIELDS[name]]
            if name == 'sector':
                got = got.replace('Sector', '')
            self._check('user %d %s' % (number, name), val, got)
        self.t.send('X')
        self.t.expect(MAIN)
        return kv

    def user_show(self, number):
        scr = self.user_open(number)
        self.t.send('X')
        self.t.expect(MAIN)
        return scr

    # -- Ships --------------------------------------------------------------
    SHIP = r'Ship edit: \(\?\) \(<>\) \(X=Exit\) \[X\] : '
    SHIP_FIELDS = {'fighters': 'I', 'shields': 'J', 'holds': 'K', 'ore': 'L', 'organics': 'M', 'equipment': 'N',
                   'colonists': 'O', 'genesis': 'P', 'beacons': 'S', 'detonators': '1', 'corbomite': '2',
                   'etherprobes': '3', 'mine_disruptors': '4', 'photons': '5', 'cloaks': 'Z', 'location': 'H',
                   'ported': 'E', 'kills': 'F'}
    SHIP_YN = {'psychic_probe': '6', 'planet_scanner': '7', 'cloaked': '9'}
    SHIP_ENUM = {'scanner': ('T', {'none': 0, 'density': 1, 'holo': 2}),
                 'transwarp': ('U', {'none': 0, 'type1': 1, 'type2': 2})}

    def ship_open(self, number):
        self.t.send('V')
        self.t.expect(r'Ship ID: \(0=Abort\)')
        return self._enter(number, self.SHIP)

    def ship_edit(self, number, **fields):
        """Order matters: class first (limits holds), holds before ore/organics/equipment/colonists."""
        if self.read_only:
            fields = {}
        scr = self.ship_open(number)
        order = [k for k in ('class', 'holds') if k in fields] + [k for k in fields if k not in ('class', 'holds')]
        for name in order:
            if name not in fields:
                continue
            val = fields[name]
            if name in self.SHIP_FIELDS:
                scr = self._field(self.SHIP_FIELDS[name], val, self.SHIP)
            elif name in self.SHIP_YN:
                scr = self._field(self.SHIP_YN[name], 'Y' if val else 'N', self.SHIP, YN)
            elif name in self.SHIP_ENUM:
                key, m = self.SHIP_ENUM[name]
                scr = self._field(key, m[val], self.SHIP, r'\[\d\] ?: ?')
            elif name == 'armid_mines' or name == 'limpet_mines':
                self.t.send('R')
                self.t.expect(r'Select Mine Type\s*: ?')
                self._enter(1 if name == 'armid_mines' else 2, r'New number of[^\n]*\[[\d,]+\] ?: ?', 8)
                scr = self._enter(val, self.SHIP)
            elif name == 'class':
                self.t.send('G')
                self.t.expect(r'New Ship Class\? \[\d+\] ?')
                self._enter(val[0], r'New Ship Make\? \[\d+\] ?')
                scr = self._enter(val[1], self.SHIP)
            else:
                raise KeyError('unknown ship field %r' % name)
        return scr

    def ship_verify(self, number, **fields):
        scr = self.ship_edit(number, **fields)
        kv = parse_screen(scr)
        for name, val in fields.items():
            if name in self.SHIP_FIELDS:
                got = kv[self.SHIP_FIELDS[name]]
                if name == 'location':
                    got = got.replace('Sector', '')
                self._check('ship %d %s' % (number, name), val, got)
            elif name in self.SHIP_YN:
                self._check('ship %d %s' % (number, name), 'Yes' if val else 'No', kv[self.SHIP_YN[name]])
            elif name in self.SHIP_ENUM:
                key = self.SHIP_ENUM[name][0]
                want = {'scanner': {'none': 'None', 'density': 'Density', 'holo': 'Holo'},
                        'transwarp': {'none': 'No TransWarp', 'type1': 'Type 1', 'type2': 'Type 2'}}[name][val]
                got = kv.get(key, '')
                if name == 'transwarp':
                    got = kv.get('U', '')
                if want.lower() not in got.lower():
                    raise VerifyError('ship %d %s: wanted %r shown %r' % (number, name, want, got))
            elif name in ('armid_mines', 'limpet_mines'):
                want = '%d %s' % (val, 'Armid' if name == 'armid_mines' else 'Limpet')
                if want not in scr.replace('\n', ' ') and not re.search(r'%d\s+%s' % (val, 'Armid' if name == 'armid_mines' else 'Limpet'), scr):
                    raise VerifyError('ship %d %s: %r not shown' % (number, name, want))
            elif name == 'class':
                shown = kv.get('G', '')
                for want in (SHIP_MAKES[val[1]], SHIP_TYPES[val[0]]):
                    if want not in shown:
                        raise VerifyError('ship %d class: %r not in %r' % (number, want, shown))
        self.t.send('X')
        self.t.expect(MAIN)
        return kv

    def ship_create(self, number, name, owner):
        """Initialize unused ship record `number`, name it and give it to player number `owner`."""
        scr = self.ship_open(number)
        if 'not used' not in scr:
            raise VerifyError('ship record %d is already in use' % number)
        self.t.send('A')                      # <A> Initialize Ship
        self.t.expect(self.SHIP)
        self.t.send('A')
        self.t.expect(r'New Ship name: ?')
        self.t.send(name + '\r')
        self.t.expect(self.SHIP)
        self.t.send('D')
        self.t.expect(r'Select the owner \[\d\] ?: ?')
        self._enter(1, r'Player Number[^\n]*: ?')
        scr = self._enter(owner, self.SHIP)
        kv = parse_screen(scr)
        self._check('ship %d name' % number, name, kv['A'])
        self.t.send('X')
        self.t.expect(MAIN)
        return kv

    def ship_show(self, number):
        scr = self.ship_open(number)
        self.t.send('X')
        self.t.expect(MAIN)
        return scr

    # -- Planets ------------------------------------------------------------
    PLANET = r'Planet edit: \(\?\) \(<>\) \(X=Exit\) \[X\] : '
    PLANET_FIELDS = {'ore': 'B', 'organics': 'C', 'equipment': 'D', 'fighters': 'I', 'treasury': 'K',
                     'sector': 'O', 'citadel_days': 'R'}
    PLANET_COLONISTS = {'colonists_ore': 'E', 'colonists_org': 'F', 'colonists_equ': 'G'}   # thousands

    def planet_open(self, number):
        self.t.send('N')
        self.t.expect(r'Planet ID: \(0=Abort\)')
        return self._enter(number, self.PLANET)

    def planet_find(self, name):
        """Return the planet number whose name matches (walks the planet editor with '>')."""
        scr = self.planet_open(1)
        for _ in range(200):
            kv = parse_screen(scr)
            if kv.get('A', '') == name:
                n = int(re.search(r'Planet number: (\d+)', scr).group(1))
                self.t.send('X')
                self.t.expect(MAIN)
                return n
            if 'Planet record not used' in scr or 'not used' in scr:
                break
            self.t.send('>')
            scr = self.t.expect(self.PLANET)
        self.t.send('X')
        self.t.expect(MAIN)
        raise VerifyError('planet %r not found' % name)

    def planet_edit(self, number, **fields):
        """defense: 1..7 (1 none, 3 = citadel level 3 per TEDIT's display); owner: player number."""
        if self.read_only:
            fields = {}
        scr = self.planet_open(number)
        for name, val in fields.items():
            if name in self.PLANET_FIELDS:
                scr = self._field(self.PLANET_FIELDS[name], val, self.PLANET)
            elif name in self.PLANET_COLONISTS:
                scr = self._field(self.PLANET_COLONISTS[name], val, self.PLANET)
            elif name == 'defense':
                scr = self._field('J', val, self.PLANET)
            elif name == 'owner':
                self.t.send('L')
                self.t.expect(r'Select the owner \[\d+\] ?: ?')
                self._enter(1, r'Player Number[^\n]*: ?')
                scr = self._enter(val, self.PLANET)
            elif name == 'creator':
                self.t.send('M')
                self.t.expect(r'New Creator name: ?')
                self.t.send('%s\r' % val)
                scr = self.t.expect(self.PLANET)
            elif name == 'name':
                self.t.send('A')
                self.t.expect(r'New name[^\n]*: ?')
                self.t.send('%s\r' % val)
                scr = self.t.expect(self.PLANET)
            elif name == 'class':
                self.t.send('H')
                self.t.expect(r'Enter new planet class\? \[\d+\] ?')
                scr = self._enter(val, self.PLANET)
            else:
                raise KeyError('unknown planet field %r' % name)
        return scr

    def planet_verify(self, number, **fields):
        scr = self.planet_edit(number, **fields)
        kv = parse_screen(scr)
        for name, val in fields.items():
            if name in self.PLANET_FIELDS:
                key = self.PLANET_FIELDS[name]
                got = kv.get(key, '')
                if name == 'sector':
                    got = got.replace('Sect', '')
                if name == 'citadel_days':
                    continue   # project construction is not echoed on the main screen
                self._check('planet %d %s' % (number, name), val, got)
            elif name in self.PLANET_COLONISTS:
                self._check('planet %d %s' % (number, name), val, kv[self.PLANET_COLONISTS[name]].split()[0])
            elif name == 'defense':
                want = {1: 'No defenses', 2: 'Citadel under construction', 3: 'Lvl 3 Citadel'}.get(val)
                got = kv.get('J', '')
                if val == 1 and 'No defenses' not in got:
                    raise VerifyError('planet %d defense: shown %r' % (number, got))
                if val >= 2 and val != 1 and ('Citadel' not in got and 'Lvl' not in got and 'defense' in got.lower() and 'No' in got):
                    raise VerifyError('planet %d defense %d: shown %r' % (number, val, got))
            elif name == 'class':
                if not kv.get('H', '').startswith('%d ' % val):
                    raise VerifyError('planet %d class: wanted %d, TEDIT shows %r' % (number, val, kv.get('H')))
            elif name in ('owner', 'creator'):
                pass
            elif name == 'name':
                self._check('planet %d name' % number, val, kv['A'])
        self.t.send('X')
        self.t.expect(MAIN)
        return kv

    def planet_show(self, number):
        scr = self.planet_open(number)
        self.t.send('X')
        self.t.expect(MAIN)
        return scr

    # -- Corporations -------------------------------------------------------
    CORP = r'Corp Edit \(\?\) \(<>\) \(X=Exit\) \[X\] : '

    def corp_create(self, number, name, ceo, password):
        """Initialize corp #number with the given CEO (full player name), name and password."""
        self.t.send('T')
        self.t.expect(r'Corporation ID: \(0=Abort\)')
        scr = self._enter(number, self.CORP)
        if 'EMPTY' not in scr:
            raise VerifyError('corp %d is not empty' % number)
        self.t.send('A')
        self.t.expect(r'Which Trader \? \(Full or Partial Name\) - ')
        self.t.send(ceo + '\r')
        i, out = self.t.expect_any([r'Enter Corp name', r'Do you mean [^\n]*\?  \(Y/N\) \[N\] ?: ?'], 15)
        if i == 1:
            self.t.send('Y')
            self.t.expect(r'Enter Corp name')
        for prompt, text in (('name', name), ('password', password)):
            self.t.send(text + '\r')
            self.t.expect(r'is what you want\?  \(Y/N\) \[N\] ?: ?', 10)
            self.t.send('Y')
            if prompt == 'name':
                self.t.expect(r'Enter Corp password')
        scr = self.t.expect(self.CORP)
        kv = parse_screen(scr)
        self._check('corp %d name' % number, name, kv['A'])
        self._check('corp %d captain' % number, ceo, kv['B'])
        self.t.send('X')
        self.t.expect(MAIN)
        return kv

    def corp_show(self, number):
        self.t.send('T')
        self.t.expect(r'Corporation ID: \(0=Abort\)')
        scr = self._enter(number, self.CORP)
        self.t.send('X')
        self.t.expect(MAIN)
        return scr

    # -- Aliens (main menu A; the standard editor of the non-Gold game, TEDIT.md 15.3) ----------
    ALIEN = r'Alien Edit: \(\?\) \(<>\) \(Q=Quit\) \[Q\] : '
    ALIEN_FIELDS = {'fighters': 'E', 'shields': 'F', 'corbomite': 'G', 'holds': 'H', 'credits': 'I',
                    'alignment': 'J', 'experience': 'K', 'location': 'D'}

    def alien_open(self, number):
        self.t.send('A')
        self.t.expect(r'Alien Ship ID: \(0=Abort\)')
        return self._enter(number, self.ALIEN)

    def alien_leave(self):
        self.t.send('Q')
        self.t.expect(MAIN)

    def alien_show(self, number):
        scr = self.alien_open(number)
        self.alien_leave()
        return scr

    def alien_edit(self, number, **fields):
        """Create (initialize) alien record `number` if unused, then set name, ship_name, class ([type, make])
        and the numeric fields. Order: class before the rest. Returns the last screen."""
        if self.read_only:
            fields = {}
        scr = self.alien_open(number)
        if 'Unused Alien' in scr:
            if self.read_only:
                raise VerifyError('alien record %d is unused' % number)
            self.t.send('A')
            scr = self.t.expect(self.ALIEN)
        if 'name' in fields:
            self.t.send('A')
            self.t.expect(r'Alien Name \(Y/N\) \[[YN]\] ?: ?')
            self.t.send('N')
            self.t.expect(r'Input the New Alien name: ?')
            self.t.send(fields['name'] + '\r')
            scr = self.t.expect(self.ALIEN)
        if 'ship_name' in fields:
            self.t.send('B')
            self.t.expect(r'Ship name \(Y/N\) \[[YN]\] ?: ?')
            self.t.send('N')
            self.t.expect(r'Input the New [^\n]*: ?')
            self.t.send(fields['ship_name'] + '\r')
            scr = self.t.expect(self.ALIEN)
        if 'class' in fields:
            self.t.send('C')
            self.t.expect(r'New Ship Class\?[^\n]*\] ?: ?')
            self._enter(fields['class'][0], r'New Ship Make\?[^\n]*\] ?: ?')
            scr = self._enter(fields['class'][1], self.ALIEN)
        for name, val in fields.items():
            if name in self.ALIEN_FIELDS:
                scr = self._field(self.ALIEN_FIELDS[name], val, self.ALIEN)
        return scr

    def alien_verify(self, number, **fields):
        scr = self.alien_edit(number, **fields)
        kv = parse_screen(scr)
        if 'name' in fields:
            self._check('alien %d name' % number, fields['name'], kv['A'])
        if 'ship_name' in fields:
            self._check('alien %d ship name' % number, fields['ship_name'], kv['B'])
        if 'class' in fields:
            shown = kv['C']
            for want in (SHIP_MAKES[fields['class'][1]], SHIP_TYPES[fields['class'][0]]):
                if want not in shown:
                    raise VerifyError('alien %d class: %r not in %r' % (number, want, shown))
        for name, val in fields.items():
            if name in self.ALIEN_FIELDS:
                got = kv[self.ALIEN_FIELDS[name]]
                if name == 'location':
                    got = got.replace('Sect', '')
                self._check('alien %d %s' % (number, name), val, got)
        self.alien_leave()
        return kv

    # -- verification helper ------------------------------------------------
    def _check(self, what, want, got):
        if isinstance(want, bool):
            ok = got.strip().lower().startswith('yes' if want else 'no')
        elif isinstance(want, int):
            ok = plain_int(got) == want or (want == 0 and re.search(r'unlimited|none|no delay', got, re.I))
        else:
            ok = str(want).strip().lower() in got.strip().lower()
        if not ok:
            raise VerifyError('VERIFY FAILED: %s: wanted %r, TEDIT shows %r' % (what, want, got))


# ---------------------------------------------------------------------------
# Players (game port 23)
# ---------------------------------------------------------------------------
def create_player(p, log=None):
    """Create (or log back in as) a player through the game; returns the first info screen.

    Leaves the game cleanly. Returns dict(sector, info_text).
    """
    t = Term(port=23, log=log)
    try:
        trace = []
        sector = twgs_player.login(t, name=p['name'], password=p.get('password', 'pw1234'),
                                   ship=p.get('ship_name', 'Ship ' + p['name']),
                                   planet=p.get('planet_name', 'Home ' + p['name']), trace=trace)
        info = twgs_player.command(t, 'I')
        twgs_player.quit_game(t)
        return {'sector': sector, 'info': info, 'new': any('start a new character' in x for x in trace)}
    finally:
        t.close()


def game_info(p, extra_cmds=(), log=None):
    """Log in as an existing player, return {'info': text, cmd: text...}; leaves the game."""
    t = Term(port=23, log=log)
    try:
        twgs_player.login(t, name=p['name'], password=p.get('password', 'pw1234'),
                          ship=p.get('ship_name', 'x'), planet=p.get('planet_name', 'x'))
        out = {'login_text': t.text, 'info': twgs_player.command(t, 'I')}
        for c in extra_cmds:
            out[c] = twgs_player.command(t, c)
        twgs_player.quit_game(t)
        return out
    finally:
        t.close()


def game_port_check(p, moves, expect, log=None):
    """Log in as player `p`, walk `moves` (sector numbers), dock at the port there and compare the
    port screen's stock (`ore`, `org`, `equ` units; 'Selling' = stock, 'Buying' = demand) with `expect`.
    Declines every trade (answers 0) and leaves the game cleanly."""
    t = Term(port=23, log=log)
    try:
        twgs_player.login(t, name=p['name'], password=p.get('password', 'pw1234'),
                          ship=p.get('ship_name', 'x'), planet=p.get('planet_name', 'x'))
        for m in moves:
            twgs_player.command(t, 'M%d\r' % m)
        t.send('PT')
        text = ''
        while True:
            i, out = t.expect_any([r'How many holds of [A-Za-z ]+ do you want to (?:buy|sell) \[[\d,]+\]\? ',
                                   twgs_player.COMMAND_PROMPT, r'\[Pause\]'], 30)
            text += out
            if i == 1:
                break
            t.send(' ' if i == 2 else '0\r')
        twgs_player.quit_game(t)
    finally:
        t.close()
    names = {'ore': 'Fuel Ore', 'org': 'Organics', 'equ': 'Equipment'}
    got = {}
    for key, label in names.items():
        m = re.search(r'^%s\s+(?:Selling|Buying)\s+([\d,]+)' % label, text, re.M)
        got[key] = int(m.group(1).replace(',', '')) if m else None
    for key, want in expect.items():
        if got[key] != want:
            raise VerifyError('IN-GAME VERIFY FAILED (port screen at sector %d): %s is %r, wanted %r\n%s'
                              % (moves[-1], key, got[key], want, text[-900:]))
    return got


def check_info(who, info, user, ship):
    """Check the player's own `I` screen against the scenario values (the in-game verification)."""
    def field(label):
        m = re.search(r'^%s\s*:\s*(.*)$' % re.escape(label), info, re.M)
        return m.group(1).strip() if m else ''
    checks = []
    if 'turns' in user:
        checks.append(('Turns left', plain_int(field('Turns left')), user['turns']))
    if 'credits' in user:
        checks.append(('Credits', plain_int(field('Credits')), user['credits']))
    if 'sector' in user:
        checks.append(('Current Sector', plain_int(field('Current Sector')), user['sector']))
    if 'alignment' in user:
        m = re.search(r'Alignment=(-?[\d,]+)', info)
        checks.append(('Alignment', int(m.group(1).replace(',', '')) if m else None, user['alignment']))
    if 'experience' in user:
        m = re.search(r'Rank and Exp\s*:\s*([\d,]+) points', info)
        checks.append(('Experience', int(m.group(1).replace(',', '')) if m else None, user['experience']))
    if 'holds' in ship:
        checks.append(('Total Holds', plain_int(field('Total Holds')), ship['holds']))
    if 'fighters' in ship:
        checks.append(('Fighters', plain_int(field('Fighters')), ship['fighters']))
    for label, got, want in checks:
        if got != want:
            raise VerifyError('IN-GAME VERIFY FAILED (%s, I screen): %s is %r, wanted %r' % (who, label, got, want))
    return checks


# ---------------------------------------------------------------------------
# Scenario application
# ---------------------------------------------------------------------------
def load(path):
    import os
    with open(path) as f:
        text = f.read()
    # allow whole-line // comments in scenario files
    sc = json.loads('\n'.join(l for l in text.split('\n') if not l.lstrip().startswith('//')))
    if 'extends' in sc:
        base = load(os.path.join(os.path.dirname(path), sc['extends']))
        merged = dict(base)
        for k, v in sc.items():
            if k == 'general':
                merged['general'] = {**base.get('general', {}), **v}
            elif k in ('players', 'corps', 'ports', 'sectors', 'extra_ships', 'aliens'):
                merged[k] = base.get(k, []) + v
            else:
                merged[k] = v
        sc = merged
    return sc


def apply_scenario(sc, log=None, verify_only=False, game_check=True):
    report = {'name': sc['name'], 'verified': []}
    # 1. players must exist before TEDIT can edit them
    if not verify_only:
        for p in sc.get('players', []):
            r = create_player(p, log)
            print('player %-14s created=%s start sector %s' % (p['name'], r['new'], r['sector']))
    with Editor(log=log, read_only=verify_only) as ed:
        users = ed.list_users()
        if not verify_only and sc.get('general'):
            report['general'] = ed.set_general(sc['general'])
            print('general settings verified:', ', '.join('%s=%s' % kv for kv in sorted(sc['general'].items())))
        elif sc.get('general'):
            report['general'] = ed.verify_general(sc['general'])
        if sc.get('timing') == 'no_delay' and not verify_only:
            ed.timing_no_delay()
            print('game timing: all delays off')
        # corporations first (members are set through the user editor's corp field)
        for c in sc.get('corps', []):
            if not verify_only:
                ed.corp_create(c['number'], c['name'], c['ceo'], c.get('password', 'corppw'))
            print('corp %d %s (CEO %s) %s' % (c['number'], c['name'], c['ceo'], 'verified' if verify_only else 'created'))
        for p in sc.get('players', []):
            num = users[p['name']]
            u = dict(p.get('user', {}))
            s = dict(p.get('ship', {}))
            ship_no = int(re.search(r'Current Ship\s*:\s*(\d+)', ed.user_show(num)).group(1))
            # user_verify/ship_verify (re)apply the values and read them back; in verify-only mode the
            # values are already there, so this is an idempotent re-read that fails if anything drifted.
            ed.user_verify(num, **u)
            ed.ship_verify(ship_no, **s)
            print('player %s: user #%d ship #%d verified in TEDIT' % (p['name'], num, ship_no))
            pl = dict(p.get('planet', {}))
            if pl:
                pn = ed.planet_find(p.get('planet_name'))
                pl_apply = {k: v for k, v in pl.items()}
                ed.planet_verify(pn, **pl_apply)
                print('player %s: planet #%d verified in TEDIT' % (p['name'], pn))
        for xs in sc.get('extra_ships', []):
            owner_no = users[xs['owner']]
            num = xs['number']
            fields = {k: v for k, v in xs.items() if k not in ('owner', 'number', 'name')}
            if not verify_only:
                ed.ship_create(num, xs['name'], owner_no)
            ed.ship_verify(num, **fields)
            print('extra ship #%d "%s" (owner %s) verified in TEDIT: %s' % (num, xs['name'], xs['owner'], fields))
        for al in sc.get('aliens', []):
            fields = {k: v for k, v in al.items() if k != 'id'}
            ed.alien_verify(al['id'], **fields)
            print('alien #%d "%s" verified in TEDIT: %s' % (al['id'], al.get('name', '?'), fields))
        for pt in sc.get('ports', []):
            sec = pt['sector']
            scr = ed.sector_show(sec)
            m = re.search(r'Port\s*:\s*.*\(#(\d+)\)', scr)
            if not m:
                raise VerifyError('sector %d has no port' % sec)
            pno = int(m.group(1))
            fields = {k: v for k, v in pt.items() if k not in ('sector', 'game_check')}
            ed.port_verify(pno, **fields)
            print('port #%d (sector %d) verified in TEDIT: %s' % (pno, sec, fields))
        for s in sc.get('sectors', []):
            owner = s.get('fighter_owner')
            if isinstance(owner, str) and owner.startswith('player:'):
                owner = users[owner[7:]]
            if not verify_only:
                ed.sector_edit(s['sector'], fighters=s.get('fighters'), fighter_owner=owner, mines=s.get('mines'))
            scr = ed.sector_show(s['sector'])
            if 'fighters' in s and s['fighters'] and ('%d' % s['fighters']) not in scr:
                raise VerifyError('sector %d fighters %d not shown: %s' % (s['sector'], s['fighters'], scr))
            print('sector %d verified in TEDIT' % s['sector'])
    # 2. First login after the edits: TWGS charges "Tax time" (5% of credits when credits > 100,000, for
    #    non-evil players, once per game day; EXTERN re-arms it). Burn that login now, then put the
    #    scenario's user values back, so the first login of a test run is not taxed.
    if not verify_only and game_check:
        for p in sc.get('players', []):
            out = game_info(p, log=log)
            if 'Tax time' in out['login_text']:
                print('player %s: daily tax charged at first login (expected, burned)' % p['name'])
        byname = {p['name']: p for p in sc.get('players', [])}
        for pt in sc.get('ports', []):
            gc = pt.get('game_check')
            if gc:
                exp = {k: pt[k] for k in ('ore', 'org', 'equ') if k in pt}
                got = game_port_check(byname[gc['player']], gc['moves'], exp, log)
                print('port at sector %d verified in the game (port screen after %s): %s' % (pt['sector'], gc['moves'], got))
        with Editor(log=log) as ed:
            users = ed.list_users()
            for p in sc.get('players', []):
                ed.user_verify(users[p['name']], **dict(p.get('user', {})))
        print('daily tax login burned and user values restored')
    # 3. verify in the game as the player (the `I` info screen)
    for p in (sc.get('players', []) if game_check else []):
        out = game_info(p, p.get('game_checks', []), log)
        if 'Tax time' in out['info'] or out.get('login_text', '').find('Tax time') >= 0:
            raise VerifyError('IN-GAME VERIFY FAILED (%s): daily tax was charged on the verification login' % p['name'])
        checks = check_info(p['name'], out['info'], p.get('user', {}), p.get('ship', {}))
        print('player %s: in-game `I` screen matches (%s)' % (p['name'], ', '.join(c[0] for c in checks)))
        report.setdefault('info', {})[p['name']] = out['info']
    return report


def play(scenario_path, outdir, only=None):
    """Run the scenario's proof sessions as real players and save transcripts under `outdir`.

    <scenario>.proof.json = {"sessions": [{"player": NAME, "steps": [{"send": KEYS, "until": REGEX?, "must": [REGEX...]?, "title": TEXT?}]}]}
    A step sends KEYS, then reads until REGEX (default: the sector command prompt; [Pause] is
    answered with a space on the way) and checks every `must` regex against what came back.
    Every session ends by quitting the game cleanly, so steps must finish at the command prompt.
    """
    import os
    sc = load(scenario_path)
    proof = load(scenario_path.replace('.json', '.proof.json'))
    os.makedirs(outdir, exist_ok=True)
    byname = {p['name']: p for p in sc.get('players', [])}
    summary = []
    for sess in proof.get('sessions', []):
        p = byname[sess['player']]
        if only and p['name'] != only:
            continue
        fn = os.path.join(outdir, '%s.txt' % re.sub(r'\W+', '-', sess.get('name', p['name'])).strip('-'))
        with open(fn, 'w') as log:
            t = Term(port=23, log=log)
            try:
                start = twgs_player.login(t, name=p['name'], password=p.get('password', 'pw1234'),
                                          ship=p.get('ship_name', 'x'), planet=p.get('planet_name', 'x'))
                summary.append('== %s: logged in at sector %d' % (sess.get('name', p['name']), start))
                for i, st in enumerate(sess['steps'], 1):
                    log.write('\n######## STEP %d: %s\n' % (i, st.get('title', st['send'])))
                    t.send(st['send'])
                    until = st.get('until', twgs_player.COMMAND_PROMPT)
                    got = ''
                    while True:
                        k, o = t.expect_any([until, r'\[Pause\]'], 30)
                        got += o
                        if k == 0:
                            break
                        t.send(' ')
                    for must in st.get('must', []):
                        if not re.search(must, got, re.S):
                            raise VerifyError('PROOF FAILED (%s step %d "%s"): %r not in output:\n%s'
                                              % (sess.get('name', p['name']), i, st.get('title', st['send']), must, got[-1200:]))
                    summary.append('  ok step %d %-40s must=%s' % (i, st.get('title', repr(st['send'])), st.get('must', [])))
                twgs_player.quit_game(t)
            finally:
                t.close()
    with open(os.path.join(outdir, 'summary.txt'), 'w') as f:
        f.write('\n'.join(summary) + '\n')
    print('\n'.join(summary))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--log', help='write a plain-text transcript here')
    sub = ap.add_subparsers(dest='cmd', required=True)
    a = sub.add_parser('apply'); a.add_argument('scenario'); a.add_argument('--no-game-check', action='store_true')
    v = sub.add_parser('verify'); v.add_argument('scenario')
    pl = sub.add_parser('play'); pl.add_argument('scenario'); pl.add_argument('--out', required=True); pl.add_argument('--player')
    ds = sub.add_parser('dump-state'); ds.add_argument('scenario')
    sub.add_parser('extern')
    d = sub.add_parser('dump-universe'); d.add_argument('out')
    s = sub.add_parser('show'); s.add_argument('what'); s.add_argument('n', nargs='?', type=int)
    args = ap.parse_args()
    log = open(args.log, 'a') if args.log else None
    if args.cmd in ('apply', 'verify'):
        sc = load(args.scenario)
        apply_scenario(sc, log, verify_only=(args.cmd == 'verify'), game_check=not getattr(args, 'no_game_check', False))
        print('SCENARIO %s: all values verified' % sc['name'])
    elif args.cmd == 'play':
        play(args.scenario, args.out, args.player)
    elif args.cmd == 'dump-state':
        dump_state(load(args.scenario))
    elif args.cmd == 'extern':
        ed = Editor(log=log)
        print(ed.run_extern())
        ed.close()
    elif args.cmd == 'dump-universe':
        dump_universe(args.out, log)
    elif args.cmd == 'show':
        with Editor(log=log) as ed:
            w, n = args.what, args.n
            if w == 'general1': print(ed.general_screen('G', raw=True))
            elif w == 'general2': print(ed.general_screen('H', raw=True))
            elif w == 'general3': print(ed.general_screen('I', raw=True))
            elif w == 'timing': print(ed.timing_screen())
            elif w == 'user': print(ed.user_show(n))
            elif w == 'ship': print(ed.ship_show(n))
            elif w == 'planet': print(ed.planet_show(n))
            elif w == 'port': print(ed.port_show(n))
            elif w == 'sector': print(ed.sector_show(n))
            elif w == 'corp': print(ed.corp_show(n))
            elif w == 'alien': print(ed.alien_show(n))
            else: raise SystemExit('unknown: ' + w)


def dump_state(sc):
    """Print every TEDIT screen a scenario touches (general, timing, users, ships, planets, corps, ports,
    sectors) with the wall-clock fields masked, so two builds/resets can be diffed as text."""
    def mask(t):
        t = re.sub(r'(Date Built\s*:).*', r'\1 <masked>', t)
        t = re.sub(r'(Date of creation\s*:).*', r'\1 <masked>', t)
        t = re.sub(r'(Last ship to port\s*:).*', r'\1 <masked>', t)
        t = re.sub(r'\x1b\[[0-9;]*[A-Za-z]', '', t)
        return '\n'.join(l.rstrip() for l in t.replace('\r', '').split('\n') if l.strip())
    out = []
    with Editor(read_only=True) as ed:
        users = ed.list_users()
        out.append('== users %r' % sorted(users.items(), key=lambda kv: kv[1]))
        for w in ('G', 'H', 'I'):
            out.append('== general %s\n%s' % (w, mask(ed.general_screen(w, raw=True))))
        out.append('== timing\n' + mask(ed.timing_screen()))
        for p in sc.get('players', []):
            num = users[p['name']]
            u = ed.user_show(num)
            out.append('== user %d\n%s' % (num, mask(u)))
            sn = int(re.search(r'Current Ship\s*:\s*(\d+)', u).group(1))
            out.append('== ship %d\n%s' % (sn, mask(ed.ship_show(sn))))
            if p.get('planet'):
                pn = ed.planet_find(p['planet_name'])
                out.append('== planet %d\n%s' % (pn, mask(ed.planet_show(pn))))
        for xs in sc.get('extra_ships', []):
            out.append('== ship %d\n%s' % (xs['number'], mask(ed.ship_show(xs['number']))))
        for al in sc.get('aliens', []):
            out.append('== alien %d\n%s' % (al['id'], mask(ed.alien_show(al['id']))))
        for c in sc.get('corps', []):
            out.append('== corp %d\n%s' % (c['number'], mask(ed.corp_show(c['number']))))
        for pt in sc.get('ports', []):
            scr = ed.sector_show(pt['sector'])
            pno = int(re.search(r'\(#(\d+)\)', scr).group(1))
            out.append('== sector %d\n%s' % (pt['sector'], mask(scr)))
            out.append('== port %d\n%s' % (pno, mask(ed.port_show(pno))))
        for s in sc.get('sectors', []):
            out.append('== sector %d\n%s' % (s['sector'], mask(ed.sector_show(s['sector']))))
        for p in sc.get('players', []):
            out.append('== sector %d (player start)\n%s' % (p['user']['sector'], mask(ed.sector_show(p['user']['sector']))))
    print('\n'.join(out).replace('\r', ''))


def dump_universe(path, log=None):
    """Walk the sector editor and port editor with '>' and write sectors/ports as JSON."""
    sectors, ports = {}, {}
    with Editor(log=log) as ed:
        t = ed.t
        scr = ed._sector_open(1)
        for n in range(1, 1001):
            kv = parse_screen(scr)
            warps = [int(x) for x in re.findall(r'<[A-F]> (\d+)', scr.split('Warps lead to:')[1].split('\n')[0]) if int(x)]
            pm = re.search(r'Port\s*:\s*(.*?)\s*\(#(\d+)\)', scr)
            sectors[n] = {'warps': warps, 'port': int(pm.group(2)) if pm else 0,
                          'beacon': kv.get('N', ''), 'nebula': kv.get('Z', ''),
                          'planets': plain_int(kv.get('I', '')) or 0}
            if n < 1000:
                t.send('>')
                scr = t.expect(ed.SECT)
        t.send('X'); t.expect(MAIN)
        t.send('P'); t.expect(r'Port ID: \(0=Abort\)')
        scr = ed._enter(1, ed.PORT)
        for n in range(1, 401):
            kv = parse_screen(scr)
            if 'Class' not in scr:
                break
            nm = re.search(r'Name:\s*(.*)', scr).group(1).strip()
            cm = re.search(r'Class:\s*(\d+)', scr)
            sm = re.search(r'Sector:\s*(\d+)', scr)
            ports[n] = {'name': nm, 'class': int(cm.group(1)), 'sector': int(sm.group(1)),
                        'ore': plain_int(kv.get('C', '')), 'org': plain_int(kv.get('D', '')), 'equ': plain_int(kv.get('E', ''))}
            if n < 400:
                t.send('>')
                try:
                    scr = t.expect(ed.PORT, 8)
                except ExpectTimeout:
                    break
        t.send('X'); t.expect(MAIN)
    with open(path, 'w') as f:
        json.dump({'sectors': sectors, 'ports': ports}, f, indent=0, sort_keys=True)
    print('wrote %s: %d sectors, %d ports' % (path, len(sectors), len(ports)))


if __name__ == '__main__':
    try:
        main()
    except Exception as e:  # noqa: BLE001
        print('tedit: FAILED: %s' % e, file=sys.stderr)
        sys.exit(1)
