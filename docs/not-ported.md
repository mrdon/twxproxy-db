# Not ported

One line per `NotPorted(...)` call: name, location, reason, plan.

- `rdtsc`: `core/Utility.pas` `rdtsc` on CPUs other than i386/x86_64 (e.g. macOS arm64). The original is an x86 `rdtsc` instruction; only `ScriptCmd.pas:1659` uses it. Returns 0. Plan: a monotonic high-resolution counter if a script needs it.
- `GUI form (<name>): no forms in headless`: `core/TWXGUIIntf.pas` `TNullGUI.ShowForm`. It covers `TModGUI.ShowForm`, for example the main form after the settings are loaded. Plan: the LCL backend in Phase 4. Headless has no forms by design. GUI build: implemented by `gui/LclGUI.pas` (`TLclGUI`); the line remains for headless.
- `GUI tray hint/main form caption`, `GUI tray icon`: `TNullGUI.SetTrayHint` and `TNullGUI.LoadTrayIcon`, called by `Database.OpenDataBase`/`CloseDataBase` through `TModGUI`. Plan: Phase 4 tray (LCL `TTrayIcon`). GUI build: implemented by `gui/LclGUI.pas` (`TLclGUI`); the line remains for headless.
- `GUI recording menu check`: `TNullGUI.SetRecording`. The state is kept in `TModGUI`, and only the menu check mark is lost. Plan: Phase 4. GUI build: implemented by `gui/LclGUI.pas` (`TLclGUI`); the line remains for headless.
- `GUI history window`: `TNullGUI.AddToHistory`, called by Process for fighter, computer and message history. Plan: Phase 4. Phase 3 may route it to the log. GUI build: implemented by `gui/LclGUI.pas` (`TLclGUI`); the line remains for headless.
- `MessageDlg with buttons other than OK (headless cannot answer)`: `TNullGUI.MessageDlg`. Every MessageDlg in core is OK-only: Database, Persistence, TCP, TWXExport and ScriptCmd `saveHelp`. Their text goes to stderr and the result is `mrOk`. Plan: the LCL dialog in Phase 4. GUI build: implemented by `gui/LclGUI.pas` (`TLclGUI`); the line remains for headless.
- `SetForegroundWindow`: `TNullGUI.BringToFront`, called by `Database.SaveSector` on a bad sector index. Plan: Phase 4. GUI build: implemented by `gui/LclGUI.pas` (`TLclGUI`); the line remains for headless.
- `script sound (PlaySound)`: `TNullGUI.PlaySound`, for the script `sound` command. Plan: a small per-OS backend in Phase 4. Headless keeps NotPorted (port-plan Phase 3).
- `script window ...` (display, position, style, font, image, draw, append, clear): `core/TWXGUIIntf.pas` `TScriptWindow` when the backend gives no window. The script `window` commands keep the window's state (name, caption, size, text), but nothing is shown. Plan: LCL script windows in Phase 4. Phase 3 routes them to the menu or log. GUI build: implemented by `gui/LclGUI.pas` (`TLclGUI`); the line remains for headless.
- `OPENINSTANCE (starting another proxy instance)`: `core/ScriptCmd.pas` `CmdOpenInstance`. The original did `ShellExecute(twxp.exe <args>)`. Plan: Phase 3/4 starts the port's own executable.
- `TerminateProcess (CLOSEINSTANCE): process <pid> left running`: `plat/TWXPlat.pas` `TerminateProcessID` off Windows. Windows does the original's `OpenProcess`+`TerminateProcess`. The `[Instances]` INI bookkeeping runs everywhere. Plan: decide whether Unix may kill a PID from `twxp.cfg` (owner).
- `exclusive-open probe (no share-mode locks ...)`: `plat/TWXPlat.pas` `FileOpenExclusive` off Windows. It is used by `deleteDatabase`/`resetDatabase`, "open in another instance". Windows does the original's `CreateFile` with share mode 0. Elsewhere the probe only checks that the file opens read/write. Plan: advisory locks (`flock`) taken by the port when it opens a database (Phase 3).
- `script sound (PlaySound): no sound backend in the GUI build yet`: `gui/LclGUI.pas` `TLclGUI.PlaySound` (the script `sound` command in the GUI build). Plan: a small per-OS sound backend (Phase 4, later step).
- `update check (WinInet request to twxu.twfm.net)`: `gui/FormMain.pas` `miUpdateCheckClick` (Help > Check for Updates, and the 25-minute `updateTimer`, once a day). The request is not made; the rest of the handler runs as when the original's request failed (nothing shown or written). Plan: owner decision (the service is upstream's; an HTTP client would be new code).
- `Setup tray icon picker (PickIconDlg)`: `gui/FormSetup.pas` `TrayImageClick` off Windows (the shell's icon chooser, `SHELL32` ordinal 62). Windows keeps the original call. Plan: a small LCL chooser over the icons of `twxp.dll` (read with `gui/PEIcons.pas`).
- Forms not in `TWXP.dpr`, left unported (dead code in the GUI program): `FormUpgrade` (registration upgrade, not used), `FormChangeIcon` (commented out in `TWXP.dpr`), `Debug`, `ScriptWindow.pas` (an older script window, superseded by `gui/FormScript.pas`; it has no `.dfm`), `FormCap`/`FormCapFind` (forms of the separate `CapEdit.dpr` capture editor). They stay in `Source/TWX27/` untouched.

## By design in headless

Not `NotPorted`: these have no counterpart without a GUI, nothing is lost, so they are silent no-ops in `TNullGUI` (each carries a `BY DESIGN` comment). The GUI build implements them (`gui/LclGUI.pas`).

- Script menu maintenance: `TNullGUI.AddScriptMenu`/`RemoveScriptMenu` (core/TWXGUIIntf.pas), called by Script on every script load and stop. They keep the main form's per-script menu entries in step with the running scripts; headless has no main menu, and the running scripts are listed and stopped through the `$` menu as in the original.

## Known deviations (no NotPorted call)

- macOS (Cocoa) GUI, first build (`gui/` README, "macOS (Cocoa)"): the status item (the tray icon) is shown only once the program has an icon to show, i.e. after a database is opened, as on Linux/Qt (the original showed the exe's icon from the start). The menu's default item (Connect / Load Script) is not drawn bold (Cocoa has no default menu item). Alt mnemonics (`&Connect`) do not exist: captions show without the underline and there are no Alt+letter shortcuts in Setup, History, About, License. The program directory of the `.app` is the folder that contains it (owner decision pending, see the README). Script `sound` stays `NotPorted`.
