#!/usr/bin/env python3
"""T3/T5/T6 replay goldens through the macOS GUI program on a runner (no Docker).

    replay_mac.py --gui out/bin/darwin-arm64/twxp --twxpd out/bin/darwin-arm64/twxpd \
                  --out out/replay-mac [--provision twxpd] [SESSION...]

Same contract and comparison as tests/gui/replay_gui.py (which provisions through the real Setup
form with xdotool, in Docker); the harness pieces (port_lab, drive.py, fake_server.py) are imported
or run as they are, nothing under fixtures/ or tests/ is written.

    drive.py (terminal) --10.77.0.10:2300--> twxp (GUI) --gameserver:23--> fake_server.py

Per session: fresh program dir (binary, twxp.dll, session scripts), pinned clock (TWXP_FAKE_NOW,
TWXP_TEST_MODE=1, TZ=UTC), a fresh process, provisioning, then the recorded terminal session and
the byte comparison with fixtures/golden/replay/<SESSION>/expected.
Provisioning: `--provision twxpd`  the program dir is created by the headless twxpd
(--create ... --accept-external, same core, same file formats) and stopped; the GUI then opens
the last database and listens, as the original does on a restart.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / 'tests' / 'replay'))
import port_lab as PL  # noqa: E402


def listening(port):
    if sys.platform.startswith('linux'):      # self-test in the Linux image
        return PL.listening(port)
    r = subprocess.run(['lsof', '-nP', '-iTCP:%d' % port, '-sTCP:LISTEN'], stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL, text=True)
    return 'LISTEN' in r.stdout


def stop(proc, wait=10):
    if proc.poll() is None:
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=wait)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def provision_twxpd(a, prog, out, env):
    """twxpd --create in the program dir, wait for the listener, stop it (state is written)"""
    args = [a.twxpd, '--dir', str(prog), '--db', 'test', '--create', '--server-host', 'gameserver',
            '--server-port', '23', '--listen-port', str(PL.LISTEN_PORT), '--sectors', '1000',
            '--accept-external', '--external-address', PL.EXTERNAL]
    perr = open(out / 'provision-twxpd.stderr', 'w')
    p = subprocess.Popen(args, stdout=open(out / 'provision-twxpd.stdout', 'w'), stderr=perr, env=env, cwd=str(prog))
    t0 = time.time()
    while not listening(PL.LISTEN_PORT):
        if p.poll() is not None or time.time() - t0 > 60:
            rc = p.poll()
            stop(p)
            perr.flush()
            print('    twxpd rc=%s stderr: %s' % (rc, (out / 'provision-twxpd.stderr').read_text(errors='replace')[-500:]), flush=True)
            return 'twxpd-did-not-listen'
        time.sleep(0.2)
    time.sleep(0.5)
    stop(p)
    for _ in range(50):          # the port is free again
        if not listening(PL.LISTEN_PORT):
            break
        time.sleep(0.2)
    return None


def run_session(a, name, s, outdir):
    out = outdir
    if out.exists():
        shutil.rmtree(out)
    prog = out / 'prog'
    for d in ('scripts', 'data', 'logs'):
        (prog / d).mkdir(parents=True)
    for sc in s['scripts']:
        shutil.copy(REPO / sc, prog / 'scripts' / os.path.basename(sc))
    exe = prog / 'twxp'
    shutil.copy(a.gui, exe)
    exe.chmod(0o755)
    shutil.copy(REPO / 'Source/TWX27/TWXP.dll', prog / 'twxp.dll')
    log = open(out / 'inner.log', 'w')
    res = {'program': 'twxp (GUI, %s)' % sys.platform, 'provision': a.provision}
    env = dict(os.environ, TWXP_FAKE_NOW=a.clock, TWXP_TEST_MODE='1', TZ='UTC')

    fcmd = [sys.executable, '-u', str(PL.HERE / 'fake_server.py'), '--listen', '0.0.0.0:23',
            '--recording', str(s['srv']), '--out', str(out), '--policy', 'coalesce', '--gap-ms', '0', '--once']
    hold = s.get('hold')
    if hold:
        fcmd += ['--hold-event', str(hold['event']), '--hold-ms', str(hold['ms'])]
    fake = subprocess.Popen(fcmd, stdout=log, stderr=subprocess.STDOUT)
    t0 = time.time()
    err = provision_twxpd(a, prog, out, env) if a.provision == 'twxpd' else 'unknown-provision'
    if err:
        res['status'] = err
    else:
        # drop what twxpd leaves that a GUI start would not see in the original's directory
        proxy = subprocess.Popen([str(exe)], stdout=open(out / 'twxp.stdout', 'w'), stderr=subprocess.STDOUT,
                                 env=env, cwd=str(prog))
        while not listening(PL.LISTEN_PORT):
            if proxy.poll() is not None or time.time() - t0 > a.start_timeout:
                res['status'] = 'proxy-did-not-listen'
                break
            time.sleep(0.1)
        res['ready_s'] = round(time.time() - t0, 2)
        if 'status' not in res:
            time.sleep(0.5)
            dcmd = [sys.executable, '-u', str(PL.HERE / 'drive.py'), '--host', PL.ALIAS_IP, '--port', str(PL.LISTEN_PORT),
                    '--keys', str(s['term']), '--out', str(out), '--key-timeout', str(a.key_timeout)]
            if s['inject']:
                dcmd += ['--inject', str(s['inject'])]
            r = subprocess.run(dcmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            (out / 'drive.log').write_text(r.stdout)
            for _ in range(80):
                if (out / 'fake-result.json').exists():
                    break
                time.sleep(0.25)
            dst = out / 'oracle-data'
            for d in ('data', 'logs'):
                if (prog / d).exists():
                    shutil.copytree(prog / d, dst / d)
            if (prog / 'twxp.cfg').exists():
                shutil.copy(prog / 'twxp.cfg', dst / 'twxp.cfg')
        stop(proxy)
        res['proxy_rc'] = proxy.returncode
    res['seconds'] = round(time.time() - t0, 1)
    stop(fake, 5)
    for k, f in (('fake', 'fake-result.json'), ('drive', 'drive-result.json')):
        p = out / f
        res[k] = json.loads(p.read_text()) if p.exists() else {'status': 'no-result'}
    if (out / 'twxp.stdout').exists():
        res['stdout_tail'] = (out / 'twxp.stdout').read_text(errors='replace')[-600:]
    (out / 'port-result.json').write_text(json.dumps(res, indent=1))
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--gui', required=True)
    ap.add_argument('--twxpd', required=True)
    ap.add_argument('--provision', default='twxpd', choices=['twxpd'])
    ap.add_argument('--fixtures', default=str(REPO / 'fixtures' / 'golden' / 'replay'))
    ap.add_argument('--clock', default=PL.DEFAULT_CLOCK)
    ap.add_argument('--key-timeout', type=float, default=60.0)
    ap.add_argument('--start-timeout', type=float, default=90.0)
    ap.add_argument('--out', default=str(REPO / 'out' / 'replay-mac'))
    ap.add_argument('sessions', nargs='*')
    a = ap.parse_args()
    a.dryrun_rec = None
    a.out = os.path.abspath(a.out)
    a.gui = os.path.abspath(a.gui)
    a.twxpd = os.path.abspath(a.twxpd)
    found = PL.find_sessions(a)
    if not found:
        print('no sessions found')
        return 1
    ok = True
    summary = {}
    for name, s in found:
        outdir = Path(a.out) / name
        res = run_session(a, name, s, outdir)
        rows = PL.compare(s, outdir)
        st = 'fake=%s drive=%s rc=%s %.1fs%s' % (res.get('fake', {}).get('status'), res.get('drive', {}).get('status'),
                                               res.get('proxy_rc'), res.get('seconds', 0),
                                               (' status=%s' % res['status']) if 'status' in res else '')
        good = bool(rows) and all(v.startswith('identical') for v in rows.values())
        ok = ok and good
        print('%s %-24s %s' % ('PASS' if good else 'FAIL', name, st), flush=True)
        for k, v in rows.items():
            print('    %-16s %s' % (k, v), flush=True)
        summary[name] = dict(result=res, compare=rows, passed=good)
    Path(a.out).mkdir(parents=True, exist_ok=True)
    (Path(a.out) / 'summary.json').write_text(json.dumps(summary, indent=1, default=str))
    print('GUI replay (macOS): %s' % ('ALL IDENTICAL' if ok else 'DIFFERENCES (see above)'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
