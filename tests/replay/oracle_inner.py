#!/usr/bin/env python3
"""ONE replay of a recorded session through the original TWXP, all in one container (no docker network).

Runs inside a `twx/twx-original-pinned` container started by oracle_par.py (as root, CAP_NET_ADMIN):

    drive.py (terminal)  --10.77.0.10:2300-->  TWXP.exe (Wine)  --gameserver:23-->  fake_server.py

10.77.0.10 is an alias on `lo` and `gameserver` is that address in /etc/hosts (docker --add-host), so the
proxy sees the terminal coming from 10.77.0.10 exactly as in the compose lab (tests/replay/lab.py) and the
welcome banner is byte-identical, while any number of these containers can run side by side: every one has
its own network namespace. Same trick as port_lab.py does for twxpd.

The container is fresh for every replay (the compose lab restarted the oracle, which re-creates its program
dir and database in the same way). Outputs in --out (the host dir mounted at /out) have the lab's names:
term.recv.raw p2s.raw oracle-data/{data,logs,...} script-list.txt var-dump.txt drive-result.json fake-result.json,
plus inner-result.json {"status": "ok"|"oracle-not-ready"|..., "ready_s", "total_s"}.
"""
import argparse
import fcntl
import json
import os
import shutil
import signal
import socket
import struct
import subprocess
import sys
import time
from pathlib import Path

REPO = Path('/repo')
HERE = REPO / 'tests' / 'replay'
ALIAS_IP = '10.77.0.10'
LISTEN_PORT = 2300
WINDIR = Path('/wine/drive_c/TWX27')


def add_alias(ip):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    def req(name, addr):
        return struct.pack('16sH2s4s8s', name, socket.AF_INET, b'\0\0', socket.inet_aton(addr), b'\0' * 8)
    fcntl.ioctl(s, 0x8916, req(b'lo:7', ip))                   # SIOCSIFADDR
    fcntl.ioctl(s, 0x891c, req(b'lo:7', '255.255.255.255'))    # SIOCSIFNETMASK


def chown_tree(out, spec):
    uid, gid = (int(x) for x in spec.split(':'))
    for root, dirs, files in os.walk(out):
        for n in dirs + files:
            try:
                os.lchown(os.path.join(root, n), uid, gid)
            except OSError:
                pass
    os.lchown(out, uid, gid)


MARKER = '/tmp/.scn-marker'


def stage(stage_dir, scripts):
    """Scripts for the replay: an optional whole tree (scenario sessions: tests/harness/stage_scripts.sh output) copied
    over the Scripts dir first, then the listed files under their base names. With a tree, a marker is touched
    afterwards so collect_files() can tell what the run itself wrote."""
    if stage_dir:
        shutil.copytree(stage_dir, WINDIR / 'Scripts', dirs_exist_ok=True)
    for s in scripts:
        shutil.copy(REPO / s, WINDIR / 'Scripts' / os.path.basename(s))
    if stage_dir:
        Path(MARKER).touch()
        time.sleep(1.1)       # mtime granularity: whatever the run writes is strictly newer than the marker


def collect_files(dst):
    """Files the run wrote in the program dir (newer than the stage marker), data/ logs/ and compiled .cts excluded.
    Stored under dst with Scripts/ renamed scripts/ (the port's program dir uses that name). Returns the names."""
    r = subprocess.run(['find', '.', '-type', 'f', '-newer', MARKER, '!', '-name', '*.cts', '!', '-path', './data/*',
                        '!', '-path', './logs/*'], cwd=str(WINDIR), stdout=subprocess.PIPE, text=True)
    got = []
    for rel in sorted(x.strip()[2:] for x in r.stdout.split('\n') if x.strip()):
        parts = rel.split('/')
        if parts[0] == 'Scripts':
            parts[0] = 'scripts'
        out = Path(dst).joinpath(*parts)
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(WINDIR / rel, out)
        got.append('/'.join(parts))
    return got


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--srv', required=True)
    ap.add_argument('--term', required=True)
    ap.add_argument('--out', default='/out')
    ap.add_argument('--inject')
    ap.add_argument('--script', action='append', default=[])
    ap.add_argument('--stage', help='scenario sessions: a script tree copied over Scripts/ before --script files')
    ap.add_argument('--collect-files', action='store_true', help='copy files the run wrote to OUT/files/ (scenario sessions)')
    ap.add_argument('--stall-timeout', type=float, help='fake server --stall-timeout (default: the fake server\'s)')
    ap.add_argument('--reply-delay-ms', type=float, default=0.0, help='fake server --reply-delay-ms (scenario sessions)')
    ap.add_argument('--policy', default='coalesce')
    ap.add_argument('--gap-ms', type=float, default=0.0)
    ap.add_argument('--hold-event', type=int)
    ap.add_argument('--hold-ms', type=float, default=0.0)
    ap.add_argument('--key-timeout', type=float, default=60.0)
    ap.add_argument('--ready-timeout', type=float, default=150.0)
    ap.add_argument('--chown')
    a = ap.parse_args()
    out = Path(a.out)
    res = {'status': 'ok'}
    t0 = time.time()
    add_alias(ALIAS_IP)
    log = open(out / 'inner.log', 'w')

    fcmd = [sys.executable, '-u', str(HERE / 'fake_server.py'), '--listen', '0.0.0.0:23', '--recording', a.srv,
            '--out', str(out), '--policy', a.policy, '--gap-ms', str(a.gap_ms), '--once']
    if a.hold_event is not None:
        fcmd += ['--hold-event', str(a.hold_event), '--hold-ms', str(a.hold_ms)]
    if a.stall_timeout:
        fcmd += ['--stall-timeout', str(a.stall_timeout)]
    if a.reply_delay_ms:
        fcmd += ['--reply-delay-ms', str(a.reply_delay_ms)]
    fake = subprocess.Popen(fcmd, stdout=log, stderr=subprocess.STDOUT)
    ent = subprocess.Popen(['twx-oracle-entrypoint'], stdout=open('/tmp/oracle-entrypoint.log', 'w'),
                           stderr=subprocess.STDOUT)
    ready = Path('/work/out/.ready')
    while not ready.exists():
        if ent.poll() is not None:
            res['status'] = 'oracle-not-ready'          # provisioning flaked / TWXP died: the caller may retry
            break
        if time.time() - t0 > a.ready_timeout:
            res['status'] = 'oracle-not-ready'
            break
        time.sleep(0.25)
    res['ready_s'] = round(time.time() - t0, 1)
    if res['status'] == 'ok':
        stage(a.stage, a.script)
        dcmd = [sys.executable, '-u', str(HERE / 'drive.py'), '--host', ALIAS_IP, '--port', str(LISTEN_PORT),
                '--keys', a.term, '--out', str(out), '--key-timeout', str(a.key_timeout)]
        if a.inject:
            dcmd += ['--inject', a.inject]
        r = subprocess.run(dcmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (out / 'drive.log').write_text(r.stdout)
        for _ in range(40):
            if (out / 'fake-result.json').exists():
                break
            time.sleep(0.25)
        subprocess.run(['twx-copy-data', str(out / 'oracle-data')], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if a.collect_files:
            res['files'] = collect_files(out / 'files')
    else:
        for f in ('provision-failure.png', 'twxp-wine.log', 'xvfb.log'):
            if Path('/work/out', f).exists():
                shutil.copy('/work/out/' + f, out / f)
        shutil.copy('/tmp/oracle-entrypoint.log', out / 'entrypoint.log')
    res['total_s'] = round(time.time() - t0, 1)
    (out / 'inner-result.json').write_text(json.dumps(res))
    if ent.poll() is None:
        ent.send_signal(signal.SIGTERM)
        try:
            ent.wait(timeout=8)
        except subprocess.TimeoutExpired:
            ent.kill()
    fake.terminate()
    if a.chown:
        chown_tree(out, a.chown)
    return 0


if __name__ == '__main__':
    sys.exit(main())
