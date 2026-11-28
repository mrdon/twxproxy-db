# Decisions

Record each decision with date, options considered, choice, and evidence.

- 2026-11-28: The base is TWX 2.7.00 (`upstream/TWX27` tip `e38486e`), ported in place in `Source/TWX27`. Confirmed by the base-version study (`docs/research/base-version/`).
- 2026-11-28: Targets are Linux, macOS and Windows. The GUI is the primary deliverable and headless is secondary. Existing files must be read unchanged. Everything runs in Docker where possible. (Owner)
- 2026-11-28: The language mode is FPC `{$mode delphi}{$H+}` (AnsiString). The 2.7 binaries are ANSI Delphi 2006/2007 builds, not Unicode.
- OPEN: the oracle binary is v2.6.21a, not 2.7.00 (see port-plan Phase 0).
