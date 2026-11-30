# Status

| Phase | State | Gate | Last verifier run | Open issues |
|---|---|---|---|---|
| 0 Environment, oracle, TWGS | done (gate + verifier) | `make up && make test-oracle` | 2026-11-28 run 3: PASS on a clean clone of `5027c4e` (`test-results/verify-phase0c-20261128-183425/`) | plan bullets not met as written: no Pack1 script in the oracle test, `.TWX` export not automated (see below) |
| 1 Core under FPC | done (gate + verifier) | T1 100%, T2/T4 pass, 3 OSes | 2026-11-28 run 2: gate met on `87192d5` (`test-results/verify-phase1b-20261128-220720/`) | 2026-11-29: a regression on Windows and macOS from overnight core changes (CI run 46244018023) was fixed; CI run 46249726612 on `e7e7b54` is green on all five jobs |
| 2 Event loop + networking | done (gate + verifier) | T3, T5, T6 (`make test-replay-port`) | 2026-11-28 run 1: gate met on a clean clone of `5744d0c` (`test-results/verify-phase2-20261128-195246/`) | port mishandles server data split into small TCP segments; coverage gaps (see below) |
| 3 Headless twxpd | done (gate + verifier) | T7 vs TWGS (`make verify-headless`) | 2026-11-29 run 3: PASS on a clean clone of `9a75ee1` (`test-results/verifier-3/`, `COMMANDS.txt`) | backlog below; not checked: native Windows/macOS live sessions, `.TWX` export/import, `.cap` recording, soak |
| 4 Lazarus GUI | in progress | T1-T7 + T8 screenshots | verifier run 1 pending | automated gates pass on Linux Qt6 (see Phase 4 evidence); macOS and native Windows are built and run only in CI (replays, settings goldens, scripted sessions, screenshots), no GUI session driven by hand on either |
| 5 Packaging | not started | fresh installs, soak | - | - |

## Test targets and how long they take (2026-11-29)

All targets run in parallel on private instances (`JOBS`, default 8). The one-connection limit of TWGS is per instance. The original starts from state baked at image build (about 1 s) instead of clicking through Setup (about 12 s).

| Target | What it checks | Time now | Before |
|---|---|---|---|
| `make test` | lint, unit tests, T1 twice, T2, T4, probes | about 1 min | same |
| `make test-replay-port` | 14 replays plus 14 fragmented-data replays, port vs goldens | 85 s | 1.6 min for the first 14 alone |
| `make test-replay-oracle` | the goldens still reproduce from the original | 29 s (orchestrator run) | 4.5 min |
| `make test-t1-wine` | T1 with the Windows build under Wine | 53 s (orchestrator run) | 3.5 min |
| `make -f build-gui.mk test-replay-gui` | replay goldens through the GUI, linux and win64 | 52 s (worker run) | serial |
| `make verify-headless` | live comparison, port vs original on TWGS | about 3.5 min (orchestrator run) | 6.5 min |
| `make verify-scripts` | each scenario's scripts through original and port, compared | about 21 min for all 18 cases (`1_ZTM` alone 12 min); one scenario 3 to 9 min | new |
| `make test-oracle` | oracle session, `.TWX` and `.cap` checks | about 3.5 min (worker run) | 9 to 10 min |

Known: under heavy mixed load, two win64 fragmented-data port replays failed once with `twxpd.exe` exiting 1 silently (being diagnosed).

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

Done on 2026-11-28: the gate passes and verifier run 2 could not make any part of it fail. The gaps at the end of this section are carried forward.

| Item | State | Evidence |
|---|---|---|
| Layout | moved | `core/`, `gui/`, `apps/`; the three move commits are pure renames (verifier) |
| Builds | linux-x86_64, win64, macOS x86_64 and arm64 | `make build`; CI run 46227585046 on `87192d5`, all five jobs and the gate green |
| Compilers | FPC 3.2.2; macOS arm64 on FPC 3.2.4 RC2 | official installers, sha256-pinned; owner decision |
| T1 | 404/404 for `twxc` (full core) and `twxc-lite` | linux (orchestrator and verifier), win64 under Wine (verifier), native Windows and macOS (CI); the runner requires the original's output name; fake compilers and corrupted goldens are all caught (verifier) |
| T2 | pass | the 7 committed oracle databases dumped by `twxdump` and by the independent Python reader are identical; the verifier's own field extraction on 45 sectors agrees; a port-created fresh database is byte-identical to the oracle's |
| T4 | pass | all 23 committed settings files exercised (17 round-tripped byte-identically, 6 from 2.6.21a loaded and checked property by property); the original loads a file written by the port and re-saves identical bytes (`tests/t4/original_reads_port.sh`, verifier re-run; its mutation mode fails as it should) |
| Core purity | lint 0 findings | LCL, VCL and OS units, raw file APIs, include files and `plat/` covered; verifier's injections caught except `Dos.FSearch` and `CopyFile` |
| Layout asserts | every persisted record | size and field offsets; a broken padding field fails the build (verifier) |
| String safety | pass | high-bit bytes in strings, comments, labels and triggers compile identically in port and original (verifier) |
| 64-bit hazards | none live | verifier |
| FPCUnit | 78 tests on linux and macOS, 69 on Windows (7 ignored) | CI |

Verifier history:
- Run 1 (`16451e5`): partly met. CI evidence was for an older commit; T2 and T4 skipped committed fixtures; the T1 runner accepted two output names. All fixed.
- Run 2 (`87192d5`): gate met, nothing blocking.

Open, carried forward:
1. **High-bit bytes in file names on Linux:** a script that includes `caf\xE9` does not find a file named `café.ts` in UTF-8; the original (Windows ANSI mapping) does.
2. T2's committed databases hold no fighters, mines, ships, traders, sector variables, beacons or anomalies; richer content is only covered by a port-written database.
3. The older settings file names (`TWX27.dat`, `TWX26.dat`, `TWXSetup.dat`) are read by neither the original 2.7 nor the port, although the plan asks for it. Owner to decide.
4. Lint does not cover `gui/` and `apps/`, and misses `Dos.FSearch` and `CopyFile`.
5. About 835 `.ts` files under `Source/Installer/` are not in the T1 corpus.
6. `Auth.pas` is dead code in the original and is left unported (recorded in `docs/decisions.md`).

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

## Phase 3 evidence (2026-11-29)

Not done: verifier run 1 failed (2026-11-29, commit `a4862be`, artifacts `test-results/phase3/verifier-1/`). Its gate runs all passed and its own hand-driven sessions matched the original. Its findings and their state (verifier run 2 not yet run):

| # | Finding | State |
|---|---|---|
| 1 | Script `window` output not routed to the menu or log | fixed (`bf3f57d`): headless logs shown, text and closed to stderr |
| 2 | No XDG / Application Support data-directory option | fixed (`c5becd0`): `twxpd --user-data`, refused on Windows |
| 3 | `twxpd` dies with an unhandled exception on a settings file with a garbage `StartupScripts.Strings` property | fixed (`23f2df1`: message and exit 1, as the original also refuses it), then changed by owner decision 2026-11-29: `twxpd` and the GUI start, skip the property, say so on stderr (`*** settings file TWX2401.dat: skipped ...`) and read the other settings; a missing auto-run script is skipped the same way. Tests `TestPersistence` (four `...Skipped`/`...Loads`/`...EndsTheReading` cases), `TestHeadless.TestGarbageStartupScriptsSettingIsSkipped`, GUI: the garbage file in `tests/gui/t4_gui.py` (`make -f build-gui.mk test-t4-gui`); `docs/file-formats.md` corrected |
| 4 | Structural comparison too weak (changed numbers or dropped keys still passed) | fixed (`e6e889b`..`249789b`): exact comparison up to the first point where the two servers differ, totals, number-source check, one-run-only shapes fail unless a named random event; mutation self-test `tests/harness/script_selftest.py` misses 0 over 151 recorded case runs |
| 5 | `MENU_REDRAW` hid a duplicate `Main> ` prompt | narrowed (`e6e889b`, `cd864b1`): a prompt is dropped only when the raw bytes show it was erased for server data, counted per side; the doubled prompt also occurs on the original |
| 6 | `twxp.cfg` had a blank line between sections | fixed (`a430fe9`) |
| 7 | A second `twxpd` on the same directory shared the database silently; `--listen-port` ignored without `--create` | fixed (`357a982`): an open database shows as in use; `/p PORT` is the original's switch for the listen port |
| 8 | Mombot startup only covered up to its failed re-login | open: Mombot 4.7's re-login fails the same way on both proxies against this TWGS |

Verifier run 2 also failed (2026-11-29, commit `1e0aa8b`, artifacts `test-results/phase3/verifier-2/`). Its gate runs passed (`make test`, replays 14 of 14, live comparison 220 of 220 twice, script suite 26 of 26) and its hand-driven offline and online sessions matched the original apart from the items below.

| # | Finding | Kind | State |
|---|---|---|---|
| 1 | Script cases: a corrupted port database (explored flags, densities, a warp, port amounts) still passes unless the case compares databases exactly (only `1_ZTM`); the mutation self-test has no database mutation | test weakness | in progress |
| 2 | Mombot startup not demonstrated (re-login loop on both proxies) | gate not met | case added (`89a64a1`): the test had not given TWGS a login name, which Mombot needs to re-enter the game; `bot-base/mombot_running` starts Mombot 4.7 and runs help, status, time and holo on both proxies, 3 worker runs passed; 1 orchestrator run failed on where a script echo lands when the server splits a prompt across packets (comparison rule in progress) |
| 3 | `$ T D D` after `$ T D E` deletes the database in the port; the original keeps the file because its edit menu leaks the file handle and Windows will not delete an open file | port differs from an original bug | kept (owner's bug-compatibility rule, `docs/decisions.md`) |
| 4 | This file said `2_Probe` and `dny_quick_foton` compare the database exactly; they do not | doc error | corrected below |
| 5 | Live comparison blind spots: doubled game prompt dropped without raw evidence; database of sectors only one run visited; settings and config files after the session; session log past the preamble; bytes to the game outside script windows | test weakness | in progress |
| 6 | SIGHUP kills `twxpd` without saving; SIGQUIT ignored | port | fixed (`2ac55a3`) |
| 7 | `--create` / `--listen-port` silently ignored when the database exists; `--sectors 99999999` wraps; `--user-data --version` rejected | port | fixed (`399617f`, `5bbc0be`, `682ff30`) |
| 8 | Plan says "logging to stdout/file"; `twxpd` writes all its own messages to stderr and has no daemon log file | plan mismatch | open |
| 9 | Truncated `.xdb`: both programs read past the end (different garbage; both crash on a truncated 60,000-sector file) | not a difference in defined behaviour | noted |
| 10 | `docs/not-ported.md` planned OPENINSTANCE for "Phase 3/4" | doc error | fixed (`a57c012`) |

Not checked by run 2: macOS and native Windows `twxpd`, `.TWX` export/import and `.cap` contents through `twxpd`, several terminals at once by hand, a soak run.

Still weak after finding 4: roaming and dice-driven cases (1_Scout, 1_Trade, 2_WorldTrade, 2_WorldSSM, 2_MassUpgrade, 2_BuyDown, 2_Col, 2_MassColonise, 1_PortFast) are compared exactly only up to the first random draw (5 to 12 key chunks), then by shapes, totals within a tolerance and number sources.

| Item | State | Evidence |
|---|---|---|
| Live comparison | 220 of 220 | `make verify-headless` on `7d3070e` plus the harness commits, orchestrator run (201 s of sessions); worker had 5 green runs in a row (`test-results/phase3/live-run{7..11}`). Earlier failures were harness faults or live randomness, now named normalisations (`PROGDIR`, `START_PAD`, `LIVE_NPC_TAIL`, `MENU_REDRAW`, `TRAILING_BLANKS`) |
| Stored logins | match | original fills its own Setup form at image build, one snapshot per prepared player; port takes the same values on the command line; database headers identical (`test-results/phase3/creds/header-compare.json`) |
| Scenario script tests | 26 of 26 cases pass | `make verify-scripts` on `249789b` plus the case fixes, orchestrator run, 1252 s: 25 passed in the run, `bot-base/z-login` failed on Zedbot's random motto announcement (it fires exactly when the script's own `getRnd` draw is 3) and passes on recompare with that named event (`test-results/phase3/scripts-final`, `final-recompare`). The run before it (`scripts-249789b`) had 2 harness failures, both fixed: a random haggling bonus line from the server, and an input-prompt pattern that missed a redrawn prompt. Mutation self-test: 0 applicable mutations missed |
| Exact cases | pass | `pro_ZTM4` over all 1000 sectors (2671 warps identical), `1_ZTM`, `2_Probe`, `dny_quick_foton`: same terminal output, bytes to the game and files; only `1_ZTM` compares the database exactly (verifier run 2, finding 1) |
| Structural cases | pass, weaker | trading, stealing, colonising, combat and bot cases roam or roll dice: exact up to the first random draw, then line shapes, totals and number sources (see above) |
| `bot-base/z-login` | passes | was a port bug: an unread I/O error from a missing script made every later file read a no-op (`56a9649`); the same class fixed across core and GUI (`0874a80`, `619ad54`) with oracle probes `tests/traps/probes/h_ioerr*.ts` |
| `trader/2_WorldTrade` | passes | 2 of 8 earlier runs failed on a random first move in the script (12% per side), not a port difference: server data identical up to the draw, all 352 move decisions legal on both sides (`test-results/phase3/wt-analysis`); the case now starts at the trade pair, 3 of 3 pass |
| `hostile` scenario | 8 cases pass | includes `$` typed at a script's open input prompt (ends the script on both proxies); photon, fighter-clearing, attack-prompt and ping scripts; only one photon script fires and none kills the alien |
| Two-player case | ran | Wingman sends `zed help` over subspace on a second connection (registered TWGS, 4 connections) |
| Open timing difference | under investigation | the port sends a 527-key burst in about 1.5 s, the original in 0.9 s; tolerated in the z-login case as `LONE_ESC_POS` |

Not covered: Mombot commands (Mombot 4.7's re-login fails the same way on both proxies against this TWGS), EP Haggle (ends at once on both), a real kill or capture, the stored login script `1_Login` (waits for a banner text this TWGS does not print).

### Since verifier run 2 (2026-11-29)

| Item | State | Evidence |
|---|---|---|
| Run 2 finding 1 (database not compared) | fixed | `database-own`, `xdb-own-server` checks and a Python model of the database (`tests/harness/xdbmodel.py`); `make verify-headless` now has 230 checks |
| Run 2 finding 2 (Mombot) | case added | `bot-base/mombot_running`: the test had given TWGS no login name |
| Run 2 finding 3 (`$ T D D` after edit) | kept as is | owner's bug-compatibility rule (`docs/decisions.md`): a leaked file handle is not replicated |
| Run 2 finding 5 (live blind spots) | fixed | `files-log-own-server`, `upstream-whole-session`, settings and config files after the session |
| Run 2 finding 8 (log to file) | fixed (`326b750`) | `twxpd --log-file FILE` / `TWXP_LOG_FILE`; tests in `TestHeadless.pas` |
| Bad startup-script settings, missing auto-run script | tolerated (owner; `a2633de`, `cc4f888`) | `twxpd` and the GUI start, skip the item and say so; `TestPersistence.pas`, `TestHeadless.pas`, `tests/gui/t4_gui.py` |
| Reload of a running script | fixed | termination notice by ID; `TestScriptReload.pas` |
| Trace mode and notes | added | `--trace`, Ctrl-T notes, GUI tray item; `docs/trace.md`, `TestTrace.pas`. The GUI note dialog has not been opened by a test |
| Test tiers and slot limit | added | `make check` / `check-full` / `check-live`; `tests/lib/slots.py` (`make slots`) |
| Scenario replays in tier 1 | 16 cases exact | `fixtures/golden/replay/scenario/` (owner-approved additions); `make check`: port replay 46 of 46 units |
| Fuzzer | 4 findings fixed | see "Fuzzer findings fixed" |
| Tray icon blank before a database is open (Qt) | fixed (`d89b6e5`) | screenshot under Xvfb with stalonetray: 1 colour in the tray slot before, 87 after; no automated test yet |
| Tier 2 on the merged tree | green | `make check-full` on `d89b6e5` (`test-results/merge/check-full-trayicon.log`) |
| Tier 3 on `09a1413` | headless 230 of 230, GUI 230 of 230, scripts 24 of 27 | `test-results/merge/check-live-09a1413.log`, `verify-gui-09a1413.log`, `test-results/phase3/scripts-09a1413` |
| The 3 script cases that failed | test artifacts, comparison fixed (`402ada8`) | `1_ZTM`: server split its last reply differently per run (packet seq 12557-12560 vs 12569); `2_MassUpgrade`: ANSI sequences split across packets, side flips per run; `1_Trade`: key totals follow the random number of ports met. Named normalisations `LATE_PROMPT_SPLIT`, `ANSI_SPLIT`, `ROAM_ALIENS`, `TRADES_AT_RANDOM`; self-test 27 cases, 0 mutations missed; stored captures pass on recompare; live re-runs pass (`test-results/phase3/flake-fix/`). `LATE_PROMPT_SPLIT` is verified on the stored capture only |
| Unopenable database at start (verifier run 3) | one stderr line | `TestHeadless.pas` `TestDatabaseNotOpenedAtStartIsReported` |
| SIGUSR1, SIGUSR2, SIGALRM (verifier run 3) | ignored | `TestHeadless.pas` `TestOtherSignalsAreIgnored` |
| Long file names (backlog) | fixed | no name is cut at 255 bytes; names over 260 characters refused as the oracle (`docs/decisions.md`); `TestLongPaths.pas`, `TestDelphiIO.pas` `TestLongNamesAreNotCut`, `tests/fuzz/regressions/long_names.ts` same on both sides |

Backlog (test weaknesses and known gaps; these do not fail the phase):
- `NUL` as a file name and the `a:` directory side effect are not emulated (`docs/decisions.md`).
- Fuzz: 14 single scripts differed once and did not reproduce; put down to the original restarting after a hang; two were not individually confirmed.
- Truncated `.xdb` (run 2 finding 9): undefined in both programs.
- Tray icon image and GUI trace-note dialog: tested since 2026-11-29 on Qt6 only (`make -f build-gui.mk test-tray-gui`, in `make check-full`); not on win64 under Wine, GTK2 or macOS.
- Tray menu state on Qt (Connect stayed while connected, because Qt never runs `OnPopup`): fixed in `d5fcecf`, tested on Qt6 and GTK2 (`tray_gui.py` case `menu-state`; GTK2 by hand with `--bin`, not in `check-full`). Not tested: macOS, and "Update Now!" (nothing in the port sets it).
- `twxpd` does not read `TWXP_USER_DATA` (the GUI does); a package's stock scripts are not copied into the per-user data directory.

Verifier run 3 (2026-11-29, `9a75ee1`): PASS, no port defect and no unmet gate item. Its gate runs: `make check` green; `make verify-headless` 228 of 230 then 230 of 230; `make verify-scripts` 26 of 27, the failed case passing alone. Both failures were traced to the comparison, added to the backlog:
- The live comparison masks TWGS's "Interval Lag" but not "Event Lag: N ms" (failed `bots:zbot_settle` and `files-log-whole` once).
- The script sync cut breaks when one server packet holds both shared and diverging text (`trader/2_WorldTrade`, tap seq 94); `LATE_PROMPT_SPLIT` does not cover it.
- `verify_headless.sh` mishandles an absolute `LIVE_RESULTS` path.
- Headless `$ D T` "Memory heap status" shows 0 where the original shows real numbers (menu only).
- One unexplained, unreproduced difference: a deaf terminal running `pro_ZTM4` once got a `Script> ` prompt from the port only (`test-results/verifier-3/hand-live/`).

## Phase 4 evidence (2026-11-28)

Not done: no verifier run, owner sign-off on screenshots pending.

| Item | State | Evidence |
|---|---|---|
| Forms converted | 5 forms | every component matches the original's definition apart from allowlisted LCL differences (`tests/gui/check_forms.py`, 0 unexplained) |
| Builds | linux Qt6 (the product), GTK2 (secondary), win64 | `make -f build-gui.mk all` |
| Replay goldens through the GUI (T3/T5/T6) | 7 of 7 sessions byte-identical on Qt6 and on win64 under Wine | `make -f build-gui.mk test-replay-gui`, provisioned through the real Setup form (worker run) |
| Settings goldens through the GUI (T4) | 9 of 9 rewritten byte-identically | `make -f build-gui.mk test-t4-gui` (worker run) |
| GUI vs `twxpd` | banner, `$` menu, connect, relay and settings file identical | `test-results/phase4/gui-vs-twxpd.json` |
| Clipped captions on Qt6 | 0 of 51 with the font chain (was 17) | `make -f build-gui.mk check-clipping`; falls back through Wine's MS Sans Serif clone, FreeSans, Liberation Sans and others |
| Latency added per round trip | Qt6 0.17 ms, native Windows 0.35 ms (original on the same runner 0.45 ms) | worker measurements |
| Native Windows screenshots | port and original, 23 shots each | CI run 46231691728 on branch `ci/gui-windows`; `test-results/phase4/compare.html` |
| About box | shows `TWX Proxy v2.7.00a` | owner decision |
| Known visible differences | open | Qt style details (tab height, rounded edits, menu row height, two bold edits drawn regular); native Windows menus are modern style where the original draws classic ones; mnemonic underlines hidden; welcome box is an LCL dialog |
| Not ported | sound, update check, tray-icon picker off Windows | `docs/not-ported.md` |
| macOS (Cocoa) | builds and runs on arm64 and x86_64 | CI run 46254924558 on branch `ci/gui-macos`: replay goldens 7 of 7, settings goldens 9 of 9, scripted session through the real Setup form and the status-item menu, median added latency about 2 ms; screenshots in `test-results/phase4/macos-*` (License window shot missing). Replays were provisioned with `twxpd --create`, not the Setup form |
| macOS open items | open | font choice (Arial Narrow is the only face with 0 clipped captions), where the `.app` keeps its data, signing and notarisation, no Alt mnemonics on Cocoa |
| T7 with the GUI | 230 of 230 through the Qt6 GUI under Xvfb, provisioned through the real Setup form | `make verify-gui` (orchestrator run on `4189ae1`; worker runs `test-results/phase4/gui-live-2`, `-3`); `make verify-gui-scripts` trader, explorer and hostile 15 of 15 (worker run `gui-live-scripts-3`); bot, planet and steal scenarios not yet run through the GUI |
| Tray icon | shown on a fresh program directory, and without `twxp.dll` (the program's own icon, linked on every OS) | `make -f build-gui.mk test-tray-gui` cases `fresh`, `no-dll` (worker run, `test-results/phase4/tray-gui/`); `fresh` fails on the parent of `d89b6e5` (tray slot one flat colour) |
| Per-user data directory (GUI) | `--user-data` and `TWXP_USER_DATA=1`: data in `$XDG_DATA_HOME/twxproxy`, install directory untouched, `twxp.dll` read from beside the executable | same target, cases `user-data`, `user-env`; Linux only: the macOS path and the Windows refusal are not run |
| GUI trace-note dialog | tray menu item opens the box; a confirmed note is one `note` record, cancelled and empty ones write nothing | same target, case `trace-note`; it found the item missing on Qt (fixed, `148e421`) |
| Tier 2 after these changes | green | `make check` (46 of 46 replay units), then `make check-full JOBS=2` (win64 unit tests under Wine, Qt6, GTK2 and win64 GUI builds, GUI replays 7 of 7, T4 GUI 10 of 10, tray tests 5 of 5), worker run on `43855df` |
| Tray menu state | Connect becomes Disconnect when connected and back, its mnemonic disconnects, Stop rows appear with a script and go after Stop All | `make -f build-gui.mk test-tray-gui` case `menu-state`; fails on Qt6 before `d5fcecf` (`test-results/phase4/tray-gui-menu-before-qt6/`), GTK2 passes before and after (`tray-gui-gtk2/`) |
| All gates on the final tree (2026-11-29) | pass | tier 2 on `f5da9cc` (`test-results/merge/check-full-f5da9cc.log`); after two test fixes (`verify_headless.sh` cleared no old state: a log of an earlier date was compared; steal outcome cut before its last character): `make check-live` 230 of 230 and 27 of 27 script cases (`check-live-2.log`), `make verify-gui` 230 of 230 (`verify-gui-2.log`) |
| Scenario scripts through the GUI | 26 of 27 live, 27 of 27 on recompare | `make verify-gui-scripts` (`test-results/merge/verify-gui-scripts-f5da9cc.log`, `test-results/phase4/gui-scripts`); the one failure was the steal outcome cut, fixed in `4c9b58c`; not re-run live after that fix |
| Phase 4 verifier | run 1 done, backlog in work | `test-results/verifier-p4-1/` |
| Verifier run 1 backlog: signals, program directory, `--user-data` box, License, test fixes | fixed (2026-11-29), see `docs/decisions.md` | `tray_gui.py` cases `signals`, `ro-dir`, `user-data-fail`, `license` (Qt6; GTK2 passes all four by hand with `--bin`); `gui_session.sh` fails on identical History shots and on a failing exit, `run_reference.sh` leaves nothing owned by root; not run: macOS, native Windows, win64 under Wine |

### Phase 4 verifier run 1 (2026-11-29)

Failed. Evidence of the run: `test-results/verifier-p4-1/` (`COMMANDS.txt`, `hand/orig/`, `hand/port/`).

| Finding | State | Evidence |
|---|---|---|
| Native paths reached core (Linux, macOS). The tray's Load Script dialog gave core `/tmp/prog/scripts/x.ts`, where the original gives `C:\TWX27\Scripts\x.ts`: `listActiveScripts`, the Stop Script submenu and error texts showed the full path instead of `x.ts`, a script with "bot" in its name did not load (`Cannot open file "/tmp/prog/scripts/tmp/prog/scripts/mybot.ts"`), and names built from the program directory mixed separators (`/tmp/prog\scripts\gui_window.ts`) | fixed (`fb2ff06`, after `e4ea1b1`) | `TWXFiles.LogicalPath` at the edge: the program directory and every dialog result handed to core (Load Script, Play Capture, export and import `.twx`, Setup's auto-run picker) are logical names, `\tmp\prog\scripts\x.ts` (`docs/decisions.md` 2026-11-29 "Native paths"). Original: `Loading and compiling script: C:\TWX27\Scripts\mybot.ts`, `[mybot.ts]`, `Script run-time error in 'RTERR.TS'` (`hand/orig/t6-list.txt`, `t14-*.txt`, `t16-bot.txt`, `11-crop.png`). Port now: `\tmp\prog\scripts\mybot.ts`, `[mybot.ts]`, `'SCRIPT.TS'`, Stop Script shows `mybot.ts`. Tests: `TestTWXFiles` `TestLogicalPath*`, `TestScriptPaths`; `make -f build-gui.mk test-tray-gui` case `load-script` (fails on `eec0cd9`: `test-results/phase4/tray-gui-before/`) |
| Load Script dialog on Qt6: file name box empty (original: `script.ts`), filter text with boxes for its parentheses | fixed (`cfdf659`) | the LCL selects an Open dialog's name only when the file exists in the current directory, and replaces the parentheses of a filter text by full-width ones (U+FF08, U+FF09) that the UI fonts lack; `gui/UILook.pas` `ApplyUIDialogs`. Shows `script.ts` and `TW script (*.ts *.cts)` (original: `TW script (*.ts, *.cts)`; Qt writes the pattern list itself). Case `load-script` loads `script.ts` with Enter alone |
| Tier 2 after the fix | green | `make check` (46 of 46 replay units), then `make check-full JOBS=2` on `b5d6a39`: win64 unit tests under Wine, GUI builds, GUI replays 7 of 7, T4 GUI 10 of 10, tray tests 7 of 7 (worker run, `test-results/phase4/check-full-b5d6a39.log`); a fresh verifier run is still due |
| Not covered by tests | open | macOS (Cocoa) and GTK2 dialogs (their name box and filter text are untouched), native Windows (code path unchanged: `LogicalPath` returns its argument; win64 unit tests under Wine pass), Play Capture, `.twx` export and import and the auto-run picker through their dialogs (same helper, not driven), tier 3 (not run; `tests/harness/livecmp.py` `PROGDIR` now also knows `\port\prog`) |

## Fuzzer findings fixed (2026-11-29)

| Item | Result | Evidence |
|---|---|---|
| Four findings (`tests/fuzz/regressions/`) | same on both sides, stable 3/3 | `python3 tests/fuzz/fuzz.py --run replay --jobs 2 --replay tests/fuzz/regressions/*.ts` |
| Oracle probes behind the rules | INI (255 bytes, 40 cases), file names (271 scripts), paths (11), masks (36), huge counts (68) | generators and outputs in `out/probes/` (not committed); rules in `docs/decisions.md` 2026-11-29 |
| Tier 2 | green | `make check-full` (JOBS=2): unit linux + win64 under Wine, 14/14 replay goldens, GUI replays identical, T4 GUI pass |
| Fuzz seed 20261129, 3000 | 19 differ, 8 buckets: 2 class 2 (oracle AV on compile; oracle stall on huge `repeat`), 6 single scripts not reproduced | `test-results/fuzz/s20261129-n3000/`; the unreproduced ones follow an oracle-only restart after the `repeat` stall and match when rerun in order (`out/probes/cluster_run.py`) |
| Fuzz seed 7340117, 3000 | 22 differ, 10 buckets: same 2 class 2, 8 single scripts not reproduced (same cause) | `test-results/fuzz/s7340117-n3000/` (machine under heavy load: 4.9 scripts/s) |
