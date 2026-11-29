{ String safety of the script compiler (TScriptCmp): the original is an ANSI build, so script
  text, constants, names and console text are raw bytes. Nothing may be transcoded.

  The expected values below are what the original 2.7.00a TWXC.exe does with the same input
  (checked under Wine: identical .cts bytes and identical console bytes, see the Phase 1 Track A
  report). They also follow from the Delphi 2007 source semantics:
  - TStrings.LoadFromFile has no BOM/encoding handling: a UTF-8 BOM is three bytes of line 1;
  - TStrings.SetTextStr: CR, LF and CRLF each end a line, a #0 ends the text;
  - UpperCase/UpCase are ASCII only. }
unit TestCompilerStrings;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry,
  ScriptRef,
  ScriptCmp;

type
  TTestCompilerStrings = class(TTestCase)
  private
    FRoot, FOldDir: string;
    FRef: TScriptRef;
    procedure WriteBytes(const RelPath, Content: string);
    function Compile(const Name: string; out Cmp: TScriptCmp): string; // '' or error message
    function Reload(const CtsName: string): TScriptCmp;
    function FindConst(Cmp: TScriptCmp; const Value: string): Boolean;
    function FindVar(Cmp: TScriptCmp; const Name: string): Boolean;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestHighBitBytesKept;
    procedure TestHeaderPaddingZero;
    procedure TestNulEndsScript;
    procedure TestBomIsPartOfFirstLine;
    procedure TestHighBitIncludeText;
    procedure TestIncludeNameWithoutDir;
    procedure TestLoadAfterMissingCts;
    procedure TestMissingIncInclude;
    procedure TestFindLabel;
  end;

implementation

uses
  TWXFiles,
  TestModules;

const
  HIGHBIT_TS =
    '# comment '#$B3#$C4#$DA#$E9#13#10 +
    'setVar $v'#$E1#$B3#$FF' "%HB%"'#13#10 +
    'setVar $ascii "caf'#$E9' '#$C9't'#$E9' '#$B3#$C4#$DA#$BF#$C0#$D9'"'#13#10 +
    ':lab'#$E1#$C9#$FE#13#10 +
    'echo $v'#$E1#$B3#$FF' & "x'#$FF'" & #179'#13#10 +
    'echo "cr1"'#13'echo "cr2"'#10 +           // a lone CR ends a line too
    'goto :lab'#$E1#$C9#$FE#13#10;

function HighBytes: string;
var
  I: Integer;
begin
  Result := '';
  for I := $80 to $FF do
    if I <> Ord('"') then
      Result := Result + Char(I);
end;

procedure TTestCompilerStrings.SetUp;
begin
  FRoot := ExcludeTrailingPathDelimiter(GetTempDir(FALSE)) + '/twxcstr-' + IntToStr(GetProcessID) + '-' + IntToStr(Random(1000000));
  ForceDirectories(FRoot + '/scripts');
  ForceDirectories(FRoot + '/include');
  FOldDir := GetCurrentDir;
  SetCurrentDir(FRoot); // twxc runs with cwd = program dir, scripts in scripts\
  FRef := TScriptRef.Create;
end;

procedure TTestCompilerStrings.TearDown;

  procedure Clear(const D: string);
  var
    SR: TSearchRec;
  begin
    if FindFirst(D + '/*', faAnyFile, SR) = 0 then
    begin
      repeat
        if (SR.Attr and faDirectory) = 0 then
          SysUtils.DeleteFile(D + '/' + SR.Name);
      until FindNext(SR) <> 0;
      FindClose(SR);
    end;
    RemoveDir(D);
  end;

begin
  FRef.Free;
  RestoreCurrentDir(FOldDir);
  Clear(FRoot + '/scripts');
  Clear(FRoot + '/include');
  RemoveDir(FRoot);
end;

procedure TTestCompilerStrings.WriteBytes(const RelPath, Content: string);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FRoot + '/' + RelPath, fmCreate);
  try
    if Content <> '' then
      F.WriteBuffer(Content[1], Length(Content));
  finally
    F.Free;
  end;
end;

function TTestCompilerStrings.Compile(const Name: string; out Cmp: TScriptCmp): string;
begin
  // same calls as apps/twxc/twxc.lpr
  Result := '';
  Cmp := TScriptCmp.Create(FRef);
  try
    Cmp.CompileFromFile('scripts\' + Name + '.ts', '');
    Cmp.WriteToFile('scripts\' + Name + '.cts');
  except
    on E: Exception do
      Result := E.Message;
  end;
end;

function TTestCompilerStrings.Reload(const CtsName: string): TScriptCmp;
begin
  Result := TScriptCmp.Create(FRef);
  Result.LoadFromFile('scripts\' + CtsName);
end;

function TTestCompilerStrings.FindConst(Cmp: TScriptCmp; const Value: string): Boolean;
var
  I: Integer;
begin
  Result := FALSE;
  for I := 0 to Cmp.ParamCount - 1 do
    if not (Cmp.Params[I] is TVarParam) and (Cmp.Params[I].Value = Value) then
      Exit(TRUE);
end;

function TTestCompilerStrings.FindVar(Cmp: TScriptCmp; const Name: string): Boolean;
var
  I: Integer;
begin
  Result := FALSE;
  for I := 0 to Cmp.ParamCount - 1 do
    if (Cmp.Params[I] is TVarParam) and (TVarParam(Cmp.Params[I]).Name = Name) then
      Exit(TRUE);
end;

procedure TTestCompilerStrings.TestFindLabel;
var
  Cmp: TScriptCmp;
begin
  // FindLabel (goto/gosub/branch): the FIRST label of that exact name, -1 if none; names are compared
  // byte for byte (the caller upper-cases), like the original's loop over the label list
  WriteBytes('scripts/labels.ts', ':aa'#13#10':ab'#13#10':aab'#13#10':ab'#13#10':x'#$E9#13#10'halt'#13#10);
  AssertEquals('', Compile('labels', Cmp));
  try
    AssertEquals(5, Cmp.LabelCount);
    AssertEquals(0, Cmp.FindLabel('AA'));
    AssertEquals('first of two', 1, Cmp.FindLabel('AB'));
    AssertEquals('duplicate kept', 'AB', Cmp.Labels[3].Name);
    AssertEquals(2, Cmp.FindLabel('AAB'));
    AssertEquals(4, Cmp.FindLabel('X'#$E9));
    AssertEquals('prefix', -1, Cmp.FindLabel('A'));
    AssertEquals('longer', -1, Cmp.FindLabel('AAA'));
    AssertEquals('case', -1, Cmp.FindLabel('aa'));
    AssertEquals('empty', -1, Cmp.FindLabel(''));
  finally
    Cmp.Free;
  end;
end;

procedure TTestCompilerStrings.TestHighBitBytesKept;
var
  Cmp, Back: TScriptCmp;
begin
  WriteBytes('scripts/highbit.ts', StringReplace(HIGHBIT_TS, '%HB%', HighBytes, []));
  AssertEquals('', Compile('highbit', Cmp));
  try
    // oracle: Code Size 122, Lines 8, Definitions 10, Commands 8
    AssertEquals(122, Cmp.CodeSize);
    AssertEquals(8, Cmp.LineCount);
    AssertEquals(10, Cmp.ParamCount);
    AssertEquals(8, Cmp.CmdCount);
  finally
    Cmp.Free;
  end;

  Back := Reload('HIGHBIT.CTS'); // ResolvePath finds highbit.cts
  try
    AssertTrue('all 127 high bytes kept in a constant', FindConst(Back, HighBytes));
    AssertTrue(FindConst(Back, 'caf'#$E9' '#$C9't'#$E9' '#$B3#$C4#$DA#$BF#$C0#$D9));
    AssertTrue(FindConst(Back, 'x'#$FF));
    AssertTrue('ASCII-only upper-casing of names', FindVar(Back, '$V'#$E1#$B3#$FF));
    AssertEquals(1, Back.LabelCount);
    AssertEquals('LAB'#$E1#$C9#$FE, Back.Labels[0].Name);
    AssertEquals(34, Back.Labels[0].Location);
    AssertEquals('HIGHBIT.TS', Back.IncludeScripts[0]);
  finally
    Back.Free;
  end;
end;

procedure TTestCompilerStrings.TestHeaderPaddingZero;
var
  Cmp: TScriptCmp;
  F: TFileStream;
  Hdr: array[0..23] of Byte;
begin
  WriteBytes('scripts/pad.ts', 'echo "hi"'#13#10);
  AssertEquals('', Compile('pad', Cmp));
  Cmp.Free;
  F := TFileStream.Create(FRoot + '/scripts/pad.cts', fmOpenRead);
  try
    F.ReadBuffer(Hdr, SizeOf(Hdr));
  finally
    F.Free;
  end;
  AssertEquals(10, Hdr[0]);
  AssertEquals('TWX SCRIPT', Copy(PChar(@Hdr[1]), 1, 10));
  AssertEquals('pad 11', 0, Hdr[11]);
  AssertEquals('version', 6, Hdr[12] + Hdr[13] * 256);
  AssertEquals('pad 14', 0, Hdr[14]);
  AssertEquals('pad 15', 0, Hdr[15]);
end;

procedure TTestCompilerStrings.TestNulEndsScript;
var
  Cmp: TScriptCmp;
begin
  // not "nul.ts": NUL is a DOS device name and the oracle reads it as the null device
  WriteBytes('scripts/zero.ts', 'echo "a"'#13#10'echo "b"'#0'echo "c"'#13#10'echo "d"'#13#10);
  AssertEquals('', Compile('zero', Cmp));
  try
    AssertEquals('oracle: Lines 2', 2, Cmp.LineCount);
    AssertEquals('oracle: Code Size 22', 22, Cmp.CodeSize);
    AssertEquals(2, Cmp.CmdCount);
  finally
    Cmp.Free;
  end;
end;

procedure TTestCompilerStrings.TestBomIsPartOfFirstLine;
var
  Cmp: TScriptCmp;
begin
  WriteBytes('scripts/bom.ts', #$EF#$BB#$BF'echo "hi"'#13#10);
  // oracle: Unknown command '<EF BB BF>ECHO', line 1 (BOM.TS), no .cts
  AssertEquals('Unknown command '''#$EF#$BB#$BF'ECHO'', line 1 (BOM.TS)', Compile('bom', Cmp));
  Cmp.Free;
  AssertFalse(TWXFiles.FileExists('scripts\bom.cts'));
end;

procedure TTestCompilerStrings.TestHighBitIncludeText;
var
  Cmp, Back: TScriptCmp;
begin
  WriteBytes('include/hb.ts', ':inc'#$E1#13#10'echo "'#$B3'inc"'#13#10'return'#13#10);
  WriteBytes('scripts/inc.ts', 'include "include\hb"'#13#10'gosub :hb~inc'#$E1#13#10);
  AssertEquals('', Compile('inc', Cmp));
  try
    // oracle: Code Size 28, Lines 5, Definitions 2, Commands 3
    AssertEquals(28, Cmp.CodeSize);
    AssertEquals(5, Cmp.LineCount);
    AssertEquals(2, Cmp.ParamCount);
    AssertEquals(3, Cmp.CmdCount);
  finally
    Cmp.Free;
  end;
  Back := Reload('inc.cts');
  try
    AssertTrue(FindConst(Back, #$B3'inc'));
    AssertTrue(FindConst(Back, ':HB~INC'#$E1));
    AssertEquals('INC.TS', Back.IncludeScripts[0]);
    AssertEquals('HB', Back.IncludeScripts[1]);
    AssertEquals('HB~INC'#$E1, Back.Labels[0].Name);
  finally
    Back.Free;
  end;
end;

procedure TTestCompilerStrings.TestIncludeNameWithoutDir;
var
  Cmp, Back: TScriptCmp;
begin
  // like pro211 XBot.ts: include "XBotCmd" (found as scripts\XBotCmd.ts); the table entry is
  // the whole name (ShortFilename of a name with no '\')
  WriteBytes('scripts/Lib.ts', ':sub'#13#10'return'#13#10);
  WriteBytes('scripts/main.ts', 'include "Lib"'#13#10'gosub :lib~sub'#13#10);
  AssertEquals('', Compile('main', Cmp));
  Cmp.Free;
  Back := Reload('main.cts');
  try
    AssertEquals('LIB', Back.IncludeScripts[1]);
    AssertEquals('LIB~SUB', Back.Labels[0].Name);
  finally
    Back.Free;
  end;
end;

procedure TTestCompilerStrings.TestLoadAfterMissingCts;
var
  Cmp, Back: TScriptCmp;
  Msg: string;
  Res, Size: Integer;
begin
  // Zedbot z-login: load "_ck_equip_haggle_tracker.cts" (missing), then load "scripts\z-figmon.cts".
  // Oracle ({$I-}): the missing file fails with the header error and its I/O error stays pending;
  // the next load still works (Delphi's Reset/BlockRead run anyway, FPC's skip while InOutRes <> 0),
  // and the error is still pending after it (a later {$I+} getScriptVersion fails). Probed under
  // Wine: load missing, load good (writes a file: it ran), load missing, load good, getScriptVersion
  // stops the script.
  WriteBytes('scripts/good.ts', 'echo "hi"'#13#10);
  AssertEquals('', Compile('good', Cmp));
  Size := Cmp.CodeSize;
  Cmp.Free;
  Msg := '';
  Back := TScriptCmp.Create(FRef);
  try
    try
      Back.LoadFromFile('nothere.cts');
    except
      on E: Exception do
        Msg := E.Message;
    end;
  finally
    Back.Free;
  end;
  try
    AssertEquals('File is not a compiled TWX script', Msg);
    Back := Reload('good.cts');
    try
      AssertEquals('code loaded', Size, Back.CodeSize);
    finally
      Back.Free;
    end;
  finally
    Res := IOResult; // never leave it pending for the next test
  end;
  AssertTrue('the failed load''s I/O error is still pending', Res <> 0);
end;

procedure TTestCompilerStrings.TestMissingIncInclude;
var
  Cmp: TScriptCmp;
  Msg: string;
  Res: Integer;
begin
  // The original's TWXC.exe (twxc wrapper, twx/twx-original) on this script prints
  // "Unable to include pack2 subroutine 'nothere.inc', line 2 (INCMISS.TS)" and writes no .cts;
  // loading such a .ts in TWXP fails the same way and leaves an I/O error pending (h_ioerr C11).
  // (The port's twxc printed nothing at all: that error made FPC's WriteLn skip, apps/twxc.)
  WriteBytes('scripts/incmiss.ts', 'echo "a"'#13#10'include "nothere.inc"'#13#10'echo "b"'#13#10);
  try
    Msg := Compile('incmiss', Cmp);
    Cmp.Free;
  finally
    Res := IOResult; // never leave it pending for the next test
  end;
  AssertEquals('Unable to include pack2 subroutine ''nothere.inc'', line 2 (INCMISS.TS)', Msg);
  AssertFalse('no .cts', FileExists(FRoot + '/scripts/incmiss.cts'));
  AssertTrue('the failed include''s I/O error is pending', Res <> 0);
end;

initialization
  RegisterTest(TTestCompilerStrings);
end.
