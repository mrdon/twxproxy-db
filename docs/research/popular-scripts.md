# Which TWX scripts players use most (research, 2026-11-28)

Purpose: decide which scripts the final live tests must cover. Compiled by a research agent from sources fetched on 2026-11-28 and from the docs inside our own corpus packs.

**Caveat:** no source publishes per-script download or usage numbers. The ranking is inferred from what the official distributions bundle, what guides recommend, what the issue trackers mention and forum thread activity. Treat ranks as judgement.

## Sources
- github.com/TW2002 (org, `twxp` and `mombot` repos, READMEs, issues, `CHANGELOG.md`)
- classictw.com forum "TradeWars Helpers & Scripts" and wiki.classictw.com (TWX Proxy page, Dnyarri's guide for returnees)
- thestardock.com Trade Wars tutorial
- bbswiki.bottomlessabyss.net Trade Wars 2002 page
- Docs shipped in the corpus: `corpus/scripts/twxp27-2.7.00a/_root/{script.html,pack2.html,changes.txt}`, `corpus/scripts/mombot47/mombot/MOMBot_Manual.html` and `help/`, `corpus/scripts/zedbot220/_root/`

Not reachable: microblaster.net, Reddit, Discord content, navhaz.com, grimytrader.com.

## Ranking

| Rank | What | Confidence | Why |
|---|---|---|---|
| 1 | **Mombot** (corp bot, about 150 commands) | High | The only actively maintained script repo in the TW2002 org; bundled with the installers; most forum and issue traffic. Current release is 5.0.1; our corpus has the compiled 4.7 pack. |
| 2 | **Zedbot / Z-Bot with Z-Login** | Medium | Bundled next to Mombot by the official README and installers; little current discussion. |
| 3 | **`pro_ZTM4`** (zero-turn map) | Medium-high | The ZTM guides recommend; players fall back to it when Mombot's own `ztm` fails. |
| 4 | **`2_WorldTrade`** (pair-port trading) with **EP Haggle** | Medium-high | Guides call it the starting point; Mombot's `wppt` is the bot equivalent and depends on the haggle script. |
| 5 | **`2_WorldSSM`, SST and SDT scripts** (evil cashing: Pack2, CK's `ck_SST+JET` and `ck_SDT`, Mombot `wsst`/`sst`/`sdt`) | Medium-high | Named by guides as the money-makers in unlimited-turn games. |
| 6 | **Colonising and upgrading** (`2_MassColonise`, `2_MassUpgrade`, `pro_ecolonizer5`, Mombot `colo`) | Medium | |
| 7 | **Rescue, gridding, alarms, login** (`ck_saveme`, gridders, `ls_Traffic`, `ls_Alien411`, `1_Login`, `1_KeepAlive`) | Medium | |

Context: most players run TWX behind the SWATH terminal; several reported problems are SWATH interop issues.

## How the two bots are operated
- **Mombot:** `>command` at the self-bot prompt, Tab hotkeys, or `botname command` over subspace from corp members. First start asks for a bot name, then leaves and re-enters the game to read its settings, so it needs the login name, password and game letter stored in the proxy database.
- **Most-used Mombot commands:** data `ztm`, `cim`, `find`, `sector`, `status`, `qss`; cashing `wppt`, `wsst`, `sst`, `sdt`, `merch`, `salesman`, `neg`, `furb`; resource `colo`, `farm`, `move`, `pimp`; defence `saveme`, `call`, `citkill`, `evac`; grid `mow`, `surround`, `ugrid`, `pgrid`; offence `foton`, `kill`, `cap`. (From a 2015 forum list for 4.x; 5.0 renames some and keeps aliases.)
- **Zedbot:** `>` self-bot prompt, `,` script menu, `[` mow, `]` charge, `}` transwarp. Z-Login reads `z-globals.cfg` and auto-loads a list of scripts at login.

## What each family needs from the game

| Scripts | Game state needed |
|---|---|
| `pro_ZTM4`, Mombot `ztm`/`cim` | Nothing but time; zero turns |
| `2_WorldTrade`, `1_Trade`, Mombot `wppt` | Holo-scanner, empty holds, credits, deep-space start, many or unlimited turns |
| `2_WorldSSM`, Mombot `wsst` | Evil alignment, about 100k credits, holo-scanner, unlimited turns |
| `2_SST`, `ck_SST+JET` | Two ships within transport range at ports that buy equipment, equipment in holds, evil alignment |
| `2_BuyDown` | A planet in a port sector, empty holds, credits |
| `2_MassColonise`, `2_MassUpgrade` | Alignment 1000 or more, planets, a fuel source, a citadel |
| Saveme and call scripts | Two corp members and a planet with a citadel |
| Gridders | Fighters, mines, a finished ZTM |

Haggling, steal success and busts are random, so those scripts need structural comparison, not exact bytes.

## Compatibility hot spots reported by users
These are behaviours scripts broke on between TWX versions; the port must match 2.7 exactly on each.
1. String versus numeric comparison in `isEqual` (`twxp` issue 36, changelog 2.06.05): comparisons are strings unless precision is non-zero.
2. `PORT.EXISTS` on an invalid sector returns false instead of raising (issue 22).
3. Sector index out of bounds errors (issues 16, 60).
4. Sector parameter names longer than 10 characters fail (issue 61, open; hits Mombot's watcher).
5. `saveGlobal` with an empty variable crashes (issue 58, open).
6. Deaf mode: ending one script must not un-deafen while others run (issue 30); `getInput` in deaf mode (issue 33, open).
7. `read`/`readToArray` on a missing file (issue 37, fixed in 2.07).
8. `getDirList`, `padLeft`/`padRight`, `format ... CURRENCY` oddities (forum reports).
9. Colour codes behave differently quoted and unquoted (issue 45).
10. Mombot at connect: login script hangs and first-logon options (issues 2, 17, 23, 25, 27).

No public report of script breakage specific to the C# TWX 3.0 was found.

## Not in our corpus
- Mombot 5.0.1 (current; source at github.com/TW2002/mombot). Ours is 4.7, compiled only.
- EP Haggle 2021 (ours is the 2019 build).
- Vid Kid's login script.

## Proposed test priority
1. Login plus Mombot and Zedbot first start (needs stored credentials).
2. `pro_ZTM4` on the full universe; compare the resulting database warps.
3. Mombot data commands: `ztm`, `cim`, `help`, `status`, `qss`, `sector`.
4. `2_WorldTrade` with haggling off (repeatable), then with EP Haggle (structural).
5. `2_WorldSSM` or Mombot `wsst` in an evil scenario (structural).
6. `2_BuyDown`, `2_MassColonise`, `2_MassUpgrade` in a planet scenario.
7. Gridders and alarms.
8. Unit tests for each hot spot above, compared against the original.
