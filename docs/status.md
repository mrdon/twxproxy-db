# Status

| Phase | State | Gate | Last verifier run | Open issues |
|---|---|---|---|---|
| 0 Environment, oracle, TWGS | in progress | `make up && make test-oracle` | 2026-11-28: gate NOT met (clean clone of `6cca242`; `test-results/verify-phase0-20261128-142450/`) | T3/T5/T6 goldens not created; `.TWX` export is GUI-only and not yet automated |
| 1 Core under FPC | in progress | T1 100%, T2/T4 pass, 3 OSes | - | compiler only so far; rest of core, T2/T4, macOS CI open |
| 2 Event loop + networking | not started | T3, T5, T6 | - | - |
| 3 Headless twxpd | not started | T7 vs TWGS | - | - |
| 4 Lazarus GUI | not started | T1-T7 + T8 screenshots | - | - |
| 5 Packaging | not started | fresh installs, soak | - | - |

## Phase 0 evidence (2026-11-28)

Not done. The first verifier run (2026-11-28) found the gate not met.

Verifier passed: clean-checkout no-cache image builds and version pins, `make up`, `make test-oracle` (5 runs, including cold and under CPU load; a proxy-bypass attempt fails as it should), an independent oracle session with a different script, `make reset-twgs`, T1 golden regeneration identical, CLAUDE.md rules.

Verifier findings still open:
1. No T3/T5/T6 goldens and no capture recorded through the oracle (replay harness in progress; owner approval needed before writing goldens).
2. `make build` and `make test` fail until `build.mk` exists (Phase 1 compiler work creates it).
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
| T3/T5/T6 goldens | not started | needs capture recording through the oracle and a replay server; owner approval before writing |

## Phase 1 evidence (2026-11-28)

Not done. Only the script compiler is ported.

| Item | State | Evidence |
|---|---|---|
| Layout | moved | `core/`, `gui/`, `apps/` (rename-only commits `c1b6682`, `5acac01`, `fef2e3e`) |
| `twxc` linux-x86_64 | T1 404/404 | `make build && make test`: 17 FPCUnit tests pass; 372 `.cts` identical, 12 identical after the padding mask, 20/20 rejections match (orchestrator run) |
| `twxc` win64 under Wine | T1 404/404 (worker run only) | `tests/t1/compare.py --twxc out/bin/win64/twxc.exe --runner wine` in `twx/wine-base`; no make target yet |
| `twxc` macOS | not started | needs CI |
| Core lint | baselined | `tests/lint/lint_core.py`: 135 findings left, all in unported units |
| Rest of core, T2, T4 | not started | |
