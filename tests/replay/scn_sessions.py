"""Scenario script sessions for the replay tests: the live scenario cases (tests/harness/script_cases.py) recorded
once against the real TWGS through the original, then replayed byte for byte (tests/replay/README.md, "Scenario
script sessions").

Fixture layout (fixtures/golden/replay/scenario/<session>/), a NESTED fixture set with its own MANIFEST.tsv,
replay.json and README.md (the top-level set and its MANIFEST.tsv are not touched by it):
    server.srv.jsonl      INPUT  recorded server conversation (tap output)
    terminal.term.jsonl   INPUT  recorded terminal keys + sync anchors (the case's own keys, typed by the harness)
    scripts.txt           INPUT  case files: repo-relative scripts copied into the Scripts dir after the stage tree
    session.json          INPUT  case key, TWGS scenario, stored login, stage tree (name + sha256 of its file list)
    expected/             oracle output (clock pinned, chunk policy coalesce); expected/files/ = files the scripts wrote

Host side and in-container code import this module (stdlib only). It reads tests/harness/script_cases.py for the
case metadata (players, case files); nothing in tests/harness is changed.
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
FIXTURES = REPO / 'fixtures' / 'golden' / 'replay' / 'scenario'
OUT = Path(os.environ.get('REPLAY_SCN_OUT') or (REPO / 'out' / 'replay-scn')).resolve()
STAGE = OUT / 'stage'                 # tests/harness/stage_scripts.sh output (the scenario tests' script tree)
STAGE_NAME = 'scenario-stage'         # session.json "stage": the tree tests/harness/stage_scripts.sh builds from corpus/
CLOCK = '2026-03-14 12:00:00'         # same pin as the top-level set (recording AND replay run with it)
PREFIX = 'scn-'
# The fake server answers every gate 20 ms after it opened (fake_server.py "REPLY LATENCY") instead of at once: a script
# that sends and then halts races "Script terminated" against the reply in the original (the top-level dny_quicklogs
# session has the same race and a 20 ms reply_hold for that one reply); live TWGS answers after milliseconds too.
REPLY_DELAY_MS = 20.0
# fake-server --stall-timeout per case (default 30 s): pro_ZTM4 waits on its own 45 s delay trigger (`setDelayTrigger
# broadCast :broadcast 45000`, pro_ZTM4.ts:801) before it sends its final sub-space broadcast
STALL_TIMEOUT = {'explorer/pro_ZTM4': 120, 'explorer/1_ZTM': 300}
# terminal-driver --key-timeout per case (default 60 s): pro_ZTM4's whole ZTM run plus that 45 s timer lies between two
# keys; 1_ZTM's ZTM run (448 s live, until its output stalled for 120 s) lies between its start and the stop key
KEY_TIMEOUT = {'explorer/pro_ZTM4': 400, 'explorer/1_ZTM': 1200}

# Ports-side expectations that are known to fail (finding reported in the session's README section); the port run
# still runs them, prints them loudly as KNOWN-FAILING, and keeps the exit status for every other session.
KNOWN_FAILING_PORT: dict[str, str] = {}


def _harness():
    p = str(REPO / 'tests' / 'harness')
    if p not in sys.path:
        sys.path.insert(0, p)
    import script_cases as SC   # noqa: E402
    return SC


def session_name(case_key: str) -> str:
    """'explorer/1_ZTM' -> 'scn-explorer-1_ZTM'"""
    return PREFIX + case_key.replace('/', '-').replace('\\', '_')


def cases() -> dict:
    """{session name: case key} for every live scenario case (exploratory x_ probes left out)."""
    SC = _harness()
    return {session_name(k): k for k, c in SC.CASES.items() if not c.name.startswith('x_')}


def case_files(case_key: str) -> list[str]:
    """The case's extra files as repo-relative paths (they must be corpus files: their bytes are checked)."""
    SC = _harness()
    c = SC.CASES[case_key]
    out = []
    for name, data in c.files.items():
        hit = None
        for p in sorted((REPO / 'corpus' / 'scripts').rglob(os.path.basename(name))):
            if p.is_file() and p.read_bytes() == data:
                hit = p
                break
        if hit is None:
            raise ValueError('%s: case file %s is not a corpus file (inline content is not supported)' % (case_key, name))
        out.append(os.path.relpath(hit, REPO))
    return out


def login(case_key: str) -> dict:
    """Stored login of the case's player, as scriptstack.Stack hands it to both proxies."""
    SC = _harness()
    c = SC.CASES[case_key]
    cr = SC.creds(c.scenario, c.use_login)
    return {'name': cr['name'], 'password': cr['password'], 'game': cr.get('game', 'A'),
            'use_login': bool(cr.get('use_login')), 'login_script': cr.get('login_script', '')}


def oracle_env(lg: dict) -> dict:
    """docker -e for the original's provisioning (twx-oracle-entrypoint / twx-provision)."""
    return {'TWX_LOGIN_NAME': lg['name'], 'TWX_LOGIN_PASSWORD': lg['password'], 'TWX_LOGIN_GAME': lg['game'],
            'TWX_USE_LOGIN': '1' if lg.get('use_login') else '0', 'TWX_LOGIN_SCRIPT': lg.get('login_script', '')}


def port_args(lg: dict) -> list[str]:
    """twxpd arguments for the same stored login (docker/twx-port/twx-port-entrypoint)."""
    a = ['--login-name', lg['name'], '--password', lg['password'], '--game', lg['game']]
    if lg.get('use_login'):
        a.append('--use-login')
    if lg.get('login_script'):
        a += ['--login-script', lg['login_script']]
    return a


def tree_sha256(d: Path) -> str:
    """sha256 over (relative path, file sha256) of every file under d, sorted: detects a corpus/stage change."""
    h = hashlib.sha256()
    for p in sorted(x for x in Path(d).rglob('*') if x.is_file()):
        h.update(('%s\0%s\n' % (p.relative_to(d).as_posix(), hashlib.sha256(p.read_bytes()).hexdigest())).encode())
    return h.hexdigest()


def build_stage(dst: Path = STAGE) -> str:
    """(Re)build the scenario script tree with tests/harness/stage_scripts.sh (read only use); returns its sha256."""
    # built next to dst and swapped in only when it differs: a run that is copying dst at this moment is never disturbed
    import shutil
    dst.parent.mkdir(parents=True, exist_ok=True)
    new = dst.parent / ('%s.new-%d' % (dst.name, os.getpid()))
    subprocess.run([str(REPO / 'tests' / 'harness' / 'stage_scripts.sh'), str(new)], check=True,
                   stdout=subprocess.DEVNULL, cwd=REPO)
    sha = tree_sha256(new)
    if dst.is_dir() and tree_sha256(dst) == sha:
        shutil.rmtree(new)
    else:
        old = dst.parent / ('%s.old-%d' % (dst.name, os.getpid()))
        if dst.exists():
            dst.rename(old)
        new.rename(dst)
        shutil.rmtree(old, ignore_errors=True)
    return sha


def session_meta(case_key: str, stage_sha: str) -> dict:
    SC = _harness()
    c = SC.CASES[case_key]
    return {'case': case_key, 'scenario': c.scenario, 'title': c.title, 'login': login(case_key),
            'stage': STAGE_NAME, 'stage_sha256': stage_sha, 'reply_delay_ms': REPLY_DELAY_MS,
            **({'stall_timeout': STALL_TIMEOUT[case_key]} if case_key in STALL_TIMEOUT else {}),
            **({'key_timeout': KEY_TIMEOUT[case_key]} if case_key in KEY_TIMEOUT else {})}


def load_session(d: Path) -> dict | None:
    f = Path(d) / 'session.json'
    return json.loads(f.read_text()) if f.exists() else None
