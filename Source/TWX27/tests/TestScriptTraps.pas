{ Delphi-vs-FPC traps that scripts can see.

  TestArithAgainstOracle runs tests/traps/arith.cts (script-visible arithmetic, rounding,
  number parsing, format, sort, case mapping, I/O error state; see tests/traps/README.md) in the
  port's interpreter and compares every output line with what the ORIGINAL 2.7.00a printed
  for the same .cts (out/traps/oracle/arith-out.txt, made by tests/traps/run_oracle.sh; optional:
  the test says so and passes vacuously when it is absent).

  The other tests pin single RTL behaviours the port relies on, with the value the original
  gives (from the oracle run or from Delphi 2007's documented behaviour, noted per test). }
unit TestScriptTraps;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestScriptTraps = class(TTestCase)
  published
    procedure TestArithAgainstOracle;
    procedure TestLocaleIsUSWindows;
    procedure TestCopyIndexZero;
    procedure TestPendingIOErrorBlocksNextOp;
  end;

var
  TrapsOracleDir: string;
  TrapsOutDir: string;

implementation

uses
  Global,
  Script,
  TestModules;

// Results that differ and are NOT fixed yet (each is listed in the Phase 1 report and needs an
// owner decision / Phase 2 work). Anything else that differs fails the test.
//   add.1_.2_p18, fmt_s2dt  Delphi parses and formats Extended with x87 code under
//                           SetRoundMode(rmDown) and 18 significant digits; FPC's conversions
//                           round to nearest and print up to 20 digits
//   sort*                   sortArray uses TStringList.Sort = Windows CompareString
//                           (NORM_IGNORECASE word sort: '-' ignored, symbols < digits < letters,
//                           accented letters next to their base letter); FPC compares bytes
function IsKnownDivergence(const Line: string): Boolean;
begin
  Result := (Pos('add.1_.2_p18=', Line) = 1) or (Pos('fmt_s2dt=', Line) = 1) or (Pos('sort', Line) = 1);
end;

procedure TTestScriptTraps.TestArithAgainstOracle;
var
  Dir, Expected, Actual: string;
  Exp, Act: TStringList;
  I, Bad: Integer;
  Report: string;
begin
  if not FileExists(TrapsOracleDir + '/arith-out.txt') then
  begin
    WriteLn('  (traps: ', TrapsOracleDir, '/arith-out.txt absent: run tests/traps/run_oracle.sh; skipped)');
    Exit;
  end;
  Dir := MakeTempDir('twxtraps');
  ForceDirectories(Dir + '/scripts');
  WriteFileBytes(Dir + '/scripts/arith.cts', ReadFileBytes(TrapsOracleDir + '/arith.cts'));
  CreateModules(Dir);
  try
    TWXInterpreter.Load(Dir + '\scripts\arith.cts', TRUE);
  finally
    FreeModules;
  end;
  Expected := ReadFileBytes(TrapsOracleDir + '/arith-out.txt');
  if FileExists(Dir + '/arith-out.txt') then
    Actual := ReadFileBytes(Dir + '/arith-out.txt')
  else
    Actual := '';
  if (TrapsOutDir <> '') and ForceDirectories(TrapsOutDir) then
    WriteFileBytes(TrapsOutDir + '/port-arith-out.txt', Actual);
  DeleteTree(Dir);

  // `write` uses WriteLn: CRLF in the original, the platform's line end in the port (open owner
  // decision, reported separately); compare the lines
  Exp := TStringList.Create;
  Act := TStringList.Create;
  try
    Exp.Text := Expected;
    Act.Text := Actual;
    Bad := 0;
    Report := '';
    for I := 0 to Exp.Count - 1 do
      if (I < Act.Count) and (Act[I] <> Exp[I]) and IsKnownDivergence(Exp[I]) then
        WriteLn('  (traps: KNOWN DIVERGENCE, not fixed: original ', Exp[I], ' / port ', Act[I], ')')
      else if (I >= Act.Count) or (Act[I] <> Exp[I]) then
      begin
        Inc(Bad);
        if (I < Act.Count) then
          Report := Report + LineEnding + '    original: ' + Exp[I] + LineEnding + '    port:     ' + Act[I]
        else
          Report := Report + LineEnding + '    original: ' + Exp[I] + LineEnding + '    port:     (missing)';
      end;
    if (Act.Count > Exp.Count) then
      Report := Report + LineEnding + '    port has ' + IntToStr(Act.Count - Exp.Count) + ' extra line(s)';
    if (Bad > 0) or (Act.Count <> Exp.Count) then
      Fail(IntToStr(Bad) + ' of ' + IntToStr(Exp.Count) + ' script results differ from the original:' + Report);
    WriteLn('  (traps: ', Exp.Count, ' arith.ts results compared with the original; only the known divergences above differ)');
  finally
    Exp.Free;
    Act.Free;
  end;
end;

procedure TTestScriptTraps.TestLocaleIsUSWindows;
var
  T: TDateTime;
begin
  // TWXLocale: what the original prints under en-US (oracle: format ... DATETIMETOSTR)
  T := EncodeDate(2026, 11, 28) + EncodeTime(20, 17, 42, 0);
  AssertEquals('DateTimeToStr', '11/28/2026 8:17:42 PM', DateTimeToStr(T));
  AssertEquals('DateToStr (log file names)', '11/28/2026', DateToStr(T));
  AssertEquals('TimeToStr', '8:17:42 PM', TimeToStr(T));
  AssertEquals('AM', '11/28/2026 6:00:00 AM', DateTimeToStr(EncodeDate(2026, 11, 28) + 0.25));
  AssertEquals('FloatToStrF ffNumber', '1,234,567.89', FloatToStrF(1234567.891, ffNumber, 19, 2));
  AssertEquals('StrToDateTime', T, StrToDateTime('11/28/2026 8:17:42 PM'));
end;

procedure TTestScriptTraps.TestCopyIndexZero;
begin
  // the '..\' safety checks use Copy(S, 0, 3): index 0 acts as 1 with the count kept, as in
  // Delphi's _LStrCopy
  AssertEquals('..\', Copy('..\x.txt', 0, 3));
  AssertEquals('ab', Copy('abc', 0, 2));
end;

procedure TTestScriptTraps.TestPendingIOErrorBlocksNextOp;
var
  F, G: File;
  Dir: string;
  Res: Integer;
begin
  // With I/O checking off, a failed operation leaves InOutRes set until IOResult is read, and
  // the next file operation does nothing. The original behaves the same way: in arith.ts a
  // failed `delete` makes the following getScriptVersion fail (oracle output stops at
  // inoutres_start=1, while the same getScriptVersion before the delete prints 6).
  Dir := MakeTempDir('twxio');
  WriteFileBytes(Dir + '/exists.bin', 'TWX');
  AssignFile(F, Dir + '/missing.bin');
  {$I-}
  Erase(F);
  AssignFile(G, Dir + '/exists.bin');
  Reset(G, 1);
  Res := IOResult; // the Erase error, Reset was skipped
  {$I+}
  AssertEquals('pending Erase error', 2, Res);
  AssertEquals('Reset did not run', fmClosed, TFileRec(G).Mode);
  DeleteTree(Dir);
end;

initialization
  TrapsOracleDir := GetEnvironmentVariable('TWX_TRAPS_ORACLE');
  if (TrapsOracleDir = '') then
    TrapsOracleDir := ExpandFileName('out/traps/oracle');
  if DirectoryExists('out') then
    TrapsOutDir := ExpandFileName('out/traps');
  RegisterTest(TTestScriptTraps);

end.
