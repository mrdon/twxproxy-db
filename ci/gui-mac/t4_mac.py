#!/usr/bin/env python3
"""T4 through the macOS GUI program (counterpart of tests/gui/t4_gui.py, no Docker): every 2.7.00a
settings file of fixtures/golden/t4 (read only) is loaded at start-up and saved again on exit; the
bytes must be identical. Exit is a menu item driven through System Events (see QUIT below).

  t4_mac.py --gui out/bin/darwin-arm64/twxp --out out/t4-mac [--quit app|cmdq]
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
sys.path.insert(0, str(Path(__file__).resolve().parent))
import macapp  # noqa: E402
sys.path.insert(0, str(REPO / 'tests' / 'gui'))
import t4_gui  # noqa: E402  (cmdline_of, T4 path; importing runs nothing)


def osa(script):
    r = subprocess.run(['osascript', '-e', script], capture_output=True, text=True, timeout=30)
    return (r.stdout + r.stderr).strip()


def se(body):
    return osa('tell application "System Events" to tell process "twxp"\n%s\nend tell' % body)


def windows():
    r = se('set out to ""\nrepeat with w in windows\nset n to "?"\ntry\nset n to (name of w as string)\nend try\nset out to out & n & "|"\nend repeat\nreturn out')
    return [] if (not r or 'error' in r) else r.split('|')[:-1]


QUITS = {
    # Apple event "quit" to the bundle by name
    'event': 'return "n/a"',
    # the application menu's Quit/Exit item, by accessibility (never the Apple menu: its last item logs out)
    'app': 'delay 1\nrepeat with mbi in menu bar items of menu bar 1\nif (name of mbi as string) is not "Apple" then\ntry\nrepeat with mi in menu items of menu 1 of mbi\nset n to (name of mi as string)\nif n contains "Quit" or n contains "Exit" then\nclick mi\nreturn "clicked " & n\nend if\nend repeat\nend try\nend if\nend repeat\nreturn "no Quit/Exit item"',
    'cmdq': 'delay 1\nkeystroke "q" using command down',
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--gui', required=True)
    ap.add_argument('--app', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--quit', default='event', choices=list(QUITS))
    a = ap.parse_args()
    out = Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    T4 = t4_gui.T4
    files = []
    for line in (T4 / 'MANIFEST.tsv').read_text().splitlines()[1:]:
        rel = line.split('\t')[0]
        if rel.endswith('TWX2401.dat') and '/readback-' not in rel and '/gen2-' not in rel:
            files.append(rel)
    rows = {}
    for rel in files:
        gold = (T4 / rel).read_bytes()
        name = rel.replace('/', '_')
        prog = Path(os.environ.get('RUNNER_TEMP', '/tmp')) / 'prog-t4'
        shutil.rmtree(prog, ignore_errors=True)
        (prog / 'data').mkdir(parents=True)
        (prog / 'scripts').mkdir()
        shutil.copy(REPO / 'Source/TWX27/TWXP.dll', prog / 'twxp.dll')
        (prog / 'TWX2401.dat').write_bytes(gold)
        os.utime(prog / 'TWX2401.dat', (0, 0))
        args = t4_gui.cmdline_of(gold).split()
        if args:
            (prog / 'scripts' / args[0]).write_bytes(b'halt\r\n')
        env = dict(os.environ, TWXP_FAKE_NOW='2026-03-14 12:00:00', TWXP_TEST_MODE='1')
        p = macapp.launch(prog, a.app, {'TWXP_FAKE_NOW': '2026-03-14 12:00:00', 'TWXP_TEST_MODE': '1'}, name, out, args)
        t0 = time.time()
        while 'Setup' not in windows() and time.time() - t0 < 25:
            time.sleep(0.4)
        time.sleep(1)
        up = 'Setup' in windows()
        macapp.activate()
        if a.quit == 'event':
            q = osa('tell application "TWX Proxy DB" to quit')
        else:
            q = se(QUITS[a.quit])
        if p.wait(20):
            rc = 'exited'
        else:
            subprocess.run(['screencapture', '-x', str(out / (name + '-stuck.png'))])
            p.kill()
            rc = 'killed'
        got = (prog / 'TWX2401.dat').read_bytes() if (prog / 'TWX2401.dat').exists() else b''
        written = (prog / 'TWX2401.dat').exists() and os.stat(prog / 'TWX2401.dat').st_mtime > 0
        same = got == gold and written
        diff = '' if written else 'NOT WRITTEN by the program'
        if got != gold:
            k = next((i for i in range(min(len(got), len(gold))) if got[i] != gold[i]), min(len(got), len(gold)))
            diff = 'first difference at byte %d (golden %d bytes, saved %d)' % (k, len(gold), len(got))
        rows[rel] = {'args': args, 'rc': rc, 'setup_shown': up, 'quit_reply': q[:120], 'written': written,
                     'identical': same, 'detail': diff}
        print('%s %-55s args=%s rc=%s setup=%s written=%s %s %s' % ('PASS' if same else 'FAIL', rel, args, rc, up,
                                                                    written, diff, q[:80]), flush=True)
        if a.quit == 'app' and rc == 'killed' and len(rows) == 1:
            break           # the quit path does not work: no point in killing 22 more
    (out / 'report.json').write_text(json.dumps(rows, indent=1))
    ok = rows and all(r['identical'] for r in rows.values())
    print('T4 through the macOS GUI: %s (%d files)' % ('PASS' if ok else 'FAIL', len(rows)))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
