# Status

| Phase | State | Gate | Last verifier run | Open issues |
|---|---|---|---|---|
| 0 Environment, oracle, TWGS | done (gate + verifier) | `make up && make test-oracle` | 2026-11-28 run 3: PASS on a clean clone of `5027c4e` (`test-results/verify-phase0c-20261128-183425/`) | plan bullets not met as written: no Pack1 script in the oracle test, `.TWX` export not automated (see below) |
| 1 Core under FPC | in progress | T1 100%, T2/T4 pass, 3 OSes | - | macOS arm64 does not build (record layout); no verifier run yet |
| 2 Event loop + networking | in progress | T3, T5, T6 | - | replay through the port: 13 of 14 runs identical; linux `script-dny_quicklogs` differs; no verifier run yet |
| 3 Headless twxpd | not started | T7 vs TWGS | - | - |
| 4 Lazarus GUI | not started | T1-T7 + T8 screenshots | - | - |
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

Not done: macOS arm64 and the verifier run are open.

| Item | State | Evidence |
|---|---|---|
| Layout | moved | `core/`, `gui/`, `apps/` (rename-only commits `c1b6682`, `5acac01`, `fef2e3e`) |
| Core compiles without LCL/VCL/Windows units | linux, win64, macOS x86_64 | `make build`; CI run 46208810858 |
| Core lint | 0 findings | run by `make test` |
| Layout asserts | in place | compile-time size and offset checks for every persisted record |
| T1 | 404/404, lite and full `twxc` | linux (orchestrator), Windows native and cross-built, macOS x86_64 (CI) |
| T2 | pass | `twxdump` vs the independent Python reader; a port-created fresh database is byte-identical to the oracle's (needs the oracle file from `tests/t2/make_oracle_xdb.sh`; skipped in CI) |
| T4 | pass | 14 original-written 2.7.00a settings files round-trip byte-identically (linux, Windows, macOS x86_64) |
| FPCUnit | 68 tests pass on linux | 60 run on Windows (7 ignored), 69 on macOS x86_64 |
| Script arithmetic | exact | software x87; 48,450 probe lines identical to the original |
| macOS arm64 | FAILS | FPC aligns ShortString fields differently on aarch64, so the layout asserts stop the build (work in progress) |
| Known divergences | open | `sort` and string-equality collation for punctuation and high-bit characters |
| Verifier | not run | |

## Phase 2 evidence (2026-11-28)

Not done.

| Item | State | Evidence |
|---|---|---|
| Event loop, timers | implemented | FIFO posts, VCL-style timers, single thread (`core/TWXEvents.pas`) |
| Networking | implemented | ScktComp-shaped sockets on lNet's event layer (`core/TWXNet.pas`); lNet subset pinned under `third_party/lnet` |
| `twxpd` | runs headless | creates or opens a database, listens, connects, `$` menu, clean exit, test clock pin `TWXP_FAKE_NOW` |
| T3/T5/T6 via replay, linux | 6 of 7 sessions identical | `make test-replay-port` (orchestrator run): `script-dny_quicklogs` terminal output differs in the order of two messages |
| T3/T5/T6 via replay, win64 under Wine | 7 of 7 identical | same run |
| Verifier | not run | |
