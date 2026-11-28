# TWX Proxy cross-platform port plan (Free Pascal + Lazarus)

Status: ready to execute, written 2026-11-28. Read this file and `CLAUDE.md` before doing anything.

## 1. Goals

1. **Base: TWX Proxy 2.7.00**, which is `Source/TWX27` on `main`. `main` was branched from `upstream/TWX27`, tip `e38486e`. See §3 for the lineage and §4 for why this base.
2. **Primary deliverable: a Lazarus GUI build** that looks and behaves as close to the original Windows app as possible: same forms, menus and tray behavior.
3. **Secondary deliverable: a headless daemon `twxpd`**, where the in-game telnet menu is the only UI. It is built from the same core units.
4. **Runs on three OSes:** Linux x86_64, macOS (arm64 and x86_64) and Windows x64. Every OS gets both the GUI and the headless build.
5. **Hard requirement: file compatibility.** Files produced by Windows TWX must be read and written unchanged. That covers `.xdb` databases, compiled `.cts` scripts, `.ts`/`.inc` sources (including the encrypted Pack2 includes), `.cap` captures, settings files (`TWX2401.dat`, older `TWX27.dat`/`TWX26.dat`/`TWXSetup.dat`) and `.TWX` export files.
6. **Everything reproducible in Docker:**
   - toolchain
   - original-TWX oracle
   - TWGS game server
   - test runner

   The only exception is macOS, which needs a real Mac or a CI runner (see §6).

## 2. Non-goals
- No new features, no refactors for taste, no "modernization". Behavior parity first.
- No rewrite in another language. TWX 3.0 (C#) already exists for people who want that.

## 3. Repo layout and lineage

`main` is a real clone of github.com/TW2002/twxp, with all 244 upstream commits intact.

**Remotes:**
- `upstream` is TW2002/twxp.
  - `upstream/TWX27` is the 2.7 Pascal line.
  - `upstream/master` also carries the C# TWX 3.0 code in `Source/TWX30` and the older 2.6.21 snapshot in `Source/TWX27`.
- `xide` is the owner's import of the original Xide releases: 2.03, 2.03b13, and the Pro 2.10/2.11 side branch. It is read-only reference material, for example for Delphi 7 / ANSI-era semantics.

**Paths:**

| Path | Contents |
|---|---|
| `Source/TWX25`, `Source/TWX26` | Older versions, upstream as-is. Reference only, do not modify. |
| `Source/TWX27` | **The code being ported, in place.** |
| `Source/TWX27/Scripts/` | Small corpus of upstream scripts. |
| `msi/` | Upstream installers. `msi/TWXP27.msi` is the **oracle**. Phase 0 must confirm its version matches `Source/TWX27`; if not, build an oracle another way, e.g. from the matching upstream release. |
| `docs/` | This plan, `file-formats.md`, `decisions.md`, `not-ported.md`, `status.md`. |
| `docker/` | Dockerfiles and compose (§6). |
| `corpus/` | Script corpus for the golden tests. |
| `fixtures/golden/` | Committed oracle outputs. |
| `fixtures/private/` | Gitignored real user files. |
| `vendor/` | Gitignored, non-redistributable inputs (TWGS). See `vendor/README.md`. |

**Port layout (Phase 1 creates it inside `Source/TWX27`):**
- `core/` contains no LCL units.
- `gui/` holds the Lazarus forms.
- `apps/` holds `twxproxy.lpr` (GUI), `twxpd.lpr` (headless) and `twxc.lpr` (compiler).
- `tests/` holds FPCUnit tests.

**Moves:** use `git mv` so blame and history follow the files. Make each move a separate commit with no other changes. That keeps upstream fixes portable.

## 4. Why 2.7.00, and what we know about it
- **Version lineage:** Xide 2.03 → ElderProphet 2.04/2.05 → MicroBlaster 2.06 → 2.6.21 → **2.7.00**, last commit 2024-02. The Pro 2.10/2.11 releases are a 2005 dead-end branch.
- **Community usage:** current community scripts and data files target 2.06/2.07. TWX 3.0 also defines "compatibility" as 2.7 behavior.
- **The base-version study confirmed 2.7.00.** It is the only version that:
  - reads current users' v9 `.xdb` files
  - runs the v2–v6 `.cts` files on disk with the correct ID tables
  - provides what Mombot 4.x and Zedbot 2.5 need (2.06+)

  Full findings, per-version command/sysconst tables and `.cts` scanning tools are in `docs/research/base-version/`. Use 2.05.73 (`Source/TWX25`) and 2.03b13 (remote `xide`) as cleaner references where 2.7 edits look suspect.

**Facts about the 2.7 code:**
- **Compiler: the shipped binaries are ANSI builds** from Delphi 2006/2007 (see the `.bdsproj` files). The `.dproj` is only a later IDE upgrade. `string` = AnsiString, `Char` = 1 byte, and strings are written to files as raw bytes. FPC `{$mode delphi}{$H+}` matches this directly, so there is no Unicode work.
- **Networking:** VCL `ScktComp` (`TServerSocket`/`TClientSocket`, `TCP.pas:32`); ICS is commented out. Neither exists in FPC.
- **Event model:** single-threaded and event-driven.
  - Notifications go through `PostMessage(WM_USER)` and are dispatched from `Application.OnMessage`.
  - There are about 6 `TTimer` uses, including per-trigger script delay timers.
- **64-bit:** about 35 `Integer(Pointer)` casts, mostly in Database, Bubble and Script. The warp cache does `*4` pointer math. **This breaks on 64-bit.**
- **Core/GUI coupling:**
  - The unit chain `Global` → `GUI` → all forms drags the GUI into every core unit.
  - About 13 `TWXGUI.*` calls and several `MessageDlg`/`ShowMessage` calls sit inside core units.
  - The script `window` command creates a `TForm`.
- **Windows-only APIs:**
  - tray icon (Shell_NotifyIcon), `ShellExecute`, `SetForegroundWindow`
  - `PlaySound` (script `sound` command), `GetTickCount`
  - VERSIONINFO, the registry (only in the Auth module)
  - in total, 23 units use `Windows`
- **On-disk records:**
  - They use `ShortString` (`string[40]`) and are not packed.
  - They are written raw with `BlockWrite` at `Index*SizeOf(TSector)+SizeOf(TDataHeader)`.
  - The layout depends on alignment (`$A`) and enum-size (`$Z`) settings, and there are hard-coded field offsets (e.g. `Pointer(Integer(SectorVar)+10)`).
- **Paths:**
  - Backslashes are hard-coded in about 30 places.
  - Scripts include each other with backslashes and mismatched case, e.g. `include "include\playerInfo"` for the file `PlayerInfo.ts`.
- **Tests:** none.
- **More 64-bit hazards:** `Script.pas:1807` fakes a dynamic array length via `Dec(PLongint(Ptr))`. FPC stores the length as a SizeInt at a different offset, so replace this with an explicit count.
- **File formats the port must handle:**
  - `.xdb` v9 only (strict equality check, `Database.pas:395`). Optionally add read-only import of v7/v8.
  - `.cts` v2–v6. Freeze 2.7's command and sysconst ID tables exactly, including the duplicate `SECTOR.ANOMOLY`/`ANOMALY` entries.
  - Settings file is `TWX2401.dat` (2.7 GUI build). Also read `TWX27.dat`, `TWX26.dat` and legacy `TWXSetup.dat`.
- **Windows-only extras in 2.7:** `OPENINSTANCE` uses ShellExecute of `twxp.exe` (`ScriptCmd.pas:3918`); there are also `TWXP.dll`, FindWindow/SendMessage remnants, `OutputDebugString`, the icon chooser and the update checker.
- **Known upstream bugs:** #58, #60, #61 and #33 at github.com/TW2002/twxp/issues. Preserve the behavior unless the owner decides otherwise.

## 5. Lessons from the failed Aug 2025 attempt (owner's `~/dev/twxp`, branch `lazarus-spike`)

That attempt's docs declared phases 1–3 "100% complete, 47 tests passing". It never started; its final build fails with `Can't find unit DataBase used by Bubble`.

| What went wrong | Rule here |
|---|---|
| Phases marked done because the agent said so | A phase is done only when its **gate command passes in Docker**, and an **independent verifier subagent** confirms it (§8) |
| Tests covered the new abstractions, not parity with the original | Tests compare against **oracle outputs** produced by the original Windows TWX |
| `LazarusCompat.pas` stubbed Win32 calls as silent no-ops | No silent stubs. Unported code calls `NotPorted('name')`, which logs loudly, and gets an entry in `docs/not-ported.md` |
| Copied the code into a new tree, with big rewrites and `.backup` files | Port in place, with small mechanical commits; no `.backup`/`.old` files ever |
| Vendored Synapse and added threads | Keep the original single-threaded event model (lNet) |
| Case-sensitive unit names broke Linux | Build on Linux (case-sensitive) from the first commit; unit names must match file names exactly |

Mine the old attempt only as reference (its `.lfm` conversions and `docs/lazarus-*.md`), never as a base. `~/dev/twist` (a Go reimplementation) has useful parser test ideas and a TWX gap analysis.

## 6. Environment: everything in Docker

All images are defined in `docker/`. `docker compose` (file `docker/compose.yaml`) ties them together on a private network. Host requirements: Docker only.

| Image / service | Contents | Purpose |
|---|---|---|
| `toolchain` | Ubuntu LTS + FPC 3.2.2 + Lazarus 4.x (pin exact versions), win64 cross-compiler, `xvfb`, `msitools`, Python 3 + pytest + pexpect | Build the Linux and win64 binaries, run unit tests, extract MSIs |
| `wine-base` | Wine (pinned) + Xvfb + xdotool, a 64-bit prefix with common fonts | Base for the two Windows-app images |
| `delphi-build` | `wine-base` + the owner-supplied pre-Unicode Delphi command-line compiler (`vendor/delphi/`) | Builds the **2.7.00 oracle** from unmodified `Source/TWX27` |
| `twx-original` | `wine-base` + the 2.7.00 oracle built by `delphi-build`, plus the shipped 2.6.21a (`msi/TWXP27.msi` / `Source/Installer`) | **Oracles.** Each provides `TWXC.exe` (CLI compiler) and `TWXP.exe` (GUI under Xvfb, listening for terminals). |
| `twgs` | `wine-base` + TWGS from `vendor/twgs/installed` + `vendor/twgs/twgs-registry.system.reg` imported with `wine regedit`, running `twgsserv.exe` | **Real game server** on port 23 in the compose network |
| `twx-port` | Runtime image with the built `twxpd` | System under test (headless) |
| `twx-port-gui` | Runtime image with the built Lazarus GUI under Xvfb, plus a VNC/screenshot helper | System under test (GUI) |
| `runner` | `toolchain` (or slim Python) + test harness | Drives telnet sessions, compares transcripts and DB dumps, writes `test-results/` |

**Making TWGS headless and deterministic** (part of Phase 0):
- Find out how to run `twgsserv.exe` non-interactively. TWGS also has an admin port; document it.
- Create a test game (or several) with a small, fixed universe through TWGS's own tools, BIGBANG under Wine. Note that game A in the copied registry is currently marked deleted.
- Snapshot the configured game directory into a Docker volume or image layer, so **every test run starts from identical server state**. Write a `reset-twgs` make target.
- Script the account creation and login sequence once, as a reusable harness helper.
- Game play involves randomness and time, so live-server comparisons check **structure**: the DB dump after a session, menu outputs, script variables. **Byte-exact** comparisons use deterministic capture replay through a fake server (§7).

**Windows builds:**
- Cross-compile win64 in the `toolchain` image.
- Smoke-test them under Wine in Docker, then for real on a GitHub Actions `windows-latest` runner.
- On Windows, the port and the original can be compared side by side on the same data dir.

**macOS** can't run in Docker. Build and test on a GitHub Actions `macos-latest` (arm64) runner, plus `macos-13` for x86_64 if still available, or on the owner's Mac. The `runner` harness must be runnable natively there without Docker (TWGS stays in Docker on Linux, or tests use capture replay).

**CI:** GitHub Actions.
- Linux: the Docker compose stack.
- Windows and macOS: native runners using the same test harness.

**Make targets** (all wrap Docker): `make build`, `make test`, `make golden` (owner approval only), `make up` / `make down` (compose stack), `make reset-twgs`, `make verify-headless`, `make verify-gui`.

## 7. Compatibility test strategy

**Oracle:** the original TWX 2.7 under Wine in Docker. Cross-check file formats with TWX 3.0's C# readers (`upstream/master:Source/TWX30`). jmslagle/TWXProxy (Python) claims an `.xdb` port; that claim is unverified.

| # | Test | Method | Pass criterion |
|---|---|---|---|
| T1 | Compiler | Compile every `.ts` in `corpus/` with oracle TWXC and with port TWXC | `.cts` byte-identical, 100% |
| T2 | DB read | Open every `.xdb` (fixtures/private + oracle-generated) and dump it to canonical JSON | Dump identical to the oracle-side dump |
| T3 | DB write | Replay a `.cap` through the parser into a fresh `.xdb` (oracle vs port) | Byte-identical `.xdb` |
| T4 | Setup | Load the settings file (`TWX2401.dat`, plus older `TWX27.dat`, `TWX26.dat`, `TWXSetup.dat`), save it, reload it | Round-trip identical; the original reads the port's output |
| T5 | Proxy/telnet | Fake game server replays a capture; a terminal connects through the proxy | Byte streams both directions identical to the oracle run |
| T6 | VM | Scripts run against capture replay (deterministic) | Bytes sent, echo output and final variable dump identical to the oracle |
| T7 | Live | Scripted sessions against dockerized TWGS through oracle and port (identical reset state) | Structural equivalence: DB dump, menu outputs, script results |
| T8 | GUI | Screenshot checklist per form per OS versus the original under Wine/Windows | Owner sign-off; automated: every menu item/action reachable |

All of these run identically on Linux, Windows and macOS (TWGS-dependent ones only where Docker is available).

## 8. Agent execution model (for the orchestrating agent)

**Orchestrator:** you, the top-level agent. You own the plan, branch and commits, and work through the phases in order.

**Worker subagents** do bounded implementation tasks, e.g. "convert the casts in Database.pas", "port TCP.pas to TWXNet". Give each one:
- the exact files
- the rules from `CLAUDE.md`
- the gate it must make pass

Run independent workers in parallel only on disjoint files.

**Verifier subagents** are mandatory at the end of every phase, and after any task that claims runtime behavior works.
- They start fresh. Give them only:
  - this repo
  - the phase's gate and checklist
  - the instruction "try to prove it does not work"

  Do **not** give them your conclusions.
- They must actually **run** things:
  1. Build in Docker.
  2. `make up`.
  3. Start the headless `twxpd` (or GUI under Xvfb).
  4. Connect a terminal (pexpect/telnet in `runner`, or `tmux` + `telnet`).
  5. Log in to the dockerized TWGS through the proxy.
  6. Use the `$` menu, load and run real scripts.
  7. Compare against the same steps through the oracle.
- They report with evidence: commands run, transcript excerpts, diff output, and the paths of saved artifacts under `test-results/`.
- They never edit source or goldens.
- If a verifier finds a failure, fix it and run a **new** verifier. Don't argue with the report.

**Status:** keep `docs/status.md` current.
- Per phase: gate command, last verifier run (date, result, artifact path), open issues.
- "Done" may only be written next to a passing gate plus a passing verifier report.

**Stopping and asking the owner:** stop when blocked on missing vendor files, TWGS licensing or registration prompts, any need to regenerate goldens, or any decision recorded as owner-only.

## 9. Phases

Each phase ends with a **gate**, a command whose expected output proves the phase is done, followed by a verifier run.

### Phase 0: Environment, oracle, TWGS
- Build the `toolchain`, `wine-base`, `delphi-build`, `twx-original` and `twgs` images and `docker/compose.yaml`.
- **Build a 2.7.00 oracle from the unmodified source with a period Delphi compiler under Wine** (owner decision, 2026-11-28). The only shipped binary, `Source/Installer/TWXP27/TWXP27/TWXP.exe`, reports **v2.6.21a**, not 2.7.00.
  1. **Get a compiler.** It must be a **pre-Unicode** Delphi: 2006/2007 (what the `.bdsproj` files target), or Turbo Delphi 2006 / Delphi 7 if the code compiles with it (TTrayIcon needs 2006+ unless shimmed). Delphi 2009+ / Community Edition is **not** acceptable, because it builds Unicode and changes behavior.
     - The owner supplies the licensed compiler in `vendor/delphi/`: an installed tree, or the installer plus the registration.
     - Only the command-line compiler (`dcc32.exe` + RTL/VCL `.dcu`/`.pas` + `ScktComp`) is needed, not the IDE.
     - **If `vendor/delphi/` is missing, stop and ask.** Never fetch Delphi from unofficial sources.
  2. **Build the `delphi-build` image** (FROM `wine-base`). It runs `dcc32` on `Source/TWX27/TWXP.dpr` and `TWXC.dpr`, using the compiler switches from the `.cfg`/`.bdsproj` files (`$A`, `$Z`, `$H`, defines). Source changes are not allowed; if something won't compile, record why and ask. Upstream `TWXP.dll` and resources come as-is.
  3. **Validate the toolchain before trusting it.** Build the **2.6.21** source (`upstream/master:Source/TWX27`) with the same compiler and compare it with the shipped 2.6.21a `TWXP.exe`/`TWXC.exe`:
     - the corpus must compile to identical `.cts`
     - a capture replay must produce an identical `.xdb`
     - sessions must produce identical transcripts

     Any difference means the compiler or switches are wrong. Fix that first.
  4. **Results:** the `twx-original` image ships **both** oracles. The built **2.7.00 is the primary oracle**, and the shipped **2.6.21a is a cross-check** for everything they share. Record the compiler version, switches and the validation results in `docs/decisions.md`.

  **Fallback** (only with owner OK): use 2.6.21a as the oracle, and cover the 2.7-only commands with tests derived from the source and the wiki.
- Get a TWGS test game running and reachable from `runner`. Write the login helper and `make reset-twgs`.
- Prove the full **oracle path** end to end: `runner` → oracle TWXProxy (Wine) → TWGS. That means: log in, `$` menu, run a Pack1 script, export the DB.
- Measure persisted record layouts (sizes and field offsets for `.xdb`, the `.cts` header and `TWXSetup.dat`). Cross-check against TWX 3.0's C# readers, and write `docs/file-formats.md`.
- Generate the first goldens: T1 `.cts` for the corpus, and T3/T5/T6 transcripts from captures recorded through the oracle. These need owner approval, so ask.
- Extract the `msi/` script packs into `corpus/`.
- **Gate:** `make up && make test-oracle` passes; goldens committed; verifier reproduces an oracle session against TWGS from scratch on a clean checkout.

### Phase 1: Core compiles under FPC, no LCL
- Restructure with `git mv` into `core/`, `gui/` and `apps/`. Add `ITWXGUI` (the old `TModGUI` becomes an interface, with `TNullGUI` for headless and tests). Remove `Windows`, `Forms` and `Dialogs` from core, and stub the Auth module with `NotPorted`.
- **Language mode is `{$mode delphi}{$H+}`.** `string` = AnsiString and `Char` = 1 byte, which matches the ANSI original. Make sure FPC never applies codepage conversion to protocol or file strings: set `DefaultSystemCodePage` to CP_NONE/raw, or use RawByteString where it matters. Test this with high-bit/CP437 bytes.
- Use `{$PACKRECORDS}`/`{$PACKENUM}` as measured in Phase 0, plus compile-time `SizeOf`/offset asserts for every persisted record.
- Fix the 64-bit pointer issues with `PtrUInt`/`PtrInt`.
- Add `ResolvePath()`: normalize `\` to `/` and resolve each segment case-insensitively. Route all file access in core through it, and add a test that fails if core calls raw file APIs.
- **Gate:** `apps/twxc` builds for linux-x86_64, win64 (cross) and macOS (CI); T1 passes 100% on each; T2/T4 pass on all available fixtures.

### Phase 2: Event loop, timers, networking
- Add `TWXNet`, a small listen/accept/connect/send/recv-event/close interface implemented on **lNet**. lNet uses epoll on Linux, kqueue on macOS and select on Windows, and has an LCL eventer for the GUI build.
- Port `TCP.pas` with all of its behavior: telnet IAC handling, 1 ms output buffering, reconnect, multiple terminal clients.
- Add `ITWXEventLoop` with post-async and timers. In the GUI build it maps to `Application.QueueAsyncCall` + `TTimer`; in headless, to an own FIFO queue plus a timer heap in the lNet loop. Replace every `PostMessage(WM_USER)` and `TTimer` in core with it, keeping FIFO ordering and single-threaded execution.
- **Gate:** T3, T5 and T6 pass in Docker; win64 passes them under Wine.

### Phase 3: Headless runtime `twxpd`
- Config/data dir that defaults to a portable "next to the binary" layout identical to the original, with XDG / Application Support as an option.
- Logging to stdout/file, clean shutdown on signals, the `$` telnet menu as the full UI.
- Script `window` routes to the menu/log. Script `sound` is `NotPorted` in headless.
- **Gate:** T7 passes against dockerized TWGS (Pack1/Pack2 scripts, plus Mombot/Zedbot startup). A verifier subagent plays a scripted session through `twxpd` and the oracle and reports structural equivalence.

### Phase 4: Lazarus GUI (primary user-facing deliverable)
- Convert every `.dfm` with the Lazarus converter, then fix the forms by hand to match the original's layout, fonts and anchors.
- Implement `TLclGUI`:
  - LCL `TTrayIcon` for the tray
  - `OpenDocument`/`OpenURL` instead of `ShellExecute`
  - script windows as LCL forms
  - `sound` through a small per-OS backend
  - version info via FPC's `fileinfo` unit
- Widgetsets:
  - **win32** on Windows (closest to the original)
  - **cocoa** on macOS (the least mature, so budget extra time; the tray becomes a status item, the app menu follows Cocoa conventions)
  - **qt6 or gtk2** on Linux (choose from screenshots and record the choice in `docs/decisions.md`)
- **Gate:** T1–T7 pass with the GUI build; T8 screenshot sets per OS are produced in `test-results/` for owner sign-off. A verifier drives the GUI under Xvfb (xdotool) to connect, run a script and view history.

### Phase 5: Packaging and hardening
- **Linux:** AppImage and/or `.deb`, a `.desktop` file, a systemd user unit for `twxpd`.
- **macOS:** `.app` + `.dmg`, a launchd plist. Signing and notarization need the owner's Apple Developer ID; ship unsigned until then.
- **Windows:** a portable zip that drops in as a replacement for the original, plus an optional installer.
- **Hardening:** a soak test (hours against TWGS), parser fuzzing with captures, `heaptrc` leak check.
- **Gate:** fresh installs on all three OSes open a Windows data dir copied over unchanged; the soak test is clean.

**Rough effort:** 9–13 human-weeks. Phases 1–2 carry the most technical risk; the macOS GUI and packaging carry the most platform risk.

## 10. Top risks
1. **Oracle fidelity.** A self-built 2.7.00 is only trustworthy if the compiler and switches match the original's. Covered by validating the toolchain against the shipped 2.6.21a in Phase 0. Delphi under Wine may also need fiddling; dcc32 itself usually works. Also watch FPC codepage conversion silently mangling CP437/high-bit bytes; covered by the Phase 1 raw-string tests.
2. **Record layout drift.** Covered by layout asserts plus byte-exact goldens.
3. **Telnet/buffering/timing parity.** Covered by T5/T6 byte comparisons.
4. **Re-entrancy and ordering** assumptions from the Windows message pump. Covered by keeping single-threaded FIFO ordering.
5. **Case-insensitive paths** failing silently. Covered by `ResolvePath` everywhere and the raw-file-API lint test.
6. **TWXSetup.dat** is a Delphi component stream; FPC's reader is mostly compatible. T4 runs early.
7. **TWGS under Wine in Docker.** It may need GUI interaction or registration. Phase 0 de-risks this first; fall back to capture replay if blocked, and ask the owner.
8. **Script ID tables.** Any drift in command or sysconst ordering silently breaks shipped `.cts` files. Freeze the tables and run `tools/ctsscan.py`-based tests over every shipped `.cts` (Mombot, Zedbot, TWXS27).

## 11. Open questions for the owner
- Which real data files (`.xdb`, `TWXSetup.dat`, captures) can go in `fixtures/private/`?
- Is there an Apple Developer ID for signing?
- Should this be offered upstream to TW2002/twxp once it works?
