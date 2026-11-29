"""Self-tests of the replay harness itself (no Docker, no proxy): pytest tests/replay/test_replay_selftest.py"""
import json
import os
import socket
import sys
import threading
import time

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fake_server  # noqa: E402
import recfmt  # noqa: E402
import termrec  # noqa: E402
from tnclient import TelnetClient  # noqa: E402


def rec_of(*evs):
    r = recfmt.Recording()
    for i, (d, data) in enumerate(evs):
        r.events.append(recfmt.Event(i, d, i * 0.1, data if data is not None else b'', close=data is None))
    return r.finish()


def serve(rec, out, policy='coalesce', gap=0.0, stall=1.0, linger=0.3):
    srv = socket.socket()
    srv.bind(('127.0.0.1', 0))
    srv.listen(1)
    res = {}

    def run():
        conn, _ = srv.accept()
        res['r'] = fake_server.serve_one(conn, rec, str(out), policy, gap, stall, linger)
    t = threading.Thread(target=run, daemon=True)
    t.start()
    return srv.getsockname()[1], t, res


def recv_all(s, timeout=1.0):
    s.settimeout(timeout)
    got = b''
    try:
        while True:
            d = s.recv(4096)
            if not d:
                break
            got += d
    except socket.timeout:
        pass
    return got


REC = [('s2p', b'hello '), ('p2s', b'AB'), ('s2p', b'world'), ('s2p', None)]


def test_ok_and_causal(tmp_path):
    port, t, res = serve(rec_of(*REC), tmp_path)
    c = socket.create_connection(('127.0.0.1', port))
    assert recv_all(c, 0.5) == b'hello '          # 'world' is held back until AB arrives
    c.sendall(b'AB')
    assert recv_all(c, 1.0) == b'world'           # then server closes (EOF ends recv_all)
    c.close()
    t.join(5)
    assert res['r']['status'] == 'ok'
    assert (tmp_path / 'p2s.raw').read_bytes() == b'AB'


def test_divergence_is_loud(tmp_path):
    port, t, res = serve(rec_of(*REC), tmp_path)
    c = socket.create_connection(('127.0.0.1', port))
    recv_all(c, 0.3)
    c.sendall(b'AX')
    t.join(5)
    r = res['r']
    assert r['status'] == 'diverged' and r['divergence']['p2s_offset'] == 1
    assert r['divergence']['expected_hex'].startswith('42') and r['divergence']['got_hex'].startswith('58')
    assert json.load(open(tmp_path / 'fake-result.json'))['status'] == 'diverged'


def test_stall_and_extra(tmp_path):
    port, t, res = serve(rec_of(*REC), tmp_path, stall=0.5)
    c = socket.create_connection(('127.0.0.1', port))
    recv_all(c, 0.2)
    t.join(5)
    assert res['r']['status'] == 'stalled'
    port, t, res = serve(rec_of(('s2p', b'x'), ('s2p', None)), tmp_path / 'b')
    c = socket.create_connection(('127.0.0.1', port))
    recv_all(c, 0.2)
    c.sendall(b'unexpected')
    t.join(5)
    assert res['r']['status'] == 'extra-bytes'


def test_policy_chunking(tmp_path):
    rec = rec_of(('s2p', b'a'), ('s2p', b'b'), ('s2p', b'c'), ('s2p', None))
    units = fake_server.build_units(rec, 'coalesce')
    assert [u.data for u in units if not u.close] == [b'abc']
    units = fake_server.build_units(rec, 'recorded')
    assert [u.data for u in units if not u.close] == [b'a', b'b', b'c']
    # a p2s event between two server chunks is a gate: never merged across it
    rec = rec_of(('s2p', b'a'), ('p2s', b'k'), ('s2p', b'b'))
    assert [u.gate for u in fake_server.build_units(rec, 'coalesce')] == [0, 1]


def test_save_load_roundtrip(tmp_path):
    rec = rec_of(*REC)
    rec.meta = {'x': 1}
    recfmt.save_server(tmp_path / 'r.srv.jsonl', rec)
    r2 = recfmt.load_server(tmp_path / 'r.srv.jsonl')
    assert [(e.dir, e.data, e.close, e.p2s_before) for e in r2.events] == \
           [(e.dir, e.data, e.close, e.p2s_before) for e in rec.events]


def test_count_ends():
    s = b'..AB..AB'
    assert recfmt.count_ends(s, b'AB', 0) == [4, 8]
    assert recfmt.count_ends(s, b'AB', 4) == [4, 8]
    assert recfmt.count_ends(s, b'AB', 5) == [8]
    assert recfmt.count_ends(s, b'AB', 0, 6) == [4]
    assert recfmt.count_ends(b'AAA', b'AA', 0) == [2, 3]   # overlapping occurrences count


def test_terminal_record_and_replay(tmp_path):
    """A toy 'proxy' that answers every received byte with `<byte>:ok> `; record then replay."""
    def toy(srv, got):
        conn, _ = srv.accept()
        conn.sendall(b'ready> ')
        while True:
            d = conn.recv(100)
            if not d:
                break
            got.append(d)
            for b in d:
                conn.sendall(b'%c:ok> ' % b)
    srv = socket.socket()
    srv.bind(('127.0.0.1', 0))
    srv.listen(2)
    got1 = []
    threading.Thread(target=toy, args=(srv, got1), daemon=True).start()
    c = termrec.RecClient('127.0.0.1', srv.getsockname()[1], idle=0.1)
    c.expect_plain(b'ready> ', 5)
    for k in 'xyyz':       # 'y' twice: the second anchor equals the first one's tail + new output
        c.send(k)
    c.settle()
    path = tmp_path / 't.term.jsonl'
    c.save(path, {})
    c.close()
    meta, keys = recfmt.load_terminal(path)
    assert [k.data for k in keys] == [b'x', b'y', b'y', b'z']
    got2 = []
    threading.Thread(target=toy, args=(srv, got2), daemon=True).start()
    c2 = TelnetClient('127.0.0.1', srv.getsockname()[1])
    termrec.replay_keys(c2, keys, key_timeout=5)
    termrec.wait_quiet(c2, 0.2)
    assert b''.join(got2) == b'xyyz'
    assert bytes(c2.raw_received) == b'ready> x:ok> y:ok> y:ok> z:ok> '
    c2.close()


# --- compare_runs.py exit status (the replay test relies on it) -----------------------------------------

def _make_runs(tmp_path, bodies, status='ok'):
    runs = tmp_path / 'runs'
    for i, body in enumerate(bodies):
        d = runs / ('run-%02d' % i)
        d.mkdir(parents=True)
        (d / 'term.recv.raw').write_bytes(body)
        (d / 'p2s.raw').write_bytes(b'abc')
        (d / 'fake-result.json').write_text(json.dumps({'status': status}))
        (d / 'drive-result.json').write_text(json.dumps({'status': 'ok'}))
    exp = tmp_path / 'exp'
    exp.mkdir()
    return runs, exp


def _compare(runs, *extra):
    import subprocess
    here = os.path.dirname(os.path.abspath(__file__))
    return subprocess.run([sys.executable, os.path.join(here, 'compare_runs.py'), str(runs), *extra],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


def test_compare_runs_exit_status(tmp_path):
    runs, exp = _make_runs(tmp_path, [b'same\x1b[0m', b'same\x1b[0m'])
    (exp / 'term.recv.raw').write_bytes(b'same\x1b[0m')
    (exp / 'p2s.raw').write_bytes(b'abc')
    assert _compare(runs).returncode == 0
    assert _compare(runs, '--expected', str(exp)).returncode == 0
    (exp / 'term.recv.raw').write_bytes(b'samX\x1b[0m')                     # one byte off
    r = _compare(runs, '--expected', str(exp))
    assert r.returncode == 1 and 'FAIL' in r.stdout and 'differ from the expected' in r.stdout
    (exp / 'term.recv.raw').write_bytes(b'same\x1b[0m')
    (exp / 'test.xdb').write_bytes(b'x')                                    # expected file nobody produced
    assert _compare(runs, '--expected', str(exp)).returncode == 1


def test_compare_runs_detects_run_to_run_difference_and_bad_status(tmp_path):
    runs, _ = _make_runs(tmp_path, [b'aaaa', b'aaab'])
    assert _compare(runs).returncode == 1
    runs2, _ = _make_runs(tmp_path / 'b', [b'aaaa', b'aaaa'], status='divergence')
    r = _compare(runs2)
    assert r.returncode == 1 and 'fake server status' in r.stdout
    assert _compare(tmp_path / 'nothing').returncode == 2
