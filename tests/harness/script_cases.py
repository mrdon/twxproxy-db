"""Scenario script cases: which script to run in which TWGS scenario, what it is asked, how it is bounded and how
the two proxies' runs are compared (docs/port-plan.md Phase 3; docker/twgs/SCENARIOS.md has the per-scenario facts).

A case is a function `fn(ctx)` run INSIDE the runner container (scriptlib.Ctx) after the proxy is up and TWGS is
restored to the scenario; the case metadata (`CASES`) is also read on the host by the orchestrator and the comparison.

  mode   'exact'      the bytes sent to the game and the terminal text must be equal (after named normalisations)
         'structural' the game answers randomly (haggling, steals): the command/prompt SHAPE must be equal
  cut    (regex, N)   the run is bounded at the Nth match of `regex` in the game's output; both the upstream bytes and
                      the terminal text are compared only up to that point (a stop signal arrives at different points
                      in each proxy's in-flight commands)
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path

from scriptlib import Answer, Ctx

PLAYERS = {
    'trader': dict(name='Trader One', password='tradepw'),
    'evil-sst': dict(name='Raider One', password='raidpw'),
    'planet-builder': dict(name='Planet Boss', password='planpw'),
    'explorer': dict(name='Scout One', password='scoutpw'),
    'bot-base': dict(name='Botmaster', password='botpw'),
    'hostile': dict(name='Hunter One', password='huntpw'),     # only in the TWGS image that has the scenario (verify_scripts.py skips it loudly otherwise)
}
SCENARIOS = list(PLAYERS)


def creds(scenario: str, use_login=False) -> dict:
    p = PLAYERS[scenario]
    d = dict(name=p['name'], password=p['password'], game='A')
    if use_login:
        d.update(use_login=True, login_script='1_Login.ts')
    return d


@dataclass
class Case:
    scenario: str
    name: str
    fn: callable
    mode: str = 'exact'
    title: str = ''
    cut: tuple | None = None
    files: dict = field(default_factory=dict)          # extra files written into the proxy's scripts dir before the run
    files_compare: list = field(default_factory=list)  # script-written files to compare (glob, relative to the program dir)
    timeout: int = 900                                   # wall-clock budget of the session, seconds
    db_exact: bool = False                               # compare the whole database (deterministic runs: the case visits the same sectors on
                                                         # both sides; set for every case except the five random walks 1_Scout, 1_Trade,
                                                         # 2_WorldTrade, 2_MassUpgrade, 2_WorldSSM, whose databases differ in 50-570 sectors
                                                         # in honest runs, 1_PortFast (its servers showed port 938 at 47% vs 46%
                                                         # equipment in dbstrong-live-2: stock moves with game time) and
                                                         # mombot_running (no recorded evidence yet); all set cases passed it in scripts-final, scripts-249789b,
                                                         # strong-1, strong-2 and verifier-2/scripts-out). Every case also gets the
                                                         # same-server-data rule and database-own (script_compare.check_database*)
    roam: bool = False                                   # structural, random roaming script: abstract descriptions, compare the recurring vocabulary only
    use_login: bool = False                              # store 'Use login script' (1_Login.ts) too: the proxy logs the player in itself at connect
    norms: list = field(default_factory=list)            # case-specific named normalisations [(name, regex, replacement)] (script-internal randomness)
    one_sided: list = field(default_factory=list)        # roam mode: named random events whose shapes may occur in one run only [(name, 'terminal'|'upstream'|'file'|'*', regex)]
    totals: dict = field(default_factory=dict)           # script_compare.check_totals tolerances (overrides of TOTALS_DEFAULT), each justified at the case
    random_files: list = field(default_factory=list)     # [(name, file, regex)]: a file written only after a random game event, see check_files
    sync_random: tuple = ()                              # script_sync rules that may explain keys differing on identical server data (named random draws)


CASES: dict[str, Case] = {}


def case(scenario, name, **kw):
    def deco(fn):
        key = '%s/%s' % (scenario, name)
        CASES[key] = Case(scenario, name, fn, title=kw.pop('title', fn.__doc__ or name), **kw)
        return fn
    return deco


def A(rx, reply, times=1, note=''):
    # a getInput prompt ends in "> ", but both proxies redraw the input line ("\r ESC[K ESC[1A \r\n> ") when server data
    # arrives, and whether prompt and redraw reach the terminal in one packet or two is timing: accept any number of
    # redrawn prompts after the first (only the trigger is loosened; the compared streams are untouched)
    if isinstance(rx, str):
        rx = rx.encode()
    if rx.endswith(b'> $'):
        rx = rx[:-1] + rb'(?:\s*> )*$'
    return Answer(rx, reply, times, note)


# =====================================================================================================================
# explorer
# =====================================================================================================================
ZTM_END = rb'Kill script with kill prowarpspec on SS'


CLOCK_VARS = [('CLOCK_VAR', r'(?m)^("\$(?:TIMECHECKHOUR|TIMECHECKMINS)" = ")\d+"', r'\1<CLOCK>"'),
              ('CLOCK_VAR', r'(<<<=\[)\d\d:\d\d(\]=>>>)', r'\1<CLOCK>\2'),
              ('CLOCK_VAR', r'(?m)^("\$STTIME" = "Start time:\s+)[\d:]+"', r'\1<CLOCK>"')]


@case('explorer', 'pro_ZTM4', mode='exact', db_exact=True, timeout=1800, norms=CLOCK_VARS, cut=(ZTM_END.decode(), 1),
      title='pro_ZTM4 with its defaults (the 10 second timeout) to completion on the 1000-sector universe')
def explorer_ztm4(x: Ctx):
    x.login()
    x.mark('script_start')
    x.s.run('load', x.load, 'pro_ZTM4')
    x.drive('ztm', [], until=ZTM_END, limit=1500, stall=300)
    x.settle(6.0)
    x.mark('script_end')
    x.settle(4.0)
    x.dump('after')
    x.stop_all()
    x.quit()



# =====================================================================================================================
# helpers
# =====================================================================================================================
def game(x: Ctx):
    import livelib
    return livelib.Game(x.s)


def menu_key(x: Ctx, key: str, value: str | None = None, name: str | None = None):
    """In a script's settings menu (`Main> `): press `key`; when it asks for a value (`> ` prompt) send `value`."""
    c = x.c
    nm = name or ('menu_%s' % key)

    def fn():
        c.read_idle(0.25, timeout=3)
        c.send(key)
        out = c.expect_plain(rb'(Main|[A-Za-z ]+)> $|> $', 10)
        txt = out.decode('cp437', 'replace')
        if value is not None and not re.search(r'Main> $', txt):
            c.send(value + '\r')
            out += c.expect_plain(rb'Main> ', 10)
        return to_text(out)
    return x.s.run(nm, fn)


def land(x: Ctx, planet=3):
    """`L` then the planet number: the ship lands (the script wants the planet surface)."""
    c = x.c

    def fn():
        x.c.read_idle(0.25, timeout=3)
        c.send('L')
        c.expect_plain(rb'Land on which planet[^\n]*\?\s*', 10)
        c.send('%d\r' % planet)
        return to_text(c.expect_plain(rb'Planet command \(\?=help\)[^\n]*\] ', 15))
    return x.s.run('land', fn)


def settings_menu(x: Ctx, title: bytes, timeout=20):
    return x.s.run('settings_menu', lambda: to_text(x.c.expect_plain(title + rb'.*?Main> ', timeout)))


def finish(x: Ctx, dump=True, var='', var_timeout=60.0):
    x.mark('script_end')
    x.settle(3.0)
    if dump:
        x.dump('after', var, var_timeout)
    x.stop_all()
    x.quit()


import re  # noqa: E402
from tnclient import to_text  # noqa: E402

# ---- named random events whose shapes may occur in ONE run only (roam mode; script_compare.roam_equal) ----------------
ONE_SIDED_DOC = {
    'BUSTS_FILE': '2_WorldSSM writes test_busts.txt when a steal is busted (random, after the cut): the file exists on one side only when only that side\'s terminal shows "Suddenly you\'re Busted!"',
    'ROAM_SECTOR_FEATURES': 'a random walk visits different sectors: the optional "Planets :", "Beacon :" and "Aliens :" (with its continuation lines, abstracted by ROAM_ALIENS) lines of a sector display exist only where the walk went',
    'ROAM_PORT_SELL': '1_Trade trades at the ports its random walk reaches: the sell dialog ("We are buying up to", "We\'ll buy them for", "How many holds ... sell") appears only when the walk reached a port that buys what is in the holds',
    'ROAM_TRADE_BONUS': 'the game server pays an experience bonus at random after a haggled deal ("For your good trading you receive # experience point(s)."): server data (it is in the upstream tap, not proxy output) that shows up in one run only, seen on either proxy',
    'RANDOM_MOTTO_ANNOUNCE': 'Zedbot now and then (at random, seen on either proxy) announces its motto universally (Computer A; it does so exactly when its own getRnd draw $RND, 1 to 10, is 3: 3 of 3 runs with the announcement, none of 80 without): the announcement dialog, its keys and its log line exist in that run only',
    'STATUS_TURNS': 'the game server once reported "Turns 250" instead of "Turns 0" in the quick-stats block on one side (server data; the keys before it were identical): the block wraps differently, so its lines have other shapes',
}
ROAM_FEATURES = [('ROAM_SECTOR_FEATURES', 'terminal', r'^(Planets : <P>|Beacon : <B>|Aliens : <A>|<ALIEN_ROW>)$')]
ROAM_BONUS = [('ROAM_TRADE_BONUS', 'terminal', r'^For your good trading you receive # experience point\(s\)\.$')]
ZANNOUNCE = [('RANDOM_MOTTO_ANNOUNCE', 'terminal', r'^(<MOTTO>|Computer command \[TL=#:#:#\]:\[#\] \(\?=Help\)\? A|Enter your general announcement now \[# chars\]|Is this what you want to send universally\? Yes|─+C)$'),
             ('RANDOM_MOTTO_ANNOUNCE', 'file', r'^<DATE> <HHMM> - Z-Bot: ANNOUNCED - <MOTTO>$')]
# z-login is not a roam case: the same event there, plus Zedbot's scratch variable $TEMP, which holds the motto after an announcement
ZANNOUNCE_LOGIN = ZANNOUNCE + [('RANDOM_MOTTO_ANNOUNCE', 'terminal', r'^"\$TEMP" = "(<MOTTO>|#:#)"$')]

STEAL = [('STEAL_OUTCOME', r"(?:Success!?|Suddenly you're Busted!?)\x07*", '<STEAL_RESULT>')]    # the game decides a steal at random
MOVE = r'Warping to Sector'


# =====================================================================================================================
# explorer (limited turns; Pathfinder in FedSpace 5; holo scanner, 25 ether probes)
# =====================================================================================================================
@case('explorer', '1_ZTM', mode='exact', db_exact=True, timeout=900, title='Pack1 1_ZTM from the CIM prompt (source 1, start 5) to its end')
def explorer_1ztm(x: Ctx):
    x.login()
    c = x.c
    x.s.run('cim_open', lambda: (c.send('^'), to_text(c.expect_plain(rb': ', 10)))[1])
    x.mark('script_start')
    x.s.run('load', x.load, '1_ZTM')
    x.drive('run', [A(rb'Enter source sector\s*> $', '1\r'), A(rb'Enter start sector\s*> $', '5\r')], until_script_ends=True, limit=800, stall=120)
    finish(x)


@case('explorer', '1_Scout', mode='structural', roam=True, sync_random=('SCRIPT_RANDOM_WARP',), one_sided=ROAM_FEATURES, timeout=900, cut=(MOVE, 20), title='Pack1 1_Scout: 20 moves (it picks its next sector at random: structural)')
def explorer_1scout(x: Ctx):
    x.login()
    x.mark('script_start')
    x.s.run('load', x.load, '1_Scout')
    x.drive('run', [], until=MOVE.encode(), count=20, limit=300, stall=60)
    finish(x)


@case('explorer', '2_Probe', mode='exact', db_exact=True, timeout=900, cut=(r'Probe Self Destructs', 4),
      title='Pack2 2_Probe (ether probes, defaults): the first 4 probes')
def explorer_2probe(x: Ctx):
    x.login()
    x.s.run('load', x.load, '2_Probe')
    settings_menu(x, rb'Probe Settings:')
    x.mark('script_start')
    x.c.send('G')
    x.drive('run', [], until=rb'Probe Self Destructs', count=4, limit=300, stall=60)
    finish(x)


# =====================================================================================================================
# trader (Hauler One, 75 empty holds, 100k credits; 938 BSS <-> 394 SBB; start 124)
# =====================================================================================================================
@case('trader', '1_PortFast', mode='structural', roam=True, timeout=600, title='Pack1 1_PortFast between 938 and 394, 3 trades, default offers (no haggling; prices drift with port regeneration: structural)')
def trader_portfast(x: Ctx):
    x.login()
    g = game(x)
    x.s.run('move_938', g.move, 938)
    x.mark('script_start')
    x.s.run('load', x.load, '1_PortFast')
    x.drive('run', [A(rb'Enter sector to trade to\s*> $', '394\r'), A(rb'Enter times to execute script\s*> $', '3\r')],
            until_script_ends=True, limit=400, stall=90)
    finish(x)


@case('trader', '1_Trade', mode='structural', roam=True,
      totals=dict(keys=0.40, term=0.30, cls=0.10, anchors=['<scan+move>\r'], per_unit=('pt\r', ['\r'])),   # trades depend on the ports the random walk finds (4-13 'pt' in 24 moves, text 0.85-1.09 in honest runs; a total key count differed 89/53, 59/101, 83/107 between honest runs); the 25 moves are fixed by the cut, keys per trade are not random (5 CRs per 'pt' in all six recorded runs)
      sync_random=('SCRIPT_RANDOM_WARP',), one_sided=ROAM_FEATURES + ROAM_BONUS + [('ROAM_PORT_SELL', 'terminal', r"^(How many holds <P> sell|We are buying up to #\. You have # in your holds\.|We'll buy them for # credits\.)$")], timeout=900, cut=(MOVE, 25), title='Pack1 1_Trade: its first 25 moves')
def trader_1trade(x: Ctx):
    x.login()
    x.mark('script_start')
    x.s.run('load', x.load, '1_Trade')
    x.drive('run', [], until=MOVE.encode(), count=25, limit=300, stall=60)
    finish(x)


def worldtrade(x: Ctx, haggle_off=True, ep=False):
    x.login()
    # start in 938: from 124 the script's first move is a random draw (12% go to 632 and roam about ten sectors
    # before the first trade), which made one side roam and the other trade in place in about a quarter of the runs
    x.s.run('move_938', game(x).move, 938)
    if ep:
        x.s.run('load_ep_haggle', x.load, '_EP_Haggle2019')
        x.settle(3.0)
    x.s.run('load', x.load, '2_WorldTrade')
    settings_menu(x, rb'World Trade Settings:')
    if haggle_off:
        menu_key(x, 'P', None, 'ppt_open')
        menu_key(x, 'H', None, 'ppt_haggle_toggle')
        x.c.send('Q')
        x.c.expect_plain(rb'World Trade Settings:.*?Main> ', 10)
    x.mark('script_start')
    x.c.send('G')
    x.drive('run', [], until=rb'Agreed, \d+ units', count=8, limit=400, stall=90)
    finish(x)


@case('trader', '2_WorldTrade', mode='structural', roam=True, sync_random=('SCRIPT_RANDOM_WARP',), one_sided=ROAM_FEATURES + ROAM_BONUS, timeout=900, cut=(r'Agreed, \d+ units', 8),
      title='Pack2 2_WorldTrade, script haggling OFF (PPT menu H), first 8 trades')
def trader_worldtrade(x: Ctx):
    worldtrade(x, True)


# =====================================================================================================================
# evil-sst
# =====================================================================================================================
@case('evil-sst', '1_SST', db_exact=True, mode='structural', timeout=900, norms=STEAL, cut=(r'You leave the port', 1), title='Pack1 1_SST with ships 1 and 2: until its first port visit ends (the script then waits for a Success!/Busted! text that the game does not print for a 0-hold steal)')
def evil_1sst(x: Ctx):
    x.login()
    x.mark('script_start')
    x.s.run('load', x.load, '1_SST')
    x.drive('run', [A(rb"Enter this ship's ID\s*> $", '1\r'), A(rb"Enter other ship's ID\s*> $", '2\r'),
                    A(rb'Enter max holds to steal for this ship\s*> $', '75\r'), A(rb'Enter max holds to steal for other ship\s*> $', '75\r')],
            until=rb'You leave the port', count=1, limit=400, stall=90)
    finish(x)


SUCCESS = rb'Success!|Busted!'


@case('evil-sst', '2_SST', db_exact=True, mode='structural', timeout=900, norms=STEAL, cut=(r'Success!|Busted!', 1), title='Pack2 2_SST: other ship 2, haggling off: its first steal (the script then reports "Turn limit hit" in an unlimited-turn game and ends, on both proxies)')
def evil_2sst(x: Ctx):
    x.login()
    x.s.run('load', x.load, '2_SST')
    settings_menu(x, rb'SST Settings:')
    menu_key(x, 'I', '2', 'set_other_ship')
    menu_key(x, 'T', '-1', 'set_turn_limit')
    menu_key(x, 'H', None, 'haggle_toggle')
    x.mark('script_start')
    x.c.send('G')
    x.drive('run', [], until=SUCCESS, count=1, limit=400, stall=90)
    finish(x)


@case('evil-sst', '2_WorldSSM', mode='structural',
      random_files=[('BUSTS_FILE', 'test_busts.txt', r"Suddenly you're Busted!")],   # the script records busted ports in this file: no bust (random) on a side, no file
     
      totals=dict(term=0.35),   # after the cut (first steal attempt) a bust and a success lead to different paths: whole-session text 0.81-1.20 in honest runs
      timeout=900, norms=STEAL, cut=(r"Suddenly you're Busted|Success!", 1),
      title='Pack2 2_WorldSSM, haggling off: its first steal attempt (success or bust is random; after a bust the script follows a different path)')
def evil_worldssm(x: Ctx):
    x.login()
    x.s.run('load', x.load, '2_WorldSSM')
    settings_menu(x, rb'World SSM Settings:')
    menu_key(x, 'S', None, 'ssm_open')
    menu_key(x, 'H', None, 'ssm_haggle_toggle')
    x.c.send('Q')
    x.c.expect_plain(rb'World SSM Settings:.*?Main> ', 10)
    x.mark('script_start')
    x.c.send('G')
    x.drive('run', [A(rb'Clear existing bust list\? \(Y/N\)> $', 'N')], until=rb"Suddenly you're Busted|Success!", count=1, limit=500, stall=90)
    finish(x)


# =====================================================================================================================
# planet-builder (Colony Ship in orbit of planet 3, sector 185)
# =====================================================================================================================
@case('planet-builder', '2_BuyDown', db_exact=True, mode='structural', timeout=900, title='Pack2 2_BuyDown from the planet surface, default product, quantity 150')
def planet_buydown(x: Ctx):
    x.login()
    land(x)
    x.s.run('load', x.load, '2_BuyDown')
    settings_menu(x, rb'BuyDown Settings:')
    menu_key(x, 'U', '150', 'set_quantity')
    x.mark('script_start')
    x.c.send('G')
    x.drive('run', [], until_script_ends=True, limit=400, stall=90)
    finish(x)


@case('planet-builder', '2_Col', db_exact=True, mode='structural', timeout=900, cut=(r'Command \[TL=[^\]]*\]:\[1\]', 1),
      title='Pack2 2_Col from the planet surface, turn limit 0, fuel from the port: until the first arrival at Terra (after that the script waits in a NavPoint menu on both proxies)')
def planet_col(x: Ctx):
    x.login()
    land(x)
    x.s.run('load', x.load, '2_Col')
    settings_menu(x, rb'Colonisation Settings:')
    menu_key(x, 'C', '1', 'set_cycle_limit')
    menu_key(x, 'T', '0', 'set_turn_limit')
    x.mark('script_start')
    x.c.send('G')
    x.drive('run', [], until=rb'Command \[TL=[^\]]*\]:\[1\]', count=1, limit=300, stall=90)
    finish(x)


@case('planet-builder', '2_MassColonise', db_exact=True, mode='structural', timeout=900, cut=(r'Command \[TL=[^\]]*\]:\[1\]', 1),
      title='Pack2 2_MassColonise from the command prompt in orbit (it refuses to start from the surface): until its first arrival at Terra (after that the script sits in a NavPoint menu on both proxies)')
def planet_masscol(x: Ctx):
    x.login()
    x.s.run('load', x.load, '2_MassColonise')
    settings_menu(x, rb'Mass Colonise Settings:')
    x.mark('script_start')
    x.c.send('G')
    x.drive('run', [], until=rb'Command \[TL=[^\]]*\]:\[1\]', count=1, limit=300, stall=120)
    finish(x)


@case('planet-builder', '2_MassUpgrade', mode='structural', roam=True, sync_random=('SCRIPT_RANDOM_WARP',), one_sided=ROAM_FEATURES + [('STATUS_TURNS', 'terminal', r'^(Sect #│Turns <N>│.*│Org #|Equ #│Col #│Phot #│.*│AtmDt #|Crbo #│EPrb #│.*│Exp #|Ship # MerCru)$')], timeout=900, title='Pack2 2_MassUpgrade: start (menu, GO) and the first 90 seconds')
def planet_massupgrade(x: Ctx):
    x.login()
    x.s.run('load', x.load, '2_MassUpgrade')
    settings_menu(x, rb'Mass Upgrade Settings:')
    x.mark('script_start')
    x.c.send('G')
    x.drive('run', [], limit=90, stall=60, timed=True)
    finish(x)


# =====================================================================================================================
# bot-base (Botmaster, CEO of corp 1, sector 543; stored login Botmaster/botpw/A)
# =====================================================================================================================
ZMOTTO = [('RANDOM_BOT_CODE', r'\d{3,}(?=\[Z\])|(?<=\[Z\])\d{3,}|(?<=\[Z\]RESETALLSYSTEMS\[Z\])\d+', '#'), ('RANDOM_MOTTO', r'Z-Bot does MY dirty work!|Edit the\s+z-mottos\.cfg\s+file to add your own mottos\.|Edit the z-mottos\.cfg file to add your own mottos\.', '<MOTTO>')]


# Zedbot keeps random numbers in variables ($RND, its authentication code $Z_CODE): their values in a variable dump
# Zedbot's log lines carry the wall-clock minute after the date (<DATE>  13:31): not covered by CLOCK (no seconds, no AM/PM)
ZMOTTO.append(('CLOCK_HHMM', r'(<DATE>\s+)\d{1,2}:\d{2}\b', r'\1<HHMM>'))
# the occasional universal announcement of the motto (keys "c a <motto>\r y q", see ONE_SIDED_DOC) is removed from the key stream
ZMOTTO.append(('RANDOM_MOTTO_ANNOUNCE', r'c a <MOTTO>\r y q', ''))
ZMOTTO += CLOCK_VARS
ZMOTTO.append(('RANDOM_BOT_VARS', r'(?m)^("\$(?:RND|Z_CODE)" = ")\d+"', r'\1#"'))

ZESC = [('LONE_ESC_POS', r'([^\x1b\r])\x1b([^\x1b\r]*\r)', r'\1\2<ESC1>')]


@case('bot-base', 'z-login', db_exact=True, mode='structural', timeout=900, norms=ZMOTTO + ZESC, sync_random=('RANDOM_MOTTO_ANNOUNCE',), one_sided=ZANNOUNCE_LOGIN,
      title='Zedbot z-login with the stored login: its options screen (G saves z-globals.cfg), then run again after the reconnect it asks for')
def bot_zlogin(x: Ctx):
    x.login()
    x.s.run('load', x.load, 'z-login')
    x.drive('options', [A(rb'\[ENTER\] to refresh this screen if necessary\..*?> $', 'G')], limit=120, stall=30, quiet_end=15)
    x.settle(3.0)
    x.s.run('load_again', x.load, 'z-login')
    # the second run starts z-bot, which asks for its name (as in the z-bot case)
    x.drive('second', [A(rb'Please enter your botname: > $', 'zed\r')], limit=240, stall=60, quiet_end=40)
    finish(x, var_timeout=180.0)


@case('bot-base', 'z-bot', db_exact=True, mode='structural', roam=True, timeout=900, norms=ZMOTTO, sync_random=('RANDOM_MOTTO_ANNOUNCE',), one_sided=ZANNOUNCE,
      title='Zedbot z-bot first start with the stored login: bot name, then startup until quiet')
def bot_zbot(x: Ctx):
    x.login()
    x.s.run('load', x.load, 'z-bot')
    x.drive('startup', [A(rb'Please enter your botname: > $', 'zed\r')], limit=240, stall=60, quiet_end=40)
    finish(x)


MOMBOT_END = rb'You were not found in the player database'


@case('bot-base', 'mombot', db_exact=True, mode='structural', timeout=900, cut=(MOMBOT_END.decode(), 1),
      title='Mombot 4.7 first start after a login with ENTER at the TWGS name prompt (name typed at the game\'s own prompt): bot name, game settings, X; its re-enter only sends the game letter, so the game asks "What is your name?" and gets "A" (same on both proxies; mombot_running logs in as a TWGS user does); run bounded at that point')
def bot_mombot(x: Ctx):
    x.login()
    x.s.run('load', x.load, 'mombot\\mombot')
    x.drive('startup', [A(rb"name of the bot\? \(one word, no spaces\)\s*> $", 'mombot\r')], until=MOMBOT_END, count=1, limit=300, stall=90)
    x.settle(4.0)
    finish(x)


def login_twgs_name(x: Ctx):
    """Log in the way a TWGS user does: the name typed at TWGS's own "Please enter your name (ENTER for none):" prompt
    (not ENTER there and the name at the game's "What is your name?"). TWGS then hands the name to the game, which no
    longer asks for it; Mombot's exit/re-enter expects exactly that (after X it only sends the game letter, T and the
    password)."""
    import livelib as L
    import twgame
    s, c = x.s, x.c
    who = x.scen['player']
    s.run('menu_open', L.menu_open, c)

    def connect():
        c.send('c')
        out = c.expect_plain(rb'Attempting to connect to: [^\n]*\n', 10)
        c.expect_plain(rb'Connection accepted\.', 25)
        c.expect_plain(rb'Telnet connection detected', 10)
        return out
    s.run('connect', connect)

    def twgs_name():
        out = c.expect_plain(rb'Please enter your name \(ENTER for none\): ', 20)
        c.send(who['name'] + '\r')
        return to_text(out)
    s.run('twgs_name', twgs_name)
    trace: list = []
    start = s.run('login', lambda: twgame.login(c, trace=trace, name=who['name'], password=who['password']))
    s.note(login_trace=trace, start_sector=start)
    if start is None:
        s.dead = True
    return start


# Mombot's help ends with one of 12 hints picked by getrnd (mombot50 source/commands/general/help.ts :get_hint_tips;
# the 4.7 .cts shows different hints per run on either proxy)
L_CMD = rb'Command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? : '
MOMBOT_NORMS = [('MOMBOT_RANDOM_HINT', r'(?s)(Hints/Tips -+[^\n]*\n).*?(\n[ \t]*-{40,})', r'\1<HINT_TIP>\2')]
MOMBOT_NORMS.append(('MOMBOT_TIME_KEYS', r'(Current system time - )\d{1,2}:\d{2}:\d{2} [AP]M', r'\1<CLOCK>'))
ONE_SIDED_DOC['MOMBOT_TIME_KEYS'] = 'Mombot\'s time command sends the wall-clock time over sub-space ("Current system time - 6:19:53 PM"): the time in the keys is replaced by <CLOCK> (the two sessions run side by side, a second apart)'
ONE_SIDED_DOC['MOMBOT_RANDOM_HINT'] ='Mombot\'s help ends with a hint it picks at random (getrnd over 12 hints, commands/general/help): the hint lines are replaced by <HINT_TIP>'


@case('bot-base', 'mombot_running', mode='structural', timeout=900, norms=MOMBOT_NORMS,
      title='Mombot 4.7 first start, logged in with the name at the TWGS prompt: sub-space channel 2002 set first, bot name, startup (exit and re-enter, "is ACTIVE"), then the self commands help, status, time, holo')
def bot_mombot_running(x: Ctx):
    login_twgs_name(x)
    # a player who has no sub-space channel (0, as in the scenario) gets a random one from Mombot (getrnd, include/player
    # :setsschn): tune to a fixed channel first, as a corp would (game Computer > N > 4)
    c = x.c

    def channel():
        comp = rb'Computer command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? '
        sett = rb'Settings command \(\?=Help\) \[Q\] '
        c.send('C')
        c.expect_plain(comp, 10)
        c.send('N')
        c.expect_plain(sett, 10)
        c.send('4')
        c.expect_plain(rb'Tune to which sub-space channel\? \[\d+\] ', 10)
        c.send('2002\r')
        out = c.expect_plain(sett, 10)
        c.send('Q')
        c.expect_plain(comp, 10)
        c.send('Q')
        c.expect_plain(L_CMD, 10)
        return to_text(out)
    x.s.run('subspace_channel', channel)
    x.s.run('load', x.load, 'mombot\\mombot')
    x.drive('startup', [A(rb"name of the bot\? \(one word, no spaces\)\s*> $", 'mombot\r')], limit=300, stall=90, quiet_end=30)
    x.mark('commands')
    for cmd in ('help', 'status', 'time', 'holo'):
        x.c.send('>')
        x.drive('prompt_%s' % cmd, [], until=rb'mombot>', limit=15, stall=15)
        x.c.send(cmd + '\r')
        x.drive('cmd_%s' % cmd, [], limit=40, quiet_end=8, stall=40)
    finish(x)


@case('bot-base', 'z-bot_commands', db_exact=True, mode='structural', roam=True, timeout=900, norms=ZMOTTO, sync_random=('RANDOM_MOTTO_ANNOUNCE',), one_sided=ZANNOUNCE,
      title='Zedbot after its startup: self-bot prompt (>) with help, help data, help movesys; then Wingman (second player, direct TWGS connection) sends "zed help" over subspace')
def bot_zbot_commands(x: Ctx):
    x.login()
    x.s.run('load', x.load, 'z-bot')
    x.drive('startup', [A(rb'Please enter your botname: > $', 'zed\r')], limit=240, stall=60, quiet_end=30)
    x.mark('commands')
    for cmd in ('>', 'help\r', 'help data\r', 'help movesys\r'):
        x.c.send(cmd)
        x.drive('cmd_%s' % (cmd.strip().replace('\r', '') or 'CR'), [], limit=30, quiet_end=6, stall=30)
    w = x.second_player('Wingman', 'wingpw')
    if w is not None:
        w.send("'")
        w.expect_plain(rb'Sub-space radio', 10)
        w.send('zed help\r')
        x.drive('wingman_help', [], limit=40, quiet_end=8, stall=40)
        x.s.facts['wingman_text'] = to_text(bytes(w.received[-1500:]))
        w.close()
    finish(x)


@case('bot-base', 'x_loadcmd', mode='structural', timeout=300, title='probe: the script command load, failed load first',
      files={'t_load.ts': b'load "_ck_equip_haggle_tracker"\r\nload "z-figmon"\r\nload "z-bot"\r\nhalt\r\n',
             't_load2.ts': b'load "z-figmon"\r\nload "z-bot"\r\nhalt\r\n'})
def x_loadcmd(x: Ctx):
    x.login()
    x.s.run('load_t1', x.load, 't_load')
    x.drive('after_t1', [A(rb'Please enter your botname: > $', 'zed\r')], limit=30, quiet_end=8)
    x.dump('mid')
    x.stop_all('stop1')
    x.s.run('load_t2', x.load, 't_load2')
    x.drive('after_t2', [A(rb'Please enter your botname: > $', 'zed\r')], limit=30, quiet_end=8)
    x.dump('mid2')
    x.stop_all()


# ---- exploratory probes (loads a script, records its first screens): used while writing the real cases ----------------
def _probe(scenario, script, pre=None, keys=None):
    def fn(x: Ctx):
        x.login()
        g = L_Game(x)
        for sec in (pre or []):
            x.s.run('pre_move_%d' % sec, g.move, sec)
        x.s.run('load', x.load, script)
        x.drive('first', [], limit=25, quiet_end=8.0, stall=20)
        for k in (keys or []):
            x.c.send(k)
            x.drive('key_%s' % k.strip().replace('\r', 'CR') or 'CR', [], limit=15, quiet_end=5.0, stall=15)
        x.stop_all()
    return fn


def L_Game(x):
    import livelib
    return livelib.Game(x.s)


PROBES = [('trader', '2_WorldTrade', None, ['P', '?', '+', 'h']), ('trader', '2_WorldTrade_M', None, ['M', '?']),
          ('evil-sst', '2_SST', None, ['T', '0\r', 'H']), ('evil-sst', '2_WorldSSM', None, ['S', '?']),
          ('bot-base', 'z-login', None, ['G', 'G']), ('bot-base', 'z-bot', None, ['zed\r'])]
for _sc, _sn, _pre, _keys in PROBES:
    CASES['%s/x_%s' % (_sc, _sn.replace('\\', '_'))] = Case(_sc, 'x_' + _sn.replace('\\', '_'), _probe(_sc, _sn.replace('_M',''), _pre, _keys), mode='structural',
                                                          title='probe ' + _sn, timeout=300)


# =====================================================================================================================
# hostile (Hunter One in sector 239, 10 photons, 5,000 fighters; alien trader in 303, 150 enemy fighters in 435, enemy player Target One in 777)
# Scripts come from corpus/scripts/twxs27 (not part of the staged tree): they are written into the proxy's scripts directory per case.
# =====================================================================================================================
CORPUS = Path(__file__).resolve().parents[2] / 'corpus' / 'scripts'


def corpus_files(pack: str, *names: str) -> dict:
    """{published name: bytes} of scripts of a corpus pack (read on the host by the orchestrator; empty where the corpus is absent)."""
    out = {}
    for n in names:
        f = CORPUS / pack / n
        if f.is_file():
            out[n] = f.read_bytes()
    return out


TWXS = lambda *n: corpus_files('twxs27', *n)      # noqa: E731


@case('hostile', 'dny_quick_foton', db_exact=True, mode='exact', timeout=400, files=TWXS('dny_quick_foton.ts'),
      title='twxs27 dny_quick_foton (photon script) from the command prompt: every corpus photon script wants a Citadel/planet prompt and Hunter One has none, so it must refuse and halt the same way')
def hostile_foton(x: Ctx):
    x.login()
    x.mark('script_start')
    x.s.run('load', x.load, 'dny_quick_foton')
    x.drive('run', [], limit=40, quiet_end=8, stall=30)
    finish(x)


@case('hostile', 'Rin_burst_and_retreat', db_exact=True, mode='structural', timeout=600, files=TWXS('Rin_burst_and_retreat.ts'),
      title='twxs27 Rin_burst_and_retreat: from 239 burst into 435 (150 enemy fighters), attack wave 400, deploy 10 fighters, retreat')
def hostile_burst(x: Ctx):
    x.login()
    x.s.run('load', x.load, 'Rin_burst_and_retreat')
    x.mark('script_start')
    x.drive('run', [A(rb'Deploy how many figs in sector\?\s*> $', '10\r'), A(rb'\(d, o, t\)\s*(> )?$', 'd'),
                    A(rb'Attack with how many fighters\?\s*> $', '400\r'), A(rb'Deploy mines\?\s*(> )?$', 'n'),
                    A(rb'citadel prompt\)\s*(> )?$', 'n'),
                    A(rb'MIGHT get photoned!\s*$', '+'),
                    A(rb'\(0 to reset\)\s*> $', '435\r')],
            until=rb'sector 435 secured', limit=120, stall=45, quiet_end=30)
    finish(x)


@case('hostile', 'dny_killfig', db_exact=True, mode='structural', timeout=600, files=TWXS('dny_killfig.ts'),
      title='twxs27 dny_killfig against the alien trader sector 303 (M303, attack with 10 fighters, retreat, density scan)')
def hostile_killfig(x: Ctx):
    x.login()
    x.s.run('load', x.load, 'dny_killfig')
    x.mark('script_start')
    x.drive('run', [A(rb'Hit which sector\?\s*> $', '303\r'), A(rb'default = 10\)\?\s*> $', '10\r')], limit=120, stall=45, quiet_end=25)
    finish(x)


@case('hostile', 'dny_target', db_exact=True, mode='structural', timeout=600, files=TWXS('dny_target.ts'),
      title='twxs27 dny_target (attack script) on the enemy player Target One in 777: 10 fighters, one wave, retreat')
def hostile_target(x: Ctx):
    x.login()
    g = game(x)
    x.s.run('move_777', g.move, 777)
    x.s.run('load', x.load, 'dny_target')
    x.mark('script_start')
    x.drive('run', [A(rb'Target \(case sensitive\):\s*> $', 'Target One\r'), A(rb'Number of figs to attack with:\s*> $', '10\r'),
                    A(rb'Maximum number of attack waves:\s*> $', '1\r')], limit=120, stall=45, quiet_end=25)
    finish(x)


@case('hostile', 'dny_target_dollar', db_exact=True, mode='structural', timeout=600, files=TWXS('dny_target.ts'),
      title='twxs27 dny_target left at its open Target getInput prompt, then a lone $ typed: both proxies end the script (the key is input, not the terminal menu)')
def hostile_target_dollar(x: Ctx):
    x.login()
    g = game(x)
    x.s.run('move_777', g.move, 777)
    x.s.run('load', x.load, 'dny_target')
    x.mark('script_start')
    x.drive('run', [], until=rb'Target \(case sensitive\):\s*> ', limit=60, stall=40)
    x.settle(3.0)
    x.mark('before_dollar')
    x.s.run('dollar', lambda: (x.c.send('$'), x.settle(8.0))[1])
    x.mark('after_dollar')
    finish(x)


@case('hostile', 'Al_Surround_Photon_2', db_exact=True, mode='structural', timeout=600, files=TWXS('Al_Surround_Photon_2.cts'),
      title='twxs27 Al_Surround_Photon_2 (DU Surround Photon, compiled): surround sector ON, start; it holo scans, visits 303/435/777 (fights the 150 fighters in 435), drops a fighter in each, returns and waits as the photon script')
def hostile_surround_photon(x: Ctx):
    x.login()
    x.s.run('load', x.load, 'Al_Surround_Photon_2')
    x.mark('script_start')
    x.drive('run', [A(rb'Surround Sector\s+No\b.*?> $', '2'), A(rb'Surround Sector\s+Yes\b.*?> $', 'S')],
            until=rb'Running photon script at my location', limit=150, stall=60, quiet_end=30)
    finish(x)


@case('hostile', '2_Ping', db_exact=True, mode='structural', timeout=600,
      title='Pack2 2_Ping (attack script) from 777 against Target One, safe pings: the first ping on GO, then one more on the trigger text "PING 1" typed into the subspace radio')
def hostile_ping(x: Ctx):
    x.login()
    g = game(x)
    x.s.run('move_777', g.move, 777)
    x.s.run('load', x.load, '2_Ping')
    settings_menu(x, rb'Ping Settings:')
    menu_key(x, 'T', 'Target One', 'set_target')
    x.mark('script_start')
    x.c.send('G')
    x.drive('first_ping', [], limit=60, stall=45, quiet_end=15)

    def trigger():
        x.c.send("'")
        x.c.expect_plain(rb'Sub-space radio', 10)
        x.c.send('PING 1\r')
        return to_text(x.c.expect_plain(rb'Message sent on sub-space channel|Command \[TL=[^\]]*\]:\[\d+\] \(\?=Help\)\? : $', 15))
    x.s.run('trigger_ping', trigger)
    x.drive('second_ping', [], limit=60, stall=45, quiet_end=15)
    finish(x)


@case('hostile', 'Al_Quick_Kill_2', db_exact=True, mode='structural', timeout=600, files=TWXS('Al_Quick_Kill_2.cts'),
      title='twxs27 Al_Quick_Kill_2 (DU Quick Kill, compiled) started in 303 next to the alien trader: Kill on Sight ON, target ALL; it reads ship/ranking data, announces on subspace and waits (it does not attack the alien: both proxies must agree on that)')
def hostile_quick_kill(x: Ctx):
    x.login()
    g = game(x)
    x.s.run('move_303', g.move, 303)
    x.s.run('load', x.load, 'Al_Quick_Kill_2')
    x.mark('script_start')
    x.drive('run', [A(rb'Kill on Sight\s+No\b.*?> $', '3'), A(rb'Kill on Sight\s+Yes\b.*?> $', 'S')],
            until=rb'Targeting ALL with', limit=90, stall=45, quiet_end=25)
    finish(x)
