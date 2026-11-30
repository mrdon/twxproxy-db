# twxproxy-db: agent instructions

This repo is a fork of TW2002/twxp. Its goal is to port TWX Proxy 2.7 (`Source/TWX27`, Delphi) to Free Pascal/Lazarus on Linux, macOS and Windows. It needs a GUI that matches the original, a headless `twxpd`, and byte-compatible file formats.

**Start here:** read `docs/port-plan.md` in full, then `docs/status.md` (create it if missing), then `docs/decisions.md`.

## Hard rules
1. **"Done" means a passing gate plus a passing verifier subagent.** Never mark a phase or task done on your own say-so. Record evidence (command, result, artifact path) in `docs/status.md`.
2. **Goldens are sacred.** Never create, regenerate or edit anything in `fixtures/golden/` without the owner's explicit approval in the conversation. If a golden test fails, the port is wrong until proven otherwise.
3. **No silent stubs.** Unported functionality calls `NotPorted('<name>')`, which logs loudly, and gets a line in `docs/not-ported.md`.
4. **Port in place, minimal diffs.**
   - Moves use `git mv` in their own commits.
   - Keep mechanical changes (casts, paths, uses clauses) separate from behavioral ones.
   - Never create `.backup`, `.old` or copied trees.
   - Don't modify `Source/TWX25`, `Source/TWX26` or `msi/`.
5. **Core never depends on the LCL.** Units under `core/` must not use `Forms`, `Controls`, `Dialogs`, `Graphics`, `Windows`, `Messages` or `ScktComp`. Enforce this with a test.
6. **Single-threaded event model.** No threads in core. Networking uses lNet behind `TWXNet`.
7. **Case-exact unit and file names.** Every file access in core goes through `ResolvePath`.
8. **Everything runs in Docker** (`make ...`). Don't install toolchains on the host. macOS is the only exception, and runs in CI or on the owner's Mac.
9. **Missing `vendor/` inputs, licensing or registration prompts, or owner-only decisions: stop and ask.** Never download substitute binaries from unofficial sources.

## Verification protocol
At the end of every phase, and whenever you claim runtime behavior works, spawn a **fresh verifier subagent**:
- Brief it with the repo path, the phase gate and the checklist from `docs/port-plan.md` §9, and the instruction "try to prove it does not work". Don't give it your conclusions.
- It must actually run things in Docker:
  1. `make build`, then `make up`.
  2. Start `twxpd` (or the GUI under Xvfb).
  3. Connect a terminal through the proxy to the dockerized TWGS.
  4. Log in, use the `$` menu, and run real scripts.
  5. Repeat the same steps through the oracle (original TWX under Wine) and compare.
- It reports commands, transcript excerpts and diffs, and saves artifacts under `test-results/`.
- It never edits source or goldens.
- When it finds a failure: fix it, then spawn a **new** verifier.
- A run fails the phase only for a port defect or an unmet gate item. Weaknesses in the tests themselves go to the backlog in `docs/status.md` and do not fail the phase.

Use worker subagents for bounded tasks on disjoint files. Brief each one with the exact files, these rules, and the gate it must pass.

## Commits
- Subject is imperative and at most 50 characters, with a short bullet body. No issue keys or co-author lines.
- Use one branch per phase (`phase-0-env`, ...) and merge to `main` when the gate and the verifier pass.

## Test tiers
Use the fastest tier that can catch the mistake. Workers iterate on tier 1 and only climb when it is green.
- **Tier 1, `make check` (about 3 min):** unit and golden tests plus the replay goldens through `twxpd`. Exact comparisons, no game server. Run after every change.
- **Tier 2, `make check-full` (about 10 min):** tier 1 plus Windows unit tests under Wine, the GUI build, GUI replays and GUI settings goldens. Run before pushing core or GUI changes.
- **Tier 3, `make check-live` (about 30 min):** live sessions against the dockerized game server (`verify-headless`, `verify-scripts`; `verify-gui` for the GUI). Random and slow: a failsafe before closing a phase, not a development loop. When a live test finds a port bug, add a tier 1 test (unit, probe or replay) that reproduces it before fixing.
- **Host-wide slot limit.** All test runs of this user on the machine, in any worktree and with any `JOBS`, share a hard limit of `TWX_MAX_SLOTS` heavy containers (default `max(4, cores/3)`; one slot = one container running Wine or Xvfb+GUI, TWGS included). Launchers wait for free slots by themselves; `make slots` shows who holds them.
- **Never bypass the slot limit** (no direct `docker run` or `docker compose up` of Wine/GUI containers outside `tests/lib/slots.py` or `with_slots.py`, no raising `TWX_MAX_SLOTS` to get past a queue). A new launcher goes through `tests/lib/`. Details: `tests/replay/README.md` "Parallel runs".

## Commands
Phase 0 fills these in. Keep this list accurate.
- `make build`: build all port binaries in Docker
- `make test`: unit + golden tests
- `make up` / `make down`: compose stack (TWGS, oracle, port, runner)
- `make reset-twgs`: restore the TWGS test game to its snapshot
- `make test-oracle`: oracle end-to-end smoke test
- `make verify-headless` / `make verify-gui`: scripted live sessions
- `make verify-gui-scripts`: scenario script tests with the Lazarus GUI (Qt6, Xvfb) as the port
- `make package`: preview release packages in `out/release` (`packaging/package.sh`)
