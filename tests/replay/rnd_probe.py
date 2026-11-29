#!/usr/bin/env python3
"""getRnd probe: does the pinned clock pin a script's random draws, and does the port draw the same numbers?

  rnd_probe.py run [--n 3]        host side: N fresh originals (twx/twx-original-pinned, clock pinned) and N fresh
                                   linux twxpd (TWXP_FAKE_NOW pinned), each loads tests/replay/scripts/rp_rnd.ts (five
                                   getRnd 1 1000000) from the terminal menu; then the Delphi-LCG analysis below.

Analysis: Delphi's Random(Range) is the LCG  RandSeed := RandSeed * $08088405 + 1;  Result := (RandSeed * Range) shr 32
(32-bit unsigned). For each run the five draws are searched for a 32-bit seed that produces them; a hit shows the
generator IS that LCG and gives the seed (RandSeed before the first draw). The same seed is then fed to FPC's Random in
a two-line FPC program (twx/toolchain) to show what the port's RTL generator draws from it.
Output: out/replay-scn/rnd/ (one dir per run, analysis.json).
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
OUT = REPO / 'out' / 'replay-scn' / 'rnd'
CLOCK = '2026-03-14 12:00:00'
RND_RX = rb'RND (\d+) (\d+) (\d+) (\d+) (\d+)'
M = 0x08088405


def lcg_seed(draws, rng=1000000):
    """32-bit seeds s0 such that Delphi's Random(rng) from RandSeed=s0 gives draws (1-based values, as getRnd adds 1)."""
    v = [d - 1 for d in draws]
    lo = -(-(v[0] << 32) // rng)
    hi = -(-((v[0] + 1) << 32) // rng)
    inv = pow(M, -1, 1 << 32)
    hits = []
    for s1 in range(lo, hi):
        s, ok = s1, True
        for want in v[1:]:
            s = (s * M + 1) & 0xffffffff
            if (s * rng) >> 32 != want:
                ok = False
                break
        if ok:
            hits.append(((s1 - 1) * inv) & 0xffffffff)
    return hits


def delphi_draws(seed, n=5, rng=1000000):
    out, s = [], seed
    for _ in range(n):
        s = (s * M + 1) & 0xffffffff
        out.append(((s * rng) >> 32) + 1)
    return out


# ------------------------------------------------------------------------------------------- in the containers
def drive(host, port, out: Path):
    sys.path.insert(0, str(HERE.parent / 'harness'))
    from tnclient import TelnetClient
    c = TelnetClient(host, port)
    c.expect_plain(rb'Press \$ to activate terminal menu', 30)
    for k, pat in (('$', rb'Main> '), ('s', rb'Script> '), ('s', rb'Load Script> '), ('rp_rnd\r', RND_RX)):
        c.send(k)
        c.expect_plain(pat, 20)
    c.read_idle(1.0, 5)
    (out / 'term.recv.raw').write_bytes(bytes(c.raw_received))
    m = re.search(RND_RX, bytes(c.plain))
    c.close()
    return [int(x) for x in m.groups()]


def inner_oracle(a):
    sys.path.insert(0, '/repo/tests/replay')
    import oracle_inner as OI
    out = Path(a.out)
    OI.add_alias(OI.ALIAS_IP)
    ent = subprocess.Popen(['twx-oracle-entrypoint'], stdout=open(out / 'entrypoint.log', 'w'), stderr=subprocess.STDOUT)
    t0 = time.time()
    while not Path('/work/out/.ready').exists() and time.time() - t0 < 150 and ent.poll() is None:
        time.sleep(0.25)
    shutil.copy('/repo/tests/replay/scripts/rp_rnd.ts', OI.WINDIR / 'Scripts' / 'rp_rnd.ts')
    try:
        res = {'draws': drive(OI.ALIAS_IP, OI.LISTEN_PORT, out)}
    except Exception as e:      # noqa: BLE001
        res = {'error': repr(e)}
    (out / 'result.json').write_text(json.dumps(res))
    ent.terminate()
    OI.chown_tree(out, a.chown)


def inner_port(a):
    sys.path.insert(0, '/work/tests/replay')
    import port_lab as PL
    out = Path(a.out)
    prog = out / 'prog'
    (prog / 'scripts').mkdir(parents=True, exist_ok=True)
    shutil.copy('/work/tests/replay/scripts/rp_rnd.ts', prog / 'scripts' / 'rp_rnd.ts')
    PL.add_alias(PL.ALIAS_IP)
    env = dict(os.environ, TWXP_FAKE_NOW=CLOCK, TWXP_TEST_MODE='1', TZ='UTC')
    p = subprocess.Popen(['/work/out/bin/linux-x86_64/twxpd', '--dir', str(prog), '--db', 'test', '--create', '--server-host',
                          'gameserver', '--server-port', '23', '--listen-port', '2300', '--sectors', '1000',
                          '--accept-external', '--external-address', PL.EXTERNAL], env=env, cwd=str(prog),
                         stdout=open(out / 'twxpd.stdout', 'w'), stderr=open(out / 'twxpd.stderr', 'w'))
    t0 = time.time()
    while not PL.listening(2300) and time.time() - t0 < 30:
        time.sleep(0.1)
    try:
        res = {'draws': drive(PL.ALIAS_IP, 2300, out)}
    except Exception as e:      # noqa: BLE001
        res = {'error': repr(e)}
    (out / 'result.json').write_text(json.dumps(res))
    p.terminate()
    subprocess.run(['chown', '-R', a.chown, str(out)])


# ---------------------------------------------------------------------------------------------------- host
def fpc_draws(seeds):
    """FPC's RTL Random(1000000)+1, five times, from RandSeed = each seed (the port's generator, twx/toolchain)."""
    d = OUT / 'fpc'
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    src = ['program rndfpc;', 'var i, k: Integer;', 'const S: array[0..%d] of LongWord = (%s);' % (
        len(seeds) - 1, ', '.join('%d' % s for s in seeds)), 'begin', '  for k := 0 to High(S) do begin',
           '    RandSeed := S[k];', "    for i := 1 to 5 do Write(Random(1000000) + 1, ' ');", '    WriteLn;', '  end;',
           'end.']
    (d / 'rndfpc.pas').write_text('\n'.join(src) + '\n')
    rel = os.path.relpath(d, REPO)
    r = subprocess.run(['docker', 'run', '--rm', '--user', '%d:%d' % (os.getuid(), os.getgid()), '-e', 'HOME=/tmp/home',
                        '-v', '%s:/work' % REPO, '-w', '/work/' + rel, 'twx/toolchain', 'sh', '-c',
                        'fpc -iV && fpc -O1 rndfpc.pas >/dev/null && ./rndfpc'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    lines = r.stdout.strip().splitlines()
    return lines[0], [[int(x) for x in l.split()] for l in lines[1:]]


def cmd_run(a):
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    runs = {'oracle': [], 'port': []}
    uid = '%d:%d' % (os.getuid(), os.getgid())
    for i in range(a.n):
        d = OUT / ('oracle-%d' % i)
        d.mkdir()
        subprocess.run(['docker', 'run', '--rm', '--name', 'twxpar-rnd-orc-%d-%d' % (os.getpid(), i), '--cap-add', 'NET_ADMIN',
                        '--hostname', 'oracle', '--add-host', 'gameserver:10.77.0.10', '-v', '%s:/repo:ro' % REPO,
                        '-v', '%s:/corpus:ro' % (REPO / 'corpus'), '-v', '%s:/out' % d, '-e', 'TWX_BUILD=2.7.00a',
                        '-e', 'TWX_DB=test', '-e', 'TWX_SERVER_HOST=gameserver', '-e', 'TWX_SERVER_PORT=23',
                        '-e', 'TWX_LISTEN_PORT=2300', '-e', 'TWX_SECTORS=1000', '-e', 'TWX_KEEP_DATA=0',
                        '-e', 'REPLAY_FAKETIME=%s' % CLOCK, 'twx/twx-original-pinned', 'python3', '-u',
                        '/repo/tests/replay/rnd_probe.py', 'inner-oracle', '--out', '/out', '--chown', uid],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        runs['oracle'].append(json.loads((d / 'result.json').read_text()))
        d = OUT / ('port-%d' % i)
        d.mkdir()
        subprocess.run(['docker', 'run', '--rm', '--name', 'twxpar-rnd-port-%d-%d' % (os.getpid(), i), '--cap-add', 'NET_ADMIN',
                        '--add-host', 'gameserver:10.77.0.10', '-v', '%s:/work' % REPO, '-w', '/work', '-e', 'HOME=/tmp/home',
                        'twx/toolchain', 'python3', '-u', '/work/tests/replay/rnd_probe.py', 'inner-port',
                        '--out', '/work/' + os.path.relpath(d, REPO), '--chown', uid],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        runs['port'].append(json.loads((d / 'result.json').read_text()))
    ana = {'clock': CLOCK, 'runs': runs, 'lcg': {}}
    seeds = []
    for side in ('oracle', 'port'):
        for i, r in enumerate(runs[side]):
            if 'draws' not in r:
                print('%s run %d: %s' % (side, i, r))
                continue
            hits = lcg_seed(r['draws'])
            ana['lcg']['%s-%d' % (side, i)] = hits
            print('%-6s run %d: draws %s   Delphi LCG seed(s): %s' % (side, i, r['draws'], ['0x%08x' % h for h in hits] or 'NONE (not the Delphi LCG)'))
            if side == 'oracle' and hits:
                seeds.append(hits[0])
    if seeds:
        ver, fpc = fpc_draws(seeds)
        ana['fpc_version'] = ver
        ana['same_seed'] = []
        print('\nsame seed, both generators (FPC %s RTL Random vs the Delphi LCG):' % ver)
        for s, f in zip(seeds, fpc):
            dl = delphi_draws(s)
            ana['same_seed'].append({'seed': s, 'delphi': dl, 'fpc': f})
            print('  seed 0x%08x  Delphi %s  FPC %s  %s' % (s, dl, f, 'SAME' if dl == f else 'DIFFERENT'))
    (OUT / 'analysis.json').write_text(json.dumps(ana, indent=1))
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    p = sub.add_parser('run')
    p.add_argument('--n', type=int, default=3)
    for k in ('inner-oracle', 'inner-port'):
        p = sub.add_parser(k)
        p.add_argument('--out', required=True)
        p.add_argument('--chown', required=True)
    a = ap.parse_args()
    if a.cmd == 'run':
        return cmd_run(a)
    (inner_oracle if a.cmd == 'inner-oracle' else inner_port)(a)
    return 0


if __name__ == '__main__':
    sys.exit(main())
