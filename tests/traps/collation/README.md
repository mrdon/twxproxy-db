# Windows collation: data from a real Windows run

The original is a 32-bit ANSI Delphi 2007 program. Its script `sort` (`TStringList.Sort`) and the
string fallback of `isEqual`/`isNotEqual` (`AnsiSameStr`) call Windows `CompareStringA` with
`LOCALE_USER_DEFAULT`, and `StringReplace(..., rfIgnoreCase)` calls `CharUpperBuffA`. The port
reproduces them in `Source/TWX27/core/TWXCollate.pas`, with weights generated from the data here.
Owner decision (2026-11-28): match Windows exactly, with the weights taken from a real Windows
run. The port pins code page 1252 and en-US on every OS, Windows included.

**These files are test data from a real Windows run. They are not goldens** (`fixtures/golden/` is
untouched). Never edit them by hand; regenerate them with the workflow below.

## How they were produced

* Workflow `.github/workflows/collation.yml` on branch `ci/collation`, run
  <https://github.com/mrdon/twxproxy-db/actions/runs/46215336354> (branch commit `d8be4b3`), both jobs on
  `windows-latest`.
* Runner image `win25-vs2026` version `20261123.321.1`: Windows Server 2025 Datacenter 24H2,
  build 26100.33828.
* `GetACP()` = 1252, `GetOEMCP()` = 437, user default, system default and thread LCID 0x0409,
  user default locale name `en-US`, `LOCALE_IDEFAULTANSICODEPAGE` = 1252, NLS version
  (`GetNLSVersionEx(COMPARE_STRING, "en-US")`) 0x00060502 (`windows/api/info.txt`).
* **api job** (`ci/windows/collation.ps1`): runs in the 32-bit Windows PowerShell (SysWOW64), a
  WOW64 process like the original. It calls `CompareStringA`, `LCMapStringA(LCMAP_SORTKEY)`,
  `CharUpperBuffA`/`CharLowerBuffA` and the other APIs directly through P/Invoke, with
  `LOCALE_USER_DEFAULT`. It does not use .NET's own culture comparison. Inputs are `input/*.txt`
  (from `gen_corpus.py`, copied to the branch as `ci/collation/input`). Outputs, in `windows/api/`:

  | file | contents |
  |---|---|
  | `info.txt`, `summary.txt` | locale, code page, OS, image, counts. CompareStringA agreed with memcmp of the sort keys for every compared pair: 0 disagreements |
  | `bytes.tsv` | per byte: CharUpperBuffA, CharLowerBuffA, CharUpperA, CharLowerA, LCMAP_UPPERCASE/LOWERCASE, IsCharAlphaA/IsCharUpperA, sort keys with flags 0, NORM_IGNORECASE and SORT_STRINGSORT (the `ucs` column is a broken MultiByteToWideChar call: ignore it) |
  | `cmp1-0.txt`, `cmp1-ic.txt` | CompareStringA of every pair of one-byte strings (row a, column b, `<` `=` `>`), flags 0 and NORM_IGNORECASE |
  | `keys.tsv` | sort keys (flags 0, NORM_IGNORECASE) of the 7249 corpus strings (`!`: LCMapStringA gives no key for an empty string) |
  | `keys2.tsv.gz`, `keys3.tsv.gz` | sort keys of every 2-byte string and of every 3-byte string over the 27-byte alphabet in `input/alpha3.txt` |
  | `pairs.tsv` | CompareStringA (flags 0, NORM_IGNORECASE) of 6000 pairs, mostly near misses |
  | `sorts.txt` | the 221 lists of `input/lists.txt` sorted by Delphi 2007's `TStringList.QuickSort` with `CompareStringA(NORM_IGNORECASE)`, i.e. `TStringList.Sort` |
  | `profile.tsv` | which key `GetPrivateProfileStringA` (TIniFile.ReadString) finds for `x`+byte: ASCII letters match case-insensitively, other bytes only exactly; keys holding control bytes are not found |

* **original job** (`ci/windows/run-probes.ps1`): extracts `oracle/TWXP27-2.7.00a.msi`
  (`twxp.exe` md5 `7bd9b86e…`), compiles the probes with the original `twxc.exe`, and runs them in
  the original `twxp.exe` started with a master script (as `../run_probes.sh` does under Wine).
  `windows/probes/` keeps what they wrote (`NAME-out.txt`, `p_coll_ini-dotcfg.txt`, `log.txt`)
  and, in `cts/`, the `.cts` files `twxc.exe` wrote for the small probes.

The probes (`../probes/`, made by `../gen_probes.py`) are:

| probe | site |
|---|---|
| `p_coll_sort` | `sortArray` of the 221 lists (`TStringList.Sort`) |
| `p_coll_eq` | `isEqual`/`isNotEqual` at precision 0 and 3 of the first 2500 pairs (`AnsiSameStr`) |
| `p_coll_ini` | `saveVar`/`loadVar` of names that differ only in case or by ignorable bytes (profile key matching) |
| `p_coll_repl` | `replaceText` around embedded NULs (`StringReplace`/`AnsiPos`) |
| `p_coll_names` | variables and labels whose names hold punctuation and high-bit bytes (`.cts` compared too) |
| `p_collate`, `p_sort` | the older sort and equality probes (also kept with Wine results in `../characterization/` and `../expected/`) |

## The model and the tables

`gen_tables.py` decodes the single-byte sort keys in `bytes.tsv` into per-byte weights and writes
`Source/TWX27/core/TWXCollateTables.inc`. Its docstring explains the sort-key rule. The same rule
reproduces all 184,934 recorded keys of longer strings. `gen_tables.py --check` (part of
`make test`) checks offline that the committed include file is what the data gives, and that the
rule reproduces every recorded key.

## Tests

* `Source/TWX27/tests/TestTWXCollate.pas` compares the Pascal emulation with every record in
  `windows/api`: both 256×256 matrices, every sort key and its order, every pair, every sorted
  list (both through `TTWXStringList` and through `Utility.SortStringsDelphi`), and both case maps.
* `TestScriptTraps.TestProbesAgainstOracle` runs every probe that has output in
  `windows/probes/` in the port's interpreter and compares the files byte for byte.
* `check_cts.py` compiles the probes in `windows/probes/cts/` with the port's `twxc` and compares
  them with the original's, masking header bytes 11, 14 and 15 as T1 does.
* `check_routing.py` checks that every core unit calling one of the replaced RTL routines lists
  `TWXCollate` after `SysUtils`/`StrUtils`/`Classes`.

## Regenerating

1. `python3 tests/traps/collation/gen_corpus.py && python3 tests/traps/gen_probes.py`
2. Copy `input/*.txt` to `ci/collation/input/` and the probes to `ci/collation/probes/` on the
   `ci/collation` branch. Push it, or start the workflow with `workflow_dispatch`.
3. Download the `collation-api` and `collation-probes` artifacts into `windows/api` (gzip
   `keys2.tsv` and `keys3.tsv` with `gzip -9n`) and `windows/probes`. Update the run details
   above, then run `python3 tests/traps/collation/gen_tables.py`.
