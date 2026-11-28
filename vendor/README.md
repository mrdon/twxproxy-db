# vendor/ (gitignored, local only)

Non-redistributable or large binary inputs used to build the Docker test environment.
Nothing here is committed except this file. If you are an agent and something listed is
missing, STOP and ask the owner for it; never download substitutes from random sites.

| Path | What | Used by |
|---|---|---|
| `twgs/TWGS220B.EXE` | Trade Wars 2002 Game Server 2.20b installer (EIS) | `docker/twgs` (fallback install path) |
| `twgs/installed/` | An already-installed TWGS tree (`C:\Program Files\EIS\TWGS`), copied from the owner's Wine prefix | `docker/twgs` (preferred: copy into a fresh Wine prefix) |
| `twgs/twgs-registry.system.reg` | TWGS's `HKLM\Software\Epic Interactive Strategy\...` registry keys (port 23, 16 nodes, games A-Z; note game A is currently marked deleted, so a game must be created) | `docker/twgs` (import with `wine regedit`) |
| (none needed) | The original TWX 2.7 installer is committed upstream at `msi/TWXP27.msi`, plus script packs `msi/TWXScripts.msi`, `Mombot47-Pre1.msi`, `Zedbot220-Pre1.msi` | `docker/twx-original`, corpus extraction |
| `delphi/` | **Needed for the oracle:** a licensed pre-Unicode Delphi (2006/2007 preferred, or 7). Either an installed tree (at least `Bin/dcc32.exe` + `Lib/` with RTL/VCL incl. ScktComp) or the installer plus registration | `docker/delphi-build` |
