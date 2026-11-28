# Phase 1 work breakdown: "Core compiles under FPC, no LCL"

Read-only analysis. Nothing was built or modified. Paths are relative to `/home/mrdon/dev/twxproxy-db/Source/TWX27` unless prefixed. All line numbers come from grep or reads of the current tree. Anything marked **NV** (not verified) is FPC or RTL behaviour I could not check without a compiler. Each NV needs a unit test.

## 0. Findings that change the plan

1. **The TWXC closure in the original is the entire program, 25 units including every form.** Three edges cause it:
   - `ScriptRef.pas:143` (`uses ScriptCmd`) exists only so `TScriptRef.Create` (`:295,298`) can call `BuildCommandList`/`BuildSysConstList`.
   - `ScriptCmd` pulls in everything else.
   - `ScriptCmp.pas:182` (`uses Global`) is needed only by `TVarParam.Dump` (`:441-449`, `TWXServer.AddBuffer`).
   - Section 3 proposes a cheap split (Track A) that gives a testable `twxc` without waiting for Database, Menu, TCP, Script or ScriptCmd bodies. Full-core work (Track B) runs in parallel.
2. **Use "logical Windows-style paths, resolved at the I/O edge".**
   - Names that end up inside `.cts` files must stay byte-identical to what the Wine oracle produced. Examples:
     - `ScriptCmp.pas:1636` stores `UpperCase(ScriptName)`.
     - `:1862` stores `UpperCase(StripFileExtension(ShortFilename(<include text as typed>)))`.
     - The include table is written at `:1956`.
   - So `ShortFilename`/`StripFileExtension`/`FetchScript` must keep splitting on `\` only (`Utility.pas:204,233,318`). Do not teach `ShortFilename` about `/`: an include written as `"inc/foo"` yields the table entry `INC/FOO` on the oracle.
   - The port's `twxc` normalises `ParamStr(1)` by turning `/` into `\`. Absolute `/x/y.ts` becomes `\x\y.ts`, so `ResolvePath` must treat a leading `\` as root. Every actual open, exists-check or create goes through `ResolvePath`.
3. **The T1 harness already fixes the call shape.** `tests/golden/t1_inner.sh` runs `twxc.exe scripts\<rel>.ts` with cwd = program dir.
   - The port must accept a backslash path argument on Linux.
   - Output is `Fileout + '.cts'` with `Fileout` truncated at the first `.`: the leftmost one, because the local `StripFileExtension` at `TWXC.dpr:41-50` never breaks out of its loop. The harness README says the driver names the output explicitly.
   - Oracle compile errors are CRLF (`WriteLn` on Windows). `WriteLn` on Linux gives LF. Decide in `decisions.md`: emit `#13#10` explicitly, or compare with CR stripped.
4. **FPC use-after-free in `.cts` writing.** `ScriptCmp.pas:1913, 1925, 1934` are `Val := PChar(<function result or property getter temp>)`, followed later by `BlockWrite(F, Val^, Len)`.
   - Delphi keeps hidden string temporaries until the routine exits. FPC releases them at end of statement.
   - Fix: hold each value in a local `string` first. This is mechanical but essential for T1.
5. **Writable typed constant.** `ScriptRef.pas:199-201` declares `const Buffer: array[0..63] of Char = #0` and passes it to `FloatToText` (`:211`) as an output buffer. Under `{$J-}` FPC places it in read-only data and the write segfaults. Fix: make it a local `var`. The Delphi cfgs use `-$J-`.
6. **`TModGUI` is a persisted component.** Its published properties are `DatabaseName`, `ListenPort`, `StartupScripts`, `CmdLine`, `FirstLoad` and `TrayHint` (write-only), at `GUI.pas:68-73`. The class name `'TModGUI'` is file content (`Persistence.pas:123-126`; `docs/file-formats.md` §8.7).
   - The plan says "TModGUI becomes an interface". That would rename the persisted class and touch about 60 call sites.
   - Recommendation: keep the class `TModGUI` in core, moved to `core/GUI.pas` and stripped of forms. It holds the state and forwards actions to a new `ITWXGUI` backend (`TNullGUI`, later `TLclGUI`). `Global.TWXGUI` stays typed `TModGUI`, so every `TWXGUI.ProgramDir` call site is untouched.
   - This deviates from the plan text. The owner should confirm it (decisions.md).
7. **`Persistence.pas:117` hard-codes module index `i <> 3` (skip TModMenu)**, and `:136` uses `I <> 8`. Module registration order (set in `TWXP.dpr`) is therefore file-format-relevant. T4 must cover it.
8. **`Makefile` runs `make -f build.mk`, and `build.mk` does not exist.** Phase 1 must create it. Root `tests/` exists untracked, with `golden/` and `harness/`. The plan says Phase 1 creates `tests/` inside `Source/TWX27`; the layout needs one decision.
9. **Unit-name clash NV:** local `Process.pas` (unit `Process`) vs FCL's `process` unit, which is on the default fpc.cfg unit path. Ensure `-Fu core` is searched first, or test it.
10. **CLAUDE.md says commits have "no co-author lines"; the harness attribution reminder asks for one.** The orchestrator should decide. I made no commits.

## 1. Unit inventory

Class key: core, gui, app, dead. "VCL/Win" lists only the VCL/Windows-only units used.

| File | LOC | `uses` interface | `uses` implementation | VCL/Win-only units | Class |
|---|---|---|---|---|---|
| Ansi.pas | 52 | none | none | none | core (constants only) |
| Utility.pas | 514 | Classes | SysUtils | none (but `rdtsc` is `asm`, `:479-482`) | core |
| Observer.pas | 140 | Classes | none | none | core |
| Encryptor.pas | 266 | Classes, Sysutils | none | none | core |
| core.pas | 296 | SysUtils, Classes, Windows | Messages, Forms, Persistence | Windows, Messages, Forms | core |
| Persistence.pas | 302 | SysUtils, Windows, Dialogs, Contnrs, Classes, Core | none | Windows, Dialogs | core |
| ScriptRef.pas | 393 | Utility, SysUtils, Classes, Math | ScriptCmd | none | core |
| ScriptCmp.pas | 2107 | Core, SysUtils, Classes, ScriptRef, Contnrs | Utility, Global, Ansi, Encryptor, Windows | Windows | core |
| Database.pas | 1587 | Core, Classes, SysUtils | Global, Utility, Windows, Forms, Ansi, Dialogs | Windows, Forms, Dialogs | core |
| Bubble.pas | 406 | SysUtils, Core, Database, Classes, Script | Global, Utility, Ansi, TCP | none | core |
| Log.pas | 476 | SysUtils, Classes, ExtCtrls, Core | Global, ANSI, Utility, Dialogs, Windows | ExtCtrls, Dialogs, Windows | core |
| Process.pas | 1582 | Core, Observer, SysUtils, DataBase, StrUtils, INIFiles, Classes | Global, Utility, Ansi | none (UTF-8 BOM at `:1`) | core |
| Menu.pas | 2694 | Core, Classes, Extctrls, Script, ScriptCmp, Windows, SysUtils | Utility, Database, Forms, Global, Bubble, TCP, Ansi | Extctrls, Windows, Forms | core |
| TCP.pas | 1621 | SysUtils, Windows, Classes, ScktComp, ExtCtrls, Database, Core | Global, Ansi, Utility, StrUtils, Dialogs, inifiles | Windows, ScktComp, ExtCtrls, Dialogs | core (Phase 2 rewrite) |
| TWXExport.pas | 480 | Core, SysUtils, Database, Windows, Dialogs, Utility, Winsock | Global, Ansi | Windows, Dialogs, Winsock | core |
| Script.pas | 2165 | Core, SysUtils, Classes, ExtCtrls, Contnrs, Menus, Messages, Observer, ScriptCmp, ScriptRef, FormScript, inifiles | Global, Utility, Menu, Forms, Windows, Ansi | ExtCtrls, Menus, Messages, FormScript, Forms, Windows | core |
| ScriptCmd.pas | 6478 | ScriptRef | Global, Core, Classes, SysUtils, ShellApi, Menu, DataBase, Utility, MMSystem, Script, Ansi, TCP, INIFiles, ScriptCmp, FormScript, Windows, StrUtils, DateUtils, Math | ShellApi, MMSystem, FormScript, Windows | core |
| Global.pas | 124 | GUI, Classes, Windows, Bubble, Menu, Database, Log, Process, Script, TCP, Persistence | none | GUI (drags all forms), Windows | core (coupled) |
| GUI.pas | 238 | Classes, Core, Dialogs, Script, Forms, FormSetup, FormAbout, FormLicense, FormMain, FormHistory, FormScript | none | all forms, Dialogs, Forms | hybrid: strip to core `TModGUI` |
| FormMain.pas | 1244 | Windows, SysUtils, Messages, DateUtils, Classes, Graphics, Controls, Forms, Dialogs, Menus, ScktComp, ExtCtrls, StdCtrls, ComCtrls, CommCtrl, ImgList, FileCtrl, Bubble, Database, Core, Script, ActnList, Variants, ShellAPI, WinInet | Global, GUI, Utility, TWXExport, Ansi, Registry, inifiles, strutils | many | gui |
| FormSetup.pas | 1126 | Core, Windows, Messages, SysUtils, Classes, Graphics, Controls, Forms, Dialogs, StdCtrls, ComCtrls, ExtCtrls, Database, Persistence, StrUtils, ShellAPI | Global, Utility, GUI, Ansi, CommCtrl | many | gui |
| FormHistory.pas | 181 | Core, Windows, Messages, SysUtils, Classes, Graphics, Controls, Forms, Dialogs, StdCtrls, ExtCtrls, Menus, ComCtrls | none | many | gui |
| FormAbout.pas | 70 | Windows, Messages, SysUtils, Classes, Graphics, Controls, Forms, Dialogs, ExtCtrls, StdCtrls, jpeg | GUI | many | gui |
| FormLicense.pas | 59 | same VCL set, StdCtrls | none | many | gui (reached via `GUI.pas:38`) |
| FormScript.pas | 425 | Forms, Graphics, Controls, Classes | SysUtils, Utility, Types, inifiles | Forms, Graphics, Controls | gui (code-only `TScriptWindow` form, no .dfm). Core references it (see §4). |
| Auth.pas | 602 | Observer, Core, SysUtils, Classes, ScktComp, Registry | Global, Windows, ANSI, Forms, Utility | ScktComp, Registry, Windows, Forms | dead (only FormUpgrade uses it) |
| FormUpgrade.pas | 136 | VCL set, Auth | GUI, Global | VCL | dead (not in TWXP.dpr; no references) |
| Debug.pas | 143 | VCL set, Script | none | VCL | dead |
| ScriptWindow.pas | 72 | Windows, Messages, SysUtils, Classes, Graphics, Controls, Forms, Dialogs, Script, Utility | none | VCL (`{$R *.DFM}` at `:46`, no `ScriptWindow.dfm` exists) | dead |
| FormChangeIcon.pas | 52 | VCL set + shellapi, comobj, ComCtrls | none | VCL | dead (commented out at `TWXP.dpr:89,504`) |
| FormCap.pas | 737 | VCL set + ComCtrls, ActnList, Menus, ExtCtrls, FormCapFind | none | VCL | separate GUI tool (CapEdit) |
| FormCapFind.pas | 95 | VCL set | FormCap | VCL | CapEdit |
| TWXC.dpr | 101 | Core, SysUtils, Script, ScriptCmp in '..', ScriptRef in '..' | | `Script` unnecessary | app (first milestone) |
| TWXP.dpr | 573 | Forms, Classes, Windows, SysUtils, Dialogs, FileCtrl, inifiles, 24 project units, Messages | | VCL | app (GUI main, Phase 3/4; holds module factory and `Application.OnMessage` pump, `:163,374-385`) |
| PreComp.dpr | 142 | SysUtils, Classes, Encryptor | | none | app (console; port cheaply, it is the V11 `.inc` tool) |
| CapEdit.dpr | 40 | Forms, FormCap, FormCapFind | | VCL | separate GUI tool, not Phase 1 |
| TWXProxy.dpr | 281 | older TWXP entry (writes `TWXSetup.dat`, `:141`) | | VCL | dead for the port |

**Dead status verified by grep.**
- `Auth`, `FormUpgrade`, `Debug`, `ScriptWindow`, `FormChangeIcon`, `FormCap` and `FormCapFind` are referenced by no unit in the TWXP closure.
- The closure computed from the `uses` graph for TWXP and TWXC is the same 25 units: ansi, bubble, core, database, encryptor, formabout, formhistory, formlicense, formmain, formscript, formsetup, global, gui, log, menu, observer, persistence, process, script, scriptcmd, scriptcmp, scriptref, tcp, twxexport, utility.
- `IModAuth` in `core.pas:176-199` is only an interface declaration, so there is nothing to stub with `NotPorted`.

**Proposed layout (git mv, see §9):**
- `core/`: Ansi, Utility, Observer, Encryptor, Core, Persistence, ScriptRef, ScriptCmp, Database, Bubble, Log, Process, Menu, TCP, TWXExport, Script, ScriptCmd, Global, GUI (stripped).
- `gui/`: FormMain, FormSetup, FormHistory, FormAbout, FormLicense, FormScript, plus their `.dfm`.
- `apps/twxc/twxc.lpr`, `apps/precomp/precomp.lpr`, `apps/twxproxy/` (TWXP.dpr, parked until Phase 4).
- Dead units stay in place, or move to `legacy/`.
- Win32 shims go in `plat/` (new). CLAUDE.md rule 5 forbids `Windows` in `core/`, so QueryPerformance, OutputDebugString, process kill and so on live outside core under `{$IFDEF MSWINDOWS}`.

## 2. Case mismatches (Linux, case-sensitive)

FPC resolves a `uses` identifier to a file name derived from it. NV: probably tries lowercase, as-written and upper-case spellings.

| Where | Spelling | Actual file / unit header | Impact |
|---|---|---|---|
| `core.pas:24` | header `unit Core;` | file `core.pas` (lowercase) | File does not match 19 `uses Core` spellings. **Fix: `git mv core.pas core/Core.pas`.** Then `TWXP.dpr:81` (`core in 'core.pas'`) and `TWXProxy.dpr:53` need `'Core.pas'` (mechanical). |
| uses of `Core` | Auth.pas:32, Bubble.pas:30, Database.pas:32, FormHistory.pas:29, FormMain.pas:54, FormSetup.pas:29, GUI.pas:32, Log.pas:35, Menu.pas:32, Persistence.pas:34, Process.pas:32, Script.pas:68, ScriptCmd.pas:51, ScriptCmp.pas:29, TCP.pas:37, TWXExport.pas:31, TWXC.dpr:30 | | These spellings are right once the file is renamed. |
| `Database.pas:27` | header `DataBase;` | file `Database.pas` | Header is case-insensitive in FPC; fix for tidiness. |
| `Process.pas:35` | `uses DataBase` | `Database.pas` | **Breaks on Linux. Change to `Database`.** |
| `ScriptCmd.pas:56` | `uses DataBase` | `Database.pas` | **Breaks. Change to `Database`.** |
| `Log.pas:113` | `uses ANSI` | `Ansi.pas` | **Breaks. Change to `Ansi`.** (`Auth.pas:116` has the same problem but is dead.) |
| `.dpr` `in '...'` clauses | `TWXP.dpr:63-87`, `TWXProxy.dpr:35-57`, `TWXC.dpr:33-34`, `CapEdit.dpr:29-30` | all match file names exactly except `core` | Remove the `in` clauses in the FPC `twxc.lpr` and use `-Fu`. The paths break after the moves anyway. |
| `{$R *.DFM}` vs `.dfm` files | Debug.pas:61, FormMain.pas:190, FormLicense.pas:46, FormSetup.pas:164, FormCapFind.pas:59, FormUpgrade.pas:60, FormAbout.pas:50, FormCap.pas:184, FormHistory.pas:76, ScriptWindow.pas:46 | files are `.dfm` lowercase | Phase 4 (Lazarus conversion). |
| `{$R *.RES}` | CapEdit.dpr:32, TWXProxy.dpr:60, TWXP.dpr:91 | `.res` lowercase | Phase 4. |

Every other `unit X;` header (Auth, Bubble, Debug, Ansi, FormSetup, Global, FormScript, FormLicense, FormUpgrade, ScriptRef, FormAbout, GUI, ScriptCmp, TCP, ScriptWindow, FormCapFind, FormChangeIcon, FormCap, TWXExport, Persistence, Observer, FormHistory, Encryptor, FormMain, Log, Menu, Process, Script, ScriptCmd, Utility) matches its file name. Eight headers have `unit` on one line and the name on the next (`Database` 26-27, `Encryptor` 24-25, `FormMain` 26-27, `Log`, `Menu`, `Process`, `Script`, `Utility`; `ScriptCmd` 36-37), so grep for `^unit X` misses them.

Runtime path literals (`data\`, `scripts\`, `logs\`, `twxp.cfg`, `Scripts/` in the repo) are a `ResolvePath` concern (§7).

## 3. TWXC minimal closure and required edits

### 3a. Two ways to reach T1 early

**Track B (full).** Make all 19 core units compile and link them. `twxc` is then trivial, but T1 waits on all of Phase 1. This is the "obvious" path.

**Track A (recommended accelerator).** Cut the dependency edges so that `twxc` needs only:
- Ansi, Utility, Encryptor, Core, ScriptRef, ScriptCmp.
- A `ScriptCmd` shim.
- New foundation units: `TWXFiles`, `plat/TWXPlat`, and the TWXEvents stub that `Core` needs.

Edits:
1. `git mv` is not needed. In `ScriptCmd.pas`, cut lines 6061-6470 (the bodies of `BuildSysConstList` and `BuildCommandList`; the `procedure` header lines stay) into `ScriptTable.inc` and replace them with `{$I ScriptTable.inc}`. This is a pure mechanical cut, with a single source of truth.
2. `apps/twxc/ScriptCmd.pas` (shim, unit name `ScriptCmd`, found only by twxc's `-Fu`) does `{$I ScriptTable.inc}`. It supplies nil typed constants for every referenced handler:
   - Commands: `const CmdAdd: TScriptCmdHandler = nil;` and so on, about 172.
   - Sysconsts: `TScriptConstHandler` nils, about 220.
   - Generate the const block in `build.mk` with sed over `AddCommand\('[^']*', *-?[0-9]+, *-?[0-9]+, *(\w+),` and `AddSysConstant\('[^']*', *(\w+)\)`. Do not commit it, or commit it with a regenerate-and-diff check.
   - Handlers are never called by the compiler. IDs come from list order, so a verbatim table cut keeps the IDs frozen, including the duplicate `SECTOR.ANOMOLY`/`ANOMALY` at `ScriptCmd.pas:6103,6141`.
3. `ScriptCmp.pas`: guard `uses Global` (`:182`) and the `TVarParam.Dump` body (`:441-449`) with `{$IFNDEF TWXC_LITE}`. In the lite build `Dump` raises.

Cost: one more build target and one `{$IFDEF}`. Benefit: T1 depends on about 8 small edited units and none of the 3k-line ones. Fallback: skip Track A and do Track B first.

### 3b. Required edits for Track A

M = mechanical (compile-only, behaviour-neutral). B = behavioural (can change output; needs a test).

| # | File:line | What | Type |
|---|---|---|---|
| 1 | `TWXC.dpr:32` | Drop `Script` from `uses` (`ProgramVersion` comes from Core). | M |
| 2 | `TWXC.dpr:33-34` | Drop the `in '...'` clauses. | M |
| 3 | `TWXC.dpr:27,75,79` | Keep `{$APPTYPE CONSOLE}`. Add one line to turn `/` into `\` in `ParamStr(1)` (§0.2). Keep the first-`.` `StripFileExtension` bug (`:41-50`) so the output name matches the oracle. | B |
| 4 | `TWXC.dpr:67-71,85-98` | Console line endings (CRLF) vs oracle (§0.3). | B |
| 5 | `core.pas:30-33` | Remove `Windows` from the interface `uses`. The interface needs nothing from it. | M |
| 6 | `core.pas:216-219` | Remove `Messages`, `Forms`, `Persistence` from the implementation `uses` (`Persistence` is unused there). | M |
| 7 | `core.pas:224-229` | `PostNotification` (`@@Event`, `CopyMemory`, `PostMessage(Application.Handle, WM_USER, Integer(PEvent), Integer(Param))`): reimplement over the new `TWXEvents` unit. Its only caller is `Script.pas:986`. Phase 1 stub: a FIFO plus a loud `NotPorted`. | B |
| 8 | `ScriptRef.pas:199-201,211` | Typed const `Buffer` becomes a local `var` (§0.5). | M |
| 9 | `ScriptRef.pas:211,232` | `FloatToText(Buffer, FDecValue, fvExtended, ffFixed, 18, FSigDigits)` and `TextToFloat(PChar, F, fvExtended)`: signatures NV in FPC 3.2.2. FPC overloads without `ValueType` take `Extended` (if the Delphi-style overloads are missing, use the 4-argument forms). | M/NV |
| 10 | `ScriptRef.pas:381` | `FindSysConst` casts `TScriptSysConst` to `TScriptCmd` and reads `.Name`. Works because both have `FName` first. Leave it, but do not enable `-CR` (object checks). | note |
| 11 | `ScriptCmp.pas:185` | Remove `Windows`. | M |
| 12 | `ScriptCmp.pas:182,441,447,449` | Lite-guard (§3a). | M |
| 13 | `ScriptCmp.pas:566,572,573` | `Pointer(Integer(FCode) + FCodeSize)` and `Pointer(Integer(P1) + 1)`: use `PByte`/`PtrUInt`. Better: `Move(NewCode^, (PByte(FCode)+FCodeSize)^, NewCodeSize)`. | M |
| 14 | `ScriptCmp.pas:1913,1925,1934` | Dangling `PChar(temp)` (§0.4): hold the result in a local `string`. | M, essential |
| 15 | `ScriptCmp.pas:1809` | `Name := UpperCase(FetchScript(Filename, TRUE))`: keep the logical name. | none |
| 16 | `ScriptCmp.pas:1834-1846` | `AssignFile(F, Name)/Reset(F,1)/FileSize/BlockRead/CloseFile` on `.inc`: wrap `AssignFile` through the `TWXFiles` shadow (§7). | M |
| 17 | `ScriptCmp.pas:1857,1878` | `ScriptText.LoadFromFile(Name\|Filename)`: use a `LoadTextFile(List, Name)` helper that reads raw bytes and assigns `List.Text`. This sidesteps FPC 3.2's BOM/encoding detection in `TStrings.LoadFromStream` (NV; a UTF-8 BOM or CP437 bytes could be transcoded). | B |
| 18 | `ScriptCmp.pas:1900-1901,1978` | `AssignFile(F, Filename); ReWrite(F, 1)` and `CloseFile`: use a create-path variant of `ResolvePath` (directory resolved case-insensitively, final component kept). | M |
| 19 | `ScriptCmp.pas:1891-1908` | `Hdr` is not zeroed, so padding bytes 11, 14, 15 are garbage. Add `FillChar(Hdr, SizeOf(Hdr), 0)`. The byte compare masks them anyway. | B (harmless) |
| 20 | `ScriptCmp.pas:859,810` | `TextToFloat(PChar(Value), DecValue, fvExtended)` on variable names such as `$1`. If FPC returns true for hex-ish `$...`, `NewVar.DecValue` is set and the `Value` written at `:1925` becomes `IntToStr(Trunc(..))` instead of `'0'`. Test names like `$1`, `$1e5`, `$a`, `$inf`. | NV |
| 21 | `Utility.pas:169,204,233,318` | `'scripts\'` and `'\'` literals. Keep them: they are logical names. | none |
| 22 | `Utility.pas:188` | `FileExists(NameList[I])` in `FetchScript`: must be the `ResolvePath`-aware exists. It returns the logical `NameList[I]`, not the resolved path. | B |
| 23 | `Utility.pas:479-482` | `function rdtsc : Int64; asm rdtsc end`: no 32-bit asm on x86_64 and no `rdtsc` on aarch64. Under `{$IFDEF CPUX86_64}` use `{$asmmode intel}` with an RAX/RDX combine, else `NotPorted`. Only `ScriptCmd.pas:1659` uses it. Needs `-Cn`-safe asm. | B |
| 24 | `Utility.pas:511` | `Split`: `@Line[1]` on an empty string. NV with ExtractStrings; the original passes nil implicitly. | NV |
| 25 | `Encryptor.pas:170,221` | `Pointer(Integer(P) + 1)`: use `Inc(PByte(P))`. | M |
| 26 | `Encryptor.pas:224` | `Integer(Pointer(ChunkIdx)^)` reads 4 bytes of the string. Safe, leave. | none |
| 27 | `Encryptor.pas:63` | `RegisterComponents('Samples', ...)` exists in FPC `Classes`. | none |
| 28 | `ScriptCmd.pas:6473` | `initialization SetRoundMode(rmDown)` also runs in the shim. It has no compile effect. | none |
| 29 | `ScriptCmd.pas:6061-6470` | Table cut into `ScriptTable.inc` (§3a). | M |

**Not needed for TWXC (Track A):** Database, Bubble, Log, Process, Menu, TCP, TWXExport, Persistence, Script, Global, GUI, Observer, FormScript.

## 4. Core/GUI coupling

### 4a. Call sites in core units

**`TWXGUI.*` property/method calls (about 65):**
- `ProgramDir`, about 41 sites. 40 are `TWXGUI.ProgramDir`; `ScriptCmd.pas:4041` spells it `Programdir`. Sites by file:
  - Bubble.pas:305
  - Process.pas:1272
  - Script.pas:527, 621, 622, 677, 681
  - TCP.pas:665, 1274, 1276
  - ScriptCmd.pas: 3507, 3525, 3553, 3607, 3608, 3633, 3637, 3648, 3918, 3941, 3982, 4041, 4059, 4065, 4067, 4071, 4073, 4076, 4091, 4092, 4182, 4196, 4323, 4336, 5795, 5796, 5818, 5822, 5833, 5857, 5869
- `AddToHistory`, 7 sites: Process.pas:1200, 1202, 1204, 1210, 1214, 1248, 1250.
- `CmdLine`, 8 sites: ScriptCmd.pas:2008, 2011, 2013, 5731, 5745, 5769.
- `Connected`: Menu.pas:1107, TCP.pas:1240, 1284.
- `DatabaseName`/`TrayHint`/`LoadTrayIcon`: Database.pas:461-463, 521-523.
- `Recording`: Database.pas:1540.
- `AddScriptMenu`/`RemoveScriptMenu`: Script.pas:455, 474.

**Message boxes, Application, Windows UI calls (all in core):**
- Database.pas:399 `ShowMessage` (database version mismatch).
- Database.pas:586 `SetForegroundWindow(Application.Handle)`.
- Persistence.pas:135 `MessageDlg` (exception saving module states).
- TCP.pas:954, 973 `MessageDlg` (cannot bind listening socket).
- TWXExport.pas:267, 273, 287 `MessageDlg` (import errors).
- Menu.pas:1180 `Application.Terminate`.
- ScriptCmd.pas:4467 `MessageBox` (saveHelp error).
- ScriptCmd.pas:2940 `PlaySound`.
- ScriptCmd.pas:3918 `ShellExecute` (OPENINSTANCE).
- ScriptCmd.pas:3926-3991 `OpenProcess`/`TerminateProcess` (CLOSEINSTANCE).

**Script windows (`TScriptWindow` is a TForm in `FormScript.pas`):**
- Script.pas:264-266, 924-930, 1333-1344, 2153-2161, plus `FScriptMenu: TMenuItem` at `:108,174`, which nothing outside Script.pas uses. Delete it or retype it as `TObject`.
- ScriptCmd.pas:1939-1947 (killWindow), 2918-2931 (setWindowContents), 3131-3175 (window; sets `.Caption`, `.width`, `.height`, `.Show`, `.Create(...)`), 3260-3302 (setWindowStyle/Font/Position), 3306-3321 (appendWindow), 3324-3339 (draw/clear).

**`WM_*`/`PostMessage`/`SendMessage` in core:** only `core.pas:228` (`PostMessage`) plus local consts `WM_CLOSE`/`WM_QUIT` at `ScriptCmd.pas:3926-3927`. The pump is in `TWXP.dpr:163,374-385` (app).

**`TTimer` (all `ExtCtrls`):**

| Site | Timer | Interval | Purpose |
|---|---|---|---|
| Log.pas:58,261-275 | `FLogTimer` | 1 ms, set 1/5000/X at 176-202 | Capture playback pacing. `LogTimerTimer` at `:142`. |
| TCP.pas:88,256-259 | `FBufTimer` | 1 ms | Output buffering. Enabled at 598, 619; disabled at 607, 901. |
| TCP.pas:174,1071-1076 | `tmrReconnect` | 1000 ms | Reconnect. Toggled at 1146, 1154, 1208, 1298, 1306, 1322, 1389, 1397, 1443. |
| TCP.pas:173,1079-1084 | `tmrIdle` | 60000 ms | Idle keepalive. Enabled at 1263; handler at 1413. |
| Script.pas:111,314-320,364,374 | `FtmrTime` | 1000 ms | `ProgramEvent('Time hit', ...)` at `:358`. |
| Script.pas:85-100,1427-1431,1454-1458,1025-1026,1629 | `TDelayTimer = class(TTimer)` | per trigger (`Value` ms) | Delay triggers. Created 1427, 1454; freed 1025; interval read at 1629. |
| FormMain etc. | | | gui, not core. |

**Blocking sleeps in the single thread:** Script.pas:1080 `Sleep(50)`, TCP.pas:723 and 1230 `Sleep(500)`. These stay (FPC `SysUtils.Sleep`). Note them for the Phase 2 event loop.

### 4b. Proposed `ITWXGUI` (backend of `TModGUI`)

`TModGUI` (core, persisted) keeps and owns `ProgramDir`, `DatabaseName`, `ListenPort`, `StartupScripts`, `CmdLine`, `FirstLoad`, `Connected`. Recording state is held in the module and mirrored to the backend. It forwards these to the backend:

```pascal
ITWXGUI = interface
  // state mirrors
  procedure SetDatabaseName(const Name: string);   // Database.pas:461,521
  procedure SetTrayHint(const Hint: string);       // Database.pas:462,522 (also sets caption)
  procedure LoadTrayIcon(const IconFile: string);  // Database.pas:463,523
  procedure SetRecording(Value: Boolean);          // Database.pas:1540
  function  GetRecording: Boolean;                 // GUI.pas:132
  // notifications
  procedure AddToHistory(HistoryType: THistoryType; const Text: string); // Process.pas:1200-1250
  procedure AddScriptMenu(Script: TObject);        // Script.pas:455
  procedure RemoveScriptMenu(Script: TObject);     // Script.pas:474
  // user prompts (TWXC-lite: write to stderr)
  procedure ShowMessage(Kind: TWXMsgKind; const Text: string); // Database:399, Persistence:135, TCP:954,973, TWXExport:267,273,287, ScriptCmd:4467
  procedure BringToFront;                          // Database.pas:586
  procedure Terminate;                             // Menu.pas:1180
  // script windows
  function  CreateScriptWindow(const Name, Title: string; SizeX, SizeY: Integer; OnTop, Scale: Boolean): IScriptWindow;
  // OS actions (NotPorted in headless)
  procedure PlaySound(const FileName: string);     // ScriptCmd.pas:2940
  procedure OpenInstance(const Args: string);      // ScriptCmd.pas:3918
  procedure CloseInstance(const Name: string);     // ScriptCmd.pas:3926-3991 (or NotPorted)
end;

IScriptWindow = interface   // from FormScript.pas:41-57 and ScriptCmd usage
  procedure Show;                               // :3150,3175
  procedure SetCaption(const S: string);        // :3147
  procedure SetSize(W, H: Integer);             // :3148-3149
  procedure Position(const Alignment, Margin: string);   // :3302
  procedure Style(const Fg, Bg: string);        // :3278
  procedure Font(const Name, Style: string; Size: Integer); // :3293
  procedure Image(const Name: string; Tile, Stretch: Boolean);
  procedure Draw(const Shape: string; const P: array of Integer); // :3324
  procedure Append(const Text: string);         // :3321
  procedure Clear;                              // :3339
  procedure SetTextContent(const S: string);    // :2931
  procedure Close;                              // replaces Window.Free at :1947 and Script.pas:926
  function  GetName: string;
end;
```

`TNullGUI` implements these with loud `NotPorted`/stderr. `Script.pas` stores `IScriptWindow` instead of `TScriptWindow` (`:264-266, 924-930, 1333-1344, 2153-2161`).

`IModGUI` in `core.pas:123-131` is unused. Leave it.

### 4c. Proposed `ITWXEventLoop` (Phase 2) and Phase 1 stand-ins

Phase 1 delivers a TTimer-compatible drop-in so call sites change only the type name and the `uses` line:

```pascal
TTWXTimer = class(TComponent)    // drop-in: Interval, Enabled, OnTimer, Create(AOwner)
ITWXEventLoop = interface
  procedure Post(Event: TNotificationEvent; Param: Pointer);   // core.pas:224; Script.pas:986
  function  CreateTimer(Owner: TComponent): TTWXTimer;         // optional factory
  procedure Run; procedure Quit; function ProcessOnce: Boolean; // app
end;
```

Phase 1 timers are loud `NotPorted` stubs. `TDelayTimer` (`Script.pas:85`) is retargeted to `TTWXTimer`. Replace `Application.HandleMessage` (`TWXP.dpr:565`) in Phase 3.

## 5. 64-bit hazards

| File:line | Hazard | Fix |
|---|---|---|
| Bubble.pas:110, 118, 241, 263, 353 | `Byte(Pointer(Integer(FAreaCovered)+n)^)`, same with `FBubblesCovered` | `PByte(FAreaCovered)[n]` or `PtrUInt` arithmetic |
| Bubble.pas:164, 166, 173 | `PEnd := Integer(FAreaCovered)+Sectors`; `Integer(PSource) < PEnd`; `Integer(PSource)-Integer(FAreaCovered)+1`; `PEnd` is declared Integer | Make `PEnd: PtrUInt` and use `PtrUInt` casts |
| Bubble.pas:186, 187 | `Integer(PSource) := Integer(PSource)+1` (l-value typecast, invalid on 64-bit) | `Inc(PByte(PSource))`, `Inc(PByte(PDest))` |
| Database.pas:416 | `AllocMem(DBHeader.Sectors * 4)` for the warp-in cache (pointer array) | `* SizeOf(Pointer)` |
| Database.pas:485, 487, 498 | `CacheEnd := Integer(P)+Sectors*4`; `Integer(P)<CacheEnd`; `Pointer(Integer(P)+SizeOf(Pointer))` | `PtrUInt`, `SizeOf(Pointer)` |
| Database.pas:775 | `PWarpIn(Pointer(Integer(SectorWarpCache)+(Sect-1)*4)^)` | `* SizeOf(Pointer)`, `PtrUInt` |
| Database.pas:1248-1250 | `Pointer(Integer(SectorWarpCache)+(Sect-1)*SizeOf(Pointer))`, `Pointer(P^) := W` | `PtrUInt`. Note 4 (`:775`) vs `SizeOf(Pointer)` (`:1248`) disagree on 64-bit. |
| Database.pas:869 | `while Integer(Bottom) <= Integer(Top)` | `PtrUInt(Bottom) <= PtrUInt(Top)` |
| Database.pas:872-892 | `^Word` pointer walking (`Inc(Top)`, `Inc(PFocusWarp)`) | OK (typed `Inc`). The 7-Word stride `Focus*7` at `:871` is fine. |
| Database.pas:1412, 1445 | `Pointer(Integer(DataCache)+Index)` for `ReadData`/`WriteData` | `PByte(DataCache)+Index` or `PtrUInt` |
| Log.pas:181 | `Pointer(Integer(Result)+SizeOf(TLogEntry)-1)` | `PtrUInt`. Also `ReAllocMem(Result, SizeOf(TLogEntry)+Result.EntrySize-1)` at `:177` is fine. |
| Script.pas:1657, 1663, 1669, 1675, 1681 | `ReadByte/Char/Word/Integer`: `CodeRef := Pointer(Integer(CodeRef)+n)` | `PtrUInt` / `Inc(PByte(CodeRef), n)` |
| Script.pas:1871, 1883, 1929, 1999 | `Integer(CodePos)-Integer(Cmp.Code) >= Cmp.CodeSize`; `Pointer(Integer(Cmp.Code)+Cmp.Labels[I].Location)` | `PtrUInt`/`PtrInt` differences |
| **Script.pas:1806-1820** | **Fake dynamic-array length.** `Dec(PLongint(Ptr))` reads/writes the 4 bytes before the array. FPC's header is `{refcount, high}` as SizeInt (and `high = length-1`, not length). The function-level `Ptr`, `RealCount` and `ArrayLength` locals (`:1760-1795`) go away. | Pass the exact count. Per call, build an exact-length dynamic array (`SetLength(P, ParamCount)` or `Copy(CmdParams, 0, ParamCount)`) and pass it to `Cmd.onCmd`. FPC `Slice` on dynamic arrays is NV. Keep the persistent `CmdParams` buffer for appending (`:206, 899, 956, 1774, 1788`). Handlers using `Length(Params)`/`High(Params)` then see the right size. |
| ScriptCmp.pas:566, 572, 573 | `AppendCode` byte copy with `Integer` pointer casts | `Move` or `PByte` |
| Encryptor.pas:170, 221 | `Pointer(Integer(P)+1)` | `Inc(PByte(P))` |
| TWXExport.pas:103 | `GetCRC`: `P := Pointer(Integer(P)+4)` (`:100` `Integer(P^)` dereference is OK) | `PByte`/`PtrUInt` |
| core.pas:227-228 | `@@Event`, `CopyMemory(PEvent, ..., SizeOf(TNotificationEvent))`, `Integer(PEvent)`/`Integer(Param)` as WPARAM/LPARAM. A method pointer is 16 bytes on 64-bit. | Removed with the event loop (§4c) |
| TCP.pas:1406 | `PChar('Unexpected Client Socket Error ... Error Code ') + ErrorCode`: pointer arithmetic by an error code (pre-existing bug, valid on any platform) | Change to a string concat in `DebugLog`. Behavioural but debug-only. |
| ScriptCmd.pas:2378, 2381 | `Int64(LastReadFileData.ftLastWriteTime)` record-to-Int64 cast on `WIN32_FILE_ATTRIBUTE_DATA` | Use `FileAge` |
| ScriptCmd.pas:3929, 3933, 4171-4178, 4303-4309 | `DWORD`/`THandle`/`CreateFile` | Platform shim, or `NotPorted` (§4a) |
| Menu.pas:1408, 1476, 1642, 2061, 2147 | `Integer(CurrentMenu.GetParam(n)^)`: reads 4 bytes through a stored `Pointer`. Allocated at `AddParam(I)` sites 1388, 1463, 1630, 2018. Safe on 64-bit if the param was allocated as an Integer. | Audit only. `^PChar` params at `:1945-2131` use `SizeOf(PChar)` and are safe. |
| Global.pas:90-96, ScriptCmd.pas:4377-4391 | `QueryPerformanceCounter(FStartTime)`/`Frequency` with Int64 | `plat/TWXPlat` (§1) |
| Log.pas:327 | `GetTickCount` (32-bit ms); the `.cap` timestamp wrap logic is in `GetNextLogEntry` (`:158-205`) | FPC `SysUtils.GetTickCount` returns `Cardinal`. Assert the wrap arithmetic. |

No `Tag := Integer(obj)` hits in core. `Tag` in `FActiveBotTag` is a different thing. The `FormMain`/`FormSetup`/`FormHistory`/`FormAbout`/`FormScript`/`GUI` grep for `.Tag` and `Pointer(Integer(`/`Integer(Pointer(` found none.

A documented hazard not found here: `Pointer(Integer(SectorVar)+10)` from `docs/port-plan.md` §4 does not exist in this tree.

## 6. Persisted records

### 6a. Directives

- **Delphi build:** `{$A8}` and `{$Z1}` in `TWXP.cfg`/`TWXC.cfg`/`TWXProxy.cfg`/`CapEdit.cfg`. No `{$A}`/`{$Z}`/`{$MINENUMSIZE}` in any `.pas`/`.dpr`. The only `packed` record is `TLogEntry` (`Log.pas:39`).
- **FPC `{$mode delphi}`** implies `{$H+}`.
- **Enums:** FPC delphi mode defaults to 4-byte enums (NV). Put `{$PACKENUM 1}` (equivalent to `{$Z1}`/`{$MINENUMSIZE 1}`) before the enum declarations. There is no command-line equivalent, so add a one-line `{$I twx.inc}` after `unit X;` in each unit with persisted enums. That is Database.pas (`TFighterType`/`TSectorExploredType`/`TProductType` at `:46-48`) only. Using it in all core units is simpler.
- **Records:** `{$PACKRECORDS 8}` caps alignment at 8 like `$A8`. On x86_64 default natural alignment already equals it for these types. It matters only for `Extended` (16 on x86_64-linux).
- **`twx.inc`:** `{$PACKENUM 1}{$PACKRECORDS 8}`. Include it in Database, ScriptCmp, Log, TWXExport and ScriptCmd (for `ShortHdr`).

### 6b. Persisted record types

| Record | File:line | Writer / reader | Expected SizeOf | FPC differences |
|---|---|---|---|---|
| `TDataHeader` | Database.pas:54 | `BlockRead` `:380`, `:1143`; `WriteData(@DBHeader,0,...)` `:933`; Menu.pas:2054/2065/2140/2163/2259/2320; ScriptCmd.pas:4218/4228/4314 | 720 | Contains `TDateTime` (8, offset 712); five zero-by-`GetBlankHeader` padding bytes at 707 (§1.9). No pointers. |
| `TSector` | Database.pas:110 | `ReadData/WriteData` at `Index*SizeOf(TSector)+SizeOf(TDataHeader)` (`:592, :679, :725`) | 352 | `TPort`(99) has `TDateTime`; `TSpaceObject`(78) has enum `FigType`; 3 enums need `{$PACKENUM 1}`. |
| `TSpaceObject` | Database.pas:78 | inside TSector | 48 (tail pad) | enum |
| `TPort` | Database.pas:99 | inside TSector | per doc | `Boolean` arrays and enum-indexed arrays; `TDateTime` |
| `TTrader` / `TShip` | Database.pas:84 / 92 | `WriteRecord/ReadData` with 7-byte envelope (`:1396-1404`) | 132 each | |
| `TPlanet` | Database.pas:131 | same | 48 | |
| `TSectorVar` | Database.pas:141 | `:1050-1230` | 56 | `NextVar` at offset 52 |
| `TLogEntry` | Log.pas:39 | `LogBinary` `:318-331`; `GetNextLogEntry` `:158-205` | 7 (`packed`) | Header read is `SizeOf-1` |
| `TScriptFileHeader` | ScriptCmp.pas:63 | `WriteToFile` `:1908`; `LoadFromFile` `:2008` | 24 | Padding bytes 11, 14, 15 are garbage (§3b #19) |
| `ShortHdr` | ScriptCmd.pas:1085 | `BlockRead` `:1104` | 14 | prefix of the above |
| `TExportHeader` | TWXExport.pas:49 | `BlockWrite` `:225`; `BlockRead` `:262` | 256 | `Char` arrays, no padding |
| `TExportSector` | TWXExport.pas:62 | `:228`, `:281` | 96 | no padding |
| Settings wrapper | Persistence.pas:144-155, 237-263 | two `Integer` + stream | n/a | See below. |
| Module streams | core.pas:281-288 | `WriteComponent/ReadComponent` (TPF0) | n/a | FPC RTTI order and `TStrings` nesting may differ (§8.6 of `docs/file-formats.md`) |
| `.inc` Pack2 | Encryptor.pas | `Encrypt/Decrypt` | n/a | |
| Strings written | core.pas:259-261, 270-275; Persistence.pas:126, 293-296 | 4-byte length + bytes | n/a | |

**Flags:**
- No persisted record contains a pointer or `Extended`.
- `Extended` is used only for in-memory script math: ScriptRef.pas:53, 60, 69, 219, 228; ScriptCmp.pas:773; ScriptCmd.pas:90-91, 98, 123, 134, 142, 224, 441, 716, 1907, 2157, 2496, 2872, 2900, 3024. Sizes: Delphi32 10, FPC x86_64-linux 16 (80-bit), win64 and aarch64-darwin 8. Script numeric output is therefore not portable. Owner decision for T6 on win64 and macOS arm64.
- `TWarpIn` (Database.pas:136) holds a pointer but is memory only.
- `TEmptyRecordGroup` (`:150`) is memory only.
- No `Currency`, `Comp` or `set of` in persisted records. `set of Char` appears only locally in `Utility.pas:498` and `ScriptCmd.pas:201`. FPC delphi mode `Char` is `AnsiChar`, so ExtractStrings accepts it.
- `ShortString` slack bytes: write through whole records (§1.9 of `docs/file-formats.md`).

**Compile-time asserts:** use negative-bound array types, because `{$IF SizeOf(userrecord)}` may not work (NV), for example `type _A = array[0..SizeOf(TDataHeader)-720] of Byte; _B = array[0..720-SizeOf(TDataHeader)] of Byte;`. Add runtime offset tests in FPCUnit using the offsets from `docs/file-formats.md` §1.2/§1.4.

## 7. File access inventory (all through `ResolvePath`)

Recommendation: a core unit `TWXFiles`, listed last in each affected unit's `uses`, that shadows these RTL names with `ResolvePath`-aware versions:
- `FileExists`, `DirectoryExists`, `DeleteFile`, `RenameFile`, `CreateDir`, `RemoveDir`, `FindFirst`
- `AssignFile` (overloads for untyped `File` and `TextFile`)
- `TFileStream`, `TIniFile` (a TWX-compatible INI class, §8.8 of `docs/file-formats.md`)
- `LoadTextFile(List, Name)` for `TStringList.LoadFromFile` (§3b #17)

Call sites then need only a `uses` edit, which keeps the diff minimal. A lint script (`tests/lint_core.py`) fails if a core unit mentions a raw API token without `TWXFiles` after `SysUtils`/`Classes` in `uses`. If you prefer explicit `ResolvePath(...)` calls, the same list is the edit list.

**Core units (non-GUI):**

| Unit | Lines |
|---|---|
| Bubble.pas | 305-315 (`FileName := TWXGUI.ProgramDir + '\' ...`, AssignFile/ReWrite/CloseFile) |
| Database.pas | 362, 365-368, 410, 479, 538, 543 (`TFileStream.Create`), 1133-1155 (`FindFirst('data\*.xdb')`, `AssignFile(F,'data\'+S.Name)`), 1454-1481 (`FileSize`/`BlockRead`). `SetCurrentDir(FProgramDir)` at 362, 538, 1133. |
| Log.pas | 217-244, 251 (`'logs\' + DateToStr(Date) ...`), 282-316, 349, 374 |
| Persistence.pas | 144-157, 237-280 (`TWX2401.dat`) |
| Menu.pas | 1261 (`FindFirst('scripts\*.*')`), 2050-2072, 2136-2170, 2190-2206 (FileExists/DeleteFile), 2229, 2246-2280, 2310-2326; `'data\'` literals at 1975, 2050, 2136, 2190, 2229, 2249, 2256, 2272, 2310 |
| Process.pas | 1272 (`TINIFile.Create(...cfg)`) |
| Script.pas | 400 (`SetCurrentDir`), 527-528 (INI), 615, 621-622 (`mkDir`+`SaveToFile`), 635-638 (`'scripts\'`), 668-681 (INI + `FileExists` + `LoadFromFile`), 1010 (`FCmp.LoadFromFile`); `{GAME}` replacement strips `'data\'` at 615, 676 |
| ScriptCmd.pas | 407, 2133, 2443 (`Copy(x,0,3) <> '..\'`, §8), 409-412 (Erase), 752, 910-938, 976-993, 1094-1112, 2102, 2135, 2375-2384, 2411-2428, 2445, 2455, 2634, 2711, 3186 (`GetCurrentDir + '\twxp.cfg'`), 3358-3374, 3404-3420, 3507-3553, 3607-3648, 3941, 3982, 4041, 4055-4092, 4137-4347 (the `'data\' + Database + '.xdb'` family; `CreateFile` exclusive-open probe at 4171, 4303; `CopyFile` 4091), 4434-4459, 5778 (`DatabaseName + '\'`), 5795-5869 |
| ScriptCmp.pas | 1834-1846, 1857, 1878, 1900-1978, 2004-2103 |
| TCP.pas | 665 (`twxp.cfg`), 1274, 1276 (`scripts\` + `FetchScript`) |
| TWXExport.pas | 221-231, 258-476 |
| Utility.pas | 169, 188, 204, 233, 318 |

**`ExtractFilePath(ParamStr(0))`/`Application.ExeName`:** only in app code (`TWXP.dpr:505`, `TWXProxy.dpr:263`) and `ProgramDir := GetCurrentDir` (`TWXP.dpr:157,399`). Phase 3 decides portable vs XDG layout.

**Others:** `Windows.CreateFile`/`CloseHandle` (ScriptCmd.pas:4171-4178, 4303-4309) is an exclusive-open "is the DB in use" probe, `CopyFile` (4091), `GetFileAttributesEx` (2375).

## 8. Delphi-isms that FPC `{$mode delphi}` rejects or treats differently

| # | Item | Where | Note |
|---|---|---|---|
| 1 | `{$R *.DFM}`, `{$R *.RES}` | forms (§2) | gui, Phase 4 |
| 2 | `Variants`, `WinInet`, `CommCtrl`, `ImgList`, `FileCtrl`, `jpeg`, `comobj` | FormMain etc. | gui only |
| 3 | `asm` block | Utility.pas:479 | §3b #23 |
| 4 | `{$IFDEF RELEASE}` | Menu.pas:1603 | `RELEASE` is never defined by FPC. Same as Delphi. |
| 5 | `Variant`, `absolute`, `OleVariant` | none in core (grep) | |
| 6 | `@@Event` | core.pas:227 | Gone with the event loop |
| 7 | `Integer(P) := ...` l-value cast | Bubble.pas:186-187 | §5 |
| 8 | Writable typed const | ScriptRef.pas:199 | §0.5 |
| 9 | Hidden string temps | ScriptCmp.pas:1913, 1925, 1934 | §0.4 |
| 10 | `Copy(s, 0, 3) <> '..\'` | ScriptCmd.pas:407, 2133, 2443 | Index 0 behaviour differs in FPC vs Delphi (NV). This is the parent-directory safety check; also needs `../`. Add a test. |
| 11 | `with` | Menu.pas (6), ScriptCmd.pas (8, incl. `with (ScriptRef) do` at `:6063,6249`), TCP.pas (4), Log.pas (1), Script.pas (1), ScriptCmp.pas (1) | Field/param shadowing is possible with `with` over objects that have `Name`; compile will show it |
| 12 | `Assigned` | Database (2), Log (3), Menu (7), Script (1), ScriptCmd (1) | Delphi mode OK for objects; for procedural vars `Assigned` is fine too |
| 13 | Default params | ScriptCmd.pas:123 (commented), 134-ish `Precision : Integer = 0`; core.pas:231 | OK |
| 14 | `out` params | none found | |
| 15 | `ExtractStrings` | Utility.pas:511, ScriptCmd.pas:214, 3524, 3552, Script.pas:632, ScriptCmp.pas:1690, 1707, 1724 | Signature matches. `Utility.Split` is called with `Line` possibly empty (§3b #24). |
| 16 | `TStack` | ScriptCmp.pas `IFStack` | Contnrs, same |
| 17 | `GetTickCount` | Log.pas:327 | `SysUtils.GetTickCount` in FPC |
| 18 | `QueryPerformanceCounter/Frequency` | Global.pas:94, ScriptCmd.pas:4388-4389 | `plat/` shim |
| 19 | `Sleep` | Script.pas:1080, TCP.pas:723, 1230 | SysUtils in FPC |
| 20 | `ZeroMemory`/`CopyMemory` | Database.pas:300, 819, 820, 861, 1025, 1032, 1037, 1042, 1412, 1451; Log.pas:329; TWXExport.pas:117, 127, 214 | Replace with `FillChar`/`Move` (or a `plat/` compat) |
| 21 | `OutputDebugString` | Persistence.pas:112, 118; TCP.pas:579, 1122, 1252, 1406, 1505 | `DebugLog(S)` shim |
| 22 | `htonl/ntohl/htons/ntohs` | TWXExport.pas (118-214, 265-469) | `Winsock` becomes FPC `Sockets` |
| 23 | `StrNew/StrDispose/StrLen` | ScriptCmp.pas:1093, 1118-1119, 1213-1214; Menu.pas:1949-2131 | Exist in FPC `SysUtils`/`Strings`; `Strings` unit may be needed (NV) |
| 24 | `SetRoundMode(rmDown)`, `Set8087CW(Default8087CW)` | ScriptCmd.pas:6473, 2503 | **Behavioural.** Global rounding affects `Round()`. SSE vs x87 and aarch64 differ. `Round(StrToFloat(S))` at `:155`; `Trunc(Random(..)+..)` at `:1079`. T6 numeric parity test. |
| 25 | `FloatToText(..., ffFixed, 18, ...)`, `FloatToStrF(..., ffNumber, 19, ..)`, `Format('%n')` | ScriptRef.pas:211; ScriptCmd.pas:774, 783, 786 | FPC digit generation may differ in the last digits. Test. |
| 26 | `UpperCase`/`LowerCase` | ScriptCmp.pas (3), Script.pas (8), Menu.pas (6), ScriptCmd.pas (28) | FPC `UpperCase` is ASCII-only, same as Delphi. `AnsiUpperCase` is not used in core. |
| 27 | `ContainsText` on `#179` | Process.pas:1308 (and Split at `:888`) | Locale-aware compare on a high-bit char; replace with `Pos(#179, Line) > 0`. B. |
| 28 | `AnsiPos` | Process.pas:326, 363, 1017, 1255 | Byte semantic with `{$H+}` AnsiString; OK |
| 29 | Locale-dependent output | `DateToStr`/`TimeToStr`/`DateTimeToStr`: Log.pas:251 (file name, §8.5 of `docs/file-formats.md`), TCP.pas:1256-1333 (in-band messages), Menu.pas:305, 420, 435, 1772, 1799, Process.pas:1200-1250, ScriptCmd.pas:703-707, 795, 903, 1169, 1205, 1652, 4732, 4974, 5352, 5442, 5615 | Pick a fixed `FormatSettings` and record it. `StrToDateTime` (ScriptCmd.pas:501, 640, 645, 804, 1506, 1508) is locale-dependent too. |
| 30 | `Chr`/`Ord`/`Byte(S[I])` on high-bit chars | Process.pas:888, 1308 (`#179`), TCP.pas:40-44, 322-334 (CP437), Utility.pas:88, 130, 134 | Fine as long as no codepage conversion occurs. Add a high-bit round-trip test. |
| 31 | `SetString(S, PChar(Buf), Len)` | ScriptCmp.pas:684, 1841; core.pas:274; Log.pas:147 | Binary-safe with AnsiString. Keep `{$H+}` and avoid `cwstring`/`DefaultSystemCodePage` conversions. |
| 32 | `TStringList.LoadFromFile`/`.Text` | ScriptCmp.pas:1857, 1878, 1848; Script.pas:681; ScriptCmd.pas:2384, 2428, 3637, 5822 | Encoding detection NV (§3b #17). `.Text` getter uses `LineBreak` (`#10` on Linux): only matters if description support is added (`ScriptCmp.pas:1906,1913`; `DescSize` is always 0 in TWXC). |
| 33 | `TIniFile` | Process.pas:1272, Script.pas:527-668, ScriptCmd.pas (many), TCP.pas:665 | FPC `TIniFile` semantics differ from the Windows profile API (§8.8). Shared with bots. |
| 34 | `TModGUI` published props | GUI.pas:68-73 | RTTI/TPF0 order (§8.6 of `docs/file-formats.md`) |
| 35 | `ReportMemoryLeaksOnShutdown := DebugHook <> 0` | TWXP.dpr:155 | app, Phase 3 |
| 36 | `{$HINTS OFF/ON}` | TWXP.dpr:143, 303; ScriptCmd.pas:400+ | Harmless in FPC |
| 37 | `Application.ProcessMessages` | none found in core | |
| 38 | `UpCase(Char)` | ScriptCmp.pas:1756, Menu.pas:2564, 2573, 2599 | ASCII |

## 9. Proposed commit sequence

Subject imperative, at most 50 characters, no issue keys (CLAUDE.md). `git mv` commits contain only moves.

| # | Commit | Files | Check |
|---|---|---|---|
| **S0 moves** | | | |
| 1 | Move core units to core/ | `git mv` Ansi, Utility, Observer, Encryptor, core.pas to `core/Core.pas` (case fix), Persistence, ScriptRef, ScriptCmp, Database, Bubble, Log, Process, Menu, TCP, TWXExport, Script, ScriptCmd, Global, GUI | `git diff -M --stat` shows only renames; `git status` clean |
| 2 | Move GUI units to gui/ | FormMain/Setup/History/About/License (`.pas` + `.dfm`), FormScript | same |
| 3 | Move app sources to apps/ | `TWXC.dpr` to `apps/twxc/twxc.lpr`; `PreComp.dpr` to `apps/precomp/precomp.lpr`; `TWXP.dpr` to `apps/twxproxy/twxproxy.lpr` | same |
| 4 | (optional) Move dead units to legacy/ | Auth, Debug, FormCap*, FormChangeIcon, FormUpgrade, ScriptWindow, TWXProxy.dpr, CapEdit.dpr | same |
| **S1 scaffolding** (disjoint files, parallel) | | | |
| 5 | Add FPC build scaffold | `build.mk`, `Source/TWX27/twx.cfg` (`-Mdelphi`, `-Fu` order with `core` first), `core/twx.inc` | `make build` runs |
| 6 | Add layout assert tests | FPCUnit tests (`SizeOf`/offset, §6) | Fails or passes per unit as they land |
| 7 | Add core lint test | `tests/lint_core.py`: forbidden uses (`Forms, Controls, Dialogs, Graphics, Windows, Messages, ScktComp, ExtCtrls, Menus, StdCtrls, ShellAPI, MMSystem, Registry, Winsock`), raw file API tokens, case-exact `uses` vs file names | Initially red; goes green by S6 |
| **S2 foundation** (new files only; parallel) | | | |
| 8 | Add ResolvePath and file shims | `core/TWXFiles.pas`, test | Unit test: backslash, case-insensitive, leading `\`, create-path |
| 9 | Add platform shims | `plat/TWXPlat.pas` (QPC, DebugLog, `ZeroMemory`/`CopyMemory`, GetTickCount) | compiles on linux, win64 |
| 10 | Add event loop and timer stubs | `core/TWXEvents.pas` (`ITWXEventLoop`, `TTWXTimer`, loud `NotPorted`) | compiles |
| 11 | Add ITWXGUI and TNullGUI | `core/TWXGUIIntf.pas` | compiles |
| **S3 mechanical edits, Track A** (disjoint per unit; parallel workers) | | | |
| 12 | Fix unit name case in uses | Process.pas:35, ScriptCmd.pas:56, Log.pas:113, Database.pas:27 | `lint_core` case rule |
| 13 | Make Encryptor and Utility FPC-clean | Encryptor.pas:170,221; Utility.pas:479 (rdtsc) | `fpc -Mdelphi` compiles both; V11 via PreComp |
| 14 | Cut Windows and VCL uses in Core | core.pas:30-33, 216-229 | compiles |
| 15 | Fix ScriptRef for FPC | ScriptRef.pas:199-211 | compiles |
| 16 | Fix ScriptCmp pointers and temps | ScriptCmp.pas:185, 566-573, 1913-1934 | compiles in lite mode |
| 17 | Cut ScriptCmd table into include | ScriptCmd.pas:6061-6470 to `ScriptTable.inc` | `git diff` shows pure move of 410 lines |
| **S4 behavioural edits, Track A** (sequential) | | | |
| 18 | Route compiler file I/O via TWXFiles | ScriptCmp.pas:1834-2103, Utility.pas:188 | T1 smoke (see below) |
| 19 | Build twxc app and shim | `apps/twxc/twxc.lpr` edits (§3b #1-4), `apps/twxc/ScriptCmd.pas` shim (generated const block) | **Milestone:** `make build` links `twxc`; compile one script |
| 20 | Add T1 compare script | `tests/t1/compare.py` (masks `.cts` bytes 11, 14, 15) | Dry-run oracle: `python3 tests/golden/make_t1_goldens.py out/golden-dryrun` (does not touch `fixtures/golden/`); compare all of the 403 `.ts` in `corpus/`; **gate: 100% identical** |
| **S5 Track B (full core)** (parallel workers by file; see below) | | | |
| 21 | Database + Bubble | pointer casts, `ZeroMemory`/`CopyMemory`, `TWXGUI` forwards | compiles |
| 22 | Log, Process, TWXExport | `TTimer` to `TTWXTimer`, `ContainsText`, `Winsock` to `Sockets`, `MessageDlg` to `ShowMessage` | compiles |
| 23 | Persistence + GUI.pas split | `TModGUI` core (state + backend), forms out | compiles; T4 round-trip |
| 24 | Menu | `Application.Terminate`, uses | compiles |
| 25 | TCP | `TWXNet` stub (loud `NotPorted`) in place of `ScktComp` | compiles (Phase 2 fills) |
| 26 | Script + FormScript split | `IScriptWindow`, `TDelayTimer`, fake-array fix (`:1806-1820`), `PostNotification` | compiles |
| 27 | ScriptCmd body | all the Windows calls (§4a, §5), `CmdSaveHelp` pointer write (`:4459`, decision: preserve or fix), `Sound`, `OpenInstance`, `CloseInstance` | compiles; `NotPorted` entries in `docs/not-ported.md` |
| 28 | Global | `uses` + `Windows` | compiles |
| 29 | Full link | `apps/twxc` without `TWXC_LITE` (optional), `apps/twxpd` stub | gate below |
| **S6 gate** | | | |
| 30 | Phase 1 gate run | | T1 100% on linux-x86_64, win64 cross, macOS CI; T2/T4 on available fixtures; `lint_core` green; layout asserts green; then a fresh verifier subagent |

**Parallel-safe sets** (touch disjoint files):
- Steps 5, 6, 7.
- Steps 8-11, after the S0 moves.
- Steps 12-16: each edits a different unit.
- Steps 21-28 touch different units, once the foundation (8-11) has landed.
- `ScriptCmd.pas` is touched by 12, 17 and 27: serialize those three.
- `Core.pas`/`TWXFiles` should be settled before everyone consumes them.

**Does not parallelise:** 17 before 27, and 18 before 19.

## NV list (needs tests)

- FPC unit-file search order and case (§2).
- Default enum size in delphi mode (§6).
- `TextToFloat` on `$...` names (§3b #20).
- `TStrings.LoadFromFile` encoding and BOM handling (§3b #17).
- `FloatToText` overloads (§3b #9).
- `Copy(s, 0, 3)` (§8 #10).
- `Slice` on dynamic arrays (§5).
- `Process` unit name clash (§0.9).
- `StrNew`/`StrDispose` location (`Strings` unit) in FPC.
- `TStringArray` clash with a `Types`/`SysUtils` name in FPC 3.2.2.
- `{$IF SizeOf(record)}` support.

### Critical Files for Implementation
- /home/mrdon/dev/twxproxy-db/Source/TWX27/ScriptCmp.pas
- /home/mrdon/dev/twxproxy-db/Source/TWX27/ScriptCmd.pas
- /home/mrdon/dev/twxproxy-db/Source/TWX27/Utility.pas
- /home/mrdon/dev/twxproxy-db/Source/TWX27/ScriptRef.pas
- /home/mrdon/dev/twxproxy-db/Source/TWX27/TWXC.dpr
