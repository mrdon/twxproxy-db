# docker/twgs: TWGS v2.20b under Wine

Built from the gitignored `vendor/twgs/` tree (see `vendor/README.md`) on top of `twx/wine-base`.

## How it runs
- The server is `twgs.exe`, a GUI program, run under Xvfb. `twgsserv.exe` is only a Windows-service controller and is not used.
- Ports come from the imported registry: **23** (game, telnet) and **2003** (admin, telnet, password `admin`).
- Every new connection gets `NUL` + `IAC DO 0xF6` and must answer with a telnet reply before the name prompt appears.
- The registry export is a raw Wine `system.reg` fragment. `winereg2regedit.py` converts it and the 32-bit `regedit` imports it, so the keys land under `HKLM\Software\Wow6432Node`.

## The test game
- TWGS has no command-line way to create a game. `twgs_admin.py` drives the admin telnet menu to run BIGBANG on slot A at image build time: title "TWX Test", seed 2002, 1000 sectors, all other settings default.
- The same seed gives byte-identical universe files (`twsect.dat`, `twport.dat`, `twplan.dat`, `twship.dat`, `twuser.dat`, indexes) on every image build. Files that carry timestamps differ between builds (seen: `twcfig.dat`, `TWGame.LOG`, `TWOPENG.DAT`, `twerr.log`, `OUTPUT/TWSTATS.TXT`, the Wine registry files), so `snapshot.sha256` identifies one image build, not the universe.
- The build tars the `Game` directory and the Wine registry into `/opt/twgs/snapshot.tar`. `reset-twgs.sh` (`make reset-twgs`) stops TWGS, restores the snapshot and restarts it, so every test run starts from the same server state.
- A new player's starting sector is random per login. Live comparisons must be structural, never exact-sector.

## Scenarios (game states prepared with TWGS's own editor, TEDIT)
- `/opt/twgs/snapshot.tar` stays the pristine new-game snapshot and the default. In addition the build creates
  `/opt/twgs/snapshots/<name>.tar` (+ `.sha256`, `.apply.log`) for each scenario in `scenarios/`: restore the base,
  start TWGS, create the players through the game, edit them with TEDIT (`tedit.py apply`), verify every value
  in TEDIT and in the game, stop, tar. The universe is untouched (same seed/size).
- `reset-twgs.sh [scenario]` restores one (`reset-twgs.sh --list` lists them). Without an argument it behaves as before.
- Map of the editor and recommended settings: `TEDIT.md`. Scenarios, their players, per-script requirements and
  hand-off notes for the live script tests: `SCENARIOS.md`.
- Tooling (stdlib only): `tedit.py` (apply/verify/show/play/extern/dump-universe), `twgs_term.py` (telnet terminal),
  `twgs_player.py` (game login), `build-scenario.sh`.

## Limits and quirks (all observed, 2026-11-28)
- **Unactivated.** The registry has `Activated=F`, so TWGS shows an "Activate TWGS" dialog at startup. Nothing in this image touches it; activating is the owner's call. The server works with the dialog open.
- **One connection at a time** across the game and admin ports ("Game server is currently full."). Closing the dialog does not change this. Leave ~3 s after closing a session before reconnecting.
- **No connecting healthcheck.** Because of the one-connection limit, readiness is read from `/proc/net/tcp` instead of probing the port.
- **Hidden ENTER prompts.** After `T` (Play Trade Wars 2002), and after `Z` (Begin Universe Creation) in BIGBANG, the module waits for ENTER behind a prompt it never sends. Only ENTER releases it. `twgs_admin.py` and `tests/harness/twgame.py` send it.
- **BIGBANG size field.** Editing the universe size resets other fields and ends in a `[Pause]`. `twgs_admin.py` leaves the field alone when it already shows the wanted value.
