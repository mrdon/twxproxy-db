# Files written by the original TWX Proxy 2.7.00a (Wine oracle)

Produced by `make test-oracle` (`tests/harness/oracle_flow.sh`): TWGS reset to its snapshot, the oracle restarted
with a fresh program dir and an empty `test` database (1000 sectors), a new player logged in through the proxy.
None of these files is a golden; they are candidates for fixtures that the owner may approve later. The player's
start sector, the sectors reached and the port found differ from run to run (TWGS picks a random start sector).

| path | what it is | how it was produced |
|---|---|---|
| `xdb/pre_export.xdb`, `xdb/pre_export.cfg` | the live `data\test.xdb` (+ `test.cfg`) copied after the walk and the Data-menu checks, immediately before the `.TWX` export | `cp` inside the oracle container while TWXP is running (the database is written through; the cache only avoids rewriting identical bytes) |
| `xdb/probe_1 .. probe_6 .xdb`, `probe_5b.xdb` | the same file after each stage of `oracle_probe.ts` (`setSectorParameter` add / delete), `probe_5b` after the tray import that reopens the database | stage N is triggered by typing `~` at the terminal; each copy is taken once the script echoes `stage N done` |
| `xdb/final.xdb`, `final.cfg` | the database at the end of the session (after the crafted import, quit, "Connection lost") | `@snap final` |
| `xdb/import_keep.xdb`, `import_overwrite.xdb` | a fresh database after importing `twx/session.twx` (keep-recent Yes / No) | `twx-import-twx FILE keep|overwrite` on a freshly restarted oracle |
| `xdb/playback_A.xdb` | a fresh database after `cap/span.cap` was played back: identical to a new database (353,072 bytes, no sector touched) | `twx-play-cap` on a freshly restarted oracle |
| `twx/session.twx` | `.TWX` export of `xdb/pre_export.xdb` (96,256 bytes) | tray menu `Data > Export TWX File` driven by `twx-export-twx` |
| `twx/final.twx` | `.TWX` export of `xdb/final.xdb` | same |
| `twx/roundtrip_keep.twx`, `roundtrip_overwrite.twx` | export of the database that imported `session.twx` | `twx-import-twx` then `twx-export-twx` |
| `cap/span.cap` | binary capture of a clean span of play: `F` (fighters) `1` `D`, `D`, three or more warps with `D` at each, computer port report `C R`, CIM report `^ R Q`. Frames tile the file exactly; payload equals the bytes the test terminal received in the span (`terminal.span.raw`) | Setup > Logging with "Log ANSI codes" and "Log as binary" ticked (`twx-setup-logging`, two passes: Log off, OK; Log on + both boxes, OK) and a copy of `logs\<date> test.cap` taken when the span ended |
| `cap/full.cap` | the same file at the end of the session: `span.cap` + the rest + the unframed text `\r\nConnection lost. (<date time>)` that `TModLog.WriteLog` appends | copy after `Connection lost.` |
| (not copied here) `in/*` | inputs the test generated inside the oracle volume (`crafted.twx`, `timing.cap`, `wrap.cap`, `slow.cap`, `late*.cap`, `marker.cap`, `probe_*.cap`): built by `tests/harness/twxexport.py` and `capfile.py`, NOT written by the original; their text is in `test_oracle.py` / `test_oracle_offline.py` | `oracle.Rpc.put` |

The Wine oracle's clock is the container's (UTC); `DateToStr` gives `MM-DD-YYYY` file names (`11-29-2026 test.cap`).
Readers: `tests/harness/xdb.py`, `twxexport.py`, `capfile.py`. Checks: `test_oracle_xdb.py`, `test_oracle_offline.py`
(findings in `test-results/phase0/oracle/*.json`).
