# Decisions

Record each decision with date, options considered, choice, and evidence.

- 2026-11-28: The base is TWX 2.7.00 (`upstream/TWX27` tip `e38486e`), ported in place in `Source/TWX27`. Confirmed by the base-version study (`docs/research/base-version/`).
- 2026-11-28: Targets are Linux, macOS and Windows. The GUI is the primary deliverable and headless is secondary. Existing files must be read unchanged. Everything runs in Docker where possible. (Owner)
- 2026-11-28: The language mode is FPC `{$mode delphi}{$H+}` (AnsiString). The 2.7 binaries are ANSI Delphi 2006/2007 builds, not Unicode.
- 2026-11-28: The primary oracle is the official 2.7.00a build (`oracle/TWXP27-2.7.00a.msi`, from upstream `57cdefc`), with 2.6.21a as a cross-check. A Delphi rebuild is not needed (it would cost money); only revisit it with owner approval.
- 2026-11-28: Toolchain pins: Ubuntu 24.04, FPC 3.2.2, Lazarus 4.8.0 (official SourceForge debs, sha256-checked), win64 cross units built from fpc-src. Wine is winehq-stable 10.0 on Debian bookworm with i386 (TWX and TWGS are 32-bit).
- 2026-11-28: Oracle versions confirmed from the running programs' welcome banners: `TWX Proxy Server v2.7.00a (Beta)` (`oracle/TWXP27-2.7.00a.msi`, `twxp.exe` md5 `7bd9b86e…`) and `v2.6.21a (Beta)` (`msi/TWXP27-Pre1.msi`). TWXC prints `v2.7.00` and `v2.6.12`. Both are extracted with `msiextract` because `msiexec` installs both to the same folder. The About box is broken in both (`vversion.dll`).
- 2026-11-28: The oracle database and settings are provisioned by driving the real Setup form with xdotool; no `.xdb` or `.dat` is hand-written. The original never writes `TWX2401.dat` under Wine (access violation in `SaveStateValues` on the GUI module), so program settings are re-applied on each start. Not yet confirmed on real Windows.
- 2026-11-28: TWGS runs unactivated (owner: one user and a small universe are fine for now; the owner has a key if needed). The activation dialog is never touched. Consequence: one connection at a time. Test game: slot A, seed 2002, 1000 sectors, created by BIGBANG through the admin telnet port. See `docker/twgs/README.md`.
- 2026-11-28: All extracted script packs are committed to `corpus/scripts/`, including twxs27 and zedbot220, which carry no licence statement (owner decision; the MSIs are already in the repo).
- 2026-11-28: Work happens directly on `main` with separate commits per part (owner instruction for this run), not on per-phase branches.
