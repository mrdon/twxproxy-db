# oracle_probe.ts: test helper staged into the oracle's Scripts dir by tests/harness/oracle_flow.sh.
# Walks setSectorParameter / delete (value "") through six stages, one per "~" typed at the terminal
# (a text-out trigger), so the test can copy the .xdb between stages and check the dynamic records
# (Database.pas SetSectorVar / DeleteSectorVar / AddSectorVar, docs/file-formats.md 1.5, 1.6, V6, V7, V19).
# Not part of any pack. Writes nothing but the database.
setVar $sec CURRENTSECTOR
setVar $stage 0

:loop
add $stage 1
if ($stage > 6)
  echo "*PROBE: done sector=" $sec "*"
  halt
end
echo "*PROBE: ready for stage " $stage " sector=" $sec "*"
setTextOutTrigger go :run "~"
pause

:run
echo "*PROBE: running stage " $stage "*"
if ($stage = 1)
  # three new vars: three 63-byte records (7 envelope + 56) appended in order
  setSectorParameter $sec "P_ONE" "one"
  setSectorParameter $sec "P_TWO" "two"
  setSectorParameter $sec "P_THREE" "three"
  # saveVar writes data\<db>.cfg ([Variables], docs/file-formats.md V18)
  setVar $probe_note "stage one"
  saveVar $probe_note
  saveVar $sec
elseif ($stage = 2)
  # delete a MIDDLE var: its record is flagged InUse=0 and the predecessor relinked
  setSectorParameter $sec "P_TWO" ""
elseif ($stage = 3)
  # a new var of the same record size must reuse the freed slot (file does not grow)
  setSectorParameter $sec "P_FOUR" "four"
elseif ($stage = 4)
  # delete the HEAD var: only Sector.Vars is rewritten; the record stays InUse=1 (docs/file-formats.md 1.5 / V19)
  setSectorParameter $sec "P_ONE" ""
elseif ($stage = 5)
  # a new var after a head delete: the head record was never freed, so the file grows
  setSectorParameter $sec "P_FIVE" "five"
else
  # in-place value rewrite, and a 10-char name with a 40-char value (the limits)
  setSectorParameter $sec "P_THREE" "THREE-UPDATED"
  setSectorParameter $sec "ABCDEFGHIJ" "1234567890123456789012345678901234567890"
end
getSectorParameter $sec "P_THREE" $v3
getSectorParameter $sec "P_FOUR" $v4
getSectorParameter $sec "P_FIVE" $v5
getSectorParameter $sec "P_ONE" $v1
echo "*PROBE: stage " $stage " done: P_ONE=[" $v1 "] P_THREE=[" $v3 "] P_FOUR=[" $v4 "] P_FIVE=[" $v5 "]*"
goto :loop
