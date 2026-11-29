#!/usr/bin/env python3
"""Run the steps of `make test` one after the other, stream their output, and repeat every skip at the end.

    python3 ci/run_checks.py STEP [STEP ...]        (each STEP is one command line, split like a shell would)

Every step runs even when an earlier one failed, so one run shows everything that is broken. Anything a step
prints that contains `SKIPPED:` is a skip (an optional input is absent, a test is ignored on this OS, ...); the
final section lists each distinct skip with how often it was printed, so a green run cannot hide one. Exit
status is 1 when any step failed. Skips are never failures here (T2 has its own --strict).
"""
import collections
import re
import shlex
import subprocess
import sys

sys.dont_write_bytecode = True
SKIP = re.compile(r"SKIPPED:\s*(.*\S)")


def main():
    steps = sys.argv[1:]
    skips = collections.OrderedDict()
    failed = []
    for step in steps:
        argv = shlex.split(step)
        print("---- %s" % step, flush=True)
        try:
            p = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        except OSError as e:
            print("run_checks: cannot start %s: %s" % (argv[0], e), flush=True)
            failed.append(step)
            continue
        for raw in p.stdout:
            line = raw.decode("latin-1")
            sys.stdout.write(line if line.endswith("\n") else line + "\n")
            sys.stdout.flush()
            m = None if line.startswith("T2: ") else SKIP.search(line)   # T2's summary line only names skips already printed
            if m:
                text = re.split(r"\s*\*\*\* ", m.group(1))[0]     # stderr noise (`*** NOT PORTED`) can interleave with a line
                skips[text] = skips.get(text, 0) + 1
        rc = p.wait()
        if rc != 0:
            print("run_checks: step failed (exit %d): %s" % (rc, step), flush=True)
            failed.append(step)
    print("\n==== make test: %d step(s), %d failed ====" % (len(steps), len(failed)))
    for f in failed:
        print("FAILED: %s" % f)
    if skips:
        print("==== skipped (%d distinct): a green run does not cover these ====" % len(skips))
        for text, n in skips.items():
            print("SKIPPED: %s%s" % (text, "  [x%d]" % n if n > 1 else ""))
    else:
        print("==== nothing skipped ====")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
