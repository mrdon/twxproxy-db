#!/usr/bin/env python3
"""Compare a GUI session (tests/gui/gui_session.sh) with the headless twxpd session
(tests/gui/twxpd_session.sh): terminal bytes of each step, the settings file, the exit status.

    compare_sessions.py HEADLESS_RUN GUI_RUN [GUI_RUN...] [--out FILE.json]

Terminal steps compared byte for byte: 00 banner, 02 '$' menu, 04 '$ C' connect, 06 relay.
Settings: TWX2401.dat byte for byte; on a difference the first differing offset is reported.
"""
import argparse
import hashlib
import json
import os

STEPS = {"00-recv.bin": "banner", "02-recv.bin": "$ menu", "04-recv.bin": "$ C connect", "06-recv.bin": "relay"}


def rd(p):
    try:
        with open(p, "rb") as f:
            return f.read()
    except OSError:
        return None


def first_diff(a, b):
    for i in range(min(len(a), len(b))):
        if a[i] != b[i]:
            return i
    return min(len(a), len(b)) if len(a) != len(b) else -1


def compare(base, run):
    res = {"run": run, "steps": {}, "settings": None}
    for f, label in STEPS.items():
        a = rd(os.path.join(base, "term/session", f))
        b = rd(os.path.join(run, "term/session", f))
        if a is None or b is None:
            res["steps"][label] = "missing"
        elif a == b:
            res["steps"][label] = "identical (%d bytes)" % len(a)
        elif a.replace(b"ECHO:", b"") == b.replace(b"ECHO:", b""):
            # fake_server.py prefixes every chunk it receives with ECHO:, so the number of prefixes
            # is how the server's recv() split the proxy's writes (timing of the two processes);
            # the bytes themselves are compared below through the server's own log
            res["steps"][label] = "identical apart from the number of ECHO: chunk prefixes (%d vs %d bytes)" % (len(a), len(b))
        else:
            i = first_diff(a, b)
            res["steps"][label] = "DIFFERENT at byte %d: headless %r / gui %r" % (i, a[max(0, i - 20):i + 40], b[max(0, i - 20):i + 40])
    # everything the proxy sent to the game server, byte for byte (independent of recv() chunking)
    a = rd(os.path.join(base, "server-received.bin"))
    b = rd(os.path.join(run, "server-received.bin"))
    if a is None or b is None:
        res["to-server"] = "missing"
    elif a == b:
        res["to-server"] = "identical (%d bytes)" % len(a)
    else:
        res["to-server"] = "DIFFERENT at byte %d (%d vs %d bytes)" % (first_diff(a, b), len(a), len(b))
    a = rd(os.path.join(base, "TWX2401.dat"))
    b = rd(os.path.join(run, "TWX2401.dat"))
    if a is None or b is None:
        res["settings"] = "missing"
    elif a == b:
        res["settings"] = "identical (%d bytes, sha1 %s)" % (len(a), hashlib.sha1(a).hexdigest()[:12])
    else:
        i = first_diff(a, b)
        res["settings"] = "DIFFERENT at offset %d (%d vs %d bytes): %r / %r" % (i, len(a), len(b), a[max(0, i - 16):i + 32], b[max(0, i - 16):i + 32])
    for k in ("exit-status-phase1", "exit-status-phase2"):
        v = rd(os.path.join(run, k))
        if v is not None:
            res[k] = v.decode().strip()
    lat = rd(os.path.join(run, "term/session/latency.json"))
    if lat:
        res["latency_ms"] = json.loads(lat)
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("headless")
    ap.add_argument("gui", nargs="+")
    ap.add_argument("--out")
    a = ap.parse_args()
    out = {"headless": a.headless, "runs": [compare(a.headless, g) for g in a.gui]}
    lat = rd(os.path.join(a.headless, "term/session/latency.json"))
    if lat:
        out["headless_latency_ms"] = json.loads(lat)
    s = json.dumps(out, indent=1)
    print(s)
    if a.out:
        with open(a.out, "w") as f:
            f.write(s + "\n")


if __name__ == "__main__":
    main()
