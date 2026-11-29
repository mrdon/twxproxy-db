# fixtures/golden/replay/scenario: replay goldens of the scenario script cases

Added 2026-11-29 with the repo owner's approval (new replay sessions for the scenario script cases of
`make verify-scripts`; the approval does not cover any existing golden). Do not regenerate, edit or delete anything here
without the owner's explicit approval; if a replay test fails, the port is wrong until proven otherwise.

This is a NESTED fixture set: its own `MANIFEST.tsv` (size and sha256 of every file here, this README excluded) and
`replay.json`. The top-level `fixtures/golden/replay/MANIFEST.tsv` does not list these files and was not changed; `make
test-replay-oracle` checks both manifests and replays both sets, `make test-replay-port` runs both sets through the port.
How it works (recording, replay settings, determinism study): `tests/replay/README.md`, "Scenario script sessions".

## How they were made

1. Each case of `tests/harness/script_cases.py` was recorded once, live, through the original TWXP 2.7.00a
   (`tests/replay/scn_replay.py record`): its own TWGS container restored to the case's scenario (`twx/twgs`, TWGS v2.20b
   **unregistered**: no secret file mounted, one connection; the banner reads "This is an unregistered TradeWars Game
   Server" and "Registered to Unknown", grep of every file here: 16 x "Registered to Unknown", nothing else), the stored login
   of the scenario player, the scenario test tree of scripts (`tests/harness/stage_scripts.sh` from `corpus/`), the clock
   pinned at `2026-03-14 12:00:00` during the recording too, and the harness's own case function typing the keys.
2. Every recording was replayed 5 times through the pinned original (`scn_replay.py study --n 5`, one container per run);
   only sessions whose 5 runs were byte-identical in every stream, with fake server and driver `ok` in all 5, were written
   (`scn_replay.py goldens`), the expected files from run 0. Studies: `all2` (15 sessions), `ztm4c` (pro_ZTM4).

| item | value |
|---|---|
| oracle / image / clock / policy | as the top-level set (`../README.md`): TWXP 2.7.00a under Wine, `twx/twx-original-pinned`, `2026-03-14 12:00:00`, `coalesce` |
| reply latency | `session.json` `reply_delay_ms` 20: the fake server answers every gate 20 ms after it opened (see `tests/replay/README.md`) |
| timeouts | `session.json` `stall_timeout` / `key_timeout` where a script waits longer than the defaults (only pro_ZTM4: 120 s / 400 s) |
| stage tree | `session.json` `stage_sha256` 02ef83b6f6c9cfc16b2185ebc4e5e33f7becd1962216c77cdd389f6df7a4862b: the replay rebuilds the tree and refuses to run on a different one |
| game server | TWGS v2.20b unregistered, scenario snapshots of `docker/twgs/SCENARIOS.md` |
| fixed addresses | terminal 10.77.0.10, game server `gameserver:23` (as the top-level set) |

Player names and passwords in `session.json` and in the recordings are the test players of `docker/twgs/SCENARIOS.md`.

## Layout

Per session: `server.srv.jsonl`, `terminal.term.jsonl` (inputs), `scripts.txt` (case files from `corpus/`), `session.json`
(case key, scenario, stored login, stage tree, replay settings), `expected/{term.recv.raw,p2s.raw,test.xdb,proxy.log}` and,
when the run wrote files in the program dir, `expected/files/<path>` (none of these 16 sessions writes one). Every expected
file is compared byte for byte; no masks.

## Sessions (16 of the 27 cases)

| dir | case |
|---|---|
| `scn-explorer-pro_ZTM4` | pro_ZTM4 with its defaults to completion (1000 sectors), then its sub-space broadcast (45 s timer) |
| `scn-explorer-2_Probe` | Pack2 2_Probe, the first 4 ether probes |
| `scn-trader-1_PortFast` | Pack1 1_PortFast 938 <-> 394, 3 trades |
| `scn-evil-sst-1_SST` | Pack1 1_SST ships 1 and 2, first port visit |
| `scn-evil-sst-2_SST` | Pack2 2_SST, first steal |
| `scn-planet-builder-2_BuyDown` | Pack2 2_BuyDown from the planet surface, quantity 150 |
| `scn-planet-builder-2_Col` | Pack2 2_Col until the first arrival at Terra |
| `scn-planet-builder-2_MassColonise` | Pack2 2_MassColonise until the first arrival at Terra |
| `scn-hostile-dny_quick_foton` | twxs27 dny_quick_foton refusing without a Citadel prompt |
| `scn-hostile-Rin_burst_and_retreat` | twxs27 Rin_burst_and_retreat into 435 |
| `scn-hostile-dny_killfig` | twxs27 dny_killfig against 303 |
| `scn-hostile-dny_target` | twxs27 dny_target on Target One in 777 |
| `scn-hostile-dny_target_dollar` | dny_target at its Target prompt, then a lone `$` |
| `scn-hostile-Al_Surround_Photon_2` | twxs27 Al_Surround_Photon_2 (compiled) |
| `scn-hostile-2_Ping` | Pack2 2_Ping, two pings |
| `scn-hostile-Al_Quick_Kill_2` | twxs27 Al_Quick_Kill_2 (compiled) |

Every session ends with the variable dump and stop of the harness's `finish()`; where the game was still connected the
recording ends with `$` `c` (the proxy disconnects).

The 11 other cases are not here (`tests/replay/README.md`, "Scenario script sessions", has the per-case evidence).
