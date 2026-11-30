#!/usr/bin/env python3
"""T4 through the GUI program: every 2.7.00a settings file of fixtures/golden/t4 (read only) is
loaded by the GUI program at start-up and saved again on exit; the bytes must be identical
(docs/port-plan.md T4: "load, save, reload: round-trip identical").

    python3 tests/gui/t4_gui.py [--out test-results/phase4/t4-gui]      (host; docker)

Per file, in one twxg/gui-test container (Xvfb, openbox, stalonetray), the Qt6 build:
  fresh program dir (binary, twxp.dll, empty data/, the golden copied to TWX2401.dat); when the
  file records a script argument (TModGUI.CmdLine, e.g. `foo.ts`), the program is started with
  that argument, as the original was, and a one-line script (`halt`) of that name is staged so
  the load succeeds; the program shows its Setup form (no database), and is left through the tray
  menu's Exit (the original's save point); the saved TWX2401.dat is compared with the golden.
The 2.6.21a files (TWX27.dat) are not used: the 2.7 program never reads that name
(docs/decisions.md). The headless round trip of the same files is TestPersistence (make test).

One more file, not a golden: tests/traps/settings-garbage/TWX2401-garbage.dat, which the original
wrote itself and then refused at every start. The GUI program must start with it, name the skipped
property on stderr, and save a file without it on exit (docs/decisions.md 2026-11-29, owner).
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / 'tests' / 'lib'))
import slots  # noqa: E402  (host-wide limit on Xvfb containers)
T4 = REPO / 'fixtures' / 'golden' / 't4'
GARBAGE = 'tests/traps/settings-garbage/TWX2401-garbage.dat'
SKIPPED_LINE = '*** settings file TWX2401.dat: skipped TModGUI.StartupScripts.Strings'
BIN = 'out/bin/linux-x86_64/twxp-qt6'


def cmdline_of(data):
    """TModGUI.CmdLine from a TWX2401.dat (Delphi component stream: vaString = 6, len, bytes)"""
    i = data.find(b'\x07CmdLine')
    if i < 0:
        return ''
    j = i + 8
    if data[j] != 6:
        return ''
    n = data[j + 1]
    return data[j + 2:j + 2 + n].decode('latin-1')


def sh(*c):
    return subprocess.run(list(c), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True).stdout


def inner(out):
    out = Path(out)
    os.environ['DISPLAY'] = ':99'
    subprocess.Popen(['Xvfb', ':99', '-screen', '0', '1280x1024x24', '-nolisten', 'tcp'],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1)
    subprocess.Popen(['openbox'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.Popen(['stalonetray', '--geometry', '1x1+0+0', '-i', '24', '--kludges=force_icons_size'],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1)
    rows = {}
    files = []
    for line in (T4 / 'MANIFEST.tsv').read_text().splitlines()[1:]:
        rel = line.split('\t')[0]
        if rel.endswith('TWX2401.dat') and '/readback-' not in rel and '/gen2-' not in rel:
            files.append(rel)
    files.append(GARBAGE)
    for rel in files:
        gold = (REPO / rel if rel == GARBAGE else T4 / rel).read_bytes()
        name = rel.replace('/', '_')
        prog = Path('/tmp/prog')
        shutil.rmtree(prog, ignore_errors=True)
        (prog / 'data').mkdir(parents=True)
        (prog / 'scripts').mkdir()
        shutil.copy(REPO / BIN, prog / 'twxp')
        shutil.copy(REPO / 'Source/TWX27/TWXP.dll', prog / 'twxp.dll')
        (prog / 'TWX2401.dat').write_bytes(gold)
        os.utime(prog / 'TWX2401.dat', (0, 0))    # proves below that the program wrote it again
        args = cmdline_of(gold).split()
        if args:
            (prog / 'scripts' / args[0]).write_bytes(b'halt\r\n')
        env = dict(os.environ, TWXP_FAKE_NOW='2026-03-14 12:00:00', TWXP_TEST_MODE='1', NO_AT_BRIDGE='1')
        logf = open(out / (name + '.log'), 'w')
        p = subprocess.Popen(['./twxp'] + args, cwd=str(prog), env=env, stdout=logf, stderr=subprocess.STDOUT)
        # the Setup form shows (no database): the program is up
        up = False
        for _ in range(100):
            if sh('xdotool', 'search', '--onlyvisible', '--name', '^Setup$').strip():
                up = True
                break
            time.sleep(0.2)
        time.sleep(1)
        # tray menu > Exit (stalonetray at +0+0; mnemonic x)
        sh('xdotool', 'mousemove', '12', '12', 'click', '3')
        time.sleep(1)
        sh('xdotool', 'key', 'x')
        try:
            rc = p.wait(timeout=20)
        except subprocess.TimeoutExpired:
            sh('import', '-window', 'root', str(out / (name + '-stuck.png')))
            p.kill()
            rc = 'killed'
        got = (prog / 'TWX2401.dat').read_bytes() if (prog / 'TWX2401.dat').exists() else b''
        written = (prog / 'TWX2401.dat').exists() and os.stat(prog / 'TWX2401.dat').st_mtime > 0
        shutil.copy(prog / 'TWX2401.dat', out / (name + '.saved'))
        same = got == gold and written
        diff = '' if written else 'NOT WRITTEN by the program'
        if got != gold:
            k = next((i for i in range(min(len(got), len(gold))) if got[i] != gold[i]), min(len(got), len(gold)))
            diff = 'first difference at byte %d (golden %d bytes, saved %d)' % (k, len(gold), len(got))
        if rel == GARBAGE:
            said = SKIPPED_LINE in (out / (name + '.log')).read_text(errors='replace')
            same = up and said and written and rc == 0 and b'StartupScripts' not in got and b'TModGUI' in got
            diff = 'garbage list: started=%s said=%s saved without it=%s' % (up, said, written and b'StartupScripts' not in got)
        rows[rel] = {'args': args, 'rc': rc, 'written': written, 'identical': same, 'detail': diff}
        print('%s %-55s args=%s rc=%s written=%s %s' % ('PASS' if same else 'FAIL', rel, args, rc, written, diff),
              flush=True)
    (out / 'report.json').write_text(json.dumps(rows, indent=1))
    uid, gid = (int(x) for x in os.environ.get('HOST_IDS', '0:0').split(':'))
    for f in out.iterdir():
        os.lchown(f, uid, gid)
    os.lchown(out, uid, gid)
    return all(r['identical'] for r in rows.values())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default='test-results/phase4/t4-gui')
    ap.add_argument('--inner', action='store_true')
    a = ap.parse_args()
    if a.inner:
        sys.exit(0 if inner('/work/' + a.out) else 1)
    os.makedirs(a.out, exist_ok=True)
    with slots.slots(1, 'gui t4'):
        r = subprocess.run(['docker', 'run', '--rm', '--name', 'twxg-t4-%d' % os.getpid(), '-v', '%s:/work' % REPO,
                            '-w', '/work', '-e', 'HOST_IDS=%d:%d' % (os.getuid(), os.getgid()), 'twxg/gui-test',
                            'python3', '-u', '/work/tests/gui/t4_gui.py', '--inner', '--out', a.out])
    print('T4 through the GUI: %s -> %s' % ('PASS' if r.returncode == 0 else 'FAIL', a.out))
    sys.exit(r.returncode)


if __name__ == '__main__':
    main()
