# T2: database read

`make test` runs `run_t2.py`, which compares the port's reading of `.xdb` files with an independent reader.

* `apps/twxdump/twxdump.lpr` (`twxdump dump F.xdb`) opens the file through the port's real `Database` unit (`TModDatabase.OpenDataBase`, `LoadSector`, `GetSectorItems`, `ListSectorVars`/`GetSectorVar`, `GetWarpsIn`).
* `xdbdump.py` reads the bytes with stdlib Python (it imports `tests/harness/xdb.py` and does not change it).
* The two outputs must be identical, byte for byte.

## Canonical JSON

The canonical form is `json.dumps(obj, ensure_ascii=True, separators=(',', ':'))` followed by `\n`, with keys in the order below.

```
{"header":{"program","version","sectors","stardock","alpha_centauri","rylos","address","description",
           "server_port","listen_port","login_script","password","login_name","game","icon_file",
           "use_rlogin","use_login","rob_factor","steal_factor","last_port_cim"},
 "sectors":[ for sector 1..N:
   {"index","warp":[6 words as stored],"warps",
    "port":{"name","dead","build_time","class_index","buy_product":[3],"product_percent":[3],
            "product_amount":[3],"update"},
    "navhaz","figs":{"quantity","owner","type"},"mines_armid":{...},"mines_limpet":{...},
    "constellation","beacon","update","anomaly","density","explored",
    "ships_ofs","traders_ofs","planets_ofs","vars_ofs",
    "planets":[{"name"}],"traders":[{"name","ship_type","ship_name","figs"}],
    "ships":[{"name","owner","ship_type","figs"}],"vars":[{"name","value"}],"warps_in":[origins]}]}
```

* **Strings** are ShortString contents: as many bytes as the length byte says, without clamping. This is the FPC/Delphi ShortString to AnsiString conversion. The bytes are decoded as latin-1, so every byte ≥ 0x80 or < 0x20 becomes a `\u00xx` escape (`\n`, `\r`, `\t`, `\b`, `\f` use their short forms). Slack bytes after the length are not dumped.
* **`game`** is the single `Char`.
* **Booleans and enums** (`dead`, `anomaly`, `explored`, `type`, `use_login`, ...) are the raw stored byte.
* **`TDateTime`** is 16 lowercase hex digits of the IEEE-754 bits, little-endian read as a u64. No float formatting is involved.
* **Linked lists** follow `TModDatabase.ReadRecordList`: from the sector's envelope offset, follow the envelope `Next`. The payload is zero-extended to the record size.
* **Sector variables** follow `ListSectorVars` and `GetSectorVar`: at most 64 chain entries, empty names skipped, and the value is the first match from the head.
* **`warps_in`** follows the open-time cache: sectors 1..N, warps up to the first 0, each origin prepended.

## Inputs

Required (committed in git, never skipped; a missing file, or a replay manifest listing fewer than seven, is a failure):

* `fixtures/golden/replay/<session>/expected/test.xdb`, every row of `fixtures/golden/replay/MANIFEST.tsv` that ends in `expected/test.xdb`: seven populated databases written by the original under Wine. Each is dumped by `twxdump` and by `xdbdump.py`; the canonical JSON must be identical. The runner reads whatever is in the tree, so a regenerated session is picked up.

Optional (exist only locally or after the unit tests; each absent one prints a `SKIPPED: T2 ...` line and is named in the summary line):

* `out/t2/oracle/fresh-<N>.xdb`, written by the original. Make it with `tests/t2/make_oracle_xdb.sh [N]` on the host; it needs docker and the oracle image, takes about a minute, and writes under `out/` only. The script records the Setup form values in `fresh-<N>.json`. The runner creates `out/t2/port/fresh-<N>.xdb` with `twxdump create` from the same values, requires the two files to be byte-identical, and dumps both. Any difference is printed as byte ranges. This is the first evidence for T3.
* `test-results/phase0/oracle/xdb/data/*.xdb`, an oracle session database (`make test-oracle`).
* `out/t2/port/port-rich.xdb`, written by the port's Database unit in the FPCUnit tests (they run before T2 in `make test`). It contains ports, ships, traders, planets, sector variables (including the delete-head quirk), and high-bit strings.

The last line says what ran: `T2: PASS (9 dumps compared; fresh-db-vs-oracle SKIPPED: no oracle file)`.

## Strict mode

`run_t2.py --strict` (or `T2_STRICT=1`) makes any skipped optional part a failure. Use it on a machine that has every optional input; `make test` and CI run non-strict, because the Wine oracle image is not available there. The committed databases are required in both modes.
