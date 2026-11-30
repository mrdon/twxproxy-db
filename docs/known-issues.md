# Known issues

State as of release 2.7.00a-db.0.1.1 (2026-11-30). Evidence and history are in `docs/status.md`; deliberate differences from the original are in `docs/decisions.md`; unported features are in `docs/not-ported.md`.

## Not yet tested by a person

- **Windows GUI (`twxp.exe`).** Builds, passes unit tests on Windows in CI, and passes recorded and scripted sessions under Wine. It has not been used on a real Windows machine.
- **macOS.** Builds and passes unit tests in CI. No GUI session has been run, and there is no package. Open choices: font, where the `.app` keeps its data, signing and notarisation.
- **Linux desktops.** The GUI has only been run under a virtual display (Xvfb with openbox and a simple tray). KDE, GNOME and others are untried. GNOME without a tray extension has no system tray, so the tray menu cannot be reached there.
- **Long sessions.** No soak run of several hours has been done.

## Differences from the original a user or script can notice

- **Sounds** are not played (`sound` logs a "not ported" line).
- **Random numbers.** `getRnd` does not give the original's sequence for a given start. The original's is not reproducible either.
- **Paths shown on Linux and macOS.** Script names are shown in Windows style without a drive letter (`\home\you\twx\scripts\x.ts`), while file error messages show the native path (`/home/you/twx/scripts/x.ts`).
- **`NUL` as a file name** creates an ordinary file; the original discards writes to it.
- **Writing `a:b.txt`** does not also create an empty `a:` directory, which the original does.
- **Deleting a file whose name is over about 300 characters** does nothing; the original hangs.
- **Bad settings files.** A setting that cannot be read is skipped with a message and the program starts; the original refuses some such files.
- **Unwritable program folder.** The GUI shows one message and exits; the original crashes.
- **Qt file dialogs.** The file type text reads `TW script (*.ts *.cts)`, without the original's comma.
- **Setup on Qt6.** The outer Cancel button is slightly clipped at its right and bottom edges.
- **Mombot 5** needs TWX 3.0 commands and does not run, as on the original 2.7.

## Gaps in what was verified

- **Dialogs not driven by a test:** Play Capture, `.twx` export and import, and the Setup auto-run picker. They use the same path conversion as Load Script, which is tested.
- **Tray tests run on Qt6 only.** GTK2 was run by hand for some cases; the Windows build's tray is untested.
- **One unexplained difference, seen once and not reproduced:** a terminal in "deaf" mode running `pro_ZTM4` got a `Script> ` prompt from the port that the original did not print (`test-results/verifier-3/hand-live/`).
- **Fuzzer.** Fourteen generated scripts differed once and did not differ again when re-run. They follow a script on which the original hangs and restarts; two of them were not individually confirmed to have that cause.
- **Truncated databases.** Both programs read past the end of a cut-off `.xdb`, with different results.
- **Phase 4 gate.** The plan asks for screenshot sets per OS. Only Linux (Qt6, GTK2) and the Windows build under Wine have them.
- **The GUI verification pass** failed once on the Load Script defect fixed in 0.1.1. A second pass has not been run on the fixed tree.

## Live test flakiness (tests, not the port)

The live comparisons run two game sessions against two game servers, which behave randomly. Each case below has failed at least once for a reason traced to the game or the test:

- `trader/1_Trade` (random-walk trading): which ports are met inside the compared window differs per run.
- A timed game event ("You recover N of your turns") arriving while the proxy's Data menu is open leaves a redrawn `Data> ` prompt the comparison does not remove.
- `LATE_PROMPT_SPLIT`, `ALIEN_ONE_SIDED` and `DENSITY_ROW_SPLIT` rules were each proven on one stored capture only.

## Packaging

- The Linux packages bundle the Qt6 binding library and need the system Qt6 libraries.
- Linux GUI data is in `~/.local/share/twxproxy`. Stock scripts are copied there when missing and never overwritten, so script updates in a new release do not replace edited copies.
- No installer for Windows, no `.app` for macOS, no signing.
