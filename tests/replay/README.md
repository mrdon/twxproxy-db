# tests/replay: deterministic capture/replay harness (T3, T5, T6)

Live TWGS sessions are not reproducible (random start sector, wall-clock text), so byte-exact tests
replay a RECORDED server conversation through a fake server:

```
terminal driver  <->  proxy under test (oracle now, port later)  <->  fake game server (replays a recording)
   drive.py                    host:port in, host:port out                 fake_server.py
```

Recording is the same chain with the real TWGS behind a relay:

```
record_session.py  <->  proxy (oracle)  <->  tap.py  <->  real TWGS
```

Status: dry run against the oracle (2.7.00a, Wine) complete; nothing here is a golden yet. All outputs live
under `out/replay-dryrun/` (gitignored). Proposed fixture layout in "Golden layout" below.

## Files

| file | role |
|---|---|
| `recfmt.py` | on-disk formats (below), anchor counting |
| `tap.py` | recording relay (proxy -> tap -> real server), one `.srv.jsonl` per connection |
| `fake_server.py` | replays a `.srv.jsonl` causally; detects divergence/stall; writes `p2s.raw`, `fake-result.json` |
| `termrec.py` | `RecClient` (records keys + sync anchors) and the causal replay loop |
| `record_session.py` | in-container scenario driver used while recording (`new`, `return`, `clv`, `quicklogs`, `ports`, `ansi`) |
| `drive.py` | terminal driver: causal replay of a `.term.jsonl` (+ optional injected interactions) |
| `lab.py` | host-side docker orchestration of the private compose project `twxreplay` |
| `compose.replay.yaml` | the private lab (runner at fixed IP, `gameserver` = tap or fake, oracle, twgs) |
| `record_all.py` | host-side: records all sessions (`python3 tests/replay/record_all.py [new return clv ...]`) |
| `study.py`, `study_matrix.sh` | N-run determinism study; `compare_runs.py` compares runs; `fidelity.py` live-vs-replay |
| `normalize.py` | option B: the exact masks for non-pinned clocks |
| `faketime/` | THROWAWAY image recipe for option A (pinned clock under Wine) |
| `inject/*.json` | T6 injected menu interactions (script list, variable dump) |
| `test_replay_selftest.py` | pytest self-tests of the harness (no Docker needed): `pytest tests/replay/test_replay_selftest.py` |

Stdlib + pytest only; `lab.py`, `record_all.py`, `study.py` are host-side (need the docker CLI), everything else
runs anywhere Python 3.9+ runs, including macOS/Windows runners (host:port for the proxy, nothing Docker-specific).

## Formats (version 1)

Both are JSON lines; line 1 is a header `{"format":"twx-replay-recording","version":1,"kind":"server"|"terminal","meta":{...}}`.
Payloads are lowercase hex. Event order in the file is the order the tap read the bytes.

`NAME.srv.jsonl` (server conversation, from `tap.py`):

```
{"seq":0,"dir":"p2s","t":0.0,"len":3,"hex":"fffdf6"}          proxy -> server bytes
{"seq":1,"dir":"s2p","t":0.0028,"len":1,"hex":"00"}           server -> proxy bytes
{"seq":165,"dir":"s2p","t":41.2,"close":true}                  server closed its write side
```

`seq` is the global order, `t` seconds since accept (informational only: never used for sync, so it can differ
between re-recordings). Chunk boundaries are what the tap's `recv()` returned.

`NAME.term.jsonl` (what the terminal sent):

```
{"seq":19,"hex":"44","label":"display","anchor":"33366d35361b...","count":1,"pos":12840,"t":9.1}
```

`hex` = the application bytes sent (before telnet IAC escaping), `label` = free text, `anchor` = last 40 raw wire bytes
the terminal had received when it sent the key (after output had been quiet 0.5 s), `count` = see sync rule,
`pos` = terminal stream length at send time (informational).

`inject.json` (T6, drive.py): `{"<key index>"|"end": [step...]}`, step = `{"send":"$","expect":"Main> ","timeout":10,"capture":"name"}`
(`send`, `expect` (regex on the ANSI-stripped stream), `capture` (saves matched output to `OUT/name.txt`) all optional).
Steps for index i run after the output that precedes key i has arrived and before key i is sent.

Outputs of one replay run (directory `OUT/`): `term.recv.raw` (every wire byte proxy -> terminal), `term.sent.raw`
(terminal -> proxy), `p2s.raw` (proxy -> server, written by the fake server), `fake-result.json`, `drive-result.json`,
`<capture>.txt` (e.g. `var-dump.txt`, `script-list.txt`), `oracle-data/` (copy of the proxy's `data/` + `logs/`).

## Causal sync rules

**Fake server (server -> proxy).** Recorded server chunk N is sent only after the proxy has sent every byte that
preceded chunk N in the recording (`p2s_before`). No timing decides ordering. The proxy's bytes are compared as a
STREAM against the recorded proxy->server stream as they arrive (TCP may re-chunk; chunk boundaries of the proxy's
output do not matter). The proxy's own telnet negotiation (`IAC DO 246` at connect, `WILL 3/0/1` replies to the
server's negotiation) is part of that stream, so the proxy has to produce the same negotiation to get the next chunk.
On the first differing byte, bytes beyond the recording (`extra-bytes`), a proxy that stops sending what the
recording expects for `--stall-timeout` seconds (`stalled`), or a proxy that closes early (`proxy-closed-early`,
`short`): it logs `fake: FAIL ...`, writes the divergence (stream offset, expected/got hex+text, next recorded event) to
`fake-result.json` and closes the connection. A successful run ends with `"status":"ok"` after the proxy has closed
or `--linger` seconds of silence.

**Chunk policy** (`--policy`, per arm file): `coalesce` (default) merges consecutive server chunks that have no
proxy->server byte between them into ONE `send()`; `recorded` sends each recorded chunk separately, `--gap-ms` apart.
See the determinism study for why `coalesce` is the recommended policy.

**Terminal driver (terminal -> proxy).** A key is sent only after the terminal has received the output that preceded
it in the recording. "That output" is identified by content: the key's `anchor` (tail of the output at send time) and
`count` (how many times the anchor ENDS at or after the end of the previous key's anchor match, up to the send position,
in the recorded stream). The driver waits until the stream holds `count` such occurrences after the previous match end,
sends the key, and the end of that occurrence becomes the new "previous end". No byte counts, no sleeps: a run with
different clock text or IP lengths still syncs. The recorder only sends after 0.5 s of silence, so the anchor is always
the true tail of the output. If the anchor never shows up the driver fails after `--key-timeout` with the unconsumed tail
(`drive-result.json` `status: stalled`). Injected steps are ordinary steps: they run at a quiet point and the next key
resumes from the end of the stream.

**What a proxy under test must provide**: a terminal listener (host:port), a way to point its game-server connection at
the fake server (address stored in the DB header = `gameserver:23` in the lab; this string ends up in the `.xdb`, so use
the same one for oracle and port), and a way to fetch its `data/` (`.xdb`, `logs/`). The fixed runner IP `10.77.0.10`
appears in the banner ("Active connection detected from:").

## How to record

```
python3 tests/replay/record_all.py            # all six sessions, ~4 min, resets TWGS between them
python3 tests/replay/record_all.py new return # subset (`return` must follow `new` without a TWGS reset: it does)
```
Each session: fresh TWGS (`reset-twgs.sh` inside the `twxreplay` twgs container), fresh proxy (empty `.xdb`), runner connects
to the oracle, tap records the server side, `record_session.py` records the keys. The shipped T6 scripts are copied into the
oracle's `Scripts` dir with `docker cp` (they are not in the MSI's set; the port run must stage the same files).

## How to replay (oracle now)

```
python3 - <<'EOF'
import sys; sys.path.insert(0, 'tests/replay'); import lab, json
lab.up('replay', env={'ORACLE_IMAGE': 'twxreplay/twx-original-faketime', 'REPLAY_FAKETIME': '2026-03-14 15:09:26'})
r = lab.replay_once('sess-ports', lab.OUT/'rec', lab.OUT/'runs/mine',
                    inject=json.load(open('tests/replay/inject/t6-ports.json')))
print(r)
EOF
python3 tests/replay/study.py --rec sess-new --n 20 --tag mytag [--env ORACLE_IMAGE=... --env 'REPLAY_FAKETIME=...']
python3 tests/replay/compare_runs.py out/replay-dryrun/runs/mytag [--mask]
python3 tests/replay/lab.py down
```
One replay = restart oracle (12 s, mostly its xdotool provisioning) + 1 s replay. For the port: same, with the port
container/process instead of `oracle` (same `lab.replay_once`, different service), `--policy`/`--gap-ms` unchanged.

## Determinism study (oracle 2.7.00a, 20 runs per configuration unless noted)

Method: every run restarts the oracle container (fresh empty `.xdb`, fresh proxy state), arms the fake server with the
same recording, replays the terminal side, and keeps `term.recv.raw`, `p2s.raw`, the copied `data/test.xdb` and `logs/*.log`.
`compare_runs.py` groups runs by sha256 and, for differing ones, lists the byte ranges (and for the `.xdb` the field).
Cells are "runs identical to the most common version / runs". Cost: 13.5 s per run (12.3 s oracle restart, 1 s replay;
the T6 variable dump of ls_CLV adds 26 s because the proxy dribbles 146 KB through its 1 ms output timer).

### Before any fix (real clock), `sess-new`

| study | runs | status ok | proxy->terminal | proxy->server | .xdb | log file | var dump | script list |
|---|---|---|---|---|---|---|---|---|
| A0-real-new | 20 | 20 | 1/20 | 20/20 | 1/20 | 1/20 | - | - |
| A0-real-new (masked) | 20 | 20 | 20/20 | 20/20 | 20/20 | 20/20 | - | - |

Every difference, with its cause (evidence: `compare_runs.py out/replay-dryrun/runs/A0-real-new`):

| stream | difference | cause | narrowest fix |
|---|---|---|---|
| proxy->terminal | 2 ranges per run: the time of day in "Connection accepted. (11/28/2026 10:04:11 PM)" and in the final "Connection lost. (...)" | `DateTimeToStr(Now)` TCP.pas:1256, 1316 (`Now` = wall clock) | pin the clock, or mask the `ESC[36;1m...ESC[35;1m` field |
| proxy->terminal | banner line `You are logging to file: logs\11-28-2026 test.log` (only differs across midnight/different days; identical within one day) | log file name = date, TCP.pas:776 | same |
| `.xdb` | 17 fields: `TSector.UpDate` (offset 312) of the 16 sectors seen/scanned by the session and `TSector.SPort.UpDate` (offset 72) of the one port seen | `Database.pas` SaveSector stamps `Now` | same; nothing else differs (see below) |
| `logs\*.log` | the two clock fields (`Connection accepted. (...)`, `Connection lost. (...)`) | `TWXLog.WriteLog(... DateTimeToStr(Now))` | same |
| proxy->server | none (20/20) | | |
| terminal->proxy | none (20/20) | | |

NOT observed in any run, over 6 different sessions: run-to-run differences from uninitialised record padding, ShortString slack,
header padding (offset 707), dynamic-record ordering, menu state, `getRnd`/time use by the three scripts. (The header
`LastPortCIM` stayed 0; this session type never sets it.) A masked-timestamp `.xdb` was identical in 20/20 runs.

### Option A: pinned clock (libfaketime under Wine) vs option B: masks

| study | runs | status ok | proxy->terminal | proxy->server | .xdb | log file | var dump | script list |
|---|---|---|---|---|---|---|---|---|
| A1-pinned-new | 20 | 20 | 20/20 | 20/20 | 20/20 | 20/20 | - | - |
| A1-pinned-return | 10 | 10 | 10/10 | 10/10 | 10/10 | 10/10 | - | - |
| A1-pinned-ports | 20 | 20 | 20/20 | 20/20 | 20/20 | 20/20 | - | 20/20 |
| A1-pinned-quicklogs | 10 | 10 | 10/10 | 10/10 | 10/10 | 10/10 | - | 10/10 |
| A1-pinned-ansi | 10 | 10 | 10/10 | 10/10 | 10/10 | 10/10 | - | 10/10 |
| A1-pinned-clv | 10 | 10 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 |

Option A reproduces ALL streams literally byte-identical, with zero masks, for all six sessions and the T6 outputs
(variable dump, script list). Replay vs the LIVE session it was recorded from (`fidelity.py`): proxy->terminal identical
after the clock-only masks (`new`: 18163 bytes, `return`: 14245 bytes), and the live-recorded `.xdb` equals the replayed one after masking the
8-byte stamps.

Option B (masks, `normalize.py`) on the unpinned runs: see the "(masked)" row above: 20/20 identical in every stream with the masks below.
The complete mask list is: (1) the date/time between `ESC[36;1m` and `ESC[35;1m` after "Connection accepted. (" and
"Connection lost. (" (terminal stream); (2) the `M-D-YYYY` in `logs\M-D-YYYY test.log` (banner); (3) the same two clock
fields in the text log; (4) `.xdb`: the 8-byte TDateTime at sector offset 72 (port) and 312 (sector), and header offset 712,
each only if non-zero. Dates are NOT zero padded (`3-14-2026`, `3/14/2026 3:09:25 PM`: en-US `M/D/YYYY h:mm:ss AM/PM`).

**Recommendation: A (pinned clock) for all goldens**, B only as documented fallback.
- A gives literal byte-identity with no masks to maintain, and the mask list in B is easy to get subtly wrong (it already
  needed a fix for non-padded dates while this was written). Golden generation is a one-off in Docker, where faketime works.
- A also exercises the port's date formatting, which B hides. The port needs a clock hook anyway: a `Now` indirection read from an env var/command line
  (`TWXP_FAKE_NOW`, local time, treated as frozen), a few lines natively on Linux/macOS/Windows; libfaketime also works on a native Linux FPC binary.
- Things to know about A under Wine 10 (all measured here):
  1. Debian's `libfaketime:i386` (0.9.10) does NOT work: the oracle's Wine host (`/opt/wine-stable/bin/wine`, the 32-bit loader) is i386 and the
     packaged i386 lib silently fakes nothing (symbol-version lookups fail; `date` under it prints the real time).
     Upstream libfaketime 0.9.12 built with `-m32` works. `faketime/Dockerfile` builds it.
  2. Only the i386 wine host should be preloaded. With the (working, amd64) packaged lib applied to everything under a frozen clock, Wine hung at
     startup in my probes (cause not isolated; wineserver is x86_64 and was the only process that lib could fake). `faketime/wine-faketime` starts
     wineserver unpreloaded (`wineserver -p`) and preloads only `wine`; that setup ran all ~190 runs without a hang.
  3. `FAKETIME_DONT_FAKE_MONOTONIC=1`, `FAKETIME_NO_CACHE=1`; the clock is frozen (`2026-03-14 15:09:26`), every timer still works because
     Wine's timers use the real monotonic clock.
  4. QUIRK: the pinned `15:09:26` is printed as `3:09:25 PM`. The stored TDateTime is 46095.63155092592 = 15:09:26.000 to the double's precision,
     and the Delphi 2007 RTL `DateTimeToStr` truncates milliseconds (the double is 54565.9999... s). FPC's `DateTimeToStr` may round and print `:26`.
     The port's text must equal the golden `:25`, so (a) choose a pin whose fraction is exact, e.g. `12:00:00.000` (A2 below), and (b) add a
     unit test of the port's `DateTimeToStr` on the xdb TDateTime values.
- The port-side requirement for A is therefore: a clock hook, the oracle's en-US `FormatSettings`, and the same truncation for the
  `Connection accepted/lost` text and the log file name `M-D-YYYY`.

Pin at exactly 12:00:00 (`A2-pin-noon`, 3 runs): prints `3/14/2026 12:00:00 PM`, stored TDateTime `46095.5` exactly, all streams 3/3 identical. Use this pin.

| study | runs | status ok | proxy->terminal | proxy->server | .xdb | log file | var dump | script list |
|---|---|---|---|---|---|---|---|---|
| A2-pin-noon | 3 | 3 | 3/3 | 3/3 | 3/3 | 3/3 | - | - |

### Chunk policy (how the fake server cuts server data)

The proxy reads whatever has arrived (TCP.pas:1337 `tcpClientOnRead`, 256-byte `ReceiveBuf` loop) and: runs `ProcessTelnet` on that read only
(NO parser state kept between reads: `Func := None` is a local, TCP.pas:1491, so an IAC sequence split over two reads is misparsed), forwards the read to the terminals
as ONE `SendText` (wrapped in CR/clear-line/move-up/prompt while a `$` menu is open: TCP.pas:1357), and applies quick-text replacement per read.
So terminal bytes CAN depend on read boundaries when a menu is open, a quick-text pattern spans a boundary, or an IAC is split.
Policies measured (`--policy`): `coalesce` (one send per gate window), `recorded` (the tap's chunks, 0 ms or 5 ms apart),
`split:64` / `split:1` (stress: every send cut into 64-byte / 1-byte pieces, 0 ms apart):

| study | runs | status ok | proxy->terminal | proxy->server | .xdb | log file | var dump | script list |
|---|---|---|---|---|---|---|---|---|
| coalesce (A1-pinned)-new | 20 | 20 | 20/20 | 20/20 | 20/20 | 20/20 | - | - |
| P1-recorded0-new | 20 | 20 | 20/20 | 20/20 | 20/20 | 20/20 | - | - |
| P3-split64-new | 10 | 10 | 10/10 | 10/10 | 10/10 | 10/10 | - | - |
| P4-split1-new | 5 | 5 | 4/5 | 5/5 | 5/5 | 5/5 | - | - |
| coalesce (A1-pinned)-ports | 20 | 20 | 20/20 | 20/20 | 20/20 | 20/20 | - | 20/20 |
| P1-recorded0-ports | 20 | 20 | 20/20 | 20/20 | 20/20 | 20/20 | - | 20/20 |
| P2-recorded5-ports | 10 | 10 | 10/10 | 10/10 | 10/10 | 10/10 | - | 10/10 |
| P3-split64-ports | 10 | 10 | 10/10 | 10/10 | 10/10 | 10/10 | - | 10/10 |
| P4-split1-ports | 5 | 5 | 1/5 | 5/5 | 5/5 | 5/5 | - | 5/5 |
| coalesce (A1-pinned)-clv | 10 | 10 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 |
| P1-recorded0-clv | 10 | 10 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 |

Findings:
- `coalesce`, `recorded` (0 ms and 5 ms) and `split:64` give byte-identical terminal output, proxy->server stream and `.xdb` in every run, and
  `recorded` output is byte-identical to `coalesce` output (checked by sha across policies for new/ports/clv). About 190 runs in total across all policies except `split:1`, no chunk-related difference.
- `split:1` (stress) is NOT reproducible: terminal output differs between runs (new 4/5, ports 1/5 identical); proxy->server and `.xdb` stay identical.
  Mechanisms seen: (a) an IAC command split over reads leaks its tail into the terminal stream (`ff fc 05` arrived as `ff` | `fc 05`:
  the 2 bytes `fc 05` appeared in the terminal output after "Connection accepted"); (b) while a script prompt/menu is active, the proxy wraps EVERY read in
  `CR ESC[K ESC[1A ... prompt`, so the number of reads changes the output (ls_Ports run: 20415 vs 19855 bytes).
- Decision: replay with `coalesce` (default): fewest read events (one send per causal gate window), zero measured sensitivity, no timer dependence
  (gap 0), replay of a 40-key session takes ~1 s, and its output equals the live session's. `recorded` is kept as a documented alternative. Do not
  use the tap's chunk boundaries as ground truth: they are the tap's `recv()` boundaries, not TWGS's. The port MUST still process a read like the
  oracle (per-read telnet parse, per-read menu wrapper), because that behaviour is observable.

### Other suspects

- **Banner client IP**: "Active connection detected from: 10.77.0.10". Fixed by giving the runner a static IP in the compose network
  (the port must be run from the same address, or the banner masked).
- **Menu state leaking between clients / state between replays on one proxy**: YES, both (experiment `leak_experiment.py`, output `out/replay-dryrun/runs/leak/`): (1) a second replay on the same proxy process stalls: the telnet option state
(`FOptionSent`) is per proxy, not per client, so the second terminal never receives the `IAC WILL 3/0/1` the first one got and the driver's
first anchor (`...ff fb 03 ff fb 00 ff fb 01 Main> `) never appears; (2) `$` then `d` on client A, drop client A: client B connecting later
sees the proxy still inside the menu (`d` prints `Sector> `): menu state is global and survives the disconnect. => the proxy MUST be restarted
(fresh `.xdb`, fresh process) for every replay; the port must reproduce this global state only if a test depends on it (none of ours do).
- **Scripts using time or getRnd**: the three T6 scripts (and `EP_ansi`) use neither (grep of the sources); `1_*` and `pro_ZTM4` do.
  Scripts using `setDelayTrigger`, `getDate/getTime`, `getRnd`, `delay` are NOT replay-deterministic without a pinned clock
  and seeded RNG; exclude them from T6 or pin the RNG in the port and compare structurally.

## T6 dry run (oracle)

Scripts (shipped, from `corpus/scripts/twxs27/`; staged by `docker cp` into the oracle's `Scripts` dir), each recorded WHILE running live against
TWGS through the tap and then replayed (`inject/t6-*.json` adds `$ s i` and, for ls_CLV, `$ s v`):

| script | what it does under replay | server bytes (p2s) | terminal bytes | outputs compared |
|---|---|---|---|---|
| `ls_CLV` | sends `^Q/`, `clvq`, parses the player list into arrays, echoes banner, waits on a text-out trigger (`!`) | 122 | 146350 (incl. dump) | p2s, terminal, `script-list.txt`, `var-dump.txt` (44811 bytes, 10/10 identical) |
| `dny_quicklogs` | `cd`, waitFor/getWord of the date, answers `[Pause]`, quits the computer; halts | 135 | 17621 | p2s, terminal, script-list (empty: script halted) |
| `ls_Ports` | echo menu, `getConsoleInput`, `^RQ` CIM update + `waitfor ENDINTERROG`, port table over all 1000 sectors; user quits | 118 | 18525 | p2s, terminal, script-list |
| `EP_ansi` (extra) | echo only: SGR/background/CP437 box drawing, 1 ms output buffer | 114 | 21575 | p2s, terminal |

A final variable dump is only possible for a script that is paused on a trigger (ls_CLV). A script that waits in `getConsoleInput`
is killed by `$` instead of opening the menu (oracle behaviour, see oddities), and a halted script has no variables.
Replay reproduces the live bytes: the fake server accepted the proxy's bytes as `ok` in every run, i.e. the scripts sent exactly the
recorded commands in the recorded order, which is the T6 "bytes sent to the server" criterion; terminal echo and dump are byte-identical
across runs (tables above).

## Golden layout and comparison rules (proposal; nothing is written to `fixtures/golden/` without owner approval)

```
fixtures/golden/replay/
  MANIFEST.tsv                       session, oracle build, pinned clock, sha256 + size of every file below
  <session>/                         new-player, returning-player, script-ls_CLV, script-dny_quicklogs, script-ls_Ports, script-EP_ansi
    session.srv.jsonl                INPUT: recorded server conversation (the tap output, as is)
    session.term.jsonl               INPUT: recorded terminal keys + anchors
    inject.json                      INPUT (T6 only): menu interactions to run at the end
    expected/term.recv.raw           T5: every byte proxy -> terminal
    expected/p2s.raw                 T5/T6: every byte proxy -> server
    expected/test.xdb                T3: the proxy database after the session
    expected/var-dump.txt            T6: `$ s v <enter>` dump (only where the script is still resident: ls_CLV)
    expected/script-list.txt         T6: `$ s i`
    expected/proxy.log               optional: logs\<date> test.log
```

All `expected/*` files are produced by the ORACLE with the clock pinned (`FAKETIME` below) and the chunk policy `coalesce`.
Inputs and expected outputs are committed together; the manifest records the pin so the port run uses the same.

| test | what runs | comparison rule |
|---|---|---|
| T3 DB write | replay `session` through the proxy, fetch `data/test.xdb` | `test.xdb` byte-identical to `expected/test.xdb` (clock pinned). Fallback without a pinned clock: `normalize.norm_xdb` on both sides (the 8-byte `TDateTime` stamps at sector offsets 72 and 312, header 712, only where non-zero) |
| T5 telnet | same run | `term.recv.raw` and `p2s.raw` byte-identical to `expected/` (clock pinned). Fallback: `normalize.norm_term` (the two `DateTimeToStr(Now)` fields of "Connection accepted/lost" and the date in the banner's log file name). Also required: `fake-result.json` status `ok` (the proxy->server stream matched the recording byte for byte, i.e. the proxy performed the same telnet negotiation) |
| T6 VM | replay with `inject.json` | bytes to the server (`p2s.raw`), terminal output (`term.recv.raw`), `var-dump.txt`, `script-list.txt` byte-identical |

## Proposed Makefile text (not applied)

```make
REPLAY_FT := ORACLE_IMAGE=twxreplay/twx-original-faketime REPLAY_FAKETIME="2026-03-14 15:09:26"

image-twx-original-faketime: image-twx-original   ## (throwaway until docker/twx-original absorbs it)
	docker build -t twxreplay/twx-original-faketime -f tests/replay/faketime/Dockerfile tests/replay/faketime

replay-record: ## record the six sessions through the tap (needs twgs; writes out/replay-dryrun/rec)
	python3 tests/replay/record_all.py

test-replay-oracle: image-twx-original-faketime ## T3/T5/T6 replay through the oracle, N runs must be identical
	python3 tests/replay/study.py --rec sess-new --n 5 --tag t-new --env ORACLE_IMAGE=... --env REPLAY_FAKETIME=...
	python3 tests/replay/compare_runs.py out/replay-dryrun/runs/t-new     # exit status to be added: nonzero on any diff

test-replay-port: build ## same replays through twxpd (to be written in Phase 2; same lab.replay_once with the port service)
```

## Oracle oddities seen (matter for the port)

(`TCP.pas` line numbers are those of `Source/TWX27/TCP.pas` at commit 9c9e62a; the file has since moved to `Source/TWX27/core/`.)

1. Telnet parser state is not kept between reads (`TTelnetSocket.ProcessTelnet`: `Func := None` is local). An IAC sequence split over two reads leaks
   its tail into the terminal stream (observed with 1-byte server writes). Whole-sequence boundaries (what TWGS does: one 3-byte write per option) are safe.
2. Telnet option state (`FOptionSent`) is global to the proxy, not per terminal: a second terminal does not get `WILL 3/0/1` again.
3. Proxy menu state is global and survives client disconnects.
4. While a menu or script prompt is active every server read is re-emitted as `CR ESC[K ESC[1A <data> CRLF <prompt>`: terminal output depends on read boundaries then.
5. Handshake: the proxy sends `IAC DO 246` to the server before the server says anything, and `IAC DO 246` to each terminal. A terminal reply (any verb for
   option 246, e.g. `WONT`) makes it send `WILL 3`, `WILL 0`, `WILL 1`; a terminal that does not answer never gets them. Our terminal client refuses every option
   (`tnclient.refuse_options`); the port run must use the same client. Toward the server the recorded stream is: `ff fd f6`, then replies
   `ff fb 03`, `ff fb 00 ff fb 01 ff fb 00 ff fc 18 ff fc 1f ff fc 20 ff fc 21 ff fc 22 ff fc 27 ff fc 24` (TWGS opens with NUL, DO 246, WILL 0, DO 0, WILL 1, WILL 3, WONT 5, DONT 24 1f 20 21 22 ...).
6. Dates are en-US, unpadded: `3/14/2026 3:09:25 PM`; log file `logs\3-14-2026 test.log`. `DateTimeToStr` truncates: TDateTime 46095.63155092592 (15:09:26.000) prints `3:09:25 PM`.
7. `$` while a script waits in `getConsoleInput` terminates the script instead of opening the menu; a script paused on a trigger lets `$ s v` dump variables.
   The variable dump of ls_CLV (all 4x200-element arrays) is 146 KB and takes ~25 s: the proxy pushes it through the 1 ms output timer one line at a time.
8. The `.xdb` on disk is up to date while TWXP is running (write-through): copying it after the session already holds every update, and the live-session `.xdb` equals the replayed one.
   No uninitialised padding or ShortString slack varied in any run; the only varying bytes were the `Now` stamps.
9. `docker compose restart` of the oracle container gives a clean proxy (the entrypoint wipes `data/*`, `logs/*`, `twxp.cfg`, `*.dat` and re-provisions, 12 s). A faster start by restoring a
   provisioned snapshot with `TWX_KEEP_DATA=1` failed: the "accept external connections" setting is not on disk until TWXP exits, so the restored proxy answers "External connections are disabled".
10. TWGS prints its own wall-clock (rankings `11/28/54 09:58:56 PM`, log dates): in recordings it is frozen, which is what makes replays reproducible; never record the T6 dump of a script that echoes server time and expect live reproducibility.

## Open problems

- Terminal output is sensitive to read boundaries while a menu is open or inside an IAC; our sessions never have server data in flight while a menu is open, and only the `coalesce` policy is validated for the port. A "menu open while server data arrives" session is not recorded.
- A final variable dump exists only for ls_CLV. The two other server-interactive scripts halt or wait in `getConsoleInput`.
- One server connection per replay (a script that makes the proxy reconnect would get the recording replayed from the start); reconnect/login scripts are not covered.
- `lab.py`/`study.py` need the docker CLI (Linux host). On macOS/Windows runners the port is started natively: `fake_server.py`, `drive.py`, `compare_runs.py` run unchanged, only the orchestration glue has to be written (`lab.replay_once` is ~25 lines).
- `compare_runs.py` has no exit status yet (report only); a CI target must add one.
- The throwaway faketime image is built from the network (apt + GitHub tarball of libfaketime 0.9.12); pinning a checksum is needed before it moves into `docker/`.
- Replays were not repeated with `--recreate` (fresh container instead of `restart`); `restart` kept the Wine prefix and gave identical results.
- The date pin must use an exactly representable time (12:00:00) or the port must replicate Delphi's truncation.

