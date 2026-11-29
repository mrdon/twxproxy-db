{ Delphi-vs-FPC traps that scripts can see.

  TestArithAgainstOracle runs tests/traps/arith.cts (script-visible arithmetic, rounding,
  number parsing, format, sort, case mapping, I/O error state; see tests/traps/README.md) in the
  port's interpreter and compares every output line with what the ORIGINAL 2.7.00a printed
  for the same .cts (out/traps/oracle/arith-out.txt, made by tests/traps/run_oracle.sh; optional:
  the test says so and passes vacuously when it is absent).

  TestProbesAgainstOracle runs every probe script tests/traps/probes/NAME.ts that has an
  expectation tests/traps/expected/NAME-out.txt (what the ORIGINAL wrote for it, made by
  tests/traps/run_probes.sh --save; committed; h_* probes run with a 1000-sector database), or tests/traps/collation/windows/probes/NAME-out.txt
  (what the ORIGINAL wrote on native Windows: tests/traps/collation/README.md), in the port's
  interpreter and compares, byte for
  byte, NAME-out.txt and every other NAME-*.txt file the original wrote for it. TWX_PROBES="a b" also runs probes without an expectation (output
  saved under out/traps/port/ only), for working on new probes.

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
    procedure TestProbesAgainstOracle;
    procedure TestLocaleIsUSWindows;
    procedure TestCopyIndexZero;
    procedure TestPendingIOErrorBlocksNextOp;
  end;

var
  TrapsOracleDir: string;
  TrapsOutDir: string;
  TrapsDir: string;

implementation

uses
  Global,
  Script,
  Database,
  TestModules;

// Results that differ and are NOT fixed yet. Anything else that differs fails the test. None
// left: add.1_.2_p18 and fmt_s2dt were fixed by TWXExtended (the software x87), sort* by
// TWXCollate (Windows CompareString word sort, tests/traps/collation).
function IsKnownDivergence(const Line: string): Boolean;
begin
  Result := FALSE;
end;

// Probe result files that differ from the original and are NOT fixed yet (reported, not failed; a
// listed file that becomes identical fails the test: remove it from the list). Each has its reason.
function KnownProbeDivergence(const FileName: string): string;
begin
  Result := '';
end;

// Probes for which the port raises an exception out of the interpreter where the original stops the
// script with "Unknown script run-time error" (reported, not failed). None left: h_globarr (the
// original's double free of a shared array list) is a deliberate deviation now (DeliberateDeviation).
function KnownProbeCrash(const Name: string): string;
begin
  Result := '';
end;

// Oracle result files the port deliberately does NOT reproduce (owner decisions). The port's output
// is compared with the PORT-DEFINED expectation of the same name in port-defined/ instead; the
// oracle file stays as documentation of what the original does, and must still be a prefix of the
// port's output (the original stopped where the port goes on).
function DeliberateDeviation(const ExpDir, FileName: string): string;
begin
  Result := '';
  if (ExpDir = 'expected') and (FileName = 'h_globarr-out.txt') then
    Result := 'owner decision 2026-11-29: array globals work in the port; the original double-frees the shared '
      + 'array list and stops at C2 (oracle-terminal/h_globarr.term); port expectation: port-defined/h_globarr-out.txt';
end;

// On Windows each drive keeps a current directory: after a script ran in a temporary program
// directory that is then deleted, the temp drive's one is gone, and FPC's ForceDirectories (which
// checks DirectoryExists('C:')) fails for every later temporary directory. Point it back at the
// temp root.
procedure ResetDriveDir;
var
  Cwd: string;
begin
  Cwd := GetCurrentDir;
  SetCurrentDir(GetTempDir(FALSE));
  SetCurrentDir(Cwd);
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
    WriteLn('  SKIPPED: traps arith.ts oracle comparison (tests/traps/run_oracle.sh, needs the oracle image): absent ', TrapsOracleDir, '/arith-out.txt');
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
    IOResult; // the script's failed `delete` left an I/O error pending (see RunProbe)
    ResetDriveDir;
  end;
  Expected := ReadFileBytes(TrapsOracleDir + '/arith-out.txt');
  if FileExists(Dir + '/arith-out.txt') then
    Actual := ReadFileBytes(Dir + '/arith-out.txt')
  else
    Actual := '';
  if (TrapsOutDir <> '') and ForceDirectories(TrapsOutDir) then
    WriteFileBytes(TrapsOutDir + '/port-arith-out.txt', Actual);
  DeleteTree(Dir);

  // `write` ends lines with CRLF in both (TWXFiles.UseCRLF); compared line by line here, byte
  // for byte by the probes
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

// Run probes/Name.ts in a fresh program directory (probes/*.ts in scripts\, probes/data/* in the
// program directory). Returns that directory (the caller deletes it); every Name-*.txt the probe
// wrote, except its Name-in-*.txt inputs, is also copied to out/traps/port/.
function RunProbe(const Name: string): string;
var
  Dir: string;
  SR: TSearchRec;
  Head: PDataHeader;
begin
  Dir := MakeTempDir('twxprobe');
  ForceDirectories(Dir + '/scripts');
  // every probe source goes to scripts\ (a probe may `load` a sub-script), as run_probes.sh does
  if SysUtils.FindFirst(TrapsDir + '/probes/*.ts', faAnyFile, SR) = 0 then
  try
    repeat
      WriteFileBytes(Dir + '/scripts/' + SR.Name, ReadFileBytes(TrapsDir + '/probes/' + SR.Name));
    until SysUtils.FindNext(SR) <> 0;
  finally
    SysUtils.FindClose(SR);
  end;
  if SysUtils.FindFirst(TrapsDir + '/probes/data/*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Attr and faDirectory) = 0 then
        WriteFileBytes(Dir + '/' + SR.Name, ReadFileBytes(TrapsDir + '/probes/data/' + SR.Name));
    until SysUtils.FindNext(SR) <> 0;
  finally
    SysUtils.FindClose(SR);
  end;
  CreateModules(Dir);
  try
    if (Copy(Name, 1, 2) = 'h_') then
    begin
      // h_* probes run in the original with a 1000-sector database (twxdump create, as the original's
      // Setup form makes it): give the port the same (run_probes.sh)
      ForceDirectories(Dir + '/data');
      Head := GetBlankHeader;
      try
        Head^.Sectors := 1000;
        Head^.ServerPort := 2002;
        Head^.ListenPort := 2300;
        Head^.Game := ' ';
        TWXDatabase.CreateDatabase(Dir + '/data/probe.xdb', Head^);
      finally
        FreeMem(Head);
      end;
      // by its logical name, as the original's `twxp probe.xdb` (saveVar's INI is then data\probe.cfg)
      TWXDatabase.OpenDataBase('data\probe.xdb', 0);
    end;
    TWXInterpreter.Load(Dir + '\scripts\' + Name + '.ts', TRUE);
  finally
    if (Copy(Name, 1, 2) = 'h_') and TWXDatabase.DataBaseOpen then
      TWXDatabase.CloseDataBase;
    FreeModules;
    // a script's failed `delete` leaves the I/O error pending, as in the original: clear it
    IOResult;
    ResetDriveDir;
  end;
  // saveVar's INI file is <database>.cfg, '.cfg' with no database (as run_probes.sh collects it)
  if ((Name = 'p_ini') or (Name = 'p_coll_ini')) and FileExists(Dir + '/.cfg') then
    WriteFileBytes(Dir + '/' + Name + '-dotcfg.txt', ReadFileBytes(Dir + '/.cfg'));
  if (TrapsOutDir <> '') and ForceDirectories(TrapsOutDir + '/port') then
    if SysUtils.FindFirst(Dir + '/' + Name + '-*.txt', faAnyFile, SR) = 0 then
    try
      repeat
        if (Pos(Name + '-in-', SR.Name) <> 1) then
          WriteFileBytes(TrapsOutDir + '/port/' + SR.Name, ReadFileBytes(Dir + '/' + SR.Name));
      until SysUtils.FindNext(SR) <> 0;
    finally
      SysUtils.FindClose(SR);
    end;
  Result := Dir;
end;

// first differing lines of two outputs (lines end at LF; a CR is shown as \r)
function DiffReport(const Expected, Actual: string; out Count: Integer): string;
var
  Exp, Act: TStringList;
  I, N: Integer;

  function Show(const S: string): string;
  begin
    Result := StringReplace(S, #13, '\r', [rfReplaceAll]);
  end;

begin
  Exp := TStringList.Create;
  Act := TStringList.Create;
  try
    Exp.LineBreak := #10;
    Act.LineBreak := #10;
    Exp.Text := Expected;
    Act.Text := Actual;
    Count := 0;
    Result := '';
    N := Exp.Count;
    if (Act.Count > N) then
      N := Act.Count;
    for I := 0 to N - 1 do
      if (I >= Exp.Count) or (I >= Act.Count) or (Exp[I] <> Act[I]) then
      begin
        Inc(Count);
        if (Count <= 12) then
        begin
          if (I < Exp.Count) then
            Result := Result + LineEnding + '    original: ' + Show(Exp[I])
          else
            Result := Result + LineEnding + '    original: (no line)';
          if (I < Act.Count) then
            Result := Result + LineEnding + '    port:     ' + Show(Act[I])
          else
            Result := Result + LineEnding + '    port:     (no line)';
        end;
      end;
  finally
    Exp.Free;
    Act.Free;
  end;
end;

// expectations: expected/ (the original under Wine), collation/windows/probes/ (the original
// on native Windows: tests/traps/collation/README.md) and port-defined/ (NOT from the original:
// behaviour the port defines where the original cannot produce a result, owner decisions; see
// tests/traps/README.md); a probe is run once per directory
procedure TTestScriptTraps.TestProbesAgainstOracle;
const
  ExpDirs: array[0..2] of string = ('expected', 'collation/windows/probes', 'port-defined');
  ExpKinds: array[0..2] of string = ('the original', 'the original', 'the PORT-DEFINED expectation');
var
  SR: TSearchRec;
  Names, Files: TStringList;
  Name, Dir, Expected, Actual, Report, Failures, Extra, ExpDir: string;
  I, J, Count, Lines, Total, D: Integer;
begin
  Names := TStringList.Create;
  Files := TStringList.Create;
  Failures := '';
  Total := 0;
  try
  for D := 0 to High(ExpDirs) do
  begin
    ExpDir := TrapsDir + '/' + ExpDirs[D];
    Names.Clear;
    Names.Sorted := TRUE;
    Names.Duplicates := dupIgnore;
    if not DirectoryExists(ExpDir) then
      WriteLn('  SKIPPED: probes against the original: ', ExpDir, ' absent');
    if SysUtils.FindFirst(ExpDir + '/*-out.txt', faAnyFile, SR) = 0 then
    try
      repeat
        Name := Copy(SR.Name, 1, Length(SR.Name) - Length('-out.txt'));
        if FileExists(TrapsDir + '/probes/' + Name + '.ts') then
          Names.Add(Name);
      until SysUtils.FindNext(SR) <> 0;
    finally
      SysUtils.FindClose(SR);
    end;
    if (D = 0) then
      Extra := Trim(GetEnvironmentVariable('TWX_PROBES'))
    else
      Extra := '';
    while (Extra <> '') do
    begin
      I := Pos(' ', Extra + ' ');
      Names.Add(Copy(Extra, 1, I - 1));
      Extra := Trim(Copy(Extra, I + 1, MaxInt));
    end;
    for I := 0 to Names.Count - 1 do
    begin
      Name := Names[I];
      try
        Dir := RunProbe(Name);
      except
        on E: Exception do
          if (KnownProbeCrash(Name) <> '') then
          begin
            WriteLn('  (probes: KNOWN DIVERGENCE ', Name, ': ', KnownProbeCrash(Name), '; port raised ', E.ClassName, ')');
            Continue;
          end
          else
            raise;
      end;
      try
        // the expected files of this probe: Name-out.txt and every other Name-*.txt it writes
        Files.Clear;
        Files.Sorted := TRUE;
        if SysUtils.FindFirst(ExpDir + '/' + Name + '-*.txt', faAnyFile, SR) = 0 then
        try
          repeat
            Files.Add(SR.Name);
          until SysUtils.FindNext(SR) <> 0;
        finally
          SysUtils.FindClose(SR);
        end;
        if (Files.Count = 0) then
          WriteLn('  SKIPPED: probe ', Name, ' (', ExpDirs[D], '): no expectation file; port output is in out/traps/port/');
        for J := 0 to Files.Count - 1 do
        begin
          Expected := ReadFileBytes(ExpDir + '/' + Files[J]);
          if FileExists(Dir + '/' + Files[J]) then
            Actual := ReadFileBytes(Dir + '/' + Files[J])
          else
            Actual := '';
          Lines := 0;
          for Count := 1 to Length(Expected) do
            if (Expected[Count] = #10) then
              Inc(Lines);
          Inc(Total, Lines);
          if (DeliberateDeviation(ExpDirs[D], Files[J]) <> '') then
          begin
            if (Copy(Actual, 1, Length(Expected)) <> Expected) or (Actual = Expected) then
              Failures := Failures + LineEnding + '  ' + ExpDirs[D] + '/' + Files[J] +
                ': deliberate deviation, but the original''s output is no longer a proper prefix of the port''s'
            else
              WriteLn('  (probes: DELIBERATE DEVIATION ', ExpDirs[D], '/', Files[J], ': ',
                DeliberateDeviation(ExpDirs[D], Files[J]), ')');
          end
          else if (Actual = Expected) and (KnownProbeDivergence(Files[J]) <> '') then
            Failures := Failures + LineEnding + '  ' + ExpDirs[D] + '/' + Files[J] +
              ' is identical to the original now: remove it from KnownProbeDivergence'
          else if (Actual = Expected) then
            WriteLn('  (probes: ', ExpDirs[D], '/', Files[J], ': ', Lines, ' lines identical to ', ExpKinds[D], ')')
          else if (KnownProbeDivergence(Files[J]) <> '') then
            WriteLn('  (probes: KNOWN DIVERGENCE ', ExpDirs[D], '/', Files[J], ': ', KnownProbeDivergence(Files[J]), ')')
          else
          begin
            Report := DiffReport(Expected, Actual, Count);
            if (Count = 0) then
              Report := LineEnding + '    (same lines, different bytes: line ends?)';
            Failures := Failures + LineEnding + '  ' + ExpDirs[D] + '/' + Files[J] + ': ' + IntToStr(Count) + ' of ' +
              IntToStr(Lines) + ' lines differ' + Report;
          end;
        end;
      finally
        DeleteTree(Dir);
      end;
    end;
  end;
  finally
    Names.Free;
    Files.Free;
  end;
  if (Failures <> '') then
    Fail('probe output differs from its expectation:' + Failures);
  WriteLn('  (probes: ', Total, ' result lines compared with the original and the port-defined expectations)');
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
  // the next file operation does nothing. In arith.ts a failed `delete` makes the following
  // getScriptVersion fail in the original too (oracle output stops at inoutres_start=1, while the
  // same getScriptVersion before the delete prints 6): there it is the {$I+} check that raises,
  // Delphi's routines do not skip: core units get Delphi's semantics from core/TWXDelphiIO.inc
  // (TTestDelphiIO; this test uses FPC's System routines).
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
  TrapsDir := GetEnvironmentVariable('TWX_TRAPS_DIR');
  if (TrapsDir = '') then
    TrapsDir := ExpandFileName('tests/traps');
  RegisterTest(TTestScriptTraps);

end.
