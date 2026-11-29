# Status

| Phase | State | Gate | Last verifier run | Open issues |
|---|---|---|---|---|
| 0 Environment, oracle, TWGS | in progress | `make up && make test-oracle` | 2026-11-28: gate NOT met (first run, `test-results/verify-phase0-20261128-142450/`); second run started after the replay goldens landed | `.TWX` export is GUI-only and not automated |
| 1 Core under FPC | in progress | T1 100%, T2/T4 pass, 3 OSes | - | macOS and native Windows CI in progress; no verifier run yet |
| 2 Event loop + networking | in progress | T3, T5, T6 | - | started in parallel (owner approved); depends on replay goldens |
| 3 Headless twxpd | not started | T7 vs TWGS | - | - |
| 4 Lazarus GUI | not started | T1-T7 + T8 screenshots | - | - |
| 5 Packaging | not started | fresh installs, soak | - | - |

## Phase 0 evidence (2026-11-28)

Not done. The first verifier run (2026-11-28) found the gate not met.

Verifier passed: clean-checkout no-cache image builds and version pins, `make up`, `make test-oracle` (5 runs, including cold and under CPU load; a proxy-bypass attempt fails as it should), an independent oracle session with a different script, `make reset-twgs`, T1 golden regeneration identical, CLAUDE.md rules.

Verifier findings still open:
1. (Addressed, awaiting the second verifier) T3/T5/T6 goldens: recorded through the oracle against TWGS and committed under `fixtures/golden/replay`.
2. (Addressed, awaiting the second verifier) `make build` and `make test` now run via `build.mk`.
3. `.TWX` export is GUI-only in the original and is not automated.
4. `test-oracle` runs `pro_ZTM4` from the 2.7 installer's scripts, not a `pro211-dist/Pack1` script (those are not installed in the oracle), and depends on the script's 10-second start window.
5. Health checks test listening state, not a real login (by design for TWGS: one connection at a time).

Fixed after the run: the wrong "only `twcfig.dat` differs" claim in `docker/twgs/README.md`; `test-oracle` now clears the old `.xdb` copy first.

| Item | State | Evidence |
|---|---|---|
| Images build | built | `make images`; FPC 3.2.2, Lazarus 4.8, Wine 10.0 |
| Oracle versions | confirmed | banners `v2.7.00a (Beta)` and `v2.6.21a (Beta)`; see `docs/decisions.md` |
| TWGS test game | running | slot A, seed 2002, 1000 sectors; `make reset-twgs` restores the snapshot; limits in `docker/twgs/README.md` |
| Oracle path end to end | orchestrator run passes | `make test-oracle`: 2 tests passed in 32 s; artifacts in `test-results/phase0/oracle/` |
| DB export | partly | the oracle-written `.xdb` is copied out and checked against `docs/file-formats.md`; `.TWX` export exists only in the GUI menu (`FormMain.pas:884`) |
| File formats | written from source | `docs/file-formats.md`; V1, V3, V5, V8 confirmed on a real oracle `.xdb`, V2, V6, V18 partly, the rest open |
| Corpus | extracted | 5 packs under `corpus/scripts/`, `corpus/MANIFEST.md` |
| T1 goldens | committed (owner approved) | `fixtures/golden/t1`: 384 `.cts`, 20 recorded rejections; two generator runs byte-identical |
| T3/T5/T6 goldens | committed (owner approved) | `fixtures/golden/replay`: 7 sessions from the pinned-clock oracle; `make test-replay-oracle` passes 7/7, 2 runs each (orchestrator run, 268 s) |

## Phase 1 evidence (2026-11-28)

Not done: macOS, native Windows and the verifier run are open.

| Item | State | Evidence |
|---|---|---|
| Layout | moved | `core/`, `gui/`, `apps/` (rename-only commits `c1b6682`, `5acac01`, `fef2e3e`) |
| Core compiles without LCL/VCL/Windows units | linux-x86_64 and win64 | `make build` links `twxc`, `twxc-full`, `twxpd`, `twxdump`, `twxtests` (orchestrator run) |
| Core lint | 0 findings | `tests/lint/lint_core.py`, run by `make test` |
| Layout asserts | in place | compile-time size and offset checks for every persisted record |
| T1 linux | 404/404, lite and full `twxc` | `make test` (orchestrator run) |
| T1 win64 under Wine | 404/404 (worker runs only) | no make target yet |
| T2 | pass | `twxdump` vs the independent Python reader on 4 databases; a port-created fresh database is byte-identical to the oracle's |
| T4 | pass | 14 original-written 2.7.00a settings files load and save back byte-identically (`fixtures/golden/t4`) |
| FPCUnit | 31 tests pass on linux | does not yet run on Windows |
| Known divergences | open | script decimal arithmetic and sort collation (work in progress, see `docs/decisions.md`) |
| macOS, native Windows | in progress | CI branch `ci/ports` |
| Verifier | not run | |
