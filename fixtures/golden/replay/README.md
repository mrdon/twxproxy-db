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
