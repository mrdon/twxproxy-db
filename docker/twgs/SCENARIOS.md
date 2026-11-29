# TWGS test scenarios (game states prepared with TWGS's own editor)

Owner decision (2026-11-28): final live testing uses game states prepared with TEDIT so the popular scripts have the
conditions they need, instead of only a brand-new-player game. Each scenario is a snapshot of the same universe
(seed 2002, 1000 sectors; StarDock is sector 299, Terra sector 1) with one or two prepared players.

```
make reset-twgs SCENARIO=trader      # (see "Makefile" below)  ==  /opt/twgs/reset-twgs.sh trader
/opt/twgs/reset-twgs.sh --list       # base (default), bot-base, evil-sst, explorer, hostile, planet-builder, trader
/opt/twgs/reset-twgs.sh              # unchanged: the pristine new-game snapshot
```

All players are in game slot **A**. Stored in the proxy database the way TWX expects (login name, password,
game letter): see each player below. `Turns left : Unlimited` everywhere except `explorer`.

| Scenario | Player(s) (name / password) | Ship / start | Purpose |
|---|---|---|---|
| `trader` | `Trader One` / `tradepw` | Hauler One, sector 124 (deep space, dead end) | port-pair trading, haggling |
| `evil-sst` | `Raider One` / `raidpw` | Raider One in 185, second ship Raider Two in 191 | steal/sell, rob, bust handling, two-ship scripts |
| `planet-builder` | `Planet Boss` / `planpw` | Colony Ship in 185, citadel planet 3 in 185 | colonising, planet upgrades/transport |
| `explorer` | `Scout One` / `scoutpw` | Pathfinder, sector 5 (FedSpace); limited turns | ZTM, scouting, probes, scanners |
| `bot-base` | `Botmaster` / `botpw` (CEO), `Wingman` / `wingpw` | both in sector 543; corp 1 "Bot Corp" | Mombot, Zedbot, two-player/corp scripts |
| `hostile` | `Hunter One` / `huntpw`, enemy `Target One` / `targpw` | Hunter One in sector 239 (deep space); targets in 303, 435, 777 | photon, kill, capture, attack scripts |

Other credentials: corp 1 password `botcorp`; ship and planet names are in each scenario file
(`scenarios/<name>.json`, with the sector map in its comments).

## 1. Script requirements and which scenario provides them

Sources: script sources and docs under `corpus/scripts/` (`twxp27-2.7.00a/_root/pack2.html`, `Pack1`/`Pack2` sources,
`mombot47/mombot/MOMBot_Manual.html` and `help/`, `zedbot220/_root/ZedPack-Readme.zip`) and the usage research the
coordinator supplied. "ok" = the scenario provides it; the second column says what the script needs.

| Script / family | Needs | Scenario |
|---|---|---|
| `1_Trade`, `1_Port`, `1_PortFast` | run from the sector command prompt; a long range scanner (`1_Trade` halts with "No long range scanner detected!"); credits; empty holds; two adjacent ports with complementary classes | `trader` (938 BSS <-> 394 SBB) |
| `2_WorldTrade` | deep-space start, holo scanner minimum, EMPTY holds, unlimited turns recommended | `trader` |
| EP Haggle (`_EP_Haggle2019.cts`), `ck_equip_haggle_tracker` | a port where you buy/sell; credits | `trader` (also used inside Mombot) |
| `2_BuyDown`, `wild_Class O Buydown`, `ck_buydown` | empty holds, credits, a planet in a port sector | `planet-builder` (planet in port sector 185) |
| `2_WorldSSM`, `1_SSM`, `2_Evil`, `1_SSM` | holo scanner, ~100k credits, **evil** alignment, steal factor set (rob/steal factors default 100%), unlimited turns | `evil-sst` |
| `1_SST`, `2_SST`, `TurboSST`, `ck_SST+JET`, `Rin_Team_SST`, Mombot `sst` / `wsst` | TWO ships within transport range under **xxB** ports (equipment B), equipment in holds or empty holds, evil | `evil-sst` (ships #1 and #2, ports 185 and 191, 1 hop) |
| `2_SDT`, `ck_SDT`, `Rin_Team_SDT`, `ram_Team_SDT`, Mombot `sdt` | as SST plus a source of equipment (planet or port stock) in each sector; the pack docs ask for 3 players for the full routine | `evil-sst` partly: planet with 20,000 equipment in 191, 1,000 on hand at both ports. Full SDT needs more ships/players (not built) |
| `2_MassColonise`, `2_Col`, `1_TCol`, `1_ECol`, `pro_ecolonizer5`, `Wild_Colonizer*` | run from the planet surface; alignment >= 1000; fuel source (port selling ore or another planet) in the sector; empty holds; Type 1/2 TransWarp for T-warp; at least one of the player's fighters in the sector; Terra with colonists; clear path to Terra | `planet-builder` (alignment 1,500, TransWarp type 1, port 185 sells ore, 200 fighters, 3 hops to Terra) |
| `2_MassUpgrade`, `2_Build`, `pro_masscitbuilderv09`, `ls_planet*`, Mombot `colo`, `pimp`, `furb` | planet(s) owned by the player, colonists, credits, stock to build with | `planet-builder` (planet 3, level 2 citadel, 100k colonists on each product, 5,000 of each product, treasury 250k, 500,000 credits) |
| `1_MoveCol`, `1_Move`, `1_MoveFig` | planet/ship with the cargo to move, a destination sector | `planet-builder` |
| `pro_ZTM4`, `1_ZTM`, `1_ZTMFast`, `ls_ZTM_11`, `ls_LSZTM_11`, `ck_ztm`, Mombot `ztm` | zero turns; a start sector and a source sector it can reach | any; `explorer` is the dedicated one |
| `1_Scout`, `Wild_Unexplored Sector Scout`, `ls_UnExScout_v3`, `ls_Scout_v20`, density/holo scripts (`ram_Pwarp_Density_Scout`, `pro_ShipAnalysis`) | long range scanner (density/holo), lots of turns, optional ether probes | `explorer` (holo scanner, 65,520 turns, 25 ether probes) |
| `pro_EprobeRemote`, `tt_q_probe`, `ram_Prober`, `2_Probe` | ether probes | `explorer` |
| `ck_saveme`, `ck_callsaveme`, `oz_twarp_saveme_botver`, Mombot `saveme`, `call`, `citkill`, `evac` | two corp members, a planet with a citadel (TransWarp level for evacuation), TransWarp ship | `bot-base` (corp 1, citadel level 4 with TransWarp, Type 2 ship) |
| Gridders: `ls_PassiveGridder`, `ram_Unfigged_Gridder`, `ram_Twarp_Grid`, `ls_PGRiDDER06`, `dny_*gridder`, Mombot `ugrid`/`pgrid`/`mow`/`surround` | fighters, mines, beacons, ZTM done | `bot-base` and `explorer` carry fighters/mines/beacons; there is no enemy: run against an empty universe |
| Photon scripts (`oz_foton`, `ck_superphoton`, `dny_quick_foton`), `kill`, `cap`, `foton` | an enemy; photon missiles (the ship editor can set them) | `hostile` (10 photons, an alien trader, an enemy player and enemy fighters, all adjacent) |
| Mombot (`__mom_bot.cts`, the compiled 4.7 pack) | login name/password/game letter in the proxy setup; a bot name entered at first start; it then reads ship info, game settings, ship settings, StarDock and class 0 sectors, quits and re-enters the game (so it needs the password); corp for other users; EP Haggle script for trading | `bot-base` (Botmaster). Proxy side: the stored credentials. |
| Zedbot / Z-Bot, `z-login` | `z-globals.cfg` (ALIAS, SHIPNAME, PLANETNAME, CORPNAME, CORPPW, SSCHANNEL, AUTOLOAD); z-login can create or join a corp, names the ship/planet, sets the subspace channel | `bot-base` (corp 1 already exists with CEO Botmaster, password `botcorp`; Wingman is a second member). Proxy side: the stored credentials and `z-globals.cfg`. |
| `1_Login`, `1_KeepAlive`, `z-login`, `Al_Auto_Login`, `tt_auto_extern_login` | stored login; a game that accepts the name | every scenario (names/passwords above) |

## 2. The scenarios

Common to all (from `scenarios/common.json`): unlimited turns, no Ferrengi/aliens, inactivity timeout 3,600 s,
every game delay off (ship move constant 250 ms), max course length 40. See `TEDIT.md` section 14.

### 2.1 `trader`

- Player `Trader One` (rank "Gunnery Sergeant", alignment 100 "Tolerant", 200 experience), 100,000 credits,
  ship "Hauler One" (Merchant Cruiser): 75 EMPTY holds, 500 fighters, 100 shields, holographic scanner, 5 ether probes.
  Start sector **124** (deep space, warps 632 and 938). Home planet "Trader Home" parked in sector 9.
- The pair: sector **938** "Euripides Primus" (port #313, class 6 BSS: buys ore, sells organics 1,000 and
  equipment 1,000) and sector **394** "Betelgeuse" (port #183, class 3 SBB: sells ore 1,500, buys organics and
  equipment). Walk 124 -> 938 -> 394; Sol is 3 hops via 938 -> 7 -> 1. StarDock 299 is 5 hops from 394 (computer `F` plots it).
- Proven by hand (transcript `test-results/phase3/scenarios/trader/Trader-One.txt`): buy 75 ore at 394, haggle,
  sell it at 938, buy 75 organics, sell them at 394: credits 100,000 -> 108,139 for one cycle.
- Scripts and inputs:
  - `1_Trade` / `1_PortFast` / `1_Port`: load at the command prompt in 124 or at a port; no questions for `1_Trade`
    (it reads `I` for the scanner type, scans with `S`/`D`, then ping-pongs), `1_PortFast` asks nothing before
    starting. Stop by terminating the script from the `$` menu (it has no end condition); it needs the holds empty.
  - `2_WorldTrade`: a settings menu (`addMenu`): leave the defaults, press `G` (GO). Turn haggling on or off in the
    PPT submenu; with haggling off the trades are deterministic-ish "burst" trades, with it on every offer differs.
    Stop by terminating the script.
  - Expected game commands: `I`, `S` + `D`/`H`, `M<sector>` (movement), `P` `T` (port), numeric answers at
    "How many holds of X do you want to buy/sell [75]?", offers at "Your offer [N] ?", `C` computer for plots
    (`F`), `D` re-display.
- Time/random dependent: **every price and every haggle reply** (the same cycle cost 476 and 635 credits for the
  same 75 ore in two runs), the port clock lines ("Commerce report ... 06:49:10 AM"), the docking log text
  ("Hauler One just left"), the experience point for finding an unused port, port regeneration drift between
  runs. Compare structure (prompt sequence, command sequence), never amounts.

### 2.2 `evil-sst`

- Player `Raider One`, 150,000 credits, alignment **-600**, 1,500 experience, ship "Raider One" (ship #1):
  75 holds, 1,000 fighters, 200 shields, holo scanner, 5 ether probes, start sector **185**.
  Second ship "Raider Two" (ship #2, same player): 75 holds, 500 fighters, 100 shields, holo scanner, parked in
  sector **191**. Home planet "Raider Home" in 191 with 20,000 equipment.
- Ports: 185 = port #154 "X-Beber" class 3 SBB (sells ore 2,020, buys organics/equipment), 191 = port #114 "Jae
  Tellona" class 2 BSB (buys ore/equipment, sells organics); both are xxB; 1,000 equipment on hand at each. 185 and 191
  are adjacent (transport range 1: the in-game `X` ship scan shows Raider Two at 1 hop). 185 is 3 hops from Sol
  (1 -> 2 -> 10 -> 185). Evil players are not taxed at login.
- Proven by hand (`test-results/phase3/scenarios/evil-sst/Raider-One.txt`): the port menu offers `<R> Rob this Port`;
  `R` then `(R)ob this port, (S)teal product or (Q)uit`; `S` lists the products; stealing 75 ore ended in
  "Suddenly you're Busted! ... fines you 1 Cargo Holds and all your cargo ... alignment went down by 1 point(s) ...
  LOSE 150 experience point(s)" in one run and "Success! ... alignment went down by 3 point(s) ... receive 1
  experience point(s)" in another. Both outcomes are possible in every run.
- Scripts and inputs:
  - `1_SST`: asks "Enter this ship's ID" (**1**), "Enter other ship's ID" (**2**), "Enter max holds to steal for this
    ship" (**75**), "... other ship" (**75**). Run it from the command prompt in 185 (ship 1). Stop with the `$` menu.
  - `2_SST`: "Enter steal factor" (100 or the game's), "Enter ID number of the other ship to SST with" (**2**), "Enter a
    turn limit" (any, unlimited turns here). Menu then `G`.
  - `2_WorldSSM`: menu then `G` (needs ~100k credits: 150,000 is given; run it in deep space with the ship the pack
    expects; it roams the whole universe and will leave this corner, so give it a short limit).
  - `ck_SST+JET`, `TurboSST`, `ck_SDT`, `Rin_Team_*`: same two ships; SDT additionally needs equipment on the planet
    (given) and, for the full routine, more players than this scenario has.
  - Game commands expected: `P` `R`/`P` `T`, `R`, `S`, `1`/`2`/`3` (product), the swipe count prompt, `L` land, `X` (transport
    to ship), `M`, `I`, `D`, planet commands (`T` take / `L` leave products).
- Random: steal success vs bust (alignment, experience, holds lost), haggle, rob amounts. A bust removes a cargo hold
  permanently for the rest of the session: reset the scenario between runs. To force busts for a test of bust
  handling set the steal factor high (General Editor Three `Z`, up to 850%): `tedit.py` has `steal_factor_pct`.

### 2.3 `planet-builder`

- Player `Planet Boss`, 500,000 credits, alignment **1,500** ("Unselfish"), 1,000 experience, ship "Colony Ship":
  75 EMPTY holds, 1,000 fighters, 200 shields, holo scanner, planet scanner, **Type 1 TransWarp**, 3 Genesis
  torpedoes, 5 ether probes. Start (in orbit, not landed): sector **185** with 200 of his fighters (defensive).
- Planet #3 "Boss Citadel" in 185 (class M, **level 2 citadel**, shown as `Level 2` by the game; TEDIT's defense
  number is one higher: `defense: 3`): 100 (thousand) colonists on each product, ore 5,000, organics 5,000, equipment 5,000, fighters 10,000,
  treasury ~250,000 (grows with the clock). Port 185 sells fuel ore (class 3 SBB). Path to Terra: 185 > 10 > 2 > 1
  (3 hops, 9 turns).
- Proven by hand (`test-results/phase3/scenarios/planet-builder/Planet-Boss.txt`): `L` lists the planet ("Level 2"),
  landing "Planet #3 in sector 185: Boss Citadel ... Planet has a level 2 Citadel, treasury contains 250,0xx credits",
  `C` enters the citadel, `Q` leaves, `Q` blasts off, the computer plots 185 to 1.
- Scripts and inputs: `2_MassColonise` (land first with `L` `3`; menu: `G` to go, `E` toggles E-warp colonising,
  fuel source "port" for 185's ore; set alignment ok), `2_MassUpgrade` (menu then `G`), `2_Col` (inputs: "Enter a turn
  limit", "Enter a cycle limit (0 for none)", "Enter the ID of the planet to take fuel from ('P' for port)" -> **P**),
  `1_TCol` (single-key menus: fuel source `P`/planet, category), `2_BuyDown` ("Enter turn limit", "Enter quantity to buy down"),
  `2_Build` ("number of planets per sector", "list of planet names"), Mombot `colo`/`pimp`/`furb`.
- Time dependent: treasury and product stock (production accrues continuously), Terra's colonist count, haggle
  prices. Planet products are also changed by the script's own actions; compare structure.
- Genesis torpedoes are in the ship but sector 185 is outside FedSpace, so `2_Build`/Genesis-launch scripts can create a planet there.

### 2.4 `explorer`

- Player `Scout One`, 50,000 credits, alignment 50, 100 experience, ship "Pathfinder": 75 holds, 200 fighters,
  100 shields, holo scanner, planet scanner, 25 ether probes, 5 Genesis, 25 beacons, 20 Armid + 10 Limpet mines.
  **Turn-limited**: 65,520 turns/day and 65,520 turns (the first action shows `65519`). Start sector **5**
  (FedSpace, next to Sol; warps 1, 4, 6, 813). Home planet in sector 9.
- Proven (`test-results/phase3/scenarios/explorer/Scout-One.txt`): `S` `H` (holo scan: "One turn deducted, 65519 turns
  left." and the neighbours 1, 4, 6, 813), `S` `D` (Relative Density Scan table), `E` ether probe to sector 9
  ("Probe entering sector : 1 ... 2 ... 9 ... Probe Self Destructs").
- Scripts and inputs: `pro_ZTM4` (settings, then go), `1_ZTM` ("Enter source sector", "Enter start sector": e.g. 1 and 5),
  `1_ZTMFast` (single key type, start, source, increment, file), `1_Scout`, `ls_UnExScout_v3`, Mombot `ztm`,
  `find`. Stop: terminate from the `$` menu; ZTM/scouting finish by themselves on a 1000-sector universe in minutes.
- Time/random: turn accumulation (a limited-turn game adds turns with wall-clock time, capped at one day: the count
  returns to 65,520), nothing random in movement. Density scans and holo output are deterministic given the
  universe; the order of "unexplored" flags changes as the player explores.

### 2.5 `bot-base`

- Corp **1 "Bot Corp"** (password `botcorp`). `Botmaster` (CEO): 1,000,000 credits, alignment 1,000, 1,000 experience,
  ship "Bot Flagship": 75 holds, 2,000 fighters, 400 shields, holo + planet scanner, **Type 2 TransWarp**, 25
  ether probes, 5 Genesis, 25 beacons, 20 Armid + 10 Limpet mines. Planet #3 "Bot Citadel" in 543: **level 4
  citadel** (game "Level 4": Planetary TransWarp 12 hops, Q-cannon), 100k colonists on each product, 5,000 of each product, 10,000 fighters, treasury ~250k.
  `Wingman` (corp member): 200,000 credits, alignment 500, ship "Bot Escort" (75 holds, 1,000 fighters, 200
  shields, holo, 10 probes), planet "Wing Home" in sector 626.
- Both start in sector **543** (deep space: warps 60, 626, 938). 938 is the `trader` pair's port, so `wppt`/`wsst`-style
  commands have ports near by; Sol is 3 hops (543 -> 938 -> 7 -> 1).
- Proven (`test-results/phase3/scenarios/bot-base/*.txt`): the sector display shows the other member as
  `Wingman [1]` / `Botmaster [1]` (the number is the corp), `L` shows `Bot Citadel  Level 4`, landing prints
  "Planet has a level 4 Citadel ... TransWarp power = 12 hops", `T` opens the Corp Menu and `L` there prints "Corporate Planet Scan".
- Proxy side (not done here): store `Botmaster` / `botpw` / game `A` (and for the two-player cases a second proxy
  login for `Wingman`/`wingpw`); Mombot asks for a bot name on first start, then quits and re-enters the game (needs
  the stored password), and trading modes need the EP Haggle script; Zedbot needs `z-globals.cfg` with
  ALIAS/SHIPNAME/PLANETNAME/CORPNAME=`Bot Corp`/CORPPW=`botcorp`/SSCHANNEL/AUTOLOAD (z-login finds the corp already
  made).
- Commands to try first: Mombot `>status`, `>ztm`, `>cim`, `>find`, `>sector`, `>qss`, `>wppt` (uses the trader pair
  at 938/394 within reach), `>saveme`/`>call` with Wingman, `>mow`; Zedbot `,` menu, `>` self-bot.
  Everything that attacks or needs another real player is out of scope.
- Time/random: bot replies include timestamps; haggle; planet stock/treasury; anything the bot times with the clock.

### 2.6 `hostile`

- Player `Hunter One` (password `huntpw`): 1,000,000 credits, alignment 0, 2,000 experience, ship "Hunter One"
  (Provornyy **Missile Frigate**, the class that allows the most photons): 50 empty holds, **5,000 fighters** (class
  maximum), **400 shields** (class maximum), **10 photon missiles** (class maximum), holo scanner, 5 ether probes.
  Start sector **239**: deep space, no port, warps 303 / 435 / 777, all of them deep space without ports. Home planet in sector 9.
- Targets, each in a different neighbour of 239:
  - **303**: Alien Trader `Target Trader` (the standard TEDIT Aliens editor, record 1): ship "Easy Mark"
    (Martel Matra Merchant Freighter), 30 fighters, no shields, 20 holds, 50,000 credits, alignment -500 (evil). The sector
    display shows `Aliens  : Annoyance Target Trader, w/ 30 ftrs, in Easy Mark (...)`; `A` offers
    `Attack Target Trader's Merchant Freighter (5,000-30) (Y/N) [N]?`. Aliens never move (`alien_move_odds` 255).
    Sector 303 has more warps (239, 507, 610, 874).
  - **435**: 150 DEFENSIVE fighters owned by the enemy player `Target One` (`Fighters: 150 (belong to Target One) [Defensive]`).
    Entering 435 starts a fight with them: use it for fighter-kill and fighter-clearing scripts.
  - **777**: the enemy player `Target One` (password `targpw`, alignment -300, 50,000 credits, 100 experience) in his weak ship
    "Target Skiff" (Merchant Cruiser, 20 fighters, 20 holds, no shields), shown as `Traders : Menace 1st Class Target One, w/ 20 ftrs, in
    Target Skiff (...)` (a player ship offline, attackable and capturable). He can also log in (`tedit.py play` does, the proof checks his `I`).
- Holo scan from 239 shows all three at once (`S` `H`), which is what scan/kill scripts start from.
- Not verified: the outcome of attacks (random), whether `kill`/`cap` scripts behave as in a real game. Photon firing itself was not run (the
  proof stops at the attack prompt and declines it).
- Reset between runs: any attack changes the game.

## 3. Cross-cutting facts for the script tests

- **First prompt after login**: players start at the sector command prompt after the login chain; `Wingman` and
  `Botmaster` are different players: log out cleanly (quit through `Q`, `Y`, `X`) so the single connection is
  freed before the next login. TWGS accepts one connection at a time.
- **"Tax time" at the first login of a game day** (non-evil players with more than 100,000 credits are taxed 5%):
  the snapshots are built with this already charged, so the first login after `reset-twgs.sh <scenario>` is clean.
  If a login prints `Tax time! You are being taxed ...`, maintenance (EXTERN) has run since the reset: reset again.
- **Unlimited turns** show as `Turns left : Unlimited`, the command prompt is `Command [TL=00:00:00]:[<sector>]`. `explorer` shows the number.
- **Login prompts that depend on the ship**: a cloaking device adds "Do you wish to engage a Cloaking Device?" (none here).
- **Reset between runs**: every scripted run changes the game (credits, ports, busts). Reset the scenario before each
  run (`make reset-twgs SCENARIO=<name>`); the reset restores identical files (section 4).
- **What is random and therefore structural**: haggle replies and prices; steal and rob outcomes; bust text; planet
  production accrual; clock strings in port reports; the Ferrengi/aliens are absent. **What is deterministic**:
  the universe, warps, port classes and initial stock, the player's start state, every prompt text.
- A scenario can be re-checked at any time with `tedit.py verify /opt/twgs/scenarios/<name>.json` (read-only on the
  TEDIT side, plus an `I` check as the player) and re-played with `tedit.py play /opt/twgs/scenarios/<name>.json --out DIR`.

## 4. How the scenarios are built and verified

`build-scenario.sh <name>` (one Docker layer each): restore the base snapshot, start TWGS, `tedit.py apply`:
1. create each player through the game on port 23 (the real new-player flow: name, ANSI, password, ship name, planet name);
2. TEDIT on port 2003: general settings, game timing, corp, then each player's user record, ship, planet, extra ships,
   ports and sectors, **reading every value back from the redrawn TEDIT screen** (fails the build if a value did not take);
3. a port check as the player (walk there, dock, read the port screen) where the scenario asks for it;
4. one login per player (burns the daily tax) and the user values are put back with TEDIT;
5. a final login per player: the `I` screen must show the scenario's credits, turns, sector, alignment, experience,
   holds and fighters, and no `Tax time` line.
Then stop TWGS and tar the state to `/opt/twgs/snapshots/<name>.tar` (+ `.sha256`, `.apply.log`). The live image state
is put back to the base snapshot at the end of every scenario build.

Everything a new player gets at random is pinned: start sector (user editor), ship class and make (`class: [1, 17]`),
home planet sector, class and colonists. What remains is clock-driven.

Determinism evidence (`test-results/phase3/scenarios/determinism/`):
- `<scenario>.reset{1,2,3}.manifest` + `.diff`: sha256 of all 182 files of the `Game` directory after `reset-twgs.sh <scenario>`,
  after a played proof session and a second reset, and after a third reset: identical for all five scenarios.
- `trader.build1-vs-build2.diff`: two builds of the same scenario differ in `twsect/twport/twplan/twship/twuser.dat`,
  `TWGame.LOG` and the Wine registry (timestamps, docking logs, random-universe bookkeeping). `trader.state.diff` compares what
  they MEAN, dumping every TEDIT screen of the scenario (`tedit.py dump-state`, wall-clock fields masked): the only differences
  are clock-driven accrual, 1 unit of port regeneration (`Equ 1001` vs `1000`, `Ore 1501` vs `1500`) and 1 unit of planet colonist growth.
- `base-snapshot.*.manifest`: the base universe files of the rebuilt image are identical to the shared `twx/twgs` image's
  (`twsect/twport/twplan/twship/twuser.dat`, indexes, `TWBOSS/TWFACT/TWMap/TWSMF`); only `TWGame.LOG`, `twerr.log`, `OUTPUT/TWSTATS.TXT`,
  `TWOPENG.DAT` and the registry files differ, as README.md already says.

Cost: the five scenario layers add about 8.5 minutes to the image build (106 s, 91 s, 91 s, 78 s, 144 s; the base layers incl.
BIGBANG stay cached) and about 100 MB to the image (5 x 12 MB snapshots + their layers; 5.63 GB -> 5.73 GB). Each layer rebuilds
only when its own scenario file changes, except that a change to `tedit.py` or the shared files rebuilds all five.

## 5. What TEDIT cannot do (and the closest achievable state)

- **Gold items** (not a Gold game): Gold ships/planets/aliens, `Interdicting`, planetary transport level, Quasar settings,
  max bank credits. Nothing in the scenario list needs them.
- **Enemies**: CORRECTED 2026-11-29, see TEDIT.md section 15.3: the standard TEDIT Aliens editor (`A`) can create an attackable Alien Trader in this non-Gold game (verified in play), so attack/capture/photon scripts do have a target; the `hostile` scenario (2.6) builds one. The original (wrong) statement: TEDIT can create Ferrengi/alien/rogue records only for Gold; there are no other traders to attack. Photon,
  `kill`, `cap`, `citkill` against a real target are not testable here. The closest state is a second *player* (not hostile).
  The ship editor can set photon missiles, but this game has no target.
- **Turn count in unlimited-turn mode** cannot be set (reads 0): that is why `explorer` is limited-turn.
- **Random start sector of new players** and **random haggle/steal outcomes**: not controllable. Placing the scenario
  player with the user editor's Location removes the first; the others need structural comparison.
- **The wall clock**: planet production, port regeneration and turn accumulation follow the real time; TEDIT cannot freeze it.
  The container's `Extern` schedule (about 08:00 container time, unconfirmed) may flip the day under a long test.
- **Equipment bought at StarDock** (e.g. a second ship of a different class) is not needed: TEDIT sets ship class/make
  directly (`class: [type, make]`) and creates extra ship records (`extra_ships`).
