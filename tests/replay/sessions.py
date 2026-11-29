"""The replay sessions: one table shared by recording, golden generation and the tests.

Fixture layout (fixtures/golden/replay/<dir>/):
    server.srv.jsonl      INPUT  recorded server conversation (tap output)
    terminal.term.jsonl   INPUT  recorded terminal keys + sync anchors
    inject.json           INPUT  (optional) menu interactions run at the end (T6)
    scripts.txt           INPUT  scripts to stage, one repo-relative path per line (corpus/scripts/... or tests/replay/scripts/...)
    expected/             oracle output (clock pinned, chunk policy coalesce)
"""
from __future__ import annotations

import json
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
FIXTURES = REPO / 'fixtures' / 'golden' / 'replay'
INJECT = REPO / 'tests' / 'replay' / 'inject'

CLOCK = '2026-03-14 12:00:00'      # pinned wall clock (local time of the container = UTC)
POLICY = 'coalesce'

S27 = 'corpus/scripts/twxs27/'

# dir: fixture directory; rec: recording name under out/replay/rec (record_session.py scenario = rec[5:])
SESSIONS = {
    'new-player': dict(rec='sess-new', inject=None, scripts=[],
                       covers='brand-new player: login, look around, 4 moves, port report, course plot, CIM'),
    'returning-player': dict(rec='sess-return', inject=None, scripts=[],
                             covers='returning player (continues sess-new on the same TWGS state): login, 3 moves, plot to 250'),
    'script-ls_CLV': dict(rec='sess-clv', inject='t6-clv.json', scripts=[S27 + 'ls_CLV.ts'],
                          covers='T6: ls_CLV (^Q/ + clvq parse, text-out trigger); then $ s i and $ s v (146 KB variable dump)'),
    'script-dny_quicklogs': dict(rec='sess-quicklogs', inject='t6-quicklogs.json', scripts=[S27 + 'dny_quicklogs.ts'],
                                 covers='T6: dny_quicklogs (cd, getWord of date, [Pause], quits computer; halts); then $ s i'),
    'script-ls_Ports': dict(rec='sess-ports', inject='t6-ports.json', scripts=[S27 + 'ls_Ports.ts'],
                            covers='T6: ls_Ports (getConsoleInput menu, ^RQ CIM update, port table over 1000 sectors); then $ s i'),
    'script-EP_ansi': dict(rec='sess-ansi', inject='t6-ansi.json', scripts=[S27 + 'EP_ansi.ts'],
                           covers='T6: EP_ansi (SGR, background colours, CP437 box drawing); then $ s i'),
    'menu-with-server-data': dict(rec='sess-menudata', inject=None, scripts=['tests/replay/scripts/rp_menudata.ts'],
                                  covers='proxy menu ($) open while server data arrives (4 s script timer sends `d`): the proxy re-wraps the read'),
}


def all_scripts():
    out = []
    for s in SESSIONS.values():
        for p in s['scripts']:
            if p not in out:
                out.append(p)
    return out


def inject_for(name):
    f = SESSIONS[name]['inject']
    return json.load(open(INJECT / f)) if f else None


def session_dir(name):
    return FIXTURES / name


def read_scripts(d):
    f = Path(d) / 'scripts.txt'
    return [l.strip() for l in f.read_text().splitlines() if l.strip()] if f.exists() else []


# expected-file name -> where the replay run (lab.replay_once outdir) leaves it
EXPECTED = {
    'term.recv.raw': 'term.recv.raw',
    'p2s.raw': 'p2s.raw',
    'test.xdb': 'oracle-data/data/test.xdb',
    'proxy.log': 'oracle-data/logs/*.log',
    'script-list.txt': 'script-list.txt',
    'var-dump.txt': 'var-dump.txt',
}
