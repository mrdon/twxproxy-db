# Script-visible Delphi vs FPC traps

`arith.ts` probes what a script can see of the RTL. It covers:

* integer and fractional arithmetic under `setPrecision`
* `round`, `truncate`, and `Round()` in parameter conversion (`cutText`), before and after a `round` command, because `round` calls `Set8087CW(Default8087CW)`
* values near 2^31 and 2^63
* `isNumber` acceptance, which is `TextToFloat`
* `format` (`NUMBER`, `CURRENCY`, `DATETIMETOSTR`, `STRTODATETIME`)
* `sort`, which is `TStringList.Sort`
* `upperCase`, `lowerCase` and `replaceText` on bytes ≥ 0x80
* the pending I/O error state after a failed `delete`

Each probe writes one `name=value` line to `arith-out.txt`.

* `run_oracle.sh` runs on the host and needs docker and `twx/twx-original`. It compiles `arith.ts` with the original `TWXC.exe` and runs it in the original `TWXP.exe` under Wine. It writes `out/traps/oracle/arith-out.txt` and `arith.cts`, under `out/` only.
* The FPCUnit test `TestScriptTraps.TestArithAgainstOracle` runs the same `arith.cts` in the port's interpreter and compares the results line by line. The file has to exist; when it does not, the test says so and passes.
* Divergences that are known and not yet fixed are listed in that test and printed as `KNOWN DIVERGENCE`. Any other difference fails the test.
* A probe that stops the script in the original sits at the end. Examples are `getScriptVersion` after the failed `delete`, and a multiply whose result is ≥ 2^63.
