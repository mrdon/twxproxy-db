# oracle/

Original Windows builds of TWX Proxy, used as the comparison baseline for the port. They run under Wine in Docker.

| File | Version | Provenance |
|---|---|---|
| `TWXP27-2.7.00a.msi` | TWXP.exe **v2.7.00a**, TWXC.exe 2.7.00 | `upstream/master:msi/TWXP27.msi`, added in upstream commit `57cdefc` (MicroBlaster, 2024-02-10), 5 days after the last `Source/TWX27` commit `e38486e`. The extracted `TWXP.exe` md5 is `7bd9b86e37974398658a0231f117e500` (same as `upstream/master:Source/Installer/TWXP27/TWXP27/TWXP.exe`). It contains every command name registered in `Source/TWX27/ScriptCmd.pas`. |
| `../msi/TWXP27-Pre1.msi` (on `main`) | TWXP.exe v2.6.21a | Upstream Dec 2022 "Pre1" installer. Same `.xdb` v9 / `.cts` v6 formats; use it as a cross-check only |

**Caveat:** nobody can prove that 2.7.00a was built from exactly `e38486e`; it might include uncommitted changes. When the port differs from the oracle, check whether the source explains the oracle's behavior before "fixing" the port. Record any such case in `docs/decisions.md`.
