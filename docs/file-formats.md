# Persisted file formats of TWX Proxy 2.7.00

Byte-level specification derived from `Source/TWX27` (Delphi 2006/2007, ANSI, Win32), for the Free Pascal port. Source references are `file:line` into `Source/TWX27` unless prefixed `cs:` (TWX 3.0 C#, `upstream/master:Source/TWX30/Source/Core/`). All multi-byte integers are little-endian unless stated. Items marked **[V]** are listed in section 9 for oracle verification.

Helper scripts (Python 3, stdlib only, read-only) live in `docs/research/file-formats/`:

| script | purpose | run |
|---|---|---|
| `layout.py` | Delphi `{$A8}` record layout engine; prints every table in this document and asserts the sizes | `python3 -I layout.py` |
| `cts_check.py` | strict structural parser for `.cts` v1-v6 | `python3 -I cts_check.py Source/Installer corpus` |
| `inc_crypt.py` | Pack2 `.inc` encrypt/decrypt + PreComp line filter + selftest | `python3 -I inc_crypt.py selftest` |
| `dat_parse.py` | settings-file wrapper + TPF0 parser + selftest | `python3 -I dat_parse.py TWX2401.dat` |

## 0. Compiler settings that determine every layout

| finding | evidence |
|---|---|
| `{$A8}` (8-byte record alignment) in all three project configs | `TWXP.cfg:1`, `TWXProxy.cfg:1`, `TWXC.cfg:1`, `CapEdit.cfg` (`-$A8`); `TWXProxy.bdsproj:19` (`Compiler Name="A">8`) |
| `{$Z1}` (enums are 1 byte) | `-$Z1` in the same cfgs; `bdsproj` `Name="Z">1` |
| no `{$A..}`, `{$ALIGN}`, `{$Z..}`, `{$MINENUMSIZE}` directive in any `.pas`/`.dpr` | grep over `Source/TWX27` found only `{$I-}`/`{$I+}`/`{$HINTS}`/`{$APPTYPE}`/`{$R}`; the `.dproj` files carry no align/enum keys |
| only `packed record` in the code base is `TLogEntry` | `Log.pas:39` |
| `{$H+}` (long strings), `{$J+}`, `{$B-}`, `{$P-}` | cfgs; `string` = AnsiString, `Char` = AnsiChar (1 byte) |

**Binary confirmation.** The shipped `Source/Installer/TWXP27/TWXP27/TWXP.exe` (a 2.7.x installer payload; not individually version-checked) contains `imul reg,0x160 ; add eax,0x2D0` at file offset `0xB1854` (the `Index*SizeOf(TSector)+SizeOf(TDataHeader)` expression: 352 and 720), `push 0x2D0` at `0xB1000` (`WriteHeader`), and `mov eax,0x38` / `push 0x38` / `mov eax,[eax+0x34]` throughout `0xB1099-0xB16AF` (the sector-var routines: `SizeOf(TSectorVar)=56`, `NextVar` at offset 52). This matches the computed layouts below. (It confirms sizes and `TSectorVar.NextVar`; the other offsets follow from the same rules but are not individually confirmed, see section 9.)

**Rules used** (`layout.py`): each field is aligned to `min(natural alignment, 8)`; a record's alignment is its largest member alignment and its size is rounded up to it; `string[N]` = N+1 bytes, align 1; `Boolean`/`Byte`/enum = 1; `Word` = 2; `Integer`/`LongInt` = 4; `TDateTime` (IEEE double, days since 1899-12-30) = 8, align 8; array alignment = element alignment; nested records are aligned to their own alignment. Padding bytes inside records are **not initialised by the program** unless the record was zeroed first (see 1.9 and 2.1).

## 1. `.xdb` database, version 9

Declared in `Database.pas:40-155`; read/written only by `TModDatabase`. `DATABASE_VERSION = 9` (`:40`) is checked with strict equality (`:395`, `OpenDataBase`; `ProgramName` check `:388`); version 7 = 2.03, 8 = 2.04/2.05, 9 = 2.06/2.07.

### 1.1 File structure

```
offset                      size            content
0                           720             TDataHeader
720 + I*352   (I = 0..N)    352 each        TSector for sector I; the slot for I=0 exists and is unused
720 + (N+1)*352 ...         to EOF          dynamic records (1.5): ships, traders, planets, sector vars
```
* Sector offset: `Index*SizeOf(TSector)+SizeOf(TDataHeader)` (`SaveSector:558`, `LoadSector:716`) = `Index*352 + 720`.
* `CreateDatabase` (`:528-546`) writes `Head` then `Head.Sectors + 1` copies of `NULLSector` (loop `0..Head.Sectors`, `:541`). **Size of a fresh N-sector DB = 720 + (N+1)*352.** `NULLSector` (`:1023`) is all-zero except `Density = -1` (`$FFFFFFFF` at offset 324).
* Start of the dynamic area: `SizeOf(TSector)*(Sectors+1) + SizeOf(TDataHeader)` (`CacheEmptyRecords:1273`, `DumpData:936`).
* `Sectors` is a `Word`; `StarDock`/`AlphaCentauri`/`Rylos` are sector numbers (0 = unknown; `65535` is stored into `StarDock` by the reset-database paths, `ScriptCmd.pas:4319`, `FormSetup.pas:664,893`).

### 1.2 TDataHeader (SizeOf = 720, align 8)  `Database.pas:54-76`

| field | Delphi type | offset | size | notes |
|---|---|---|---|---|
| ProgramName | string[12] | 0 | 13 | must equal `'TWX DATABASE'` (`:386`); byte 0 = 12 |
| Version | Byte | 13 | 1 | 9 |
| Sectors | Word | 14 | 2 | |
| StarDock | Word | 16 | 2 | |
| AlphaCentauri | Word | 18 | 2 | |
| Rylos | Word | 20 | 2 | |
| Address | string[40] | 22 | 41 | default `'<Server>'` (`GetBlankHeader:296`) |
| Description | string[40] | 63 | 41 | |
| ServerPort | Word | 104 | 2 | default 2002 |
| ListenPort | Word | 106 | 2 | default 2300 |
| LoginScript | string[255] | 108 | 256 | |
| Password | string[40] | 364 | 41 | plain text |
| LoginName | string[40] | 405 | 41 | |
| Game | Char | 446 | 1 | single letter |
| IconFile | string[255] | 447 | 256 | |
| UseRLogin | Boolean | 703 | 1 | |
| UseLogin | Boolean | 704 | 1 | |
| RobFactor | Byte | 705 | 1 | |
| StealFactor | Byte | 706 | 1 | |
| (padding) | | 707 | 5 | aligns the double; zero when created via `GetBlankHeader` (`ZeroMemory`) |
| LastPortCIM | TDateTime | 712 | 8 | |

`GetBlankHeader` (`:296`) zeroes the record, then sets ProgramName, Version, Address, ServerPort=2002, ListenPort=2300. The header is rewritten whole (720 bytes) by `WriteHeader` (`:926`) and by `BlockWrite(F, Head, SizeOf(TDataHeader))` in `ScriptCmd.pas:4228`, `Menu.pas:2065,2163`, `FormSetup.pas:363`.

### 1.3 Enumerations (1 byte each, `{$Z1}`)  `Database.pas:46-48`

| type | values |
|---|---|
| TFighterType | ftToll=0, ftDefensive=1, ftOffensive=2, ftNone=3 |
| TSectorExploredType | etNo=0, etCalc=1, etDensity=2, etHolo=3 |
| TProductType | ptFuelOre=0, ptOrganics=1, ptEquipment=2 (array index only) |

### 1.4 TSector (SizeOf = 352, align 8)  `Database.pas:110-129`

| field | Delphi type | offset | size | notes |
|---|---|---|---|---|
| Warp | array[1..6] of Word | 0 | 12 | 0 terminates the list; `Warp[1]` is element offset 0 |
| (padding) | | 12 | 4 | before `SPort` (align 8) |
| SPort | TPort | 16 | 64 | table below |
| NavHaz | Byte | 80 | 1 | |
| (padding) | | 81 | 3 | |
| Figs | TSpaceObject | 84 | 48 | table below |
| Mines_Armid | TSpaceObject | 132 | 48 | |
| Mines_Limpet | TSpaceObject | 180 | 48 | |
| Constellation | string[40] | 228 | 41 | |
| Beacon | string[40] | 269 | 41 | |
| (padding) | | 310 | 2 | |
| UpDate | TDateTime | 312 | 8 | 0 = never |
| Anomaly | Boolean | 320 | 1 | |
| (padding) | | 321 | 3 | |
| Density | LongInt | 324 | 4 | -1 = unknown |
| Warps | Byte | 328 | 1 | warp count |
| Explored | TSectorExploredType | 329 | 1 | |
| (padding) | | 330 | 2 | |
| Ships | LongInt | 332 | 4 | file offset of first ship record header, 0 = none |
| Traders | LongInt | 336 | 4 | same, traders |
| Planets | LongInt | 340 | 4 | same, planets |
| Vars | LongInt | 344 | 4 | file offset of first sector-var record header, 0 = none (`-1` is a transient sentinel, never stored: `SaveSector` maps it to 0) |
| (tail padding) | | 348 | 4 | record size rounded to 8 |

**TPort** (SizeOf 64, align 8; `:99-108`)

| field | type | offset (in TPort) | size | notes |
|---|---|---|---|---|
| Name | string[40] | 0 | 41 | |
| Dead | Boolean | 41 | 1 | |
| BuildTime | Byte | 42 | 1 | |
| ClassIndex | Byte | 43 | 1 | 0 = special, 9 = StarDock |
| BuyProduct | array[TProductType] of Boolean | 44 | 3 | |
| ProductPercent | array[TProductType] of Byte | 47 | 3 | |
| ProductAmount | array[TProductType] of Word | 50 | 6 | |
| UpDate | TDateTime | 56 | 8 | |

**TSpaceObject** (SizeOf 48, align 4; `:78-82`): `Quantity LongInt @0`, `Owner string[40] @4 (41)`, `FigType TFighterType @45`, tail pad 2 @46.

Absolute field offsets inside the sector (add `720 + I*352`): Warp[k] `2*(k-1)`; SPort.Name 16; SPort.Dead 57; SPort.ClassIndex 59; SPort.ProductAmount 66; SPort.UpDate 72; NavHaz 80; Figs.Quantity 84; Figs.Owner 88; Figs.FigType 129; Mines_Armid 132; Mines_Limpet 180; Constellation 228; Beacon 269; UpDate 312; Anomaly 320; Density 324; Warps 328; Explored 329; Ships 332; Traders 336; Planets 340; Vars 344.

### 1.5 Dynamic records (after the sector array)

Every record in the dynamic area has a 7-byte manually-written envelope (`WriteRecord`, `:1396-1406`; no alignment, no padding):

| offset in record | size | content |
|---|---|---|
| 0 | 2 | `Size` (Word) = `SizeOf` of the payload record |
| 2 | 1 | `InUse` (Byte): 1 live, 0 free |
| 3 | 4 | `Next` (Integer): file offset of the next record header in the list, 0 = end |
| 7 | Size | payload (the raw Delphi record, padding included) |

The next record starts at `Pos + Size + 7` (`DumpData:951-959`, `CacheEmptyRecords:1281`). Sector fields `Ships/Traders/Planets/Vars` hold the **file offset of the envelope** (not of the payload). Payload read = `ReadData(Rec, Pos+7, Size)` (`ReadRecordList:1327`).

| payload | SizeOf | `Size` word | layout (offset: field) |
|---|---|---|---|
| TTrader `:84-90` | 132 | 132 | 0 Name[41], 41 ShipType[41], 82 ShipName[41], (pad 1 @123), 124 Figs i32, 128 NextTrader i32 |
| TShip `:92-97` | 132 | 132 | 0 Name[41], 41 Owner[41], 82 ShipType[41], (pad @123), 124 Figs i32, 128 NextShip i32 |
| TPlanet `:131-134` | 48 | 48 | 0 Name[41], (pad 3 @41), 44 NextPlanet i32 |
| TSectorVar `:141-145` | 56 | 56 | 0 VarName[11] (string[10]), 11 Value[41] (string[40]), (no pad) 52 NextVar i32 |

`NextTrader`/`NextShip`/`NextPlanet` inside the payload are never written by the code (`NULL*` zeroes them and the lists are chained through the envelope `Next`); treat them as ignored. For sector vars the opposite holds: the envelope `Next` is always 0 and the chain is `NextVar` inside the payload (value = envelope offset of the next var; 0 = end). The traders and ships records are both 132 bytes, so a freed trader slot can be reused for a ship and vice versa (1.6).

**Writing a list** (`WriteRecordList:1345-1370`): items are written from the last list element to the first, each with `Next` = the previously written record's offset (0 for the last element); the returned head (the first element's record) is stored into `Sector.Ships/Traders/Planets`. Reading follows `Next` from the head, so list order is preserved. `SaveSector` (`:558`) purges the sector's old list (`PurgeRecordList`) and rewrites it only when the corresponding `TList` argument is non-nil.

**Sector vars** (`AddSectorVar:1050`, `FindSectorVar:1091`, `DeleteSectorVar:1188`, `ListSectorVars`): singly linked through payload `NextVar`; a new var is appended at the tail; names are compared with Delphi `string[10]` equality (case-sensitive; assigning a longer name silently truncates to 10, upstream issue #61; values truncate to 40). `ListSectorVars` stops after 64 entries. Deleting the *head* var only rewrites `Sector.Vars` (sentinel -1 then 0) and does **not** mark that record free; the loop also keeps scanning afterwards (`:1188-1237`). Deleting a non-head var sets its `InUse` to 0 and relinks the predecessor.

### 1.6 Free/empty record management (in memory only, rebuilt on open)

* `CacheEmptyRecords` (`:1273`) scans the dynamic area sequentially (`Pos += Size + 7`); every record with `InUse = 0` is added to a per-`Size` bucket (`TEmptyRecordGroup`, `:150`, `CacheEmptyRecord:1297`).
* `GetEmptyRecord(Size)` (`:1253`) returns the **last** cached free record whose `Size` word equals the request exactly, else `DBSize` (append at end of file). No splitting, no coalescing, no truncation.
* `PurgeRecordList` (`:1372`) sets `InUse := 0` (byte at `Pos+2`) for each record in a chain and adds it to the cache; payload and `Next` bytes are left as they were.
* `DBSize` = `FileSize` refreshed after each physical write (`WriteData`, `:1421`).

### 1.7 I/O behaviour that affects bytes on disk

* `WriteData` with cache on (default) writes only when the bytes differ from the cache (`CompareMem`), so identical rewrites do not touch the file. The cache grows in 50000-byte steps (`:1431`).
* `SaveSector` merges with the stored sector before writing (`:558-715`): keeps old `Warp` when the new `Warp[1]=0`, keeps old `Density`/`Anomaly` when new `Density=-1`, keeps old port `UpDate`/`ProductAmount`/`ProductPercent` when new `SPort.UpDate=0`, keeps old `Vars` when new is 0, recomputes `Warps` (count of leading non-zero warps), sets `DBHeader.StarDock/AlphaCentauri/Rylos` (and rewrites the header) when it sees class 9 / `'Alpha Centauri'` / `'Rylos'`. These are behaviours, not layout, but they decide what bytes the oracle produces.
* Out-of-range `Index`/`Warp` makes `SaveSector` close the database (`:573-581`).

### 1.8 In-memory structures that look like file data but are not persisted

| structure | what | 64-bit note |
|---|---|---|
| `SectorWarpCache` (`:416`) | `AllocMem(Sectors*4)`: array of N pointers; entry `Sect-1` heads a singly linked list of `TWarpIn{Origin:Word; NextWarpIn:^TWarpIn}` (SizeOf 8) holding sectors that warp *into* `Sect` | `*4` and `Integer(P)` arithmetic at `:498,775,1248` |
| `EPWarpCache` | `Word` array of `(N+1)*7`: `[S*7]` = warp count, `[S*7+1..6]` = warps of sector S | plain index math |
| `Que`, `ReverseArray`, `SectorAsWord`, `VoidArray`, `CheckedArray` | BFS scratch, `(N+1)` entries | `PlotWarpCourse` compares `Integer(Bottom) <= Integer(Top)` pointer values (`:869`) |

Built on open by loading every sector 1..N and stopping a sector's warp scan at its first zero warp (`:416-445`).

### 1.9 Padding and slack bytes

Records are copied whole between memory and file, so padding and ShortString slack bytes are whatever the in-memory record held. Sectors come from `NULLSector` (zeroed) or from a previously loaded record, so padding is normally 0 but a string that is later shortened keeps its old tail bytes after the length-prefixed value. **Do not compare `.xdb` files byte-for-byte; compare decoded fields.** The port should keep the same "load raw record, edit in place, write raw record" pattern so slack behaves identically. `TDataHeader` produced by `GetBlankHeader` is zero-padded; headers produced elsewhere may carry stack garbage in the 5 padding bytes at 707.

### 1.10 Older versions (optional read-only import)

`TWX25` (v8) differs only in the header: no `IconFile` (256) and no `UseRLogin`, and the second port word is named `Port` (`ListenPort` in v9). `layout.py` computes the v8 header as **464 bytes** (`LastPortCIM @456`); `TSector` and the dynamic records are identical (diff of `Source/TWX25/Database.pas` vs `TWX27`). TWX26 is identical to TWX27. v7 (2.03, `xide` 67769c5) has the same sector record with `Class0_1/Class0_2` in place of `AlphaCentauri/Rylos` and no `ListenPort`; **[V]** its header size was not computed (not needed unless v7 import is wanted).

### 1.11 Cross-check against TWX 3.0 C#

TWX 3.0 stores its own format (`cs:Database.cs:57` `DatabaseVersion = 16`, BinaryReader/Writer with .NET length-prefixed strings) and carries one reader for the Delphi format, `LoadFromTWX26` (`cs:Database.cs:2866`).

| item | Delphi 2.7 (this doc) | C# `LoadFromTWX26` | verdict |
|---|---|---|---|
| header field order and types | 1.2 | `cs:2915-2940` same order, same string lengths | agree |
| `LastPortCIM` position | offset 712 after 5 padding bytes | read immediately after `StealFactor` (offset 707) | **disagree** |
| header size | 720 | implicitly 715 (sequential reads, no seek) | **disagree** (binary confirms 720) |
| sector 0 slot | present, 352 bytes at 720 | loop starts at sector 1 right after the header (`cs:2885`) | **disagree** |
| `SPort` start in sector | 16 (4 padding bytes after `Warp`) | read immediately after the 6 warps (offset 12) | **disagree** |
| `TSpaceObject` | 48 bytes (2 tail pad) | 46 bytes (`cs:3063`) | **disagree** |
| sector size | 352 | 334 implied (`layout.py` prints it) | **disagree** |
| field order inside sector | 1.4 | `cs:2947-3055` same order | agree |
| `Explored` mapping | etNo..etHolo = 0..3 | 0..3 (`cs:3030`) | agree |
| linked lists | envelope 1.5 | skipped (pointers read, lists not followed, `cs:3040`) | n/a |

Conclusion: the C# TWX26 importer assumes a packed layout. It cannot be used as a layout reference; the Delphi `{$A8}` layout in this document is the authority (and is confirmed by the binary immediates, section 0).

## 2. `.cts` compiled scripts

`ScriptCmp.pas:42` `COMPILED_SCRIPT_VERSION = 6`; writer `WriteToFile:1887-1984`, reader `LoadFromFile:1986-2105`; the byte stream the interpreter walks is in `Script.pas:ProcessCmd:1722-1856` and `Execute:1858`. `TWXC.dpr:90` (console compiler) and the in-proxy compiler both call `WriteToFile`.

### 2.1 Layout

```
24      TScriptFileHeader
DescSize  description text (skipped by the loader; the 2.7 writer always writes DescSize=0: FDescription is never filled, and TWXC ignores its [descfile] argument)
CodeSize  byte code (2.2)
...       param table (2.3), terminated by one 0 byte
...       include-name table (2.4), terminated by a 4-byte 0
...       label table (2.5), runs to end of file (no count, no terminator)
```

**TScriptFileHeader** (SizeOf 24, align 4; `:63-68`)

| field | type | offset | size | notes |
|---|---|---|---|---|
| ProgramName | string[10] | 0 | 11 | bytes `0A 'TWX SCRIPT'` |
| (padding) | | 11 | 1 | uninitialised (`Hdr` is not zeroed, `:1892-1898`) |
| Version | Word | 12 | 2 | 2..6 accepted (`:2011-2013`) |
| (padding) | | 14 | 2 | uninitialised |
| DescSize | Integer | 16 | 4 | |
| CodeSize | Integer | 20 | 4 | |

`cts_check.py` over the 950 `.cts` files under `Source/Installer` and `corpus`: 949 parse exactly (header, code walk lands on `CodeSize`, every const/var reference is inside the param table, labels sit on command boundaries, file consumed exactly). Versions seen: v1 x2, v3 x203, v4 x261, v5 x65, v6 x418. Padding bytes 11, 14, 15 are genuinely garbage in the wild (e.g. `(2,64,2)`, `(119,255,255)`), so **the loader must ignore them and a byte-compare of regenerated `.cts` must mask offsets 11, 14, 15**. The single failure (`MOM48/mombot4p/commands/cashing/tricon.cts`) is a plain-text file with a wrong extension. v1 files (2 present) are rejected by the loader (`Version < 2`).

### 2.2 Byte code (`Script.pas:1858-1880`, `ScriptCmp.pas:CompileParamLine:1510-1552`)

Each command, back to back, no alignment:

| size | field |
|---|---|
| 1 | ScriptID (index into the include-name table; 0 = the script itself) |
| 2 | Line (Word) |
| 2 | Command ID (Word; index into the registration order of `ScriptCmd.pas` `AddCommand`, see `docs/research/base-version/tables/ord-db-75665f3.txt`) |
| n | parameters, each: 1 type byte + payload (below) |
| 1 | `00` terminator |

Parameter type byte and payload (`:44-49`, compile `CompileValue:~870-1010`, run `ProcessCmd`, `SeekVariable:1721`, `GetSysConstValue:1707`):

| type | name | payload |
|---|---|---|
| 1 | PARAM_VAR | i32 param-table index; u8 index count `n`; then `n` index parameters, each a full type byte + payload (recursive) |
| 2 | PARAM_CONST | i32 param-table index |
| 3 | PARAM_SYSCONST | u16 system-constant ID (registration order of `AddSysConstant`, `ordc-*` tables); u8 index count; indexes as above |
| 4 | PARAM_PROGVAR | no payload (never meaningfully used) |
| 5 | PARAM_CHAR | u8 character code (`#13` style literals) |

A command's code is appended with `AppendCode(..., NewCodeSize: Byte)` (`:557`): length+1 is passed as a `Byte`, so a command longer than 255 bytes silently wraps. The compiler port must reproduce or reject this. Labels store the code offset at which the next command starts (`BuildLabel(..., FCodeSize)`, `:1272-1275`).

### 2.3 Param table

Repeated until a type byte of 0:

| type byte | payload |
|---|---|
| 1 (TCmdParam, i.e. a constant) | i32 `Len`; `Len` bytes of `Value`, **each XOR 113** |
| 2 (TVarParam) | i32 `Len`; `Len` bytes of `Value` XOR 113; i32 `Len2`; `Len2` bytes of `Name` XOR 113 |

The table index used by `PARAM_VAR`/`PARAM_CONST` is the order of appearance (0-based). Only obfuscation in the format: XOR 0x71 (`ApplyEncryption(..., 113)`, `:669`). Strings are single-byte (ANSI); no `.cts` in the corpus has UTF-16.

### 2.4 Include table

Repeated: i32 `Len` (> 0), `Len` raw bytes (upper-cased script name, not XORed); ends with `Len = 0`. Entry 0 is the main script's own name (`CompileFromStrings:1624`, `IncludeScriptList.Add(UpperCase(ScriptName))`). Names are used to prefix labels/vars of included files (`NAME~label`).

### 2.5 Label table

Repeated until EOF: i32 code offset; i32 `Len`; `Len` raw bytes name (upper case; include-prefixed `INC~NAME` for included files). Linear search by name (`Script.pas:GotoLabel`).

### 2.6 Versions 2-6

The reader and writer are byte-identical in TWX25 (v5) and TWX27 (v6) (`diff` of `ScriptCmp.pas` from `WriteToFile` on shows only a blank line); the 2.03 writer (v3, `67769c5`) has the same header and `Version <>` equality check. **The container is the same for v2-v6; versions differ only in the command-ID and sysconst-ID tables** (append-only for commands, reshuffled above index 107 for sysconsts between 2.6.10 and 2.6.21; see `docs/research/base-version/README.md` and `tables/`). The loader's only version logic is the range check. Highest command ID seen per version in the corpus: v1 85, v3 92, v4 102, v5 112, v6 120. Cross-reference: `docs/research/base-version/tools/cts.py` (header and param-block probe: reads version at offset 12, sizes at 16/20, tests the first param for UTF-16) and `ctsscan.py` (command/sysconst ID scan) agree with this layout; `ctsscan.py`'s `par()` is exactly the parameter grammar in 2.2.

### 2.7 Cross-check against TWX 3.0 C# (`cs:ScriptCmp.cs`)

| item | result |
|---|---|
| 24-byte header with 1+2 padding bytes, Version at 12, sizes at 16/20 | agree (`cs:4691-4731` documents the same offsets) |
| writer writes `0A "TWX SCRIPT" 00`, version, `00 00` padding | agree (writes zero padding; Delphi leaves it undefined) |
| param encoding type 1/2, XOR 113, `0` terminator, include table with `0` terminator, labels to EOF | agree (`cs:4650-4684`, `4797-4860`) |
| version range | **differs**: C# `CompiledScriptVersion = 7`, accepts 2..7 (`cs:49,4778`); Delphi 2..6 |
| alternate 21-byte header (null-terminated string, no padding) | C# only (`cs:4722`); no Delphi writer produces it; nothing in the 950-file corpus matches it |
| description | C# writes the joined text; Delphi 2.7 always writes none |

## 3. Pack2 encrypted includes (`.inc`)

`Encryptor.pas` (`TEncryptor`), used by `ScriptCmp.pas:IncludeFile:1796-1860` (decrypt; applies when the resolved name ends in `.INC`, case-insensitive) and by `PreComp.dpr` (encrypt, a separate console tool). Parameters are hard-coded in both places (`ScriptCmp.pas:1825-1832`, `PreComp.dpr:116-122`):

| property | value |
|---|---|
| Key | `'195,23,85,11,77'` -> bytes C3 17 55 0B 4D; the algorithm XORs all key bytes together, so the effective key is the single byte **199 (0xC7)** |
| Shift / ShiftKey | 14 / 78 |
| ChunkSize | 25 |
| ChunkKey (scramble seed) | 210 |

**Plain text produced by PreComp** (`PreComp.dpr:72-110`): load the `.ts` into a `TStringList`; per line strip leading spaces (while `J < Length`), drop lines that are empty or start with `#`; `Scpt.Text` (CRLF-terminated lines) is encrypted. No other comment handling (so `//` comments stay). Output name = input up to the first `.` + `.inc`.

**Stage 1, per-byte (`Encrypt:93-130`)**: `Last := $18; CheckSum := $F0`. For `I = 1..Len` over the plaintext byte `B`: `CheckSum ^= B; C := B; B ^= K(=199); if I mod 14 = 0 then B ^= 78; B ^= Last; Last := C; emit B`. After the loop emit one byte `CheckSum`. (`Last` is the previous *plaintext* byte.) Result `S` has `Len+1` bytes.

**Stage 2, chunking (`:132-165`)**: split `S` into chunks of 25 bytes (last one shorter). For chunk number `I` (1-based): `ChunkKey := first byte of the chunk (stage-1 byte)`. Prepend four bytes built with `J = 1..4`, each *prepended* in turn: `Char( ((I >> 8*(J-1)) & 0xFF) xor 210 xor ChunkKey xor J )`. The stored order is therefore `J=4,3,2,1` (most significant index byte first). The chunk data follows unmodified. The finished 29-byte chunk (4 + 25; last chunk 4 + remainder) is appended to the output if `Random < 0.5` **or** the chunk is short, otherwise prepended (`Random` is evaluated first, `:158`). So the file is the chunks in a random permutation of "append / prepend" placement; **the encryptor is non-deterministic** and the last short chunk is always at the very end unless `Len+1` is an exact multiple of 25.

**Decrypt (`:167-249`)**: `I := 1; X := 1`; while `I < Length(file)`: take `Copy(file, I, 29)`; fail if shorter than 5; `ChunkKey := chunk[5]`; decode the four index bytes by `byte[j] ^= (5-j) ^ ChunkKey ^ 210` (j = 1..4), build the integer little-endian from the reversed order; if it equals `X` append the chunk's bytes 5.. to `S`, `I := 1`, `X++`; else `I += Length(chunk)`. Then `Last := $18; CheckSum := $F0`; for `I = 1..Length(S)-1`: `B := S[I] ^ Last; if I mod 14 = 0 then B ^= 78; B ^= 199; emit B; CheckSum ^= B; Last := B`. Fail unless `CheckSum = S[last]`. The result text is split into lines by `TStringList.Text`.

`inc_crypt.py` implements both directions; `selftest` round-trips random inputs of lengths 0, 1, 24, 25, 26, 49-51, 1000 with different placements. Because the encryptor is random, tests must compare decrypted plaintext, never ciphertext.

**Cross-check (`cs:LegacyScriptEncryption.cs`)**: key `{195,23,85,11,77}`, Shift 14, ShiftKey 78, ChunkSize 25, ChunkSeed 210 (`:10-15`), per-byte stage (`:133-165`), index bytes and decode loop (`:198-246`) and the checksum rule all agree line for line. Differences: C# uses a deterministic LCG for placement (`:267`) and reads `chunk[4]` for `ChunkKey` as the Delphi `Chunk[5]` (same byte); C# stops at `offset < length-1` = Delphi `I < Length`.

## 4. Settings files: `TWX2401.dat`, `TWX27.dat`, `TWX26.dat`, `TWXSetup.dat`

### 4.1 Which file

| file | written by | source |
|---|---|---|
| `TWX2401.dat` | `TWXP.exe` 2.7.00 | `TWXP.dpr:189`; `Core.pas:39` (`SetupFile`) |
| `TWX27.dat` | `TWXP.exe` 2.6.21 (`upstream/master:Source/TWX27`) | not in this tree |
| `TWX26.dat` | `TWXP.exe` 2.6.10 | `Source/TWX26/TWXP.dpr:179` |
| `TWXSetup.dat` | legacy `TWXProxy.exe` (all versions) | `TWXProxy.dpr:141` |

The file lives in the current directory (`ProgramDir`). Saved from `FinaliseProgram` (`TWXP.dpr:304-323`) and from the setup form; loaded in `InitProgram` right after the nine modules are created (`:192-199`). The different names exist because the published-property set differs between builds: 2.7 added `TModGUI.ListenPort` and `CmdLine` relative to 2.6.10 (published-block diff).

### 4.2 Wrapper (`Persistence.pas:88-163, 165-176, 224-290`)

| offset | size | field |
|---|---|---|
| 0 | 4 | `DataSize` = total file size including this 8-byte prefix |
| 4 | 4 | `Checksum`: XOR of the payload as consecutive little-endian 32-bit words; a trailing partial word is read into a zeroed Integer (`CalcChecksum`) |
| 8 | ... | payload |

Load rules: file size must be > 8 and equal `DataSize`, otherwise the file is silently ignored; if the checksum differs the module states are silently not applied (`LoadStateValues` still returns True, `:262-280`).

Payload = for each persisted module in module-list order: `i32 len | ClassName[len] (raw bytes, e.g. 'TModDatabase') | module stream`. `ClassName` is `Module.Classname` (`:112`); the port must emit identical class-name strings.

### 4.3 Module stream = `TStream.WriteComponent(Self)` (`Core.pas:281`, binary DFM / TPF0)

```
'TPF0'                                  4 bytes signature
ShortString ClassName   (len byte + chars, e.g. 0C 'TModDatabase')
ShortString Name        (always empty: 00; modules are created unnamed)
repeat { ShortString PropName ; value }   one entry per stored published property
00                                      end of properties
(no child components: TComponent.GetChildren is empty)
00                                      end of children
```
Values (standard `TValueType`): `02` Int8 / `03` Int16 / `04` Int32 (smallest signed size that fits), `06` string (len byte + bytes, <= 255) or `0C` long string (i32 len + bytes), `08` False / `09` True, `01` list (items until `00`). Properties with an `IsStored`/`default` clause are omitted when default; none of the properties below declares a `default`, so **every readable+writable published property is written**, and read-only or write-only ones (`WarpCount`, `TrayHint`) are skipped. `Name` is `stored False`, `Tag` has `default 0`, so neither appears.

### 4.4 Modules, order and properties

Module-list order = creation order = `TModuleType` (`TWXP.dpr:96-102`): index 0 `mtDatabase`, 1 `mtBubble`, 2 `mtExtractor`, 3 `mtMenu`, 4 `mtServer`, 5 `mtInterpreter`, 6 `mtClient`, 7 `mtLog`, 8 `mtGUI`. **Index 3 (`mtMenu`) is skipped when saving** (`Persistence.pas:115`, `if (i <> 3)`); it would write nothing useful anyway. The `except` branch tests `I <> 8` to suppress the error dialog for the GUI module (`:134`). The load side has no index skip (the `if I <> 4` is commented out, `:204`), so `TModServer` state **is** applied.

Properties are written in RTTI order (ancestors first, then declaration order **[V]**):

| idx | ClassName | published properties in declaration order (type -> expected encoding) | source |
|---|---|---|---|
| 0 | TModDatabase | `DatabaseName` string; `UseCache` Boolean; `Recording` Boolean; `ServerPort` Word; `ListenPort` Word (`WarpCount` read-only, skipped) | `Database.pas:258-264` |
| 1 | TModBubble | `MaxBubbleSize` Integer | `Bubble.pas:64-66` |
| 2 | TModExtractor | `MenuKey` Char (expected `06 01 <ch>`, default `$`) **[V]** | `Process.pas:168-170`, `:189` |
| 3 | TModMenu | not saved | |
| 4 | TModServer | `ListenPort` Word; `StreamEnabled` Bool; `AllowLerkers` Bool; `LerkerAddress` string; `AcceptExternal` Bool; `ExternalAddress` string; `BroadCastMsgs` Bool; `LocalEcho` Bool | `TCP.pas:160-168` |
| 5 | TModInterpreter | `AutoRunText` string (the `AutoRun` list joined with CRLF) | `Script.pas:181-182` |
| 6 | TModClient | `Reconnect` Bool; `ReconnectDelay` Integer; `BlockExtended` Bool; `UserDisconnect` Bool | `TCP.pas:217-221` |
| 7 | TModLog | `BinaryLogs` Bool; `LogANSI` Bool; `LogData` Bool; `LogEnabled` Bool; `MaxPlayDelay` Cardinal; `NotifyPlayCuts` Bool | `Log.pas:100-106` |
| 8 | TModGUI | `DatabaseName` string; `ListenPort` Integer; `StartupScripts` (TStringList; expected as property `StartupScripts.Strings` = list of strings, only when non-empty **[V]**); `CmdLine` string; `FirstLoad` Bool (`TrayHint` write-only, skipped) | `GUI.pas:89-95` |

Loading calls each property setter in stored order (`TModDatabase.SetDatabaseName` closes and **opens the named database** as a side effect of loading; `TModServer`/`TModClient` setters may restart sockets), so property order is observable behaviour. After loading, every module gets `StateValuesLoaded` (`TModInterpreter` loads the auto-run scripts, `TModGUI` shows the main form).

Persisted values that contain **no** floating-point data, so no `Extended` (10-byte) concern in this file.

### 4.5 Cross-check

TWX 3.0 does not read or write TPF0 or `TWX*.dat` (`git grep TPF0\|TWX2401 upstream/master -- Source/TWX30` returns nothing). `cs:Persistence.cs` copies the wrapper (size at 0, XOR checksum at 4, `i != 3` skip at `:74`, class tag = type name at `:84`, `ProcessStateValues`) but streams its modules through its own `GetStateValues`, not TPF0, so it is not interoperable and gives no evidence for section 4.3/4.4. Its `CalcChecksum` ignores a trailing partial word (`cs:187`) where Delphi zero-pads it. Agreement on wrapper: size field, checksum field position, class tag encoding, module skip index 3.

### 4.6 Corrections from files written by the original (2026-11-28)

Checked against settings files written by the unmodified 2.7.00a and 2.6.21a binaries, under Wine and on real Windows (GitHub `windows-latest`). Where this section and 4.3/4.4 disagree, this section wins.

- **Empty string properties are not written.** Seen omitted: `TModDatabase.DatabaseName`, `TModServer.LerkerAddress`, `TModServer.ExternalAddress`, `TModInterpreter.AutoRunText` (the module can have zero properties), `TModGUI.DatabaseName`, `TModGUI.CmdLine`. Integers and Booleans are always written, including 0 and False.
- **`TModGUI.StartupScripts` is usually not written, but can be.** The original frees the list at startup without clearing the field (`TWXP.dpr:559`), so at exit it streams whatever the freed memory holds: usually nothing, but sometimes a property `StartupScripts.Strings` with a garbage list (`tests/traps/settings-garbage/TWX2401-garbage.dat`, written by the original at the end of an ordinary scripted session). `StartupScripts` is still nil when the file is loaded, so the property path cannot be read. The original then shows "Exception EReadError in module twxp.exe at ...: Error reading TModGUI.StartupScripts.Strings: Invalid property path." (Wine's crash dialog when a JIT debugger is set up) and exits with code 1 at every start until the file is moved away, never listening and leaving the file unchanged (`tests/traps/settings-garbage/oracle-report.txt`). The modules before `TModGUI` have their settings by then; it is the exception that stops the program. The port (`twxpd` and the GUI) does not copy the refusal (`docs/decisions.md` 2026-11-29, owner): a stored property it cannot apply is stepped over, named on stderr (`*** settings file TWX2401.dat: skipped TModGUI.StartupScripts.Strings: Invalid property path (the other settings are used)`), and the properties and modules after it are read; a value it cannot step over (a collection, an unknown type byte, a length past the end) ends the reading there with the same kind of line, and the program still starts. An auto-run script (`TModInterpreter.AutoRunText`) whose file is missing is skipped with such a line too, where the original tries to load it and then fails to open the database. Loading never rewrites the file; the next ordinary save (Setup OK, exit) writes it without the property. The port itself never writes the property (it clears the field).
- **`TModGUI.DatabaseName` was absent in every file.** After a restart the original finds its database through the `TWXP.dpr` fallback that opens the last `.xdb`, not through this file.
- **`TModGUI.ListenPort` is always 0** in 2.7.00a files. 2.6.21a's `TModGUI` has only `FirstLoad`.
- **Confirmed as documented:** wrapper size and checksum (V13), the TPF0 prefix with an empty component name (V14), module order with `TModMenu` skipped, property order, and the value encodings (V12): Boolean `08`/`09`, integers in the smallest signed width, `Char` as `06 01 <ch>`.
- **Save, load, save is a fixed point:** the second-generation file is byte-identical.
- **When the original saves:** only on Setup OK and on exit. The Setup OK save always fails silently at module 8 (`TModGUI`); the exit save succeeds only in some states, for example with a terminal client connected. Both come from use-after-free bugs in the original.
- **Not covered by any real file yet:** non-empty `LerkerAddress` or `AutoRunText`, strings of 256 bytes or more, `TWX26.dat`, `TWXSetup.dat`.

## 5. `.cap` binary capture files and `.log` text logs

`Log.pas`: `TLogEntry = packed record Timestamp: Cardinal; EntrySize: Word; Entry: Byte end` (`:39-43`), SizeOf = 7 but the `Entry` byte is a placeholder for the variable payload. On disk each frame is:

| offset | size | field |
|---|---|---|
| 0 | 4 | `Timestamp` = `GetTickCount` (ms since boot, wraps at 2^32) at the time of logging (`LogBinary:319-329`) |
| 4 | 2 | `EntrySize` = payload length (Word, so frames are <= 65535 bytes) |
| 6 | EntrySize | raw bytes as received from the server (ANSI stream if `LogANSI`, else ANSI-stripped) |

Frames are simply concatenated, appended with `Seek(FLogFile, FileSize)` (`:384-420`). No header, no trailer.

Readers: playback (`GetNextLogEntry:153-210`) reads a 6-byte header (`SizeOf(TLogEntry) - 1`), skips `EntrySize = 0` "dud" frames, treats the file as ended when `FilePos + 7 >= FileSize` (so a final frame whose total length is <= 7 is never played), sets the timer to `Timestamp - FLastPlayTime` (with wraparound handling `Timestamp + (High - Last)` when time went backwards, capped to 5000 ms above `MaxPlayDelay`). CapEdit (`FormCap.pas:429-452`) rejects a frame if fewer than `MinFrameSize = 7` (`:181`) bytes remain or `EntrySize` overruns the file, and exports frames either raw (same 6-byte header + data) or as text with `#13` -> CRLF (`:411-427`).

File name (`GetLogName:249-263`): `logs\` + `DateToStr(Date)` + `' '` + database base name, then `/` and `:` replaced by `-`, extension `.cap` if `BinaryLogs` else `.log`. **The date text is locale-dependent** (`DateToStr` uses the system short date format). `.log` is a raw text append of the stream (CR/LF as received); a new file starts when `Trunc(Now)` changes.

TWX 3.0 (`cs:Log.cs:470-477`) writes the same 6-byte header (`uint` ms tick + `ushort` size) with `TickCount64` truncated, and reads it identically (`:586-619`, same delta/wrap rule); its file name is `yyyy-MM-dd <name>.cap` (`:483`), a deliberate difference.

## 6. `.TWX` import/export (`TWXExport.pas`)

Menu "export/import TWX file"; records are fixed-size, fields **big-endian (network order, `htonl`/`htons`)** except `crc32` and where noted.

**TExportHeader** (256 bytes, no padding; `:49-60`)

| offset | size | field | notes |
|---|---|---|---|
| 0 | 4 | id | `'TWEX'` |
| 4 | 4 | time_created | BE, Unix time of export |
| 8 | 4 | ver | BE, 1 |
| 12 | 4 | sectors | BE |
| 16 | 4 | stardock | BE (`DBHeader.StarDock`) |
| 20 | 4 | cls0port_sol | BE, always -1 on export |
| 24 | 4 | cls0port_alpha | BE, -1 |
| 28 | 4 | cls0port_rylos | BE, -1 |
| 32 | 4 | crc32 | **native little-endian** (see below) |
| 36 | 220 | reserved | zero |

**TExportSector** (96 bytes, no padding; `:62-82`), one per sector 1..N in order

| offset | size | field | encoding |
|---|---|---|---|
| 0 | 1 | info | 1-9 port class; 10 no port; 11 unexplored (`Explored <> etHolo` and class 0); 12 port destroyed; test order 11, 12, 10, else class (`:136-143`; `ExportTWXFile:107`) |
| 1 | 1 | navhaz | raw `NavHaz` byte (-1 = unknown on the format level, export never writes -1) |
| 2 | 2 | reserved2 | 0 |
| 4 | 4 | sector_update | BE Unix time, 0 = never |
| 8 | 4 | ftrs | BE fighter count |
| 12 | 2 | ftr_owner | -1 |
| 14 | 1 | ftr_type | -1 if `Quantity = 0`, Toll 1, Offensive 2, Defensive 3; **`ftNone` with `Quantity <> 0` leaves 0** |
| 15 | 1 | anom | -1 if `Density = -1`, else 0/1 |
| 16 | 2 | armids | BE 16-bit |
| 18 | 2 | armid_owner | -1 |
| 20 | 2 | limpets | BE 16-bit |
| 22 | 2 | limpet_owner | -1 |
| 24 | 12 | port_amt[3] | BE fuel/org/equip; -1 each when class 0 |
| 36 | 3 | port_per[3] | raw bytes; -1 when class 0 |
| 39 | 1 | warps | `Sector.Warps`, -1 when 0 |
| 40 | 24 | warp_sect[6] | BE |
| 64 | 4 | port_update | BE Unix time, 0 = never or class 0 |
| 68 | 4 | density | BE |
| 72 | 24 | reserved | 0 |

Unix time: `Round((TDateTime - 25569) * 86400)` (`ConvertToCTime:84`; Delphi `Round` is round-half-even, as is FPC `Round`); import converts back with `/86400 + 25569`.

**Checksum** (`GetCRC:94-105`, `ExportTWXFile:107-195`): XOR of every 32-bit word, read as native little-endian memory (not byte-swapped) over the header (with `crc32 = 0`) and all sector records; the result is stored raw into `crc32` (offset 32, little-endian on x86). Import XORs the whole file (including the stored `crc32`) and requires 0 (`:285`). Byte-order of the fields stored big-endian therefore does not matter to the check; only that words are read little-endian.

Import notes: sector count must equal the open DB's (`:265`), version must be 1; it merges warps in sorted order, only overwrites a sector when the file's timestamp is newer (unless `KeepRecent` is false), and builds `BuyProduct` from the class. Quirk: the 16-bit `armids`/`limpets` -1 test is `ntohl(armids) = -1` (`:431,438`), a 32-bit swap of a 16-bit field, so the sentinel test behaves differently from the export intent **[V]**.

**Cross-check (`cs:ProxyGameOperations.cs`)**: sizes 256/96 (`:28-29`), field offsets (`:790-835`), big-endian helper (`:906`), CRC = XOR of LE words stored LE at offset 32 (`:443-455,765`), import reads armids/limpets as proper 16-bit values (`:531-532`). Disagreements (all in the 3.0 writer): `ftr_type` unknown/other written as -1 (Delphi: 0 in the `ftNone, Quantity<>0` case); `navhaz` clamped 0..100 (Delphi: raw); `info` 11 test uses `Explored != Yes`; warp count recomputed from non-zero warps (Delphi: stored `Warps` field).

## 7. Other persisted files

| file | writer / reader | format |
|---|---|---|
| `twxp.cfg` (INI, program dir) | `TWXP.dpr:394-500` (`CreateConfig`), `FormMain`, `ScriptCmd` (`DefaultStyle`, `Switchbot`, ...), `FormScript.pas:120-160` | `TIniFile` (Windows profile API: writes immediately, case-insensitive, strips surrounding quotes on read). Sections: `[TWX Proxy]` `Upgrade`, `UpdateAvailable`, `LastUpdateCheck`; `[Instances]` `<dbname>=<pid>` (removed on exit, `TWXP.dpr:314-319`); `[Bot:<alias>]` `Name`, `Script`, `NameVar`, `CommsVar`, `LoginScript`, `Theme` (pipe-separated: tag length, tag, then six `~1..~6` quick-text codes); `[QuickLoad]` `Ignore` plus `<prefix>_=<folder>` pairs; `[Window Style]` `Foreground`, `Background`, `FontName`, `FontStyle`, `FontSize`, `Scale`, `PenWidth`, `PenColor`, `BrushStyle`, `BrushColor`, `Alignment`, `Margin` (script `defaultStyle`). Created with defaults when missing (`CreateConfig`). |
| `data\<db>.cfg` (INI) | `SAVEVAR`/`LOADVAR` (`ScriptCmd.pas:2085-2105, 2620-2640`), `Script.pas:SwitchBot/GetActiveBotName:524-678`, `Process.pas:1272` (`$STARDOCK`) | single section `[Variables]`, key = script variable name (e.g. `$BOT~BOT_NAME`), value = string (arrays are not stored, only the scalar `Value`). Deleted together with the `.xdb` (`Menu.pas:2203`, `ScriptCmd.pas:4186,4327`). |
| `SAVEGLOBAL` / `LOADGLOBAL` | `ScriptCmd.pas:2026-2070, 2529-2590` | **memory only**: `TWXGlobalVars` list; nothing is written to disk. Lost on exit. |
| `<db>_Bubbles.txt` | `Bubble.pas:DumpBubbles:298-318` | text report written next to the program (`TWXGUI.ProgramDir + '\' + DatabaseName + '_Bubbles.txt'`) |
| exported warp/ports/sector text files | `FormMain.pas:560-880` | `*.txt`; warp export starts with `:` + CRLF (Swath compatible), fixed-width columns |
| `scripts\<bot dir>\help\<cmd>.txt` | `CmdSaveHelp` (`ScriptCmd.pas:4434-4470`) | writes `FS.Write(S, SizeOf(S))` where `S` is a `string`: this writes the **4-byte string pointer**, not the text (bug; contents are garbage). Preserve or fix by owner decision. |
| script `write`/`writeEx` output | `ScriptCmd.pas:3350-3430` | `Append`/`ReWrite` + `WriteLn` text files at an arbitrary path; line ending is the platform's (CRLF on Windows) |
| script `read`/`readToArray`, `getFileList`, `delete`, `makeDir`, `fileExists` | `ScriptCmd.pas` | arbitrary text files; `LoadFromFile` |
| `data\<name>\*`, `*_<name>*.*`, `scripts\Mombot\Games\<name>\` | `ClearScriptData` (`ScriptCmd.pas:4053-4080`) | per-database script data deleted by `DELETEDATABASE` with a second argument |
| `logs\<date> <db>.log|.cap` | section 5 | |
| `data\*.xdb` listing | `ListDatabases:1121`, `FormSetup`, `/dblist` | header probe (`ProgramName` and `Version` checks) |
| registry (`Auth.pas:TRegistry`) | licensing remnant | out of scope |

## 8. Hazards not covered by `docs/port-plan.md` section 4

1. **`CmdSaveHelp` writes a pointer** (`ScriptCmd.pas:4459-4462`, `FS.Write(S, SizeOf(S))`): 4 bytes of address on 32-bit, 8 on 64-bit; the file content is meaningless and non-deterministic.
2. **Uninitialised padding in `.cts` headers** (`Hdr` not zeroed): bytes 11, 14, 15 are garbage in real files (2.1); the byte-identical regression test must mask them.
3. **`AppendCode(..., NewCodeSize: Byte)`** silently truncates commands whose encoded length+1 exceeds 255 bytes (`ScriptCmp.pas:557,1550`).
4. **`GetTickCount`** (32-bit ms) is the `.cap` timestamp; the port needs a wrapping 32-bit ms clock and the wrap arithmetic in `GetNextLogEntry`.
5. **`DateToStr` in log file names** is locale-dependent (`Log.pas:251`); pick a fixed rule and record it in `decisions.md` (the original on a US locale yields `MM-DD-YYYY`).
6. **Property RTTI order and `TStrings` nesting** in TPF0: FPC's `TWriter` is not guaranteed to emit the same order or the same `StartupScripts.Strings` form; write the settings stream with an explicit, tested writer (section 4) instead of relying on FPC RTTI.
7. **Class-name strings are file content** (`Module.Classname`, `Persistence.pas:112`): the FPC module classes must keep the names `TModDatabase`, `TModBubble`, `TModExtractor`, `TModServer`, `TModInterpreter`, `TModClient`, `TModLog`, `TModGUI`.
8. **`TIniFile` semantics**: Delphi's Windows `TIniFile` (profile API) vs FPC's `TIniFile` (caches and rewrites the whole file, different quote and whitespace handling); `data\<db>.cfg` is shared with bots, so use a tested compatible reader/writer.
9. **Text-mode I/O**: `WriteLn`/`Append` use CRLF on Windows (`write` command, bubble export) but LF on Linux/macOS unless forced; and `TStringList.LoadFromFile`/`.Text` handle line endings differently across RTLs.
10. **`DeleteSectorVar` on the head record** neither frees the record nor stops scanning (`Database.pas:1188-1236`); the file therefore accumulates unreachable "in use" records. Reproduce for byte-faithful DB growth, or document a fix.
11. **`TTrader` and `TShip` are both 132 bytes** and free-record reuse is by exact size only, so reuse crosses types (1.6); a typed free list in the port would diverge from the original file evolution.
12. **`Sectors`, `StarDock`, etc. are `Word`**, and `Word` ListenPort/ServerPort go through TPF0 as signed `Int16`/`Int32` by magnitude (values above 32767 use `04` Int32).
13. **ShortString slack bytes** (1.9) make `.xdb` files non-canonical; the port must treat them as don't-care in tests but still write through whole records.
14. **`Persistence.CalcChecksum`** zero-pads a trailing partial word; any re-implementation that drops it (as the C# one does) would reject real files whose payload length is not a multiple of 4.

## 9. To verify against oracle output

Produce these files with the original `TWXP.exe` (2.7.00a under Wine, see `docs/research`) and check with the helper scripts. Nothing in `fixtures/golden/` is created by this document.

| # | claim | concrete check |
|---|---|---|
| V1 | `SizeOf(TDataHeader)=720`, `TSector=352` | **Partly confirmed** by the binary immediates (section 0). File check: create an N-sector DB (e.g. `CreateDatabase`, N=1000); file size must be exactly `720 + (N+1)*352`, i.e. `720 + 1001*352 = 353,072`. |
| V2 | TDataHeader field offsets (esp. `LastPortCIM @712`, `Game @446`, `IconFile @447`) | In a fresh header: byte 0 = 0x0C and bytes 1-12 `TWX DATABASE`; byte 13 = 9; the string `<Server>` length byte at 22; `0x07D2` (2002) LE at 104 and `0x08FC` (2300) at 106; after the `SetDatabase`/login-script edits the matching strings appear at 108, 364, 405; `LastPortCIM` (set by a `CIM` port report) must be a plausible double at 712, not at 707. |
| V3 | TSector offsets 16/84/132/180/228/269/312/320/324/328/329/332-344 | Extract a sector known to hold a port: `ClassIndex` at `720+I*352+59`; `ProductAmount` word at +66; port `UpDate` double at +72; `Figs.Quantity` at +84; `Density=-1` (`FF FF FF FF`) at +324 in an untouched sector. |
| V4 | `TSpaceObject` = 48 (tail pad) | Set a known armid mine count and owner string via the live game; value at +132, owner length-byte at +136, `FigType` at +129 for fighters. |
| V5 | `TTrader`/`TShip` = 132, `TPlanet` = 48, `TSectorVar` = 56, envelope 7 bytes | Walk the dynamic area from `720+(N+1)*352` with `Size,InUse,Next`: every `Size` must be in {132, 48, 56} and `pos += Size+7` must land exactly on EOF. |
| V6 | `Ships/Traders/Planets/Vars` hold envelope offsets; `Next` ordering; sector var `NextVar` | After visiting a sector with 2+ planets, follow `Planets` -> `Next` chain; check each offset equals a walked record start; after `setSectorParameter` twice, `Vars` -> record -> payload offset 52 holds the second var's envelope offset. |
| V7 | Free-record reuse by exact size, no coalescing | Cause a ship list rewrite with fewer ships; `InUse=0` records must appear and a later trader/ship insert must reuse them (EOF must not grow). |
| V8 | v9 `Version` byte and ProgramName check | `.xdb` from the oracle: byte 13 = 9. |
| V9 | `.cts` padding bytes are garbage, not zero | Compile a script twice with the oracle `TWXC.exe`; bytes 11, 14, 15 may differ between runs/builds; everything else must be byte-identical. `cts_check.py` must accept the output. |
| V10 | `.cts` description always empty from `TWXC` | `DescSize` (offset 16) == 0 for `TWXC script desc.txt`. |
| V11 | `.inc` codec | Run `PreComp.exe` (build from `PreComp.dpr`) on a small script twice: outputs differ (random placement) but `inc_crypt.py decrypt` returns the PreComp-filtered text for both, and the proxy includes it. Also decrypt a real `Pack2` `.inc` shipped by Xide Pack2 if one is in the corpus. |
| V12 | TPF0 property order, value encodings, `Char` property as `06 01 <ch>`, `Word` as Int16, no `Tag`/`Name` entries, empty `Name`, `StartupScripts.Strings` shape and the nil-`StartupScripts` case | Run the oracle once, quit, and run `dat_parse.py TWX2401.dat`: module tags in order `TModDatabase, TModBubble, TModExtractor, TModServer, TModInterpreter, TModClient, TModLog, TModGUI` (no `TModMenu`); verify each module's property list against 4.4. Second run: start with a script argument, quit, relaunch: confirm whether the reload with a non-empty `StartupScripts.Strings` succeeds (`GUI.StartupScripts` is `nil` at load time, `GUI.pas:52,157`). |
| V13 | Wrapper | `DataSize` == file length; checksum == XOR of payload LE words (zero-padded tail); `dat_parse.py` reports `size_ok` and `chk_ok`. |
| V14 | TPF0 prefix byte, `$F0` flags | First bytes after the class tag must be `54 50 46 30 0C 'TModDatabase' 00`. |
| V15 | `.cap` frame | Enable binary logging, send a known string; first frame: 4-byte tick, `EntrySize`, payload; frames tile the file exactly. |
| V16 | `.TWX` export | Export from a populated DB; size must be `256 + 96*N`; `crc32` at offset 32 makes the XOR of all LE words 0; check one port sector against the field table (class, `port_amt` BE at 24/28/32, `port_per` bytes at 36-38). |
| V17 | Import `armids = -1` behaviour | Import a hand-built `.TWX` whose `armids = FFFF` and compare the resulting sector with 6. |
| V18 | `data\<db>.cfg` and `twxp.cfg` | After `saveVar`, the file holds `[Variables]` and `$NAME=value`; compare line endings, quoting and trailing blank lines with the port's INI writer. |
| V19 | DeleteSectorVar head-record quirk | Add two sector params, delete the first; the freed (head) record must still read `InUse=1`. |

## 10. Uncertain items summary

* TPF0 details come from Delphi RTL knowledge, not from repository source (V12-V14): property order, `Char` encoding, nil-class property behaviour, `TStrings` path naming.
* Individual `TSector`/`TDataHeader` offsets other than total sizes and `TSectorVar.NextVar` are derived, not binary-confirmed (V2-V4).
* v7 header size (1.10).
* Whether any shipped `.cts` carries a non-zero `DescSize` (none of 950 do).
* No real `.xdb`, `.dat`, `.cap`, `.TWX` or `.inc` file was available in this tree at the time of writing; only `.cts` was validated empirically.
