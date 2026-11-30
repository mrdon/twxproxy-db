{ Long file names in script file commands (docs/decisions.md 2026-11-29 "Long names").

  Two things, both seen from a script running in the port's interpreter:

  * No name is cut. The RTL's file variables hold 255 characters of a name; a `write` to a longer real
    path used to make a file with a cut name that `fileExists` then did not find. The program directory
    here is itself some 350 bytes deep, so every real path is far longer than that, also the internal
    ones (the script that is loaded, the database).

  * The oracle's limit. The original hands names to the ANSI Windows API, which in the oracle (Wine)
    takes 260 characters: with 261 nothing is written, found, read, listed, made or deleted. The values
    asserted are what the oracle printed for the same commands (probes with tests/fuzz/fuzz.py
    --replay, reproducer tests/fuzz/regressions/long_names.ts). The limit is on the name as the script
    gives it, whatever the real path's length. Windows applies its own rules, so that part is Unix only. }
unit TestLongPaths;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestLongPaths = class(TTestCase)
  private
    FRoot, FProg: string;
    // 'w\' and four directories of 49 characters: 202 characters
    function Base: string;
    // a name of exactly Len characters in the deepest directory
    function Named(Len: Integer; const Ext: string; Fill: Char = 'f'): string;
    // 'w\.\.\ ... \x.txt', Len characters as given, which names w\x.txt (or w\xx.txt)
    function Dotted(Len: Integer; out Short: string): string;
    function RealPath(const Logical: string): string;
    function RunScript(const Lines: array of string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestNamesUpTo260AreWhole;
    procedure TestNamesOver260AreRefusedAsTheOracle;
    procedure TestLengthIsThatOfTheNameAsGiven;
    procedure TestDatabaseInADeepProgramDirectory;
  end;

implementation

uses
  StrUtils,
  Global,
  Script,
  Database,
  TestModules;

procedure TTestLongPaths.SetUp;
var
  I: Integer;
begin
  IOResult;
  FRoot := MakeTempDir('twxlong');
  FProg := FRoot;
{$IFDEF UNIX}
  for I := 1 to 5 do
    FProg := FProg + PathDelim + StringOfChar('p', 60);
{$ELSE}
  I := 0;
{$ENDIF}
  ForceDirectories(FProg + PathDelim + 'scripts');
end;

procedure TTestLongPaths.TearDown;
begin
  IOResult;
  DeleteTree(FRoot);
end;

function TTestLongPaths.Base: string;
var
  I: Integer;
begin
  Result := 'w\';
  for I := 1 to 4 do
    Result := Result + StringOfChar('d', 49) + '\';
end;

function TTestLongPaths.Named(Len: Integer; const Ext: string; Fill: Char): string;
begin
  Result := Base + StringOfChar(Fill, Len - Length(Base) - Length(Ext)) + Ext;
end;

function TTestLongPaths.Dotted(Len: Integer; out Short: string): string;
begin
  Result := 'w\' + DupeString('.\', (Len - 2 - 5) div 2);
  Short := StringOfChar('x', Len - Length(Result) - 4) + '.txt';
  Result := Result + Short;
  Short := 'w\' + Short;
end;

function TTestLongPaths.RealPath(const Logical: string): string;
begin
  Result := FProg + PathDelim + StringReplace(Logical, '\', PathDelim, [rfReplaceAll]);
end;

// Runs the lines as scripts\t.ts in the program directory, after making the directories of Base, and
// returns what the script wrote to res.txt (one `write` per line)
function TTestLongPaths.RunScript(const Lines: array of string): string;
var
  S, D: string;
  I: Integer;
begin
  S := 'makeDir "w"'#13#10;
  D := 'w';
  for I := 1 to 4 do
  begin
    D := D + '\' + StringOfChar('d', 49);
    S := S + 'makeDir "' + D + '"'#13#10;
  end;
  for I := Low(Lines) to High(Lines) do
    S := S + Lines[I] + #13#10;
  S := S + 'halt'#13#10;
  WriteFileBytes(FProg + PathDelim + 'scripts' + PathDelim + 't.ts', S);
  DeleteFile(FProg + PathDelim + 'res.txt');
  CreateModules(FProg);
  try
    TWXInterpreter.Load(FProg + '\scripts\t.ts', TRUE);
  finally
    FreeModules;
    IOResult; // a script's failed `delete` leaves its error pending, as in the original
  end;
  if FileExists(FProg + PathDelim + 'res.txt') then
    Result := StringReplace(ReadFileBytes(FProg + PathDelim + 'res.txt'), #13#10, '|', [rfReplaceAll])
  else
    Result := '(no res.txt)';
end;

// 260 characters: everything works, as in the oracle (write_rel260, rename_rel260, mkdir_rel260,
// mask_rel260), and the files carry their whole names
procedure TTestLongPaths.TestNamesUpTo260AreWhole;
{$IFDEF UNIX}
var
  N, Keep, Dir, Mask, Res: string;
begin
  N := Named(260, '.txt');
  Keep := Named(260, '.txt', 'k');
  Dir := Named(260, '', 'm');
  Mask := Named(260, '', '*');
  AssertEquals(260, Length(N));
  Res := RunScript([
    'write "' + N + '" "hello"',
    'fileExists $e "' + N + '"',
    'write "res.txt" "fe=" $e',
    'read "' + N + '" $l 1',
    'write "res.txt" "rd=" $l',
    'readToArray "' + N + '" $a',
    'write "res.txt" "ra=" $a',
    'getFileList $g "' + N + '"',
    'write "res.txt" "gf=" $g',
    'getFileList $g "' + Mask + '"',
    'write "res.txt" "gfm=" $g',
    'rename "' + N + '" "w\t.txt"',
    'fileExists $e "w\t.txt"',
    'write "res.txt" "ren=" $e',
    'rename "w\t.txt" "' + N + '"',
    'fileExists $e "' + N + '"',
    'write "res.txt" "back=" $e',
    'write "' + N + '" "more"',
    'readToArray "' + N + '" $a',
    'write "res.txt" "app=" $a',
    'delete "' + N + '"',
    'fileExists $e "' + N + '"',
    'write "res.txt" "del=" $e',
    'makeDir "' + Dir + '"',
    'dirExists $e "' + Dir + '"',
    'write "res.txt" "md=" $e',
    'removeDir "' + Dir + '"',
    'dirExists $e "' + Dir + '"',
    'write "res.txt" "rm=" $e',
    'writeEx "' + Keep + '" "kept"',
    'write "res.txt" "end"']);
  AssertEquals('fe=1|rd=hello|ra=1|gf=1|gfm=1|ren=1|back=1|app=2|del=0|md=1|rm=0|end|', Res);
  AssertTrue('the real path is far longer than 255 bytes', Length(RealPath(Keep)) > 500);
  AssertTrue('the file has its whole name', FileExists(RealPath(Keep)));
  AssertEquals('kept'#13#10, ReadFileBytes(RealPath(Keep)));
end;
{$ELSE}
begin
  WriteLn('  SKIPPED: TestLongPaths TestNamesUpTo260AreWhole: Windows limits the full path (TestDelphiIO covers names over 255 there)');
end;
{$ENDIF}

procedure TTestLongPaths.TestNamesOver260AreRefusedAsTheOracle;
{$IFDEF UNIX}
var
  N, Dir, Mask, To261, Res: string;
  SR: TSearchRec;
  Count: Integer;
begin
  N := Named(261, '.txt');
  Dir := Named(261, '', 'm');
  Mask := Named(261, '', '*');
  To261 := Named(261, '.txt', 'r');
  AssertEquals(261, Length(N));
  Res := RunScript([
    'write "' + Base + 'one.txt" "1"',
    'fileExists $e "' + N + '"',
    'write "res.txt" "fe=" $e',
    'read "' + N + '" $l 1',
    'write "res.txt" "rd=" $l',
    'readToArray "' + N + '" $a',
    'write "res.txt" "ra=" $a',
    'getFileList $g "' + N + '"',
    'write "res.txt" "gf=" $g',
    'getFileList $g "' + Mask + '"',
    'write "res.txt" "gfm=" $g',
    'delete "' + N + '"',
    // a failed delete leaves its error pending and the next write reads it (it then rewrites its
    // file instead of appending), as in the original: let this write take it
    'write "w\junk.txt" "x"',
    'makeDir "' + Dir + '"',
    'dirExists $e "' + Dir + '"',
    'write "res.txt" "md=" $e',
    // rename takes a long new name (the oracle's MoveFile does); nothing reaches the file afterwards
    'write "w\s.txt" "short"',
    'rename "w\s.txt" "' + To261 + '"',
    'fileExists $e "w\s.txt"',
    'write "res.txt" "rs=" $e',
    'fileExists $e "' + To261 + '"',
    'write "res.txt" "rto=" $e',
    'rename "' + To261 + '" "w\t.txt"',
    'fileExists $e "w\t.txt"',
    'write "res.txt" "rfrom=" $e',
    'delete "' + To261 + '"',
    'write "w\junk.txt" "x"',
    'write "res.txt" "before"',
    'write "' + N + '" "hello"',
    'write "res.txt" "after"']);
  // write_rel261, query_rel261, mask_rel261, mkdir_rel261, rename_rel261: `write` stops the script
  // with "Unable to write to file"
  AssertEquals('fe=0|rd=EOF|ra=0|gf=0|gfm=0|md=0|rs=0|rto=0|rfrom=0|before|', Res);
  AssertFalse('no directory was made', DirectoryExists(RealPath(Dir)));
  AssertTrue('the renamed file is there under its long name', FileExists(RealPath(To261)));
  // the directory holds one.txt and the renamed file: nothing under a cut name
  Count := 0;
  if (SysUtils.FindFirst(RealPath(Base) + '*', faAnyFile, SR) = 0) then
  begin
    repeat
      if (SR.Name <> '.') and (SR.Name <> '..') then
        Inc(Count);
    until (SysUtils.FindNext(SR) <> 0);
    SysUtils.FindClose(SR);
  end;
  AssertEquals(2, Count);
  // writeEx fails the same way (writeex_rel261)
  Res := RunScript([
    'write "res.txt" "before"',
    'writeEx "' + N + '" "hello"',
    'write "res.txt" "after"']);
  AssertEquals('before|', Res);
end;
{$ELSE}
begin
  WriteLn('  SKIPPED: TestLongPaths TestNamesOver260AreRefusedAsTheOracle: Windows applies its own limit');
end;
{$ENDIF}

// The length that counts is the one of the name as the script gives it (dots_260/dots_300,
// dotsq_260/dotsq_300): 'w\.\.\...\x.txt' names w\x.txt, and is refused when it is 261 characters long
procedure TTestLongPaths.TestLengthIsThatOfTheNameAsGiven;
{$IFDEF UNIX}
var
  D260, D261, S260, S261, Res: string;
begin
  D260 := Dotted(260, S260);
  D261 := Dotted(261, S261);
  AssertEquals(260, Length(D260));
  AssertEquals(261, Length(D261));
  Res := RunScript([
    'write "' + D260 + '" "hi"',
    'fileExists $e "' + S260 + '"',
    'write "res.txt" "w260=" $e',
    'read "' + D260 + '" $l 1',
    'write "res.txt" "rd260=" $l',
    'delete "' + D260 + '"',
    'fileExists $e "' + S260 + '"',
    'write "res.txt" "del260=" $e',
    'write "' + S261 + '" "hi"',
    'fileExists $e "' + D261 + '"',
    'write "res.txt" "fe261=" $e',
    'read "' + D261 + '" $l 1',
    'write "res.txt" "rd261=" $l',
    'readToArray "' + D261 + '" $a',
    'write "res.txt" "ra261=" $a',
    'getFileList $g "' + D261 + '"',
    'write "res.txt" "gf261=" $g',
    'delete "' + D261 + '"',
    'write "w\junk.txt" "x"',
    'fileExists $e "' + S261 + '"',
    'write "res.txt" "del261=" $e',
    'rename "' + D261 + '" "w\t.txt"',
    'fileExists $e "' + S261 + '"',
    'write "res.txt" "ren261=" $e',
    'write "' + D261 + '" "more"',
    'write "res.txt" "after"']);
  AssertEquals('w260=1|rd260=hi|del260=0|fe261=0|rd261=EOF|ra261=0|gf261=0|del261=1|ren261=1|', Res);
  AssertEquals('the file was not appended to', 'hi'#13#10, ReadFileBytes(RealPath(S261)));
end;
{$ELSE}
begin
  WriteLn('  SKIPPED: TestLongPaths TestLengthIsThatOfTheNameAsGiven: Windows applies its own limit');
end;
{$ENDIF}

// The program's own files in a deep program directory: a database is made, opened by its logical name
// and by its full path, and a script's saveVar reaches its configuration file
procedure TTestLongPaths.TestDatabaseInADeepProgramDirectory;
var
  Head: PDataHeader;
  Sectors: Integer;
begin
  ForceDirectories(FProg + PathDelim + 'data');
  WriteFileBytes(FProg + PathDelim + 'scripts' + PathDelim + 't.ts',
    'setVar $v "kept"'#13#10'saveVar $v'#13#10'setVar $v ""'#13#10'loadVar $v'#13#10 +
    'write "res.txt" "v=" $v'#13#10'halt'#13#10);
  CreateModules(FProg);
  try
    Head := GetBlankHeader;
    try
      Head^.Sectors := 100;
      Head^.ServerPort := 2002;
      Head^.ListenPort := 2300;
      Head^.Game := ' ';
      TWXDatabase.CreateDatabase(FProg + PathDelim + 'data' + PathDelim + 'deep.xdb', Head^);
    finally
      FreeMem(Head);
    end;
    TWXDatabase.OpenDataBase(FProg + '\data\deep.xdb', 0);
    AssertTrue('opened by its full path', TWXDatabase.DataBaseOpen);
    Sectors := TWXDatabase.DBHeader.Sectors;
    TWXDatabase.CloseDataBase;
    AssertEquals(100, Sectors);
    TWXDatabase.OpenDataBase('data\deep.xdb', 0);
    AssertTrue('opened by its logical name', TWXDatabase.DataBaseOpen);
    TWXInterpreter.Load(FProg + '\scripts\t.ts', TRUE);
    TWXDatabase.CloseDataBase;
  finally
    FreeModules;
    IOResult;
  end;
  AssertEquals('v=kept'#13#10, ReadFileBytes(FProg + PathDelim + 'res.txt'));
end;

initialization
  RegisterTest(TTestLongPaths);
end.
