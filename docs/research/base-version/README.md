# Base-version study (2026-11-28)

**Question:** which source should be the port base?
**Answer: 2.7.00** (`Source/TWX27` on `main`). Use 2.05.73 and 2.03b13 as readability and behavior references. Don't use Pro 2.10/2.11 or EP's 2.1.0 fork.

## Key findings
- **2.6/2.7 are ANSI builds** (Delphi 2006/2007, from the `.bdsproj` files; the `.dproj` is a later IDE upgrade).
  - There are zero AnsiString/RawByteString/TEncoding uses.
  - The shipped `TWXP.exe` has no Unicode RTL strings.
  - All 564 shipped `.cts` files contain single-byte strings.
  - So FPC `{$mode delphi}{$H+}` (string = AnsiString) matches the original semantics directly.
- **Command and sysconst tables:**
  - 2.03 has 91 commands, 2.05 has 115, 2.6.10 has 152, 2.7 has 172.
  - Command IDs are append-only. 2.7's `CALL` reuses `LIBCMD`'s ID 151.
  - Sysconst indexes from 108 up were reshuffled between 2.6.10 and 2.6.21/2.7, still at `.cts` v6. No shipped `.cts` uses a sysconst index ≥108; the highest command ID used is 120.
  - The port must freeze 2.7's tables exactly, including the duplicate `SECTOR.ANOMOLY`/`ANOMALY` entries (`ScriptCmd.pas:6103,6141`).
- **`.cts` versions:** 2.7 loads v2–v6 (`ScriptCmp.pas:42`). On disk today:
  - Mombot 4.8: v4/v5/v6
  - Zedbot 2.5: v4/v6
  - TWXS27 public scripts: v3/v4
- **`.xdb` versions:** v7 = 2.03, v8 = 2.04/2.05, v9 = 2.06/2.07 (`Database.pas:37-40`). The version check is strict equality with no migration (`:395`). Current users have v9. An optional read-only import of v7/v8 is possible.
- **Settings file:** depends on the build. `TWXP.dpr` writes `TWX2401.dat` (2.7), `TWX27.dat` (2.6.21) or `TWX26.dat` (2.6.10). Only the legacy `TWXProxy.dpr` writes `TWXSetup.dat`. The file is a length+checksum wrapper around `WriteComponent` (binary DFM, TPF0).
- **`.cap` format** (packed TLogEntry) is unchanged from 2.03 to 2.7.
- **Mombot 4.x and Zedbot 2.5 need 2.06+** (SAVEGLOBAL, SWITCHBOT, SETDEAFCLIENTS, STOPALL, STRIPANSI, ...).
- **64-bit hazard:** `Script.pas:1807` fakes a dynamic array's length through `Dec(PLongint(Ptr))`. On 64-bit FPC the length is a SizeInt at a different offset.
- **Known upstream bugs to preserve or flag:**
  - #58 `saveGlobal` with an empty var
  - #60 index out of bounds
  - #61 sector-param name limited to 10 chars
  - #33 `getInput` in deaf mode
  - Issue 36: string `=` semantics, fixed in 2.6.21
- **2.7 cruft:** Persistence skips hard-coded module indexes (`if i <> 3`, `if I <> 8`).

## Files
- `tables/` holds per-version command lists (`cmds-*`), sysconst lists (`const-*`), ordered ID tables (`ord-*` commands, `ordc-*` sysconsts) and handler maps (`h-*`, `hc-*`). The suffixes refer to the scratch import commits:
  - `x-67769c5` = 2.03, `x-7080a14` = 2.03b13, `x-e0812fb` = Pro 2.11 (remote `xide`)
  - `db-8811297` = 2.05.73 (`Source/TWX25`), `db-a491495` = 2.6.10 (`Source/TWX26`), `db-056c410` = 2.6.21 (`upstream/master:Source/TWX27`), `db-75665f3` = 2.7.00 (`main:Source/TWX27`)
  - `ep210` = EP 2.1.0 fork
- `tools/cts.py` tallies `.cts` header versions. `tools/ctsscan.py` scans `.cts` bytecode for the command IDs and sysconst indexes used. Use them to build the compatibility tests.
