# T4 goldens: settings files written by the original TWX Proxy

Created 2026-11-28 with owner approval. Never edit; regenerating needs owner approval.

Every file was written by an unmodified original binary (2.7.00a `TWX2401.dat`, 2.6.21a `TWX27.dat`). They hold test values only (database `test`, default ports).

- `wine/`: written under Wine in the `twx/twx-original` image. A `readback-*` directory holds the file the original wrote again after loading the matching file.
- `windows/`: written on a GitHub `windows-latest` runner (branch `ci/oracle-windows`, run 46197447531). `gen1-*` is the first save; `gen2-*` is the save after a restart that loaded `gen1-*`.

Scenario names: `nodb` = no database open, `dbopen-setup-ok` = saved by Setup OK with a database open, `rich` = external address typed and a script argument, `telnet-*` = exit through the terminal `$` menu, `wmquit-client` = `WM_QUIT` with a terminal connected, `program` = Program tab values changed, `scriptarg` = started with a script argument.

Rule for the port (test T4): load each file, save it, and the bytes must be identical. The format notes are in `docs/file-formats.md` section 4.6.
