# TEDIT map (TWGS v2.20b, "Trade Wars 2002 Sysop Editor v3.34b")

Everything here was observed by driving `<E> Run TEDIT` on the admin telnet port (2003) of the test game
(slot A, seed 2002, 1000 sectors), 2026-11-28. Raw exploration logs are in
`test-results/phase3/tedit-map/` (`explore.log`, `probe-*.log`); the universe dump is
`test-results/phase3/tedit-map/universe-seed2002.json`. `tedit.py` implements everything marked "automated".

## 0. Getting in and the rules of the road

```
admin: <name prompt> ENTER, "Enter admin password" admin ENTER, "Selection (? for menu):"
E            -> "Select game (Q for none):"   A   -> TEDIT loads (no ENTER needed, no hidden prompt)
Trade Wars 2002 Editor (?=Help) [?] :          <- main menu; Q quits to the admin menu
```

- TEDIT runs while the game is ACTIVE and while players are online (WHATSNEW.DOC: "changes made by them will
  be reflected immediately to the players online"). The game does NOT need to be inactive. (BIGBANG does.)
- The game is **not Gold** (BIGBANG "Gold" off). The Gold editors (main menu `1`-`4`), `General Three` items
  that say "These settings can only be altered from a Gold game" and the Gold-only fields of the planet editor
  are unavailable. Keys that do not exist for an editor are silently ignored (no message), so never assume a
  key worked: read the redrawn screen.
- **ENTER at a menu prompt is "exit"** (`[X]`, `[Q]` is the default). A stray `\r` after a value therefore
  leaves the editor.
- **Numeric answers are accepted as soon as the prompt's maximum number of digits is typed**, with no ENTER
  (e.g. `Select the owner [8]` takes `1` immediately; `(0 to 75)` takes `75` immediately and `7` + ENTER;
  `(0 to 250)` needs ENTER after `5`). `tedit.py` therefore sends the digits, waits 1.2 s for the next screen and
  sends ENTER only if nothing arrived. Y/N prompts take a single key, no ENTER.
- ENTER at a numeric prompt keeps the shown default (the current value). ENTER at a **text** prompt
  (names, passwords, "New Creator name", "New Ship name") does nothing: a value is required.
- Prompts show `(min to max) [current] :`. When the allowed range is 1 value or unbounded the range is
  omitted (`New number of turns left  : `): `tedit.py` matches both forms.
- **No hidden-ENTER spots were found in TEDIT or in EXTERN.** (They exist after `T` in the game and after `Z`
  in BIGBANG; see README.md.) The only `[Pause]` prompts are: toggling Tournament Mode, the "Gold only"
  notice, "Corp must have a valid CEO!", the `L` user list pages, and `D` remove derelicts.
- One telnet connection at a time across ports 23 and 2003: close the admin session cleanly and wait ~3 s
  before logging in as a player, and vice versa. If a session dies mid-prompt the node frees after a few
  seconds.
- Records are addressed by NUMBER in the editors (user, ship, planet, port, corp). To find them from names:
  `L` (user list) gives player numbers; the user screen shows `Current Ship`; the sector editor shows the port
  number of a sector (`Port : Sol (#1)`); the planet editor walks with `>`.

## 1. Main menu

```
Standard Editors                         Gold Editors (unavailable here)
<A> Aliens Editor   (record 0..50; all unused, no aliens in this game)
<F> Ferrengi Editor (record 0..40; "Unused Ferrengi": none, Ferrengi regen max is 0)
<G> General Editor One     <1> Ship Editor   <2> Planet Editor
<H> General Editor Two     <3> Alien Race Ed <4> Active Aliens Ed
<I> General Editor Three        Maintenance
<N> Planet Editor          <D> Remove derelict spacecraft (asks "Are you sure? (Y/N) [N]")
<P> Port Editor            <L> List current users (paged with [Pause]; 200 slots, ~9 pages)
<S> Sector Editor          <C> Add player to closed game
<T> Corporation Editor     <E> Repair Gold data
<U> User Editor
<V> Ship Editor
<Y> Emulation Editor  (input/output bandwidth 1 Mps, latency 150 ms: IO emulation, leave alone)
<Z> Game Timing Editor
<B> Access Manager (access modes by time of day; "All day : Multiplayer Access")
<R> Report Manager (high score / rankings / log blackout / port report delay)
<Q> Quit editor
```

## 2. General Editor One (`G`)

Each field: press the key, answer the prompt, the screen is redrawn. `Q`/ENTER leaves.

| Key | Setting | Prompt range [default here] | Automated name |
|---|---|---|---|
| X | Sysop name | text | - |
| A | Turns per day | 0 to 65,520, **0 = Unlimited** [250] | `turns_per_day` |
| B | Initial fighters | 1 to 2,500 [30] | `initial_fighters` |
| C | Initial credits | 0 to 1,000,000 [300] | `initial_credits` |
| D | Initial holds | 1 to 75 [20] | `initial_holds` |
| E | Days until an inactive user is deleted | 1 to 255 [30] | `days_until_deleted` |
| G | Ferrengi regeneration % (of max 0 = 0) | 0 to 100 [20] | `ferrengi_regen_pct` |
| H | Terran colonist reproduction (colonists/day) | 0 to 500,000 [750] | `colonist_repro` |
| I | Daily log limit (lines) | 1 to 65,535 [800] | - |
| J K L | Location of StarShips Intrepid / Valiant / Lexington | 1 to 1,000 [299] | - |
| M | Max planets per sector | 1 to 255 [5] | `max_planets_sector` |
| N | Max traders on a corp | 0 to 255 [5] (0 = no limit) | - |
| O | Underground password phrase | text (a value is required) | - |
| P | Age of game in days | | - (shown, not editable in a useful way) |
| R | Tournament mode | **toggle**, ends in `[Pause]`; turns S, T, U on | - (leave Off) |
| S | Days to allow entry | 0 to 65,535 (only when tournament is on) | - |
| T | Max pod and/or death count | 1 to 255, **no default** (only when tournament is on) | - |
| U | Lock-out mode | 1 pods+deaths, 2 deaths, 3 none | - |

Also displayed: `External Maintenance Last ran : Yesterday` (see EXTERN below), `Max # of players: 200,
sectors: 1000, ports: 400, planets: 200`.

With turns per day = 0 (unlimited) the user editor's `Turns left` becomes meaningless (reads 0, cannot be
set) and the game shows `Turns left : Unlimited`. With 65,520/day the user editor accepts up to 65,520.

## 3. General Editor Two (`H`)

Left column (letters) and right column (digits/symbols). Prompt text is the in-game explanation; ranges are
from the prompts.

| Key | Setting | Range [default] | Automated name |
|---|---|---|---|
| A B C | TriCron champion (trader name) / jackpot (0..999,999,999) / hiscore (0..9,999) | | - |
| D | Ferrengi home base sector | 11..1,000 [459] | - |
| E F G | Sector of StarDock / Rylos / Alpha Centauri class 0 ports | 1..1,000 [299] / 11..1,000 [702] / [770] | - |
| H | Ferrengi move odds, 1 in N | 2..255 [20] | `ferrengi_move_odds` |
| I | Aliens move odds, 1 in N | 2..255 [20] | `alien_move_odds` |
| J | Gfiles scores dir | text | - |
| K | Startup log blackout | 0 none, 1 one minute, 2 one hour, 3 no log [0] | - |
| L | Allow aliases | Y/N [Y] | - |
| M | Display StarDock location on the V screen | Y/N [Y] | - |
| O | Ships allowed to park overnight in FedSpace | 0..255 [5] | `fedspace_ship_limit` |
| P | Photon wave duration (s) | 0..60 [20] | `photon_wave_secs` |
| T | Max bank credits | "You must have Gold enabled" | - |
| U | Cloaking failure % per day | 0..100 [3] | `cloak_fail_pct` |
| V | NavHaz dispersion % | 0..100 [3] | `navhaz_dispersion` |
| W | New players get a home planet | Y/N [Y] | `newplayer_planets` |
| 1 | Allow MBBS MegaRob bug | toggle | - |
| 2 | Inactivity timeout (s) | 120..14,400 [300] | `inactivity_timeout` |
| 3 | Evils may steal from "buy" products | Y/N [Y] | `steal_from_buy_port` |
| 4 | Planetary trade offers, % of low-volume price | 20..100 [60] | `planet_trade_pct` |
| 5 | High scores mode | 0 on demand, 1 at extern, 2 hourly, 3 half-daily | - |
| 6 | Clear busts every N days | 1..28 [7] | `clear_busts_days` |
| 7 | Port regeneration rate, % of capacity per day | 1..200 [5] | `port_regen_pct` |
| 8 | Max regeneration per visit % | 10..100 [100] | `port_max_regen_pct` |
| 0 | Interactive sub-prompts | toggle | - |
| N | Turn accumulation days | 1..65520/turns-per-day [1]; **single-digit range accepts without ENTER** | `turn_accum_days` |
| Z X | Alien server offline mode / Gold expert mode | N/A | - |
| [ | Closed game | Y/N [N] | - |
| ] | Password required | shown `Yes` | - |
| ; | Photons disable players | Y/N [Y] | - |
| : | Maximum course length | 20..255 [20] | `max_course_length` |
| / | Daily game time limit | Y/N [N] (then minutes) | - |
| # | Invincible Ferrengal | toggle | - |
| R | Alien depreciation % | 0..200 [100] | - |

## 4. General Editor Three (`I`): prices and combat rules

Left column (all `cr`; the Gold-only first item `A` is refused): `A` Transport unit 50,000 (Gold only),
`B` Transport upgrade 25,000, `C` Tavern announcement 100, `D` Limpet removal 5,000, `E` Reregister ship 5,000,
`F` Genesis torp 20,000, `G` Armid mine 1,000, `H` Limpet mine 10,000, `I` Beacon 100, `J` Type I TWarp 50,000,
`K` Type II TWarp 80,000, `L` TWarp upgrade 10,000, `M` Psychic probe 10,000, `N` Planet scanner 30,000,
`O` Atomic detonator 15,000, `P` Corbomite 1,000, `R` Ether probe 3,000, `S` Photon missile 40,000,
`T` Cloaking device 25,000, `U` Mine disruptor 6,000, `V` Holographic scanner 25,000, `W` Density scanner 2,000.
(These are the StarDock prices; useful for working out what a scenario player "could have bought".)

Right column: `X` radiation lifetime 1..255 days [14]; `Y` rob factor 10..850 % [100]; `Z` steal factor 10..850 %
[100] (higher = more busts); `1` max Terra colonists 10,000..100,000,000 [100,000]; `2` combat penalty mode
(Y standard / N MBBS); `3` max port production 10,000..65,530; `4` port report delay in minutes 0..1,440
(0 = none); `5` startup asset dropoff (Y/N); `6` fighter lock decay (Y/N then minutes); `8` multiple photon fire
(Y/N); `[` minimum login time (Y/N); `]` capture fail % 0..100; `\` podless captures 0 always / 1 never /
2 unoccupied; `/` filter mature content (Y/N). `7 9 0` need Gold.

Price items are numeric prompts (`Enter new price`-style); only the rob/steal/regen items are automated.

## 5. Game Timing Editor (`Z`)

Delays that make scripted sessions slow and time-dependent. Defaults in this game: ship move/attack
"Third (1/3 s/t)" (a Merchant Cruiser move costs ~1 s), crime delay "Constant (2 s)", everything else None.

```
<1> Ship Move/Attack      mode 0 NORMAL 1 QUARTER 2 THIRD 3 HALF 4 DOUBLE 5 CONSTANT   (default 2)
                          CONSTANT asks "Enter Delay Time in Milliseconds (25 to 5,000) [250]"
                          (warning: below 250 ms "not recommended", data corruption possible)
<2> Planet Move           0 NONE 1 LINEAR 2 CONSTANT
<3> Other Attacks         0 NONE 1 NORMAL 2 QUARTER 3 THIRD 4 HALF 5 DOUBLE 6 CONSTANT
<4> Crime Delay (rob/steal) 0 NONE 1 CONSTANT (default 1, then milliseconds 2..5,000 [2,000])
<5> Photon Launch  <6> Photon Blast  <7> Ship IG  <8> Planetary IG  <9> Dock/Depart  <0> Land/Take off
<A> Drop/Take Mines  <B> Drop/Take Figs        0 NONE 1 CONSTANT (then milliseconds)
<C> Planet Transport  <D> Ship Transport       0 NONE 1 LINEAR 2 CONSTANT
<E> EtherProbe Scan   <F> GenTorp Launch       0 NONE 1 CONSTANT
<@> RESET DEFAULTS
```

`tedit.py`'s `timing_no_delay()` sets everything to NONE and ship move to CONSTANT 250 ms (the smallest value
TWGS recommends), then reads the screen back.

## 6. User editor (`U`)

`U`, then `User ID: (<CR>=Abort):` takes a name or a number (`<n>` ENTER). Prompt
`User edit: (?) (<>) (X=Exit) [X] :`; `<` and `>` step to the previous/next record.

| Key | Field | Prompt range | Automated name |
|---|---|---|---|
| A | Name | text | - |
| B | BBS name | text | - |
| Z | Password | text | - |
| C | Ship number | 1..800 | `ship` |
| D | Last day on | -32,768..32,767 (0 today, 1 yesterday, -n = locked out n days) | `last_day_on` |
| E | Killed by | -99..200 | - |
| F | Turns left | 0..turns-per-day (0..250 default game) | `turns` |
| G | Location (sector) | 0..1,000. **Also moves the active ship** (the ship editor's own Location reads 0 for an offline player) | `sector` |
| V | Sysop capabilities | Y/N | - |
| H | Credits | 0..1,000,000,000 | `credits` |
| I | Last sector in | | - |
| J | Member of corp | 0..50 (0 none) | `corp` |
| K | Experience points | 0..4,500,000 | `experience` |
| L | Morals ranking (alignment) | -4,500,000..4,500,000 (negative = evil/pirate) | `alignment` |
| M | Times blown up | 0..255 | `blown_up` |
| O P | Bounty amount / count | 0..999,999,999,999,999 / 0..65,535 | - |
| S T | Contract amount / count | same | - |
| U | Bank balance | 0..500,000 | `bank` |
| ! | Delete this user | | never used |

Experience and alignment set rank titles (`Civilian` 0, `Gunnery Sergeant` at 200 pts, `1st Sergeant`, ...):
the game recomputes the title on the next login.

## 7. Ship editor (`V`; the `1` Gold ship editor is unavailable)

`V`, `Ship ID: (0=Abort) (0 to 800)`. Record `#n` = the ship number shown on the user screen. Unused record:
`<A> Initialize Ship`, then `A` (name), `D` (owner: 1 player, 2 corporation, 3 rogue, 4 pirate, 5 Ferrengi,
6 alien, 7 abandoned, then "Player Number (1 to 200)"). Prompt `Ship edit: (?) (<>) (X=Exit) [X] :`.

| Key | Field | Prompt range | Automated name |
|---|---|---|---|
| A | Name (text; also the name shown in the game) | | via `ship_create` |
| C | Ship password (text, value required) | | - |
| D | Owner | see above | via `ship_create` |
| E F | Times ported / combat kills | 0..2,147,483,647 / 0..65,535 | `ported`, `kills` |
| G | Class, then make | 20 classes (0 pod .. 19 Dreadnought), 28 makes | `class: [type, make]` |
| 9 | Cloaked now | Y/N | `cloaked` |
| H | Location | 0..1,000 | `location` |
| I | Fighters | 0..2,500 | `fighters` |
| J | Shields | 0..400 | `shields` |
| K | Holds | 0..75 (**limited by the class: set class first**) | `holds` |
| L M N O | Ore / organics / equipment / colonists in holds | 0..holds | `ore` `organics` `equipment` `colonists` |
| P | Genesis torpedoes | 0..5 | `genesis` |
| R | Mines submenu: `Select Mine Type`: 1 Std class 1 (armid), 2 class 2 (limpet), then `New number of ... mines (0 to 50)` | | `armid_mines` `limpet_mines` |
| S | Marker beacons | 0..50 | `beacons` |
| T | Long range scanner | 0 none, 1 density, 2 holo | `scanner` |
| U | TransWarp | 0 none, 1 type 1, 2 type 2 | `transwarp` |
| V | On planet number | 0..200 (lands the ship) | - |
| Z | Cloaking devices | 0..5 | `cloaks` (adds a login prompt "Do you wish to engage a Cloaking Device?" which `twgs_player.login` answers N) |
| 1 | Atomic detonators | 0..5 | `detonators` |
| 2 | Corbomite level | 0..1,500 | `corbomite` |
| 3 | Ether probes | 0..25 | `etherprobes` |
| 4 | Mine disruptors | 0..10 | `mine_disruptors` |
| 5 | Photon missiles | number (no range shown) | `photons` |
| 6 7 | Psychic probe / planet scanner | Y/N | `psychic_probe` `planet_scanner` |
| 8 | Ship transfer lock | -50..200 | - |
| 0 | Interdicting | Gold only (key does nothing) | - |
| ! | Delete this ship | | never used |

## 8. Planet editor (`N`; the `2` Gold planet editor is unavailable)

`N`, `Planet ID: (0=Abort) (0 to 200)`. Planet 1 is Terra (Federation, 30,000 colonists, max 100,000),
planet 2 Ferrengal (a level 3 citadel reference: 11,320 fighters, 180,000 treasury). A new player's home planet
is the next free record. Prompt `Planet edit: (?) (<>) (X=Exit) [X] :`; `<`/`>` step.

| Key | Field | Prompt | Automated name |
|---|---|---|---|
| A | Name | text | `name` |
| H | Class | planet class (0 M .. ; the new player planet is class 2 O) | `class` |
| O | Location (sector) | 0..1,000 | `sector` |
| M | Made by (creator name) | text (value required) | `creator` |
| L | Owner | `Select the owner [n]` (1 player ...) then `Player Number (1 to 200)` | `owner` |
| B C D | Ore / organics / equipment on hand | 0..100,000 / 0..1,000,000 / 0..50,000 | `ore` `organics` `equipment` |
| I | Fighters on hand | 0..1,000,000 | `fighters` |
| E F G | Colonists working in ore / organics / equipment, **in thousands** | 0..200,000 | `colonists_ore` `colonists_org` `colonists_equ` |
| J | Defenses: `Defense level 1 = none` ... `New Defense level (1 to 7)` | 1..7; 3 = shown as `Lvl 3 Citadel` | `defense` |
| K | Treasury credits | 0..999,999,999,999,999 | `treasury` |
| R | Citadel project construction: `New Days till completion (0 to 14)` | | `citadel_days` |
| Y T U V | Transport level / military control / quasar atmosphere / quasar sector | Gold only (no-ops) | - |
| ! | Delete this planet | | never used |

## 9. Port editor (`P`)

`P`, `Port ID: (0=Abort) (0 to 400)`: PORT NUMBER, not sector. Port 1 is Sol (sector 1), 2 Alpha Centauri
(770), 3 Rylos (702), 4 the StarDock "Stargate Alpha I" (299, class 8), ports 5.. ordinary. The sector editor
shows `Port : <name> (#n)`. Prompt `Port editor: (?) (<>) (X=Exit) [X] :`. 380 trading ports exist in this
universe (74 class 1, 75 class 2, 75 class 3, 37 each of 4/5/6, 18 class 7, 24 class 8, 3 class 0).

| Key | Field | Prompt | Automated name |
|---|---|---|---|
| A | Name | text | - |
| W | Last ship to port | text (blank = Merchant Marines) | - |
| T | Last robbed by | trader name | - |
| B | Class 1..8 (list: 1 BBS, 2 BSB, 3 SBB, 4 SSB, 5 SBS, 6 BSS, 7 SSS, 8 BBB) | single digit | `class` |
| S | Sector (editable except for the class 0 ports) | | - |
| C D E | Ore / organics / equipment amount | 0..10 x productivity (e.g. 0..2,750) | `ore` `org` `equ` |
| F G H | Productivity (units/day) | 0..6,553 ("generated from the class, change with caution") | `ore_prod` ... |
| I J K | Maximum change in cost % | -100..100 | `ore_pct` ... |
| P | Accumulated trading credits | 0..999,999,999 | `credits` |
| L | Port firepower % | 10..1,000 | `firepower` |

**Stock semantics** (verified in the game): for a product the port SELLS, the TEDIT number is the stock and the
port screen shows the same number (`Fuel Ore  Selling  1500  55%`). For a product the port BUYS, the TEDIT number
is the quantity already on hand and the game shows *capacity minus on hand* as what it still wants to buy
(TEDIT ore=2000 on a port with capacity 2440 showed `Buying 440 18%`). A fresh universe has buy products at 0
on hand (full demand, e.g. `Organics Buying 2910 100%`) and sell products full. Class 0/8 ports have no
buy/sell columns. `tedit.py` only asserts in-game numbers for products the port sells.

## 10. Sector editor (`S`)

`S`, `Sector number (0=Abort) (1 to 1,000)`. Prompt `Sector editor (?) (<>) (X=Exit) [X] :`; `<`/`>` step.

| Key | Field | Notes | Automated |
|---|---|---|---|
| Z | Nebula name | text | - |
| N | Beacon text | text | - |
| A-F | Warps (up to 6) | numbers (0 = none) | read only (`dump-universe`) |
| G | Port | `Edit port? (Y/N)`, then port number | - |
| H | Fighters | `Number of fighters (0..2,000,000,000)`, then `Select the owner [8]`: 1 player (then `Player Number`), 2 corporation, 3 Federation, 4 rogue, 5 pirate, 6 Ferrengi, 7 alien traders, 8 abandoned, 9 Gold alien; defending/offensive follows | `sectors[].fighters`, `fighter_owner` |
| J | Mines | `Number of mines (0..250)`, same owner list | `sectors[].mines` |
| P | Limpets | 0..250 | - |
| I | Planets | `Edit which planet` (planet id) | - |
| K L M | Traders / Ferrengi / aliens in sector | pick a record | - |

## 11. Corporation editor (`T`)

`T`, `Corporation ID: (0=Abort) (0 to 50)`. Empty record: `<A> Initialize Corp`. Flow (automated, `corp_create`):
`A`, `Which Trader ? (Full or Partial Name) -` name ENTER (if several match, `Do you mean X? (Y/N) [N]` Y),
`Enter Corp name` name ENTER, `... is what you want? (Y/N) [N]` Y, `Enter Corp password` pw ENTER, `Y`. This makes
the CEO a member (user screen `Member of Corp : n`, game shows `[n]` after his name). Other members: set the
user's `Member of Corp` (`J`). Record screen: `<A>` name, `<B>` captain, `<C>` date, `<D>` password, alignment.

## 12. Other screens

- `L` user list: `# Trader Name  Sect Fghtrs Shlds ShipType  Trns Corp`, paged by `[Pause]`.
- `B` Access Manager, `R` Report Manager: schedule and report options (high-score and rankings modes, entry
  and game log blackout, port report delay). Not needed for tests.

## 13. EXTERN (daily maintenance) and time

`<X> Run EXTERN`, game letter, `Run EXTERN for Game A.  Are you sure? [y/N]:` `Y`. It runs in ~5-10 s, prints
a progress log and ends with `All Done!`; the admin menu returns by itself. Observed work:

```
The Ferrengi Assault Traders are on the move... (Ferrengi regeneration; 0 here)
Advance Starport Construction
The Feds check out shady Corporations.
The Federation Starships patrol the space lanes.          <- prints the FedPatrol routes
Checking for heavily armed players in FedSpace / excessive ships in FedSpace (FS-32.4b: parks > 5 ships)
Scanning for unstable Planetary Masses
Radiation Half-lives run out & NavHazard debris disperses
Federal Ship Repossession crews go to work.
Evil port busts are cleared!
```

What it changes that matters for tests:

1. **The daily "Tax time" is re-armed.** On the first login of a game day, a non-evil player with MORE THAN
   100,000 credits is taxed 5% (`Tax time! You are being taxed 5,999 credits (5%) to help support the
   Federation's struggle against the Ferrengi. ... your alignment went up by N point(s).`). 100,000 exactly is
   not taxed; 120,000 -> 5,999; 400,000 -> 19,999; evil (negative alignment) players are not taxed. A freshly
   edited player pays it on his first login; EXTERN re-arms it for everybody. `tedit.py apply` burns that login
   during the build and puts the scenario values back, so the first login of a test run is clean until EXTERN
   runs again.
2. Evil port busts are cleared; NavHaz debris disperses; FedSpace ships beyond the limit are repossessed;
   Ferrengi regenerate (none here); planets' unstable masses are checked.
3. Turn accumulation and port regeneration are NOT done by EXTERN: turns accrue by wall-clock time while
   logging in (TurnsPerDay/24 per hour, up to `turn accumulation days`), ports regenerate when visited, from the
   time since their last visit (5%/day, max 100% per visit). Both only matter in a game with limited turns or
   ports used for days.

Scheduling: the TWGS registry keeps `ExternTimeAM="T"`, `ExternTimeIndex="8"` (daily maintenance time, about
08:00 container clock) and the daily game clock follows the Wine clock (`date` in the container is UTC and
runs live; the game itself shows its own year offset, `Sun Nov 29, 2054`). We did not wait for it, so the
scheduler's behaviour at 08:00 is unconfirmed. **Recommendation for tests**: do not run live sessions across
the maintenance time; treat a `Tax time!` line or a changed `Last day on` as the signal that maintenance ran
(the scenario is then no longer in its snapshot state: `make reset-twgs SCENARIO=<name>` again). EXTERN can
also be run on demand (`tedit.py extern`) when a test wants to exercise that path deterministically.

## 14. Recommended test settings

Applied in every scenario by `scenarios/common.json` (shown with the reason):

| Setting | Value | Why |
|---|---|---|
| `turns_per_day` | 0 (unlimited; `explorer` uses 65,520 with 65,000 turns to exercise turn parsing) | scripts (World Trade/SSM, ZTM) are meant for unlimited-turn games; no turn exhaustion; `Turns left : Unlimited` is also a distinct screen to test |
| `initial_credits` | 300 (unchanged) | players are given their credits with TEDIT per scenario |
| `ferrengi_regen_pct` | 0 | no Ferrengi spawn (already zero here); `ferrengi_move_odds` 255 as belt and braces |
| `alien_move_odds` | 255 | no alien movement (no aliens exist in this non-Gold game) |
| `inactivity_timeout` | 3600 | scripted sessions that wait do not get dropped (default 300 s) |
| `max_course_length` | 40 | longer routes accepted by plotting commands |
| game timing | all None, ship move constant 250 ms | removes the 1/3 s per turn move delay and the 2 s crime delay: faster, less time-dependent |

Keep at their defaults for realism: port regeneration 5%/day, max regen per visit 100%, rob/steal factors
100%, busts cleared every 7 days, planetary trade 60%, cloak failure, NavHaz dispersion 3%, FedSpace ship limit.
They are slow in wall-clock terms (a test lasts minutes) and changing them would change what the scripts see.

Not controllable through TEDIT: the random start sector of a NEW player (scenario players are placed with the
user editor's Location), random haggle replies and steal/bust outcomes, and the wall clock shown in port reports.

## 15. Gold games and hostile targets (observed 2026-11-29 on a REGISTERED server; checked unregistered too)

Findings from the registered instance (see README.md "Registration"). The question was what registration unlocks.
**Answer: nothing in TEDIT.** Registration only lifts the connection limit (README.md). Every item below behaved the
same on the unregistered server; the "only from a Gold game" refusals come from the game's own Gold flag, which is
fixed when BIGBANG creates the game.

### 15.1 Gold needs a Gold game, not a key
- BIGBANG option `J` "Enable Gold Features" is offered and works with or without registration. Flow (all in
  `twgs_admin.py create-game --gold`): `J`, then ENTER (the help text and the Y/N prompt are only flushed by one more
  key, another hidden-ENTER spot), `Y` "Enable Trade Wars Gold features?", `Y` "Clear all custom Aliens, Ships and
  Planets to INACTIVE?", ENTER at `[Pause]`. The editor then shows `Enable Gold Features : Yes`, and the internal
  Alien Traders/Ferrengi (`V`/`W`) are switched to `No` (Gold aliens replace them).
- Gold can NOT be switched on for the existing game A from TEDIT ("Gold features may only be enabled or disabled
  during bigbang"), and registration does not change that. Game A (the base universe, all snapshots, the replay
  goldens) therefore stays non-Gold.
- A Gold game needs another slot. With the same seed and size (`create-game --slot B --seed 2002 --sectors 1000
  --gold`, about 20 s; activate it with `twgs_admin.py activate --slot B`): the universe is NOT byte-identical to
  slot A's. Compared with game A, `twport.dat`, `twship.dat` and `twuser.dat` are identical, `twsect.dat` and
  `twplan.dat` differ (first difference at byte 68853 / 347), so port/sector contents may differ slightly; compare
  before relying on sector numbers. It would need its own snapshot (`build-scenario.sh` uses slot A in
  `tedit.py`, `SLOT`, so `tedit.py` needs a slot parameter) and a game selector in the test harness (`A` is hard-coded).

### 15.2 What opens up in a Gold game (verified on slot B, read from the screens)
| Area | Game A (non-Gold) | Gold game B |
|---|---|---|
| Main menu `1` Ship Editor (Gold) | unavailable | opens: classes with Maximum/Initial values, Settings, Ratings; `+` new class, `!` delete, `G` get class |
| Main menu `2` Planet Editor (Gold) | unavailable | opens (planet classes/construction mode) |
| Main menu `3` Alien Race Editor | unavailable | opens: race 0 `Alien Traders` (id `ALIENTRADERS`), Settings / Behaviors / Spawning profile / Resources, `+` new race; fields include days until the race appears, initial and maximum number of aliens, movement chance, aggressive, rob and steal, retreat threshold |
| Main menu `4` Active Aliens Editor | unavailable | opens (`Total Races : 2`, race 0 `NOT ACTIVE` until activated) |
| General Editor Three `A` (Citadel transport unit cost, 12,500 to 200,000) and the other "only from a Gold game" items | refused with `[Pause]` | opens a normal prompt |
| Planet editor Gold fields (`Y T U V`, transport level, military control, quasar) | no-ops | not exercised (no Gold planet was created) |
| Ship editor `0` Interdicting | no-op | not exercised |
| Max bank credits (`T`) | refused | not exercised |

Not done (stopped at the description, as agreed): activating a Gold race and running the alien server. Per
`Game/TWGOLD.DOC`, aliens appear only when the race is marked active ("Race is active", Miscellaneous), has an initial
number above 0 (or the game age is above its start day), and the Gold alien server (`NONPSERV <ID>`, started by
TWGS's Alien Manager while the server is online and the game active) is running. Gold ships have deployment
General/Alien/Manual; a Manual ship is placed by TEDIT.

### 15.3 A hostile target in the NON-Gold game (this corrects section 5 of SCENARIOS.md)
The standard editors of the base game can create enemies; no Gold, no registration needed. Main menu `A` (Aliens
Editor, 50 records) and `F` (Ferrengi Editor, 40 records) hold the internal Alien Traders and Ferrengi that BIGBANG's
`V`/`W` defaults (Yes) allow. An unused record shows `Unused Alien` and `<A> Initialize Alien`:
- `A`, ship id + ENTER (`(0 to 50)` needs ENTER), `A` initializes a random record (name, ship, class, a start sector,
  30 fighters, 5 holds, a few hundred credits, alignment, experience). Fields then: `A` name (`N` then text + ENTER),
  `B` ship name, `C` make and class, `D` location, `E` fighters, `F` shields, `G` corbomite, `H` holds, `I` credits,
  `J` alignment, `K` experience. Locations below 11 make the record inactive.
- Verified in the game: with the alien in the player's sector, the sector display shows
  `Aliens  : <name>, w/ 20 ftrs, in <ship> (Martel Matra Merchant Freighter)` and the `A` command offers
  `Attack <name>'s <ship> (30-20) (Y/N) [N]?`, `How many fighters do you wish to use (0 to 30) [0]?`, a normal combat
  with `TARGET DESTROYED`, experience and alignment changes. It works while the player is online (TEDIT edits are
  live), including the player re-entering the sector. (Test used 25 fighters against 20: "too excellent", nothing to
  salvage; use fewer fighters than needed to wipe the ship out if a test wants a capture, not verified.)
- A Ferrengi record created the same way (`F`, same flow; fields name, ship name, location, fighters OH, shields OH,
  corbomite, destination, 3 grudges, operating mode) is shown in the sector display (`Ferrengi: <name>, with 20 ftrs, in
  <ship> (Ferrengi Assault Trader)`), but `A` answered `There is nothing here to attack.`; not understood, use aliens.
- `alien_move_odds` 255 (common.json) keeps the alien where TEDIT put it.

Proposal, scenario `hostile` (extends `common.json`, base universe, snapshots stay as they are): player `Raider`
(`raidpw`) with a ship that has 1,000 fighters, 200 shields and photon missiles, placed one warp away from sector
S; `aliens: [{"id": 1, "name": "Target Trader", "location": S, "fighters": 30, "shields": 0, "holds": 20, "credits":
50000, "alignment": -500}]` (an evil, well-stocked target: attack, capture, photon, kill and steal-from-ship scripts
all have something to hit). `tedit.py` needs an `aliens` section (keys above) with read-back verification like the
other sections; the record lives in `GAMEA/ALIENS.DAT`, inside the snapshot tar. Keep the registration out of it: the
scenario works single-connection.

### 15.4 Built: scenario `hostile` (2026-11-29)
`tedit.py` now has the `aliens` scenario section (`alien_open/alien_edit/alien_verify/alien_show`, CLI `tedit.py show alien N`) with
read-back verification. Flow in TEDIT: `A`, record number (+ENTER), `A` initialize if `Unused Alien`; `A` name = `A`, `N` to the
"Use System generated Alien Name (Y/N)" question, then the text; `B` ship name works the same way; `C` class then make; `D E F G H I J K`
are numeric (`D` location, `E` fighters, `F` shields, `G` corbomite, `H` holds, `I` credits, `J` alignment, `K` experience). The in-game
display of the alien's ship class shows what `C` set; the ship NAME is not shown to the attacker. The scenario file's keys are `id`, `name`,
`ship_name`, `class` ([type, make]), `location`, `fighters`, `shields`, `corbomite`, `holds`, `credits`, `alignment`, `experience`.
Per-class ship limits matter: the number prompts stop at the class maximum and a value with too many digits is cut off (the
photon prompt `(0 to 5)` of an Imperial StarShip took `10` as `1`). Photon maximum per class (TEDIT `5`): Missile Frigate 10, most others 5
(Escape Pod/Merchant Cruiser/Scout were not checked); the Missile Frigate also allows 5,000 fighters, 400 shields, 60 holds.
Not used: Ferrengi records (the `A` attack answers "nothing here to attack", 15.3) and the Gold editors.
