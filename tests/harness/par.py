"""Shared helpers for the parallel test runners (stdlib only).

Every parallel runner creates its Docker objects under one RUN id:

  * containers started with `docker run` are named  twxpar-<run>-<what>  and labelled  twxpar=1  twxpar.run=<run>
  * compose stacks use the project name            twxpar-<run>-<instance>   (compose labels everything with it)
  * nothing publishes a host port, no network is created for the single-container instances

so `Run.cleanup()` removes exactly what this run made and nothing else (never the shared `twx` project).
Cleanup runs at exit, on SIGINT/SIGTERM, and (via `par.sh`) from shell traps.

JOBS (env) is the number of instances run at once; JOBS=1 reproduces the serial behaviour. Default: a quarter of the
cores, at most 8 (see tests/replay/README.md "Parallel runs" for the measured limits).
"""
from __future__ import annotations

import atexit
import concurrent.futures as cf
import os
import re
import secrets
import signal
import subprocess
import sys
import threading
import time

# optional TWGS registration (owner's gitignored .env, mounted read-only by docker/compose.yaml; never read here)
_ENV = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), '.env')
if not os.environ.get('TWGS_SECRET_FILE') and os.path.isfile(_ENV):
    os.environ['TWGS_SECRET_FILE'] = _ENV

PREFIX = 'twxpar-'
LABEL = 'twxpar'
DEFAULT_MAX_JOBS = 8


def default_jobs() -> int:
    return max(1, min(DEFAULT_MAX_JOBS, (os.cpu_count() or 4) // 4))


def jobs(override=None) -> int:
    v = override if override is not None else os.environ.get('JOBS')
    try:
        n = int(v) if v not in (None, '') else default_jobs()
    except ValueError:
        n = default_jobs()
    return max(1, n)


def new_id() -> str:
    """Caller-supplied PAR_ID (letters, digits, '-') or a random suffix."""
    v = os.environ.get('PAR_ID', '')
    v = re.sub(r'[^a-z0-9-]', '', v.lower())
    return v or secrets.token_hex(3)


def docker(*args, check=False, capture=True, timeout=None):
    return subprocess.run(['docker', *args], check=check, text=True, timeout=timeout,
                          stdout=subprocess.PIPE if capture else None, stderr=subprocess.STDOUT if capture else None)


class Run:
    """One parallel test run: owns an id and removes everything created under it."""

    def __init__(self, what: str, rid: str | None = None):
        self.id = rid or new_id()
        self.what = what
        self.projects: list[str] = []
        self._lock = threading.Lock()
        atexit.register(self.cleanup)
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, self._on_signal)

    def _on_signal(self, signum, _frame):
        print('\n[par] signal %d: cleaning up run %s' % (signum, self.id), flush=True)
        self.cleanup()
        os._exit(128 + signum)

    # -- names
    def cname(self, *parts) -> str:
        return PREFIX + '-'.join([self.id, *[re.sub(r'[^a-z0-9_.-]', '-', str(p).lower()) for p in parts]])

    def project(self, inst: str) -> str:
        p = self.cname(inst)
        with self._lock:
            self.projects.append(p)
        return p

    def labels(self) -> list[str]:
        return ['--label', '%s=1' % LABEL, '--label', '%s.run=%s' % (LABEL, self.id)]

    # -- cleanup (idempotent)
    def cleanup(self):
        r = docker('ps', '-aq', '--filter', 'label=%s.run=%s' % (LABEL, self.id))
        ids = r.stdout.split()
        if ids:
            docker('rm', '-f', '-v', *ids)
        r = docker('ps', '-aq', '--filter', 'name=^%s%s-' % (PREFIX, self.id))   # compose containers + prefix-named
        ids = r.stdout.split()
        if ids:
            docker('rm', '-f', '-v', *ids)
        with self._lock:
            projs, self.projects = self.projects, []
        for p in projs:
            # networks/volumes of the compose project (the containers are already gone)
            for kind in ('network', 'volume'):
                ls = docker(kind, 'ls', '-q', '--filter', 'label=com.docker.compose.project=%s' % p).stdout.split()
                if ls:
                    docker(kind, 'rm', *ls)


def run_all(tasks, njobs: int, log=print):
    """tasks: list of (key, callable). Runs at most njobs at once, ALL of them (a failure never stops the others).
    Returns a list of (key, result, exception_or_None) in the order of `tasks`, whatever the completion order."""
    out = [None] * len(tasks)
    t0 = time.time()

    def one(i):
        key, fn = tasks[i]
        try:
            res, err = fn(), None
        except Exception as e:      # noqa: BLE001 - reported, never hides the other tasks
            res, err = None, e
        out[i] = (key, res, err)
        log('[par] done %-40s %s (%.0fs)' % (key, 'FAILED: %s' % err if err else 'ok', time.time() - t0))

    with cf.ThreadPoolExecutor(max(1, njobs)) as ex:
        list(ex.map(one, range(len(tasks))))
    return out
