# tests/golden: oracle outputs ("goldens")

## T1: compiler goldens

Test T1 of `docs/port-plan.md` §7: every `.ts` in the corpus is compiled by the ORIGINAL `TWXC.exe`
(build 2.7.00a, under Wine, image `twx/twx-original`) and later by the port's compiler. The oracle's
outputs are the goldens. They live in `fixtures/golden/t1/` once the owner approves them.

### Generating (owner approval required)

Goldens are sacred (CLAUDE.md rule 2). Never run this against `fixtures/golden/` without the owner's
explicit approval in the conversation:

    make golden OWNER_APPROVED=yes

Dry runs go anywhere else and are free:

    python3 tests/golden/make_t1_goldens.py out/golden-dryrun            # ~30 s wall, 5 containers
    python3 tests/golden/make_t1_goldens.py out/x --build 2.6.21a        # cross-check build

The generator is host-side (stdlib Python plus the `docker` CLI; the compose `runner` has no docker).
It starts one `twxgold-*` container per pack (`docker run --rm`), mounts the corpus read-only and
loops `twxc.exe` inside (`t1_inner.sh`; about 0.1 s per script once Wine is warm). It refuses to reuse
an existing `OUTDIR/t1`, and refuses `fixtures/golden` unless `OWNER_APPROVED=yes`.

### Layout of the output

    t1/MANIFEST.tsv                 one row per source script
    t1/LAYOUT.txt                   build + install layout used per pack
    t1/<pack>/<rel>.cts             oracle output (rel = path inside the pack, `.ts` -> `.cts`)
    t1/<pack>/<rel>.err.txt         raw oracle stdout when the oracle REJECTED the script (CRLF kept)

Packs: `pro211-dist`, `twxp27-2.7.00a`, `twxp27-2.6.21a` (byte-identical tree to 2.7.00a; kept because
the plan lists both), `twxs27`, `source-twx27` (`Source/TWX27/Scripts`). `mombot47` and `zedbot220` have
no sources, so they are not part of T1.

### Compile layout (what "mirrors a real install" means)

TWXC resolves `include "x\y"` only against the process cwd and `<cwd>\scripts\` (`FetchScript`,
`Utility.pas:151`), never against the including script's directory. So every pack is staged as
`/s/scripts/<pack tree>`, cwd `/s`, and compiled with `twxc.exe scripts\<rel>.ts`. Two overlays copy
files up the way an install would (they are the only invented layout, and the port test must repeat them):

- `twxs27`: `SupG/SupGInclude` is also copied to `scripts\SupGInclude`.
- `pro211-dist`: `Extras/XBotCmd.ts` is also copied to `scripts\XBotCmd.ts`.

The staged copy is writable and thrown away, because TWXC writes the `.cts` next to the source and the
corpus is mounted read-only. Any shipped `.cts` next to a script is deleted from the stage before that
script is compiled, so a failing compile can never be mistaken for success.

Quirk: `TWXC.dpr` `StripFileExtension` keeps everything before the FIRST `.`, so `ls_X.010.ts` writes
`ls_X.cts`. The generator copies the output out under the full name `ls_X.010.cts`. The port's test
driver must name the output explicitly instead of relying on that rule.

### MANIFEST.tsv columns

| column | meaning |
|---|---|
| `pack` | pack name |
| `source` | repo-relative path of the `.ts` |
| `source_sha256` | sha256 of the source bytes (detects corpus drift) |
| `role` | `script` or `include-only` |
| `role_reason` | `dir` (path has a directory named `*Include`), `referenced` (another script in the pack names it in an `include "..."`), or `-` |
| `result` | `ok` (a `.cts` was produced) or `fail` (the oracle rejected it; `.err.txt` exists) |
| `cts_sha256`, `cts_size` | of the unmasked golden `.cts` (`-` / `0` for fail) |
| `summary` | ok: `Code Size=.. Lines=.. Definitions=.. Commands=..` from TWXC's output; fail: the error line(s), joined with ` | ` |

`include-only` files are libraries meant to be pulled in with `include`. They are still compiled and
recorded (they compile fine on their own), but they are reported separately from standalone scripts so
a library whose own dependencies are absent from the pack is not counted as a script failure. The role
is informational; the comparison rule below applies to every row.

### Comparison rule

For each manifest row the port's compiler is run with the same layout and compared:

- `result=ok`: the port must succeed and its `.cts` must equal the golden byte for byte after masking
  header offsets 11, 14 and 15 in both files (the `TScriptFileHeader` padding is uninitialised in the
  Delphi writer, `docs/file-formats.md` §2.1). Observed: the padding is a deterministic function of the
  source text (not of path or run); 2.7.00a leaves `(0,0,0)` for 372 files and `(0,97,1)` for 12 others,
  2.6.21a leaves `(0,96,1)` in 98. The port will not reproduce that, hence the mask. Everything else,
  including the version word at offset 12, must match.
- `result=fail`: the port must also reject the script, with the same error text as `.err.txt` after
  stripping `\r` and substituting the stage prefix (`Z:\s\` appears in "Cannot open file" messages).
  Only the error line(s) are compared, not the `Compiling script '...'` banner.
