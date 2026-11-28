# Decisions

Record each decision with date, options considered, choice, and evidence.

- 2026-11-28: The base is TWX 2.7.00 (`upstream/TWX27` tip `e38486e`), ported in place in `Source/TWX27`. This is pending confirmation from the base-version study (2.03 vs 2.05 vs 2.7).
- 2026-11-28: Targets are Linux, macOS and Windows. The GUI is the primary deliverable and headless is secondary. Existing files must be read unchanged. Everything runs in Docker where possible. (Owner)
