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


def serve(rec, out, policy='coalesce', gap=0.0, stall=1.0, linger=0.3, hold=None):
    srv = socket.socket()
    srv.bind(('127.0.0.1', 0))
    srv.listen(1)
    res = {}

    def run():
        conn, _ = srv.accept()
        res['r'] = fake_server.serve_one(conn, rec, str(out), policy, gap, stall, linger, hold=hold)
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


def test_split_policy_and_hold(tmp_path):
    rec = rec_of(('s2p', b'abcde'), ('p2s', b'k'), ('s2p', b'fghij'))
    units = fake_server.build_units(rec, 'split:2')
    assert [u.data for u in units] == [b'ab', b'cd', b'e', b'fg', b'hi', b'j']
    assert [u.gate for u in units] == [0, 0, 0, 1, 1, 1]
    # a hold on a split send delays its FIRST piece only; the rest follow it
    fake_server.apply_hold(units, {'event': 2, 'ms': 5})
    assert [u.hold for u in units] == [0, 0, 0, 0.005, 0, 0]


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


# ---- reply hold (per-session setting: delay of ONE server send, relative to its gate opening) ----------------

def test_reply_hold_delays_only_the_held_send(tmp_path):
    # events: 0 s2p 'hello ' (gate 0), 1 p2s 'AB', 2 s2p 'world' (gate 2), 3 close
    port, t, res = serve(rec_of(*REC), tmp_path, hold={'event': 2, 'ms': 300}, stall=3.0)
    c = socket.create_connection(('127.0.0.1', port))
    t0 = time.monotonic()
    assert recv_all(c, 0.2) == b'hello '              # not held
    assert time.monotonic() - t0 < 0.3
    c.settimeout(3)
    t1 = time.monotonic()
    c.sendall(b'AB')                                   # opens the gate of 'world'
    assert c.recv(100) == b'world'
    waited = time.monotonic() - t1
    assert 0.28 <= waited < 1.0, waited                # held ~300 ms after the gate opened, not before it
    c.close()
    t.join(5)
    assert res['r']['status'] == 'ok' and res['r']['hold'] == {'event': 2, 'ms': 300}


def test_reply_hold_counts_from_the_gate_not_from_the_start(tmp_path):
    # the proxy answers late (400 ms): the 300 ms hold starts when AB arrives, so 'world' follows AB by ~300 ms
    port, t, res = serve(rec_of(*REC), tmp_path, hold={'event': 2, 'ms': 300}, stall=3.0)
    c = socket.create_connection(('127.0.0.1', port))
    assert recv_all(c, 0.4) == b'hello '
    c.settimeout(3)
    t1 = time.monotonic()
    c.sendall(b'AB')
    assert c.recv(100) == b'world'
    assert 0.28 <= time.monotonic() - t1 < 1.0
    c.close()
    t.join(5)


def test_reply_hold_still_detects_divergence_while_holding(tmp_path):
    port, t, res = serve(rec_of(*REC), tmp_path, hold={'event': 2, 'ms': 2000}, stall=5.0)
    c = socket.create_connection(('127.0.0.1', port))
    recv_all(c, 0.2)
    c.sendall(b'AX')
    t.join(1.5)
    assert res['r']['status'] == 'diverged'


def test_no_hold_is_immediate(tmp_path):
    port, t, res = serve(rec_of(*REC), tmp_path)
    c = socket.create_connection(('127.0.0.1', port))
    recv_all(c, 0.2)
    c.settimeout(3)
    t1 = time.monotonic()
    c.sendall(b'AB')
    assert c.recv(100) == b'world'
    assert time.monotonic() - t1 < 0.15
    c.close()
    t.join(5)
    assert 'hold' not in res['r']


def test_reply_hold_unknown_event_is_an_error():
    units = fake_server.build_units(rec_of(*REC), 'coalesce')
    for bad in (99, 1):                                # no such event / a proxy->server event
        with pytest.raises(ValueError):
            fake_server.apply_hold(units, {'event': bad, 'ms': 5})


def test_committed_reply_hold_is_exactly_the_dny_quicklogs_reply():
    import hashlib
    import sessions
    holds = {n: sessions.reply_hold(n) for n in sessions.SESSIONS}
    assert {n for n, h in holds.items() if h} == {'script-dny_quicklogs'}      # every other session: no hold
    h = holds['script-dny_quicklogs']
    assert h == {'event': 125, 'ms': 20.0}
    rec = recfmt.load_server(sessions.FIXTURES / 'script-dny_quicklogs' / 'server.srv.jsonl')
    ev = rec.events[125]
    assert ev.seq == 125 and ev.dir == 's2p' and b'<Re-Display>' in ev.data
    # it is the reply to the script's final `send "*  "` (the last p2s bytes before it) ...
    prev = [e for e in rec.events[:125] if e.dir == 'p2s'][-1]
    assert prev.data == b'\r  '
    # ... and it forms a send() of its own under the coalesce policy (the hold delays nothing else)
    units = [u for u in fake_server.build_units(rec, 'coalesce') if 125 in u.seqs]
    assert len(units) == 1 and units[0].seqs == [125]
    assert hashlib.sha256(ev.data).hexdigest() == sessions.SESSIONS['script-dny_quicklogs']['reply_hold']['data_sha256']
    # the table in sessions.py (recording time) and the committed replay.json agree
    t = sessions.SESSIONS['script-dny_quicklogs']['reply_hold']
    assert (t['event'], t['ms']) == (h['event'], h['ms'])


def test_reply_hold_rejects_wrong_content(tmp_path):
    import sessions
    fx = tmp_path
    (fx / 's').mkdir()
    rec = rec_of(('s2p', b'a'), ('p2s', b'b'), ('s2p', b'c'))
    recfmt.save_server(fx / 's' / 'server.srv.jsonl', rec)
    import hashlib
    cfg = {'sessions': {'s': {'reply_hold': {'event': 2, 'ms': 5, 'data_sha256': hashlib.sha256(b'c').hexdigest()}}}}
    (fx / 'replay.json').write_text(json.dumps(cfg))
    assert sessions.reply_hold('s', fx) == {'event': 2, 'ms': 5.0}
    cfg['sessions']['s']['reply_hold']['data_sha256'] = hashlib.sha256(b'x').hexdigest()
    (fx / 'replay.json').write_text(json.dumps(cfg))
    with pytest.raises(ValueError):
        sessions.reply_hold('s', fx)


# ---- scenario sessions (scn_sessions.py): reply latency, proxy-initiated close, written files, nested fixture set ----
def serve_delay(rec, out, ms, stall=1.0, linger=0.3):
    srv = socket.socket()
    srv.bind(('127.0.0.1', 0))
    srv.listen(1)
    res = {}

    def run():
        conn, _ = srv.accept()
        res['r'] = fake_server.serve_one(conn, rec, str(out), 'coalesce', 0.0, stall, linger, reply_delay_ms=ms)
    t = threading.Thread(target=run, daemon=True)
    t.start()
    return srv.getsockname()[1], t, res


def test_reply_delay_holds_every_send(tmp_path):
    units = fake_server.build_units(rec_of(*REC), 'coalesce')
    fake_server.apply_reply_delay(units, 30)
    assert [u.hold for u in units] == [0.03] * len(units)
    units = fake_server.build_units(rec_of(*REC), 'coalesce')
    fake_server.apply_reply_delay(units, 0)
    assert all(u.hold == 0 for u in units)
    port, t, res = serve_delay(rec_of(*REC), tmp_path, 200)
    c = socket.create_connection(('127.0.0.1', port))
    t0 = time.monotonic()
    c.settimeout(2)
    assert c.recv(100) == b'hello '
    assert time.monotonic() - t0 >= 0.18
    c.sendall(b'AB')
    t1 = time.monotonic()
    assert recv_all(c, 1.0).startswith(b'world')
    assert time.monotonic() - t1 >= 0.18
    c.close()
    t.join(3)
    assert res['r']['status'] == 'ok' and res['r']['reply_delay_ms'] == 200


def test_proxy_close_first_as_recorded_is_ok(tmp_path):
    # the recording ends with the proxy closing (a `$ c` disconnect), then the server's close
    # (the 300 ms reply latency holds the server's close, so the proxy's close arrives first, as recorded)
    rec = rec_of(('s2p', b'hi'), ('p2s', b'X'), ('p2s', None), ('s2p', None))
    port, t, res = serve_delay(rec, tmp_path, 300)
    c = socket.create_connection(('127.0.0.1', port))
    assert recv_all(c, 0.6) == b'hi'
    c.sendall(b'X')
    c.close()
    t.join(3)
    assert res['r']['status'] == 'ok' and res['r'].get('proxy_closed_first_as_recorded')


def test_proxy_close_early_without_recorded_close_still_fails(tmp_path):
    rec = rec_of(('s2p', b'hi'), ('p2s', b'X'), ('s2p', b'more'), ('s2p', None))
    port, t, res = serve(rec, tmp_path)
    c = socket.create_connection(('127.0.0.1', port))
    assert recv_all(c, 0.3) == b'hi'
    c.sendall(b'X')
    c.close()
    t.join(3)
    assert res['r']['status'] in ('proxy-closed-early', 'send-error')


def _run_dir(root, name, files, ok=True):
    d = root / name
    (d / 'oracle-data' / 'data').mkdir(parents=True)
    for f in ('fake-result.json', 'drive-result.json'):
        (d / f).write_text(json.dumps({'status': 'ok' if ok else 'stalled'}))
    (d / 'term.recv.raw').write_bytes(b'T')
    (d / 'p2s.raw').write_bytes(b'P')
    for rel, data in files.items():
        (d / rel).parent.mkdir(parents=True, exist_ok=True)
        (d / rel).write_bytes(data)
    return d


def test_compare_runs_compares_written_files(tmp_path):
    import subprocess
    cmp = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'compare_runs.py')
    runs = tmp_path / 'same'
    for i in range(2):
        _run_dir(runs, 'run-%02d' % i, {'files/scripts/log.txt': b'abc'})
    assert subprocess.run([sys.executable, cmp, str(runs)], stdout=subprocess.DEVNULL).returncode == 0
    runs = tmp_path / 'differ'
    _run_dir(runs, 'run-00', {'files/scripts/log.txt': b'abc'})
    _run_dir(runs, 'run-01', {'files/scripts/log.txt': b'abd'})
    assert subprocess.run([sys.executable, cmp, str(runs)], stdout=subprocess.DEVNULL).returncode == 1
    runs = tmp_path / 'missing'
    _run_dir(runs, 'run-00', {'files/x.txt': b'abc'})
    _run_dir(runs, 'run-01', {})
    assert subprocess.run([sys.executable, cmp, str(runs)], stdout=subprocess.DEVNULL).returncode == 1
    exp = tmp_path / 'exp'
    exp.mkdir()
    (exp / 'term.recv.raw').write_bytes(b'T')
    (exp / 'p2s.raw').write_bytes(b'P')
    (exp / 'files').mkdir()
    (exp / 'files' / 'x.txt').write_bytes(b'abc')
    runs = tmp_path / 'vsexp'
    _run_dir(runs, 'run-00', {'files/x.txt': b'abc'})
    assert subprocess.run([sys.executable, cmp, str(runs), '--expected', str(exp)], stdout=subprocess.DEVNULL).returncode == 0
    (exp / 'files' / 'y.txt').write_bytes(b'only expected')
    assert subprocess.run([sys.executable, cmp, str(runs), '--expected', str(exp)], stdout=subprocess.DEVNULL).returncode == 1


def test_manifest_nested_set_is_checked_separately(tmp_path):
    import replay_tests as RT
    fx = tmp_path / 'replay'
    (fx / 'a').mkdir(parents=True)
    (fx / 'a' / 'server.srv.jsonl').write_text('x')
    (fx / 'replay.json').write_text('{}')
    RT.write_manifest(fx)
    top = (fx / 'MANIFEST.tsv').read_bytes()
    sub = fx / 'scenario'
    (sub / 'b').mkdir(parents=True)
    (sub / 'b' / 'server.srv.jsonl').write_text('y')
    assert RT.manifest_check(fx, quiet=True) == 1          # a subdir without its own manifest is not hidden
    RT.write_manifest(sub)
    assert RT.manifest_check(fx, quiet=True) == 0
    RT.write_manifest(fx)
    assert (fx / 'MANIFEST.tsv').read_bytes() == top       # the top-level manifest does not list the nested set
    assert sorted(RT.session_dirs(fx)) == ['a', 'b']
    (sub / 'b' / 'server.srv.jsonl').write_text('changed')
    assert RT.manifest_check(fx, quiet=True) == 1
