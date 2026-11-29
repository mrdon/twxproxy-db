# fixtures/golden/replay: replay goldens for T3, T5 and T6

Created 2026-11-28 with the repo owner's approval (docs/decisions.md, "Replay goldens"). Do not regenerate,
edit or delete anything here without the owner's explicit approval; if a replay test fails, the port is wrong
until proven otherwise. `MANIFEST.tsv` holds size and sha256 of every other file (this README excluded);
`make test-replay-oracle` checks it first.

## How they were made

1. Seven sessions were recorded once against the real TWGS (`make replay-record`): the original TWXP 2.7.00a
   (oracle) runs behind a tap that records the server conversation, and a recording client records the terminal
   keys with sync anchors (format and sync rules: `tests/replay/README.md`).
2. Each recording was replayed through the oracle with a fake game server (`tests/replay/fake_server.py`) and
   the expected files below were captured from that replay (`make replay-goldens`, which first replays each
   session 5 times and refuses to write anything unless every stream is byte-identical in all 5 runs and the fake
   server reports status `ok`).

| item | value |
|---|---|
| oracle | TWXP 2.7.00a, `twxp.exe` md5 7bd9b86e37974398658a0231f117e500, under Wine 10.0 (winehq-stable, Debian bookworm) |
| image | `twx/twx-original-pinned` (`docker/twx-original-pinned/`), based on `twx/twx-original` |
| clock pin | libfaketime 0.9.12 (github.com/wolfcw/libfaketime v0.9.12, tarball sha256 4fc32218697c052adcdc5ee395581f2554ca56d086ac817ced2be0d6f1f8a9fa), `REPLAY_FAKETIME="2026-03-14 12:00:00"`, frozen, loaded into the i386 Wine loader only |
| why that time | 12:00:00 is exactly representable as a TDateTime (46095.5), so Delphi's truncating `DateTimeToStr` prints `:00` instead of `:59` |
| chunk policy | `coalesce` (consecutive recorded server chunks with no proxy byte in between are sent as one `send()`) |
| game server | TWGS v2.20b (unregistered), test game slot A, seed 2002, 1000 sectors; the recordings freeze its own wall-clock text |
| fixed addresses | runner (terminal) 10.77.0.10 (printed in the banner), game server name `gameserver:23` (stored in `test.xdb`) |

## Reply hold (per-session replay setting)

`replay.json` may hold, per session, `"reply_hold": {"event": SEQ, "ms": N, "data_sha256": H}`: the fake server sends the
one `send()` that carries recorded server event `SEQ` N ms after it became causally allowed (the proxy has sent every
byte that preceded it in the recording), instead of at once. Both the oracle replay and the port replay honour it; the
`coalesce` policy and the causal sync are unchanged, and sessions without the key replay with no delay. Details:
`tests/replay/README.md`, "Reply hold".

Only `script-dny_quicklogs` has one: **event 125, 20 ms**. Event 125 (index and `seq` coincide in
`server.srv.jsonl`) is the server's reply to the script's final `send "*  "`: the 145 bytes `\r ESC[0m \n ESC[1;44m<Re-Display>
...` followed by the `Command [TL=00:00:00]:[264] (?=Help)? :` prompt, sent after the proxy's `\r  ` (the 130th byte of the
proxy->server stream). The script does `send` then `halt`, and the original races "Script terminated" against that reply.

## Layout

Per session directory:

| file | |
|---|---|
| `server.srv.jsonl` | INPUT: recorded server conversation |
| `terminal.term.jsonl` | INPUT: recorded terminal keys + anchors |
| `inject.json` | INPUT (T6 sessions): menu interactions after the last key (`$ s i`, for ls_CLV also `$ s v`) |
| `scripts.txt` | INPUT: repo-relative paths of the scripts to copy into the proxy's `Scripts` dir (scripts are not copied here; they live in `corpus/scripts/` and `tests/replay/scripts/`) |
| `expected/term.recv.raw` | every byte proxy -> terminal |
| `expected/p2s.raw` | every byte proxy -> game server |
| `expected/test.xdb` | the proxy database after the session |
| `expected/proxy.log` | `logs\3-14-2026 test.log` (text log) |
| `expected/script-list.txt` | `$ s i` output (T6 sessions) |
| `expected/var-dump.txt` | `$ s v` dump (only `script-ls_CLV`) |

## Sessions

| dir | covers |
|---|---|
| `new-player` | brand-new player: login, look around, 4 moves, port report, course plot, CIM |
| `returning-player` | returning player (continues `new-player` on the same TWGS state): login, 3 moves, plot |
| `script-ls_CLV` | T6: ls_CLV (`^Q/` and `clvq`, array parsing, text-out trigger); `$ s i`, `$ s v` (146 KB variable dump) |
| `script-dny_quicklogs` | T6: dny_quicklogs (daily log, `[Pause]`, halts); `$ s i` |
| `script-ls_Ports` | T6: ls_Ports (console menu, `^RQ` CIM update, port table over 1000 sectors); `$ s i` |
| `script-EP_ansi` | T6: EP_ansi (SGR colours, backgrounds, CP437 box drawing); `$ s i` |
| `menu-with-server-data` | the proxy menu (`$`) is open while server data arrives: a test script (`tests/replay/scripts/rp_menudata.ts`) sends `d` 4 s after loading; the proxy re-wraps the read |

## Which test uses what

| test | files | rule |
|---|---|---|
| T3 database write | `expected/test.xdb` | byte-identical |
| T5 telnet | `expected/term.recv.raw`, `expected/p2s.raw` | byte-identical, and the fake server must report status `ok` (the proxy's whole outgoing stream matched the recording) |
| T6 script VM | `expected/p2s.raw`, `expected/term.recv.raw`, `expected/var-dump.txt`, `expected/script-list.txt` | byte-identical |
| (text log) | `expected/proxy.log` | byte-identical (compared by the same runs) |

No masks are applied: the clock is pinned, so every stream is literally identical across runs.
Port requirements (clock hook, fresh process, staging) are in `tests/replay/README.md`, "Contract for the port run".
Regenerating needs the owner's approval: `OWNER_APPROVED=yes make replay-record replay-goldens` (and the owner must remove this directory first).

## Changes after the first commit

### 2026-11-28: `script-dny_quicklogs/expected/term.recv.raw` regenerated with a 20 ms reply hold (owner approved)

Why: the first goldens were captured with the fake server replying at once (0 ms). With that, the oracle (original TWXP
under Wine) prints the game's reply (`<Re-Display>` + prompt) BEFORE "Script terminated", which only happens when the
reply reaches the proxy within about 1 ms of its last byte; with any delay of 1 ms or more, and in the live recording
against real TWGS (about 150 ms), "Script terminated" comes first. The golden therefore encoded a sub-millisecond race
and the native Linux port, which does not share Wine's extra socket notifications, could not match it (decision of
2026-11-28 in `docs/decisions.md`). Now the fake server holds event 125 for 20 ms (`replay.json`, see above); the oracle
is stable at that delay and both port builds are byte-identical to it.

Re-capture: the committed inputs of that one session were replayed 10 times through the oracle with the hold
(`OWNER_APPROVED=yes python3 tests/replay/replay_tests.py regen --n 10 script-dny_quicklogs`); all streams were
byte-identical in 10/10 runs and the fake server reported `ok`. Images used: `twx/twx-original-pinned`
`sha256:a7ec757cac0fa21aff3ac01687766973f4502790358e7e8bee1e8e36abf5af14` on `twx/twx-original`
`sha256:bfd400a06ebb5a1bd6e13df14551ac20ea88ce2950c01950ede2c5ba48926c68`, clock pinned at 2026-03-14 12:00:00.

Files changed (everything else under this directory is byte-for-byte what it was):

| file | change |
|---|---|
| `script-dny_quicklogs/expected/term.recv.raw` | same size (17623 bytes), content differs: the 145-byte reply block (event 125) now follows the 65-byte `\r\nScript terminated: ...dny_quicklogs.ts\r\n\r\n` block instead of preceding it; nothing else changed |
| `replay.json` | added the `sessions` / `reply_hold` entry |
| `MANIFEST.tsv` | rows of `replay.json` and of that `term.recv.raw` (size, sha256) |
| `README.md` | this note |

`script-dny_quicklogs/expected/{p2s.raw,test.xdb,proxy.log,script-list.txt}` are unchanged (same sha256).

## Fragmented-data goldens (added 2026-11-29, owner approved)

Each session also has `expected-split64-gap5/`: the original's output when the fake server cuts its data into 64-byte sends with a 5 ms gap, so every piece is a separate read in the proxy. Generated from 5 identical oracle runs per session with `tests/replay/policy_lab.py` (`oracle --policy split:64 --gap-ms 5 --n 5`, then `expected`). Two sessions stall under this policy in the original itself, and the expected files record that. The port must match these byte for byte as well; `port_lab.py` runs the comparison after the normal one. The `expected/` sets above were not changed.
