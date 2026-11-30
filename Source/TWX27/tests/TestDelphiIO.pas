{ Delphi's pending-I/O-error semantics (core/TWXDelphiIO.inc): built with $I-, a failed file operation
  leaves its error pending until IOResult reads it. Delphi's file routines run anyway and keep the
  pending error unless they fail themselves; FPC's do nothing. The oracle probes
  tests/traps/probes/h_ioerr.ts and h_ioerrdb.ts show the original (compared by
  TTestScriptTraps.TestProbesAgainstOracle); these tests pin the routines and the sites one by one. }
unit TestDelphiIO;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestDelphiIO = class(TTestCase)
  private
    FDir: string;
    procedure MakePending;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestRoutinesRunWhilePending;
    procedure TestNewErrorReplacesPending;
    procedure TestCheckedCallRaisesAfterRunning;
    procedure TestPersistenceSavesWhilePending;
    procedure TestDatabaseWritesWhilePending;
    procedure TestLogWritesWhilePending;
    procedure TestWriteStdErrKeepsPending;
    procedure TestLongNamesAreNotCut;
  end;

implementation

uses
  TWXTrace,
  Core,
  Global,
  Database,
  TWXPlat,
  TWXFiles,
  TestModules;

{$I TWXDelphiIO.inc}

procedure TTestDelphiIO.SetUp;
begin
  IOResult;
  FDir := MakeTempDir('twxdio');
end;

procedure TTestDelphiIO.TearDown;
begin
  IOResult; // never leave an error pending for the next test
  DeleteTree(FDir);
end;

procedure TTestDelphiIO.MakePending;
var
  F: File;
begin
  // what a script's `delete` of a missing file leaves behind (ScriptCmd.CmdDelete)
  AssignFile(F, FDir + '/nothere.txt');
  Erase(F);
  AssertTrue('an error is pending', InOutRes <> 0);
end;

procedure TTestDelphiIO.TestRoutinesRunWhilePending;
var
  F: File;
  T: TextFile;
  Code: Word;
  B: array[0..2] of Char;
  W: array[0..2] of Char;
begin
  // oracle h_ioerr C2: `delete` of an existing file while an error is pending deletes it, and the
  // error is still pending afterwards (lines=1). The other routines the same way.
  WriteFileBytes(FDir + '/e.txt', 'e');
  MakePending;
  Code := InOutRes;
  AssignFile(F, FDir + '/e.txt');
  Erase(F);
  AssertFalse('Erase ran', FileExists(FDir + '/e.txt'));
  AssertEquals('still pending after Erase', Code, InOutRes);

  AssignFile(F, FDir + '/w.bin');
  Rewrite(F, 1);
  W[0] := 'T';
  W[1] := 'W';
  W[2] := 'X';
  BlockWrite(F, W, 3);
  CloseFile(F);
  AssertEquals('Rewrite/BlockWrite/CloseFile ran', 'TWX', ReadFileBytes(FDir + '/w.bin'));
  AssertEquals('still pending after the writes', Code, InOutRes);

  Reset(F, 1);
  Seek(F, 1);
  BlockRead(F, B, 2);
  AssertEquals('FilePos', 3, FilePos(F));
  AssertEquals('FileSize', 3, FileSize(F));
  AssertTrue('Eof', Eof(F));
  CloseFile(F);
  AssertEquals('Reset/Seek/BlockRead ran', 'WX', B[0] + B[1]);
  AssertEquals('still pending after the reads', Code, InOutRes);

  // CmdWrite: Append works, IOResult still reports the old error, so the original rewrites the
  // file (p_text, h_ioerr's canary)
  WriteFileBytes(FDir + '/t.txt', 'a'#13#10);
  AssignFile(T, FDir + '/t.txt');
  Append(T);
  AssertEquals('Append ran', fmOutput, TTextRec(T).Mode);
  AssertEquals('IOResult reports the pending error', Code, IOResult);
  Rewrite(T);
  WriteLn(T, 'b');
  CloseFile(T);
  AssertEquals(0, IOResult);
  AssertEquals('truncated', 'b' + LineEnding, ReadFileBytes(FDir + '/t.txt'));

  MakePending;
  MkDir(FDir + '/d');
  AssertTrue('MkDir ran', DirectoryExists(FDir + '/d'));
  AssertEquals('still pending after MkDir', Code, InOutRes);
  RemoveDir(FDir + '/d');
end;

procedure TTestDelphiIO.TestNewErrorReplacesPending;
var
  F: File;
  Code: Word;
begin
  // Delphi's routines overwrite InOutRes with their own error: Reset of a missing file (2), then
  // BlockRead of the file that did not open (103)
  MakePending;
  InOutRes := 5;
  AssignFile(F, FDir + '/missing.cts');
  Reset(F, 1);
  AssertEquals('Reset replaced the pending error', 2, InOutRes);
  BlockRead(F, Code, 1);
  AssertEquals('BlockRead of a closed file', 103, IOResult);
end;

procedure TTestDelphiIO.TestCheckedCallRaisesAfterRunning;
var
  F: File;
  Raised: Boolean;
begin
  // $I+ code (getScriptVersion, h_ioerr C12): the pending error raises after the routine ran
  // (the original leaves the file open), and the raise reads it (lines=3 afterwards)
  WriteFileBytes(FDir + '/g.txt', 'not a script');
  MakePending;
  AssignFile(F, FDir + '/g.txt');
  Raised := FALSE;
  try
    {$PUSH}{$I+}
    Reset(F, 1);
    {$POP}
  except
    on E: EInOutError do
      Raised := TRUE;
  end;
  AssertTrue('raised on the pending error', Raised);
  AssertEquals('Reset ran first', fmInOut, TFileRec(F).Mode);
  AssertEquals('the raise read the error', 0, InOutRes);
  CloseFile(F);
end;

procedure TTestDelphiIO.TestPersistenceSavesWhilePending;
var
  Code: Word;
begin
  // the settings file is written at exit whatever a script left pending (Delphi's Rewrite and
  // BlockWrite run); FPC's skipped it and the settings were lost
  CreateModules(FDir);
  try
    SysUtils.DeleteFile(FDir + PathDelim + SetupFile);
    MakePending;
    Code := InOutRes;
    PersistenceManager.SaveStateValues;
    AssertEquals('still pending', Code, InOutRes);
    IOResult;
    AssertTrue('settings file written', FileExists(FDir + PathDelim + SetupFile));
    AssertTrue('settings file not empty', Length(ReadFileBytes(FDir + PathDelim + SetupFile)) > 8);
  finally
    FreeModules;
  end;
end;

procedure TTestDelphiIO.TestDatabaseWritesWhilePending;
var
  Head: PDataHeader;
  Code: Word;
begin
  // oracle h_ioerrdb: sector parameters set while an error is pending are in the file when the
  // database is opened again (the cached WriteData path is $I-)
  CreateModules(FDir);
  try
    ForceDirectories(FDir + '/data');
    Head := GetBlankHeader;
    try
      Head^.Sectors := 100;
      Head^.Game := ' ';
      TWXDatabase.CreateDatabase(FDir + '/data/p.xdb', Head^);
    finally
      FreeMem(Head);
    end;
    TWXDatabase.OpenDataBase(FDir + '/data/p.xdb', 0);
    AssertTrue('database open', TWXDatabase.DataBaseOpen);
    TWXDatabase.SetSectorVar(7, 'IOERR0', 'clean');
    MakePending;
    Code := InOutRes;
    TWXDatabase.SetSectorVar(7, 'IOERR1', 'pending');
    AssertEquals('still pending', Code, InOutRes);
    IOResult;
    TWXDatabase.CloseDataBase;
    TWXDatabase.OpenDataBase(FDir + '/data/p.xdb', 0);
    AssertTrue('database open again', TWXDatabase.DataBaseOpen);
    AssertEquals('clean', TWXDatabase.GetSectorVar(7, 'IOERR0'));
    AssertEquals('written while pending', 'pending', TWXDatabase.GetSectorVar(7, 'IOERR1'));
    TWXDatabase.CloseDataBase;
  finally
    FreeModules;
  end;
end;

procedure TTestDelphiIO.TestLogWritesWhilePending;
var
  Head: PDataHeader;
  SR: TSearchRec;
  Name: string;
begin
  // live comparison (files-log-own-server), builds before the Delphi I/O wrapper: the first server
  // packet after a script left an error pending (`delete` of a missing file in 2_Query and
  // ls_ShipManifest) was missing from the session log. Delphi's Seek and BlockWrite in DoLogData run;
  // its IOResult then reads the pending error.
  CreateModules(FDir);
  try
    ForceDirectories(FDir + '/data');
    ForceDirectories(FDir + '/logs');
    Head := GetBlankHeader;
    try
      Head^.Sectors := 100;
      Head^.Game := ' ';
      TWXDatabase.CreateDatabase(FDir + '/data/l.xdb', Head^);
    finally
      FreeMem(Head);
    end;
    TWXDatabase.OpenDataBase(FDir + '/data/l.xdb', 0);
    AssertTrue('database open', TWXDatabase.DataBaseOpen);
    TWXLog.DoLogData('one'#13#10, 'one'#13#10);
    AssertTrue('log open', TWXLog.LogFileOpen);
    MakePending;
    TWXLog.DoLogData('two'#13#10, 'two'#13#10);
    AssertEquals('DoLogData read the pending error', 0, InOutRes);
    TWXLog.DoLogData('three', 'three');
    TWXDatabase.CloseDataBase;
  finally
    FreeModules;
  end;
  Name := '';
  if FindFirst(FDir + '/logs/*.log', faAnyFile, SR) = 0 then
  begin
    Name := SR.Name;
    FindClose(SR);
  end;
  AssertTrue('a log file', Name <> '');
  AssertEquals('every packet logged', 'one'#13#10'two'#13#10'three', ReadFileBytes(FDir + '/logs/' + Name));
end;

procedure TTestDelphiIO.TestWriteStdErrKeepsPending;
var
  Code: Word;
begin
  // the port's own stderr diagnostics (NotPorted, headless MessageDlg, ...) used to read IOResult
  // and so clear an error the original keeps pending
  MakePending;
  Code := InOutRes;
  WriteStdErr('*** TEST: TestDelphiIO.TestWriteStdErrKeepsPending (expected)');
  AssertEquals('still pending', Code, InOutRes);
end;

// A file variable holds 255 characters of its name and System's Assign drops the rest: a script's
// `write` to a longer path made a file with a cut name, and fileExists then said 0. The routines here
// open the whole name. 300 bytes on Unix; on Windows 258 characters, under its limit of 259.
procedure TTestDelphiIO.TestLongNamesAreNotCut;
const
  Target = {$IFDEF MSWINDOWS}258{$ELSE}300{$ENDIF};
var
  Dir, Long, S: string;
  F: File;
  T: TextFile;
  B: array[0..2] of Char;
  SR: TSearchRec;
  N: Integer;
  Code: Word;
begin
  Dir := FDir;
  while (Length(Dir) + 61 < 200) do
    Dir := Dir + PathDelim + StringOfChar('d', 60);
  AssertTrue('directories', ForceDirectories(Dir));
  Long := Dir + PathDelim + StringOfChar('f', Target - Length(Dir) - 5) + '.txt';
  AssertEquals(Target, Length(Long));

  // text: Rewrite, Append, Reset
  AssignFile(T, Long);
  Rewrite(T);
  AssertEquals('Rewrite', 0, IOResult);
  WriteLn(T, 'one');
  CloseFile(T);
  AssertEquals(0, IOResult);
  AssertTrue('the file has its whole name', SysUtils.FileExists(Long));
  N := 0;
  if (SysUtils.FindFirst(Dir + PathDelim + '*', faAnyFile and not faDirectory, SR) = 0) then
  begin
    repeat
      Inc(N);
    until (SysUtils.FindNext(SR) <> 0);
    SysUtils.FindClose(SR);
  end;
  AssertEquals('and no file with a cut name was made', 1, N);
  AssignFile(T, Long);
  Append(T);
  AssertEquals('Append', 0, IOResult);
  WriteLn(T, 'two');
  CloseFile(T);
  AssertEquals('appended', 'one' + LineEnding + 'two' + LineEnding, ReadFileBytes(Long));
  Reset(T);
  AssertEquals('Reset', 0, IOResult);
  ReadLn(T, S);
  AssertEquals('one', S);
  ReadLn(T, S);
  AssertEquals('two', S);
  AssertTrue(Eof(T));
  CloseFile(T);

  // untyped: Reset, Rewrite, Erase; an open file is closed by the next open, as System's do
  AssignFile(F, Long);
  Reset(F, 1);
  AssertEquals('Reset', 0, IOResult);
  AssertEquals(Length('one' + LineEnding + 'two' + LineEnding), FileSize(F));
  BlockRead(F, B, 3);
  AssertEquals('one', B[0] + B[1] + B[2]);
  Rewrite(F, 1);
  AssertEquals('Rewrite', 0, IOResult);
  B := 'TWX';
  BlockWrite(F, B, 3);
  Seek(F, 1);
  BlockRead(F, B, 1);
  AssertEquals('read back through the same handle', 'W', B[0]);
  CloseFile(F);
  AssertEquals(0, IOResult);
  AssertEquals('TWX', ReadFileBytes(Long));

  // Delphi's pending-error rule holds for long names too
  MakePending;
  Code := InOutRes;
  AssignFile(F, Long);
  Erase(F);
  AssertFalse('Erase ran while an error was pending', SysUtils.FileExists(Long));
  AssertEquals('still pending', Code, IOResult);

  // a missing file: the errors of a short name
  Erase(F);
  AssertEquals('Erase of a missing file', 2, IOResult);
  Reset(F, 1);
  AssertEquals('Reset of a missing file', 2, IOResult);
  AssignFile(T, Long);
  Append(T);
  AssertEquals('Append to a missing file', 2, IOResult);
  Reset(T);
  AssertEquals('text Reset of a missing file', 2, IOResult);
  AssertFalse('nothing was made', SysUtils.FileExists(Long));
  AssignFile(T, Dir + PathDelim + StringOfChar('m', 60) + PathDelim + StringOfChar('f', Target));
  Rewrite(T);
  AssertTrue('Rewrite in a missing directory', IOResult <> 0);
end;

initialization
  RegisterTest(TTestDelphiIO);
end.
