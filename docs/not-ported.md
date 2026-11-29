# Not ported

One line per `NotPorted(...)` call: name, location, reason, plan.

- `rdtsc`: `core/Utility.pas` `rdtsc` on CPUs other than i386/x86_64 (e.g. macOS arm64). The original is an x86 `rdtsc` instruction; only `ScriptCmd.pas:1659` uses it. Returns 0. Plan: a monotonic high-resolution counter if a script needs it.
- `GUI form (<name>): no forms in headless`: `core/TWXGUIIntf.pas` `TNullGUI.ShowForm`. It covers `TModGUI.ShowForm`, for example the main form after the settings are loaded. Plan: the LCL backend in Phase 4. Headless has no forms by design.
- `GUI tray hint/main form caption`, `GUI tray icon`: `TNullGUI.SetTrayHint` and `TNullGUI.LoadTrayIcon`, called by `Database.OpenDataBase`/`CloseDataBase` through `TModGUI`. Plan: Phase 4 tray (LCL `TTrayIcon`).
- `GUI recording menu check`: `TNullGUI.SetRecording`. The state is kept in `TModGUI`, and only the menu check mark is lost. Plan: Phase 4.
- `GUI history window`: `TNullGUI.AddToHistory`, called by Process for fighter, computer and message history. Plan: Phase 4. Phase 3 may route it to the log.
- `GUI script menu`: `TNullGUI.AddScriptMenu`/`RemoveScriptMenu`, called by Script on load and stop. Plan: Phase 4.
- `MessageDlg with buttons other than OK (headless cannot answer)`: `TNullGUI.MessageDlg`. Every MessageDlg in core is OK-only: Database, Persistence, TCP, TWXExport and ScriptCmd `saveHelp`. Their text goes to stderr and the result is `mrOk`. Plan: the LCL dialog in Phase 4.
- `SetForegroundWindow`: `TNullGUI.BringToFront`, called by `Database.SaveSector` on a bad sector index. Plan: Phase 4.
- `script sound (PlaySound)`: `TNullGUI.PlaySound`, for the script `sound` command. Plan: a small per-OS backend in Phase 4. Headless keeps NotPorted (port-plan Phase 3).
- `script window ...` (display, position, style, font, image, draw, append, clear): `core/TWXGUIIntf.pas` `TScriptWindow` when the backend gives no window. The script `window` commands keep the window's state (name, caption, size, text), but nothing is shown. Plan: LCL script windows in Phase 4. Phase 3 routes them to the menu or log.
- `OPENINSTANCE (starting another proxy instance)`: `core/ScriptCmd.pas` `CmdOpenInstance`. The original did `ShellExecute(twxp.exe <args>)`. Plan: Phase 3/4 starts the port's own executable.
- `TerminateProcess (CLOSEINSTANCE): process N left running`: `plat/TWXPlat.pas` `TerminateProcessID` off Windows. Windows does the original's `OpenProcess`+`TerminateProcess`. The `[Instances]` INI bookkeeping runs everywhere. Plan: decide whether Unix may kill a PID from `twxp.cfg` (owner).
- `exclusive-open probe (no share-mode locks ...)`: `plat/TWXPlat.pas` `FileOpenExclusive` off Windows. It is used by `deleteDatabase`/`resetDatabase`, "open in another instance". Windows does the original's `CreateFile` with share mode 0. Elsewhere the probe only checks that the file opens read/write. Plan: advisory locks (`flock`) taken by the port when it opens a database (Phase 3).
