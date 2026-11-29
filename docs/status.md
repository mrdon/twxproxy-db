# Status

| Phase | State | Gate | Last verifier run | Open issues |
|---|---|---|---|---|
| 0 Environment, oracle, TWGS | done (gate + verifier) | `make up && make test-oracle` | 2026-11-28 run 3: PASS on a clean clone of `5027c4e` (`test-results/verify-phase0c-20261128-183425/`) | plan bullets not met as written: no Pack1 script in the oracle test, `.TWX` export not automated (see below) |
| 1 Core under FPC | in progress | T1 100%, T2/T4 pass, 3 OSes | 2026-11-28 run 1: PARTIAL (`test-results/verify-phase1-20261128-194530/`); findings fixed, run 2 started | high-bit file names on Linux (open) |
| 2 Event loop + networking | done (gate + verifier) | T3, T5, T6 (`make test-replay-port`) | 2026-11-28 run 1: gate met on a clean clone of `5744d0c` (`test-results/verify-phase2-20261128-195246/`) | port mishandles server data split into small TCP segments; coverage gaps (see below) |
| 3 Headless twxpd | in progress | T7 vs TWGS (`make verify-headless`) | - | 4 of 220 live checks fail (see Phase 3 evidence) |
| 4 Lazarus GUI | in progress | T1-T7 + T8 screenshots | - | first Linux (Qt6, GTK2) and win64 builds run; see Phase 4 evidence |
| 5 Packaging | not started | fresh installs, soak | - | - |

## Phase 0 evidence (2026-11-28)

Done on 2026-11-28: the gate command passes and verifier run 3 could not make any part of the gate fail. The gaps listed at the end of this section remain open and are carried forward.

| Item | State | Evidence |
|---|---|---|
| Images build | built | `make images`; FPC 3.2.2, Lazarus 4.8, Wine 10.0; rebuilt without cache by verifier runs 1 and 2 |
| Oracle versions | confirmed | banners `v2.7.00a (Beta)` and `v2.6.21a (Beta)`; see `docs/decisions.md` |
| TWGS test game | running | slot A, seed 2002, 1000 sectors; `make reset-twgs` restores the snapshot (verifier runs 1 and 2) |
| Oracle path end to end | passes | `make test-oracle`: passed in every orchestrator and verifier run |
| DB export | partly | the oracle-written `.xdb` is copied out and checked; `.TWX` export exists only in the GUI menu and is not automated |
| File formats | written and partly confirmed | `docs/file-formats.md`; `.xdb` and settings sections checked against original-written files |
| Corpus | extracted | 5 MSI packs plus `pro211-dist` under `corpus/scripts/`; re-extraction identical (verifier run 2) |
| T1 goldens | committed (owner approved) | `fixtures/golden/t1`: 384 `.cts`, 20 recorded rejections; regeneration identical (verifier runs 1 and 2); native Windows `twxc` agrees on all 404 rows |
| T4 goldens | committed (owner approved) | `fixtures/golden/t4`: 23 settings files; Windows files match the CI run's artifacts (verifier run 2) |
| T3/T5/T6 goldens | committed (owner approved) | `fixtures/golden/replay`: 7 sessions from the pinned-clock oracle; `make test-replay-oracle` 7/7; 27 single-bit corruptions all detected (verifier run 2, with the logs supplied) |

Verifier history:
- Run 1 (`6cca242`): gate not met. No replay goldens; `make build`/`make test` broken. Both fixed since.
- Run 2 (`75da844`): gate not met. The 7 `expected/proxy.log` goldens were excluded by a `*.log` ignore rule, so a clean clone failed `make test-replay-oracle`. Fixed in `66b4509`.
- Run 3 (`5027c4e`): PASS. `make up`, `make test-oracle` twice, its own oracle session, `make reset-twgs`, all three golden manifests in git with matching hashes, `make test-replay-oracle` 7/7 from the clone with no file outside git, T1 regeneration identical, single-bit corruptions detected.

Known gaps against the plan's Phase 0 bullets (not named by the gate sentence):
1. `.TWX` export is GUI-only in the original and is not automated.
2. `test-oracle` runs `pro_ZTM4` from the 2.7 installer, not a `pro211-dist/Pack1` script, and depends on that script's 10-second start window.
3. T3 as the plan words it ("replay a `.cap`") is covered by replay through a fake server instead; `.cap` playback is untested.
4. Replay coverage is narrow: one terminal, one connection, small scripts from one pack, one universe.
5. Health checks test listening state, not a login (by design: TWGS allows one connection).

## Phase 1 evidence (2026-11-28)

Not done: verifier run 1 judged the gate only partly met. Its findings are fixed (CI run 46220651579, all five jobs green: T1 404/404 for `twxc` and `twxc-lite` with the output name checked, T2 on the 7 committed oracle databases, T4 on all 23 settings files, stricter lint at 0 findings); `tests/t4/original_reads_port.sh` shows the original loading the port's settings file and re-saving it byte-identically. Verifier run 2 is in progress.

| Item | State | Evidence |
|---|---|---|
| Layout | moved | `core/`, `gui/`, `apps/` (rename-only commits `c1b6682`, `5acac01`, `fef2e3e`; verifier confirmed pure renames) |
| Core compiles without LCL/VCL/Windows units | all targets | `make build`; CI run 46216279809 (commit `bc1cb4e`): linux, Windows native and cross-built, macOS x86_64, macOS arm64 all pass |
| Compilers | FPC 3.2.2; macOS arm64 on FPC 3.2.4 RC2 | owner decision; official installers, sha256-pinned |
| Core lint | 0 findings | run by `make test`; verifier found blind spots (LCL units, include files, some file APIs) |
| Layout asserts | in place | build fails on a removed padding byte or changed field type (verifier mutation); `ShortHdr` and `TLogEntry` lack a size assert |
| T1 | 404/404, lite and full `twxc` | linux (orchestrator and verifier), win64 under Wine (verifier), Windows native and macOS (CI); runner does not check the output file name for dotted scripts |
| T2 | pass, incomplete | port `twxdump` vs the independent Python reader; a port-created fresh database is byte-identical to the oracle's; the 7 committed oracle databases are not yet wired in (identical when run by hand by the verifier) |
| T4 | pass, incomplete | 14 of the 23 committed settings files round-trip byte-identically; the 2.6.21a and `readback` files are not all exercised; "the original reads the port's output" is untested |
| FPCUnit | 79 tests pass on linux | |
| Script arithmetic | exact | software x87; probe lines identical to the original on every platform |
| Sorting and string equality | exact | emulated Windows collation; all recorded Windows results reproduced |
| String safety | pass | verifier compiled high-bit, BOM and lone-CR scripts with port and original: identical `.cts` and console text |
| 64-bit hazards | none live | verifier grep and build log |

Verifier run 1 findings (open):
1. CI evidence was for an older commit than the one tested (`main` had unpushed commits). `main` is pushed since.
2. T2 and T4 do not cover all committed fixtures, and skip silently.
3. The T1 runner accepts either output name for dotted script names.
4. Three `NotPorted` calls in the GUI code have no line in `docs/not-ported.md`.
5. Lint blind spots; two missing size asserts; the binary named `twxc` is the shim build, not the full core.
6. `Auth.pas` is dead code in the original (in no program file) and was left unported without a recorded reason. Recorded now: it is not part of the 2.7 program, so nothing calls it and no `NotPorted` stub is needed.
7. High-bit bytes in file names are matched as raw bytes on Linux; the original maps them through the Windows ANSI code page. Open.

## Phase 2 evidence (2026-11-28)

Done on 2026-11-28: the gate passes and verifier run 1 found nothing that blocks it. The gaps below are carried forward.

| Item | State | Evidence |
|---|---|---|
| Event loop, timers | implemented | FIFO posts, VCL-style timers, one thread, idle CPU 0 (verifier) |
| Networking | implemented | ScktComp-shaped sockets on lNet's event layer; lNet pinned and checked |
| `twxpd` | runs headless | clean exit on SIGTERM, SIGINT and `$ x` on linux; settings file written |
| T3/T5/T6 via replay | 14 of 14 runs identical | `make test-replay-port`: 7 sessions on linux and on win64 under Wine, exact bytes, no masks (orchestrator; verifier 4 runs plus 10 per session on linux, 5 on win64) |
| Mutation checks | 6 of 8 port mutants caught | missed: a swapped menu label and a changed reconnect delay (verifier) |
| Direct port-vs-oracle experiments | identical | two terminals, server drop with and without reconnect, closed port, split telnet sequences, a burst (verifier) |

Open, carried forward:
1. **Port bug:** with server data split into 64-byte TCP segments, `menu-with-server-data` stalls and `script-ls_Ports` gains extra menu-redraw bytes, while the oracle still matches its golden. No committed test catches it.
2. With a zero-delay reply, linux `twxpd` prints "Script terminated" before the reply; the oracle and `twxpd.exe` under Wine print the reply first. The 20 ms hold in that session makes all agree.
3. Replay coverage: no reconnect, multiple terminals, connection failure, split IAC or timer-order session; a variable dump in 1 of 7 sessions; replay is not run in CI.
4. T3 as the plan words it ("replay a `.cap`"): in the original, `.cap` playback only broadcasts to terminals and never feeds the database, so the plan's wording cannot be met literally; replay through a fake server stands in for it.
5. `TWXP_FAKE_NOW` is honoured by every build, not only test builds.
6. Host name lookup is synchronous in the port (asynchronous in the original).

## Phase 3 evidence (2026-11-28)

Not done.

| Item | State | Evidence |
|---|---|---|
| Live comparison harness | built | `make verify-headless`: the same scripted session through the oracle and through `twxpd` against real TWGS (reset before each), 220 checks, about 6.5 minutes; every tolerated difference is a named normalisation |
| Result on build `76af82d` | 216 of 220 pass in the best of the last 3 runs (4, 5 and 7 failures) | `test-results/phase3/live/`, worker runs only |
| Scripts | match | `pro_ZTM4`, Pack2 `2_Query`, `ls_ShipManifest`: same output, same bytes sent to the game, same files written |
| Databases | match | header and all commonly visited sectors identical after the session |
| Mombot, Zedbot | start identically, stop early on both | both need a login name, password and game letter in the proxy database, which the test database lacks |

Stable failures (work in progress):
1. Script directory listing: the port omits `.`/`..` and lists in raw directory order; the original lists in Windows order.
2. Missing-file error text uses the OS wording instead of Delphi's.
3. `twxpd` prints `NOT PORTED: GUI script menu` repeatedly (by design in headless; to be reclassified).
4. About 3 to 5 checks flake on read-boundary timing in the harness; one run showed the port sending telnet negotiation at a different moment than the oracle (under investigation).

## Phase 4 evidence (2026-11-28)

Not done. First stage only.

| Item | State | Evidence |
|---|---|---|
| Forms converted | 5 forms | every component matches the original's definition apart from 6 allowlisted LCL substitutions (`tests/gui/check_forms.py`) |
| Builds | linux Qt6 and GTK2, win64 | `make -f build-gui.mk all` |
| Runs under Xvfb | Qt6, GTK2, win64 under Wine | Setup creates a database; banner, `$` menu and relay bytes and the settings file identical to `twxpd`; tray, History, About, License, script window open; clean exit |
| Screenshots | reference and three builds | `test-results/phase4/compare.html` |
| Known defects | open | clipped labels from font substitution on Linux; empty game list in Setup from the tray under Wine; about 20 ms added latency on Windows; License scroll position; core `Process` unit name clash worked around by a build shim |
| Decisions | Qt6 on Linux; real version in About | owner, see `docs/decisions.md` |
| T1-T7 with the GUI build, macOS, verifier | not started | |
