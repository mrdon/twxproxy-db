# corpus/

Script corpus for compiler/VM golden tests.

- `scripts/pro211-dist/`: the Pack1/Pack2/Include/Extras scripts shipped with TWX Proxy Pro 2.11 (GPL, from the `xide` remote history).
- `scripts/mombot50/`: Mombot 5.0.1 source from `https://github.com/TW2002/mombot` (GPL-3.0), pinned commit in its `UPSTREAM`; imported by `import-mombot50.sh`. Most of it needs TWX 3.0 commands and is rejected by 2.7 (still valid compiler test rows).
- Also use `Source/TWX27/Scripts/` and the script packs in `msi/*.msi` (on `main`: `TWXS27-Pre1.msi`, `Mombot47-Pre1.msi`, `Zedbot220-Pre1.msi`; `upstream/master:msi/` may have newer packs) (extract them with `msiextract` inside the Docker toolchain, into `corpus/scripts/<pack>/`; check the packs' licensing before committing extracted files).
- Every `.ts` under here gets compiled by the original TWXC (oracle) and the port, and the `.cts` outputs must be byte-identical.
