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

Status: the goldens are committed in `fixtures/golden/replay/` (created 2026-11-28 with owner approval; see its
README). `make test-replay-oracle` replays every committed session through the oracle with a pinned clock and
compares byte for byte. `make test-replay-port` runs the same replays through the port (`port_lab.py`, contract below). Scratch output (recordings,
runs, arm file) lives under `out/replay/` (gitignored, override with `REPLAY_OUT`). The study results below were
measured in the dry run before the goldens were generated (the old paths `out/replay-dryrun/` are gone).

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
| `sessions.py` | the session table (fixture dir, recording, inject spec, scripts to stage, expected-file mapping), clock pin and chunk policy |
| `replay_tests.py` | host-side entry point used by the Makefile: `oracle` (the test), `validate`, `goldens`, `manifest-check` |
| `scripts/rp_menudata.ts` | tiny test script used by the `menu-with-server-data` session (not shipped with TWX) |
| (image) `docker/twx-original-pinned/` | oracle image with a pinnable clock (libfaketime 0.9.12, sha256-pinned, i386 loader only) |
| `inject/*.json` | T6 injected menu interactions (script list, variable dump) |
| `port_lab.py` | the port side (`make test-replay-port`): one throwaway container per replay; `--policy`/`--gap-ms`/`--hold-ms` for experiments; after the coalesce replays it also runs the fragmenting replay (below) |
| `policy_lab.py` | oracle replays under another chunk policy in the private project `twxsplit` (`oracle`), their run-to-run stability (`stable`), and expected files from them (`expected`, written under `out/replay-split/`, never `fixtures/`) |
| `scn_sessions.py`, `scn_replay.py`, `scn_record_inner.py` | scenario script sessions (nested set `fixtures/golden/replay/scenario/`): table, host-side record/study/goldens, in-container recorder (section "Scenario script sessions") |
| `rnd_probe.py`, `scripts/rp_rnd.ts` | getRnd probe: pinned originals vs port, Delphi-LCG seed search, same seed through FPC's `Random` |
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

**Reply hold** (per-session, optional). `replay.json` may carry `"sessions": {NAME: {"reply_hold": {"event": SEQ, "ms": N,
"data_sha256": H}}}`. The fake server then sends the one `send()` that carries recorded server event `SEQ` N milliseconds
after the moment its gate opened (the proxy has sent every byte that preceded it); the wait is real time, the proxy's
bytes are still compared while it waits, and nothing else changes (gates, `coalesce`, every other send). `sessions.reply_hold()`
verifies that `SEQ` is a server data event whose bytes hash to `data_sha256`, so a re-recording cannot silently hold another
reply. Both runners honour it: the oracle (`replay_tests.py oracle` -> `lab.replay_once(hold=...)` -> arm file key `hold`)
and the port (`port_lab.py` -> `fake_server.py --hold-event SEQ --hold-ms N`). Only `script-dny_quicklogs` has one: event 125,
20 ms (the server's reply `<Re-Display>` + command prompt to the script's final `send "*  "`; the script halts right
after sending, and the original prints "Script terminated" before that reply unless the reply arrives within about 1 ms).
Sessions without the key replay with no delay, exactly as before. `delay_fake_server.py` / `order_study.py` and
`port_lab.py --fake-delay-ms` are the older study tools (they delay by sleeping in `send()` and are experiments only; giving
`--fake-delay-ms` switches the session hold off). Re-capturing one session's expected files (owner approval only):
`OWNER_APPROVED=yes python3 tests/replay/replay_tests.py regen [--n 10] SESSION` (writes nothing unless all runs are identical).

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
OWNER_APPROVED=yes make replay-record        # all seven sessions, ~6 min, resets TWGS between them; writes out/replay/rec
python3 tests/replay/record_all.py new return # subset (`return` must follow `new` without a TWGS reset: it does)
```
Recordings become golden inputs, so `make replay-record` and `make replay-goldens` need `OWNER_APPROVED=yes` and
`replay-goldens` refuses to run while `fixtures/golden/replay/` exists.
Each session: fresh TWGS (`reset-twgs.sh` inside the `twxreplay` twgs container), fresh proxy (empty `.xdb`), runner connects
to the oracle, tap records the server side, `record_session.py` records the keys. The shipped T6 scripts are copied into the
oracle's `Scripts` dir with `docker cp` (they are not in the MSI's set; the port run must stage the same files).

## How to replay (oracle now)

```
python3 - <<'EOF'
import sys; sys.path.insert(0, 'tests/replay'); import lab, json
lab.up('replay', env={'REPLAY_FAKETIME': '2026-03-14 12:00:00'})      # oracle image twx/twx-original-pinned
r = lab.replay_once(lab.OUT/'rec/sess-ports.srv.jsonl', lab.OUT/'rec/sess-ports.term.jsonl', lab.OUT/'runs/mine',
                    inject=json.load(open('tests/replay/inject/t6-ports.json')),
                    scripts=['corpus/scripts/twxs27/ls_Ports.ts'])
print(r)
EOF
python3 tests/replay/study.py --rec sess-new --n 20 --tag mytag [--env 'REPLAY_FAKETIME=2026-03-14 12:00:00']
python3 tests/replay/compare_runs.py out/replay/runs/mytag [--mask] [--expected fixtures/golden/replay/new-player/expected]   # exit status 1 on any difference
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

Every difference, with its cause (evidence: `compare_runs.py out/replay/runs/A0-real-new`):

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
     Upstream libfaketime 0.9.12 built with `-m32` works. `docker/twx-original-pinned/Dockerfile` builds it.
  2. Only the i386 wine host should be preloaded. With the (working, amd64) packaged lib applied to everything under a frozen clock, Wine hung at
     startup in my probes (cause not isolated; wineserver is x86_64 and was the only process that lib could fake). `docker/twx-original-pinned/wine-faketime` starts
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
- **Menu state leaking between clients / state between replays on one proxy**: YES, both (experiment `leak_experiment.py`, output `out/replay/runs/leak/`): (1) a second replay on the same proxy process stalls: the telnet option state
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

## Golden layout and comparison rules (as committed)

```
fixtures/golden/replay/
  README.md  MANIFEST.tsv  replay.json         provenance, sha256 of every file, clock pin + policy
  <session>/                                   new-player returning-player script-ls_CLV script-dny_quicklogs
                                               script-ls_Ports script-EP_ansi menu-with-server-data
    server.srv.jsonl      INPUT  recorded server conversation (tap output, as is)
    terminal.term.jsonl   INPUT  recorded terminal keys + anchors
    inject.json           INPUT  (T6 sessions) menu interactions run at the end
    scripts.txt           INPUT  repo-relative paths of the scripts to stage (empty file = none)
    expected/term.recv.raw   every byte proxy -> terminal                    (T5, T6)
    expected/p2s.raw         every byte proxy -> server                      (T5, T6)
    expected/test.xdb        the proxy database after the session            (T3)
    expected/proxy.log       logs\3-14-2026 test.log                         (text log)
    expected/script-list.txt `$ s i` (T6 sessions)
    expected/var-dump.txt    `$ s v` (only script-ls_CLV: the only script still resident with variables)
```

All `expected/*` files are produced by the ORACLE with the clock pinned (`2026-03-14 12:00:00`) and the chunk policy `coalesce`.

| test | what runs | comparison rule |
|---|---|---|
| T3 DB write | replay `session`, fetch `data/test.xdb` | `test.xdb` byte-identical to `expected/test.xdb` (clock pinned). Fallback without a pinned clock: `normalize.norm_xdb` on both sides |
| T5 telnet | same run | `term.recv.raw` and `p2s.raw` byte-identical; `fake-result.json` status `ok` (the proxy->server stream matched the recording byte for byte, i.e. the same telnet negotiation) |
| T6 VM | replay with `inject.json` | `p2s.raw`, `term.recv.raw`, `var-dump.txt`, `script-list.txt` byte-identical |

`compare_runs.py RUNS --expected DIR` implements all three: exit status 0 only if every run equals the expected files byte for byte
and every run has `fake-result.json` and `drive-result.json` with status `ok`; 1 otherwise (with a per-range diff); 2 if there are no runs.

## Make targets

| target | what |
|---|---|
| `make image-twx-original-pinned` | builds `twx/twx-original-pinned` (part of `make images`) |
| `make replay-record` | OWNER APPROVAL (`OWNER_APPROVED=yes`): records the sessions against real TWGS into `out/replay/rec` |
| `make replay-goldens` | OWNER APPROVAL: validates the recordings (5 identical replays each) and writes `fixtures/golden/replay` |
| `make replay-scn-record` | OWNER APPROVAL: records scenario cases (`SCN=...`, default all) live through the oracle into `out/replay-scn/rec` |
| `make replay-scn-study` | `SCN_N` (5) pinned-oracle replays of each scenario recording, run-to-run comparison (`out/replay-scn/study/<tag>`) |
| `make replay-scn-goldens` | OWNER APPROVAL: `SCN_TAG=<study> SCN='...'` writes 5/5-identical sessions into `fixtures/golden/replay/scenario` (never overwrites) |
| `make test-replay-oracle` | `REPLAY_N` (default 2) replays of every committed session through the pinned oracle, byte-compared with `expected/`; first checks `MANIFEST.tsv`; exit 1 on any difference. Every replay is its own container (see "Parallel runs"), `JOBS` at once |
| `make test-replay-port` | replays every session through `twxpd` (linux, and win64 under Wine) and compares with `expected/`; one `port_lab.py` process per (target, session), `JOBS` at once |
| `make test-t1-wine` | T1 through the win64 `twxc.exe` under Wine, one container per pack, `JOBS` at once |
| `make test-replay-gui` | GUI replays (`tests/gui/replay_gui.py`), one process per (target, session), `JOBS` at once |

**Trace pass-through.** `TWXP_TRACE=trace.jsonl make test-replay-port` (and `test-replay-gui`) passes `TWXP_TRACE`
(and `TWXP_TRACE_REDACT`) into every replay container (`port_lab.trace_env()`), so each run writes a debug trace
(docs/trace.md) to `out/.../prog/trace.jsonl`. The results must not change: tracing is only a file written on the side.
Unset, nothing is passed.

`validate`, `goldens` and `regen` (recording side) still use the private compose project `twxreplay` (`tests/replay/compose.replay.yaml`), torn down at the end; it never touches the `twx` stack.

## Parallel runs

TWGS accepts one connection at a time, but that is a limit of ONE TWGS instance. Nothing is shared between test instances, so any number can run at once on one host, from several checkouts, by several agents.

- **Naming and cleanup.** Everything a parallel run creates is named `twxpar-<id>-...` (`<id>` = `$PAR_ID` or random) and labelled `twxpar=1 twxpar.run=<id>`; compose stacks use the project name `twxpar-<id>-<part>`. The runner removes exactly those at exit, on Ctrl-C and on TERM (`tests/harness/par.py`, `par.sh`). The shared `twx` project is not used. Outputs go to `out/par/<target>/<id>/` (own log per instance).
- **No network for replays.** The original's welcome banner prints the terminal's address, and the goldens contain `10.77.0.10`. Per-instance Docker networks cannot all have that subnet, so the oracle replay runs fake server, original (Xvfb + Wine) and terminal driver in ONE container (`oracle_inner.py`) with `10.77.0.10` as an alias on `lo` and `gameserver` as that address in `/etc/hosts` (the same design `port_lab.py` uses for `twxpd`). No network, no published port, nothing to collide: the container count is the only limit. Each replay starts a fresh original, as the lab's restart did.
- **Compose stacks** (`verify-headless`, `test-oracle`) get one private project per part, hence one Docker network each, drawn from Docker's address pool (about 30 networks on a default install): 2 for `verify-headless`, up to 4 for `test-oracle`.
- **`JOBS`** (env or `--jobs`) is the number of instances at once. Default: a quarter of the cores, at most 8. `JOBS=1` is serial. Units that fail never stop the others; the report lists every unit in a fixed order, then the exit status is 1 if any failed.
- **Host-wide slot limit (`TWX_MAX_SLOTS`).** `JOBS` limits one invocation only; several agents or worktrees running suites at once used to add up to a load of 70. Every launcher of a heavy container (anything running Wine or Xvfb+GUI; TWGS runs under Wine too) therefore also takes slots from one counting semaphore shared by all processes of this user (lock files with `flock` in `${TWX_SLOT_DIR:-${XDG_RUNTIME_DIR:-/tmp}/twx-test-slots}`, outside the repo; the kernel frees the slots of a process that dies, even by SIGKILL). The limit is `TWX_MAX_SLOTS`, default `max(4, cores/3)`. Costs: a replay or fuzz batch through the oracle, a GUI replay and a win64 replay or unit run = 1; a private live stack with TWGS + oracle = 2; a port-side live stack = TWGS 1 + 1 if the port is the GUI; a `verify-scripts` scenario = 4 (5 with `PORT_KIND=gui`); `verify-headless` = 3 (4 for the GUI); the Linux toolchain build/test step = 1 while it compiles; the Linux `twxpd` replays and other toolchain-only containers are not counted. A launcher takes all the slots it needs at once, in FIFO order (it never holds some while waiting for others) and refuses at once if it needs more than the limit. It prints one line to stderr when it starts waiting and one when it stops, with the seconds waited; the test's own timeouts start after that. `make slots` (= `python3 tests/lib/slots.py status`) shows the limit, the holders (pid, label, age) and the waiters. Launch sites use `tests/lib/slots.py` (`with slots.slots(k, label):`), `tests/lib/with_slots.py N -- CMD` (make recipes) or `tests/lib/slots.sh` (shell scripts). Never bypass it. The shared `twx` compose project (`make up`) is exempt.
- **Original start-up.** The original's image bakes the provisioned program state (`docker/twx-original/twx-bake-snapshot`): the original itself creates `data\test.xdb` through the Setup form at build time and writes `TWX2401.dat` when Setup OK is pressed with the database open; both are restored by file copy at start when the requested configuration equals the baked defaults (otherwise the GUI provisioning runs as before). A start takes about 1 s instead of 12 s.

## Contract for the port run (`make test-replay-port`, Phase 2)

Same orchestration as the oracle (`replay_tests.py oracle`: for every session dir, N times: fresh proxy -> `lab.replay_once` -> `compare_runs.py --expected`),
with a `port` service in `compose.replay.yaml` replacing the `oracle` service (a `PROXY_SERVICE` switch in `lab.py`). What the proxy under test must offer:

1. **Fresh process per replay.** Menu and telnet-option state are global to the proxy (see the oddities below); an empty `data/` and `logs/` every time,
   exactly like the oracle entrypoint which wipes them and re-provisions.
2. **Terminal listener** on `port:2300` of the service named in `ORACLE_HOST`/`ORACLE_PORT`, with external connections allowed from the runner. The driver connects
   as the runner at the fixed address `10.77.0.10` (the banner prints it), refuses every telnet option, and sends the recorded keys.
3. **Game server address** `gameserver:23` stored in the database header (`.xdb` Address `gameserver`, ServerPort 23): the fake server has that name in the lab network.
   DB name `test`, 1000 sectors, listen port 2300, auto-connect off (the recorded session types `$ c`), same program settings as the oracle provisioning
   (`docker/twx-original/twx-provision`). The string ends up in `test.xdb`, so it must equal the oracle's.
4. **Clock pinned** at local `2026-03-14 12:00:00`, frozen, read from the environment (`TWXP_FAKE_NOW`, honoured only with the opt-in `TWXP_TEST_MODE=1`; the oracle gets `REPLAY_FAKETIME`).
   The port's `Now` must be en-US formatted (`3/14/2026 12:00:00 PM`, `logs\3-14-2026 test.log`) and stamp the same TDateTime values (46095.5) into the `.xdb`.
5. **Scripts staged**: every path in `scripts.txt` is copied into the proxy's `Scripts` directory under its base name before the session (the oracle run uses `docker cp`).
6. **Outputs fetched** into the run dir the same way `lab.copy_xdb` does for the oracle: `RUN/oracle-data/data/test.xdb` and `RUN/oracle-data/logs/*.log`
   (the `.xdb` is write-through, so it can be copied while the proxy runs; otherwise stop the proxy first). `compare_runs.py` reads exactly those paths.
7. **Read behaviour matters**: process a server read like the oracle (per-read telnet parse with no state kept between reads, per-read menu wrapper); the fake server
   sends with the `coalesce` policy (one `send()` per gate window) for the goldens, and with `split:64` + 5 ms gaps for the fragmenting replay (next section).

## Fragmented server data (`split:N`, `recorded`, gaps)

A real game server's data arrives in many TCP segments; the goldens use `coalesce`. What a proxy shows depends on how many READS it
makes of the data (TCP.pas `tcpClientOnRead`: one ProcessTelnet, one menu/script-prompt wrapper, one ProcessInBound per read), and the
read count depends on arrival TIMING, not only on the bytes:

- With `split:64` and NO gap the fake server's 64-byte sends arrive within microseconds (Nagle merges the tail once the first piece is
  ACKed). The oracle under Wine is slow enough that each FD_READ handler finds the whole burst waiting and reads it in one go: its output
  equals the coalesce golden in every session (5/5 runs each, stable). The port's **win64 build under Wine** gives exactly the same bytes
  (7/7 sessions). The **linux** port reads the first piece before the rest has arrived, so a menu/script prompt open at that moment is
  redrawn around each read: `menu-with-server-data` stalls (the driver's anchor is split by the wrapper), `script-ls_Ports` gets the
  35 extra bytes of a second prompt wrap, and the result varies run to run (first difference at 13804/13868/13932 in three runs).
  That is a race between the proxy and the sender, not a difference in how a read is processed.
- With `split:64` and a **5 ms gap** every piece is its own read in both proxies. The oracle is stable (5/5 identical runs in all 7
  sessions; `menu-with-server-data` and `script-dny_quicklogs` stall at the same byte every run, `script-ls_Ports` emits the same 35
  extra bytes the linux port showed at gap 0), and BOTH port builds are byte-identical to it in every compared file of every session.

Measured (2026-11-28/29; oracle 5 runs per session and policy in project `twxsplit`, port 1 run per cell, 3 for `split:64` gap 5;
"stable" = the oracle's 5 runs byte-identical; port columns count the oracle-stable sessions the port matches byte for byte in
every compared file):

| policy | oracle stable | oracle = coalesce golden | port linux = oracle | port win64 (Wine) = oracle |
|---|---|---|---|---|
| `coalesce` (goldens) | 7/7 | 7/7 | 7/7 | 7/7 |
| `recorded`, gap 0 | 7/7 | 7/7 | 7/7 | 7/7 |
| `recorded`, gap 5 ms | 7/7 | 7/7 | 7/7 | 7/7 |
| `split:64`, gap 0 | 7/7 | 7/7 | 4/7 (menu-with-server-data stalls, dny_quicklogs, ls_Ports differ; varies run to run) | 7/7 |
| `split:64`, gap 5 ms | 7/7 (2 stall, 1 diverges, every run alike) | 3/7 | 7/7 (3 of 3 runs) | 7/7 (3 of 3 runs) |
| `split:16`, gap 0 | 6/7 (ls_Ports: 3 variants) | 6/7 | 2/6 | 6/6 (and ls_Ports equals one oracle variant) |
| `split:16`, gap 5 ms | 7/7 (6 diverge or stall: IAC sequences cut between reads) | 1/7 | 7/7 | 7/7 |
| `split:1`, gap 0 | 3/7 | 3/3 of the stable | 0/3 (an IAC cut between reads, from byte 4 of p2s) | 3/3 |

`split:16` with gaps shows the other per-read effect the README described above: an IAC command cut over two reads is misparsed
(ProcessTelnet keeps no state between reads); the oracle and both port builds misparse it identically.

So the port's read path matches the original read for read; what differs at gap 0 is only how much has arrived when the handler runs.
Winsock semantics reproduced in `core/TWXNet.pas` (`RecvDone`, `PostedReadEvent`): an FD_READ is posted on arrival while reads are
enabled; delivering it disables further FD_READs until the handler calls `recv`; a `recv` that leaves bytes behind posts the next
FD_READ at once (whose handler may then find nothing and produce an empty, but visible, wrapped read); `ReceiveText` reads what
FIONREAD reports; TCP.pas's 256-byte `ReceiveBuf` loop drains everything that has arrived by then.

**The fragmenting replay** (`port_lab.py run` without `--policy`, i.e. `make test-replay-port`): after the coalesce replays every
session is replayed again with `split:64`, 5 ms apart, and compared with the oracle's output under the same policy, taken from
`fixtures/golden/replay/SESSION/expected-split64-gap5/` when present (proposed goldens, owner approval pending), else from
`out/replay-split/split64-gap5/SESSION/expected/` (made by `policy_lab.py oracle --policy split:64 --gap-ms 5 --n 5 --out DIR` then
`policy_lab.py expected DIR --to out/replay-split/split64-gap5`). With neither it prints a `SKIPPED:` line. `--no-frag` leaves it out.
Two sessions stall under this policy (by the oracle's own behaviour), so the step takes about 4 minutes for both targets.

## Oracle clock image

`docker/twx-original-pinned/Dockerfile` (tag `twx/twx-original-pinned`, `FROM twx/twx-original`): libfaketime 0.9.12 built `-m32` in a throwaway stage from the
upstream release tag tarball with a sha256 check, only the 90 KB `.so` and a `wine` wrapper copied into the final image. `REPLAY_FAKETIME="YYYY-MM-DD HH:MM:SS"` pins the clock
(local time, UTC container); unset or empty = real clock.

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

## Scenario script sessions (`fixtures/golden/replay/scenario/`)

The live scenario script cases (`make verify-scripts`, `tests/harness/script_cases.py`: Pack1/Pack2, Zedbot, Mombot, twxs27
attack scripts against TWGS game states from `docker/twgs/SCENARIOS.md`) moved, where possible, into this exact replay form.
Files: `scn_sessions.py` (table: one session per case, `scn-<scenario>-<case>`), `scn_replay.py` (host: `record`, `study`,
`goldens`), `scn_record_inner.py` (in-container recorder), `rnd_probe.py` (getRnd probe).

**Recording** (`make replay-scn-record OWNER_APPROVED=yes [SCN=...]`): per case a private docker network with a TWGS
container (`twx/twgs`, NOT registered: no secret file is mounted, one connection; the banner says "This is an unregistered
TradeWars Game Server" / "Registered to Unknown") restored with `reset-twgs.sh <scenario>`, and ONE `twx/twx-original-pinned`
container holding tap.py, the original (stored login of the scenario player, the script tree of `tests/harness/stage_scripts.sh`,
the case's corpus files) and the recorder. The recorder runs the harness's own case function (imported read only) with a
recording client (`termrec.RecClient` rules; a key whose output does not go quiet within 4 s is sent anyway and labelled
`[busy]`). The clock is pinned during the recording too (`2026-03-14 12:00:00`), so anything a script reads from the clock and
sends upstream is what the pinned replay sends. If the case leaves the game connected, the recorder ends with `$` `c`.

**Inputs of a session** (`<session>/`): `server.srv.jsonl`, `terminal.term.jsonl`, `scripts.txt` (case files), `session.json`
(case key, scenario, stored login, `stage` + `stage_sha256` of the script tree, `reply_delay_ms`). The replay rebuilds the
script tree from `corpus/` and refuses to run when its sha256 differs. `expected/` as in the top-level set, plus
`expected/files/<path>`: files the run wrote in the program dir (newer than the staging, `data/` `logs/` `*.cts` excluded,
the original's `Scripts/` stored as `scripts/`).

**Replay settings** (both proxies, `fake_server.py`):
- `reply_delay_ms` = 20: every server send leaves 20 ms after its gate opened ("REPLY LATENCY"). With instant replies the
  original races "Script terminated" of a script that sends and halts (1_PortFast) against the reply, exactly the
  `dny_quicklogs` race; live TWGS answered after milliseconds and "Script terminated" came first. With 20 ms both studied
  sessions were 5/5 identical and matched the live order.
- A recording that ends with the PROXY closing (`$ c`) has the server's close recorded after it; such server events are only
  "sent" by the proxy's own close (`after_proxy_close`), and a proxy close after every expected byte is then `ok`.
  None of the seven top-level recordings has a server event after the proxy's close, so nothing changes for them.

**What makes a case replayable.** The fake server cannot react: the original fed the recorded bytes must send the same
bytes upstream at the same causal points in every run. `scn_replay.py study --n 5` replays every recording 5 times through
the pinned original (`oracle_par.py`, one container per run) and compares every stream run to run (`compare_runs.py`, incl.
`files/`). Goldens are written only from a 5/5-identical study with fake server and driver `ok` in every run
(`make replay-scn-goldens SCN_TAG=<study> SCN='...' OWNER_APPROVED=yes`, never overwrites a session).

**Port result** (2026-11-29, `JOBS=2 make test-replay-port`): all 16 scenario sessions byte-identical on linux and win64
(Wine) in every compared file, 46/46 units with the top-level set; no known-failing session (`scn_sessions.KNOWN_FAILING_PORT`
is empty). The scenario sessions have no split64 goldens (`--no-frag`). The GUI replay (`make test-replay-gui`) skips
them loudly: `tests/gui/replay_gui.py` has no stored login or script tree.

**Cost**: one replay of the 16 sessions is about 410 container-seconds on the oracle (pro_ZTM4 101 s, 2_Probe 41 s, the
others 18-22 s, about 15 s of each the original's Setup-form provisioning of the stored login, which has no baked snapshot
for `gameserver`), about 105 s wall per run at JOBS=4: `make test-replay-oracle` (REPLAY_N=2) gets about 3.5 min longer.
The port run adds about 2 x 190 s of container time (linux and win64), about 3 min wall at JOBS=2.

**getRnd** (`rnd_probe.py run`, results in `out/replay-scn/rnd/analysis.json`): the pinned clock does NOT pin the original's
random draws. TWXP calls `Randomize` at start; Delphi 2007 seeds `RandSeed` from `QueryPerformanceCounter`, which Wine takes
from the monotonic clock that libfaketime leaves alone (`FAKETIME_DONT_FAKE_MONOTONIC=1`). Three pinned originals drew
different numbers; every draw sequence fits Delphi's LCG (`RandSeed := RandSeed * $08088405 + 1; Result := (RandSeed * Range) shr 32`)
with seeds 0x477cc38b, 0x4a3d7776, 0x4ce4d1c7 (rising: a tick counter). The port (`twxpd`, FPC 3.2.2) draws numbers that fit
no LCG seed, and FPC's RTL `Random` given the same `RandSeed` draws a different sequence (e.g. seed 0x477cc38b: Delphi
182061 764105 853341 640163 755246, FPC 123089 461641 636597 894714 600721). A script's random choices therefore differ
between the original and the port even from the same seed: a compatibility gap (reported, not fixed here). Cases whose
scripts draw random numbers are NOT REPLAYABLE.

**Classification of the 27 cases** (recorded 2026-11-29; study `all2` = 5 pinned-oracle replays of each recording, the
first proxy->server difference quoted from `fake-result.json`; `all2` ran while the host was overloaded (load 70), so every
failure was re-run at low load, JOBS=2 (study `recheck`, 5 runs each): every one failed again the same way; artifacts under
`out/replay-scn/`):

| case | class | evidence |
|---|---|---|
| explorer/pro_ZTM4 | REPLAYABLE (pinned clock + 20 ms latency; stall 120 s, key 400 s) | 5/5 identical (study `ztm4c`). With the default 30 s stall it stalled 5/5 at p2s 31550: the script's own 45 s `setDelayTrigger broadCast` precedes its last broadcast |
| explorer/2_Probe | REPLAYABLE | 5/5 identical |
| trader/1_PortFast | REPLAYABLE (20 ms latency) | 5/5 identical; with 0 ms latency 5/5 stalled: the reply to the final `pt******` beat "Script terminated" (live: the other order) |
| evil-sst/1_SST, evil-sst/2_SST | REPLAYABLE | 5/5 identical each |
| planet-builder/2_BuyDown, 2_Col, 2_MassColonise | REPLAYABLE | 5/5 identical each |
| hostile/dny_quick_foton, Rin_burst_and_retreat, dny_killfig, dny_target, dny_target_dollar, Al_Surround_Photon_2, 2_Ping, Al_Quick_Kill_2 | REPLAYABLE | 5/5 identical each |
| explorer/1_Scout | NOT REPLAYABLE: getRnd (random next warp, `1_Scout.ts`) | 5/5 diverged: p2s 82, recorded `sd497` got `sd673` (4 runs), p2s 112 got `sd751` (1 run) |
| trader/1_Trade | NOT REPLAYABLE: getRnd (random walk, `1_Trade.ts`) | 5/5 diverged at p2s 73-80: recorded `sd98`/`sd977`, got `sd126`, `sd526`, `sd677`, `sd768`, `971` |
| trader/2_WorldTrade | NOT REPLAYABLE: getRnd (`Include/Move.ts`) | 5/5 diverged at p2s 477/557: recorded `ct124`, got `ct917`, `ct543`, `ct418` |
| evil-sst/2_WorldSSM | NOT REPLAYABLE: getRnd (`Include/WorldSSM.ts`) | 5/5 diverged at p2s 360: recorded `yq674`, got `yq393`, `yq281`, `yq990`, `q694`, `yq750` |
| planet-builder/2_MassUpgrade | NOT REPLAYABLE: getRnd (`Include/Move.ts`) | 5/5 diverged at p2s 97-231 (`ct511` vs `ct266`, ...) |
| bot-base/z-bot | NOT REPLAYABLE: getRnd (Zedbot picks a motto, `$RND`) | `all2`: 3 runs diverged at p2s 760/808 (`Z-Bot does MY dirty work!` vs `Edit the  z-mottos.cfg ...`), 2 stalled at 849; `recheck`: 5/5 stalled at p2s 849 of 854 |
| bot-base/z-bot_commands | NOT REPLAYABLE: getRnd (motto announcement `c a <motto>` in the recording, not in the replays) | 5/5 diverged at p2s 760; recorded single-player only (the Wingman part needs a registered TWGS and was skipped by the case itself) |
| bot-base/mombot_running | NOT REPLAYABLE: getRnd (Mombot's Hints/Tips line, `help`) | `recheck`: fake and driver ok 5/5, p2s identical, but 5 distinct terminal streams, first difference at byte 95966 (the hint: e.g. "Need to restart a bot?  Try the 'reboot' command."); `all2`: 4/5 ok, run 4 another hint |
| bot-base/mombot | NOT REPLAYABLE: the stop races an in-flight reply | the case stops Mombot (`$ s x`) while it waits for the TWGS menu after its X/re-enter; live the menu arrived after the stop, in the replay before it and Mombot answers it: 4/5 `extra-bytes` at p2s 252 (`A\r`), 1/5 stalled at 102 |
| bot-base/z-login | NOT REPLAYABLE: two server connections | z-login disconnects ("PLEASE RECONNECT") and the case loads it again, which connects again; the fake server replays one connection |
| explorer/1_ZTM | NOT REPLAYABLE: real-time timer output | with the default 60 s key timeout 5/5 `proxy-closed-early` at p2s 12951-13041 of 25670 (the stop key comes after 448 s of ZTM); with key 1200 s / stall 300 s (study `ztm1`) fake server and driver `ok` 5/5 and p2s (25670 bytes), `.xdb` and log identical 5/5, but the terminal stream is 3/5: 3 bytes in the variable dump differ (`Speed: 257 cmp` vs `277`, a counter `4` vs `2`), values its 60 s `setDelayTrigger updateWindow` (1_ZTM.ts:71) computes from real time |

## Open problems

- Terminal output is sensitive to read boundaries while a menu is open or inside an IAC; only the `coalesce` policy is validated for the port. One session (`menu-with-server-data`) has server data arriving while the menu is open (a script timer sends `d` 4 s after the menu was opened); it replays identically with `coalesce`, which sends the reply in whole reads.
- A final variable dump exists only for ls_CLV. The two other server-interactive scripts halt or wait in `getConsoleInput`.
- One server connection per replay (a script that makes the proxy reconnect would get the recording replayed from the start); reconnect/login scripts are not covered.
- `lab.py`/`study.py` need the docker CLI (Linux host). On macOS/Windows runners the port is started natively: `fake_server.py`, `drive.py`, `compare_runs.py` run unchanged, only the orchestration glue has to be written (`lab.replay_once` is ~25 lines).
- The pinned image still downloads the libfaketime tarball and Debian build packages at build time (tarball is sha256-pinned, apt packages are not).
- Replays were not repeated with `--recreate` (fresh container instead of `restart`); `restart` kept the Wine prefix and gave identical results.
- The date pin must use an exactly representable time (12:00:00) or the port must replicate Delphi's truncation.

