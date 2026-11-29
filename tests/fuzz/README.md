# Differential script fuzzer

`make fuzz` generates many small random TWX scripts. It runs each one offline in the original TWX Proxy
2.7.00a (Wine, image `twx/twx-original`) and in the port's `twxpd`, then compares what the script can
observe. Any difference is a candidate compatibility bug. It is not part of `make test`.

    make fuzz FUZZ_SEED=1 FUZZ_COUNT=3000 JOBS=6       # needs make build first
    make fuzz FUZZ_COUNT=300 FUZZ_ARGS=--plant          # self-check: a planted difference must be found

Results go to `test-results/fuzz/<run>/` (gitignored):
* `summary.md` and `summary.json`: the rate, statuses, buckets and coverage.
* one `bucket-NN-<signature>/` per bucket, holding:
  * `repro.ts`: the minimised script, with `repro-files/` for its input and include files;
  * `original.ts`: the smallest generated script of the bucket;
  * `oracle.txt`/`port.txt`: the terminal bytes, escaped, the files and the status. The raw bytes are in `*.term`.

Work files are kept in `out/fuzz/<run>/` with `FUZZ_ARGS=--keep-work`.

`findings/*.ts` are the confirmed reproducers of port differences that are still open (class 1
below); `regressions/*.ts` are those of fixed ones, kept to show they stay fixed (both sides must print
the same). In them, `wREPRO` is the script's work directory and `REPRO` is the per-copy key. To run them
3 times on both sides and print both outputs:

    python3 tests/fuzz/fuzz.py --run replay --jobs 2 --replay tests/fuzz/regressions/*.ts
    python3 tests/fuzz/fuzz.py --run replay --jobs 2 --replay tests/fuzz/findings/*.ts

## How it works

* `gen.py`: a seeded grammar (`--seed` and `--count` give the same scripts every time). A script is a
  list of statements (units). After each unit comes an `echo "@<k> " $var ... "*"` trace of the
  variables it touched. A footer dumps every variable. Subroutines, and include lines with their
  include files, come after the footer. The command families are arithmetic and comparison (overflow, division by
  zero, decimals with `setPrecision`, the Delphi FPU's delayed exceptions, non-numbers), strings
  (cut/pad/strip/replace/case/find/length/`format`/`splitText`/`getWord`/`getText`/`cutLengths`, bytes
  128-255 and control bytes, `#nn` character codes), arrays (dynamic, static, 2-D, out of range),
  control flow (if/elseif/else/while, forward goto, branch, gosub/return, labels, a computed goto,
  `labelExists`), includes, deterministic system constants, files in the script's own work directory
  (write, writeEx, read, readToArray, delete, rename, fileExists, getFileList, getDirList,
  makeDir/removeDir, dirExists, a failed delete followed by a write), saveVar/loadVar,
  saveGlobal/loadGlobal/listGlobals/clearGlobals, triggers (delay trigger with `pause`, text triggers,
  killTrigger, `processIn`), dateTimeToStr/Add/Diff on fixed values, `getRnd` with equal or invalid
  bounds, `echo`/`echoEx`/`clientMessage`, sector parameters, and about 6% of scripts with a compile error.
* `exclusions.py`: every command and system constant that is never generated, each with its reason.
  These are interactive, networking, GUI, sound, clock, random, scripts and instances, and databases.
  `fuzz.py` refuses to run if the generator ever emits one.
* `driver.py` runs inside the container: one program session per batch, set up like
  `tests/traps/run_probes.sh` session B (1000-sector database, `tests/traps/term_client.py` connected to
  the listening port). A master script echoes `###B id###`, loads `scripts\id.ts` (the program compiles
  it, so compile errors reach the terminal) and polls until the script has gone. After 2 s it stops it
  and echoes `###TIMEOUT###`. Then it echoes `###E id###`. When the program stops talking for 10 s
  (oracle) or 6 s (port), because of a crash, a hang or an error dialog, the script in progress is
  recorded as `stall`. The program is then restarted with the scripts after it. Each script works
  only in its own directory `w<id>\`. Its saveVar and global names and its include file names carry a
  per-copy key (`@W@`, `@K@`, `@I@` in `gen.py`). This keeps scripts in one session from seeing each
  other, and lets copies and minimised variants run side by side. After each script the master runs
  `round` on a variable. In the original that clears the x87 state (`Set8087CW`), because a pending FPU
  exception left by one script (after a "Division by zero") changed a comparison in the next one.
* `fuzz.py` (host) generates the scripts and runs them in batches. Each batch is one oracle container
  and one port container (`twxfuzz-<run>-<side>-<n>`, no network, memory-capped). Up to `JOBS`
  (at most 6) containers run at once. It compares each script's terminal bytes (its traces,
  run-time and compile error texts with line and cmd numbers, echoes), the files left in its directory,
  and its status. The script's id is normalised to `<S>`. Differences are bucketed by
  `kind:command`, where kind is trace/rterr/compile/text/status/file and command is the unit at the
  first differing line, found from the trace number or the error's line number. The smallest script of each
  bucket is minimised by delta debugging over units, then by flattening blocks and dropping single
  lines and input files. Every candidate runs on both sides, and all candidates of a step run in one
  round. The reproducer is then run in 3 more rounds on each side. It counts as stable only when the
  signature and both sides' bytes repeat 3 of 3.
* Classes in the summary: 2 = the original stalled, or raised an access violation, where the port did
  something sane (a note only); 1 = a candidate port bug, to review.

## Not covered

Interactive commands, menus, `waitFor`, networking and server text (`send`, the server side of triggers,
`setTextOutTrigger`, auto triggers), the GUI and sound, the clock and timers, random values,
other scripts and instances (`load`, `stop`, `call`, events), database management, bot and program
settings, and course plotting on an empty database. Text triggers are only set, killed, and fed through `processIn`;
a trigger that fires inside `processIn` re-enters the script, which makes the original unstable.
Files outside the script's directory, absolute paths, and file names with high-bit bytes
(`tests/traps/filenames/` covers those) are not generated. Neither are scripts longer than about 40
statements, deep nesting (2 levels), or loops with more than a few iterations. Compiled `.cts` loading is
not covered either: every script is loaded as source.
