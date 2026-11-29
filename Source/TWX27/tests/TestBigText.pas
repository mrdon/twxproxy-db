{ padLeft, padRight, center and repeat: the same bytes as the original's piece-by-piece loops for sane
  counts, and the original's out-of-memory stop for a count near 2^31 (oracle probes out/probes big,
  big2, 2026-11-29: the original fails with "Unknown script run-time error"; the port used to try to
  build a 2 GB text and hang). }
unit TestBigText;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestBigText = class(TTestCase)
  published
    procedure TestSameTextAsTheLoops;
    procedure TestHugeCountStopsTheScript;
  end;

implementation

uses
  Global,
  TWXEvents,
  TestModules;

// run Script as scripts\t.ts in a fresh program directory; the bytes of out.txt it wrote ('' if none)
function RunScript(const Script: string): string;
var
  Dir: string;
begin
  Dir := MakeTempDir('twxbig');
  ForceDirectories(Dir + '/scripts');
  WriteFileBytes(Dir + '/scripts/t.ts', Script);
  SetHeadlessEventLoop(THeadlessEventLoop.Create);
  CreateModules(Dir);
  try
    TWXInterpreter.Load(Dir + '\scripts\t.ts', TRUE);
    Result := '';
    if FileExists(Dir + '/out.txt') then
      Result := ReadFileBytes(Dir + '/out.txt');
  finally
    FreeModules;
    SetHeadlessEventLoop(THeadlessEventLoop.Create);
    DeleteTree(Dir);
  end;
end;

// the original's loops (ScriptCmd before 2026-11-29)
function OldPad(const V: string; Count: Integer; const P: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := Length(V) to Count - 1 do
    Result := Result + P;
end;

function OldRepeat(Count: Integer; const P: string): string;
var
  I, C: Integer;
  L, R: string;
begin
  if Length(P) = 1 then
  begin
    Result := '';
    for I := 0 to Count - 1 do
      Result := Result + P;
    Exit;
  end;
  L := '';
  R := '';
  C := 1;
  for I := 0 to Trunc(Count / 2 - 1) do
  begin
    L := L + P[C];
    R := P[C] + R;
    C := C + 1;
    if (C > Length(P)) then
      C := 1;
  end;
  if Length(L + R) < Count then
    L := L + P[C];
  Result := L + R;
end;

procedure TTestBigText.TestSameTextAsTheLoops;
const
  Counts: array[0..6] of Integer = (0, 1, 2, 3, 7, 10, 25);
  Pads: array[0..2] of string = ('x', 'ab', 'abc');
var
  S, Want: string;
  I, J: Integer;
begin
  S := '';
  Want := '';
  for I := Low(Counts) to High(Counts) do
    for J := Low(Pads) to High(Pads) do
    begin
      S := S + 'setVar $s "q"'#13#10'padLeft $s ' + IntToStr(Counts[I]) + ' "' + Pads[J] + '"'#13#10 +
        'write "out.txt" "[" $s "]"'#13#10 +
        'setVar $s "q"'#13#10'padRight $s ' + IntToStr(Counts[I]) + ' "' + Pads[J] + '"'#13#10 +
        'write "out.txt" "[" $s "]"'#13#10 +
        'repeat $s ' + IntToStr(Counts[I]) + ' "' + Pads[J] + '"'#13#10 +
        'write "out.txt" "[" $s "]"'#13#10;
      Want := Want + '[' + OldPad('q', Counts[I], Pads[J]) + 'q]'#13#10 +
        '[q' + OldPad('q', Counts[I], Pads[J]) + ']'#13#10 +
        '[' + OldRepeat(Counts[I], Pads[J]) + ']'#13#10;
    end;
  S := S + 'setVar $s "ab"'#13#10'padLeft $s 5'#13#10'write "out.txt" "[" $s "]"'#13#10 +
    'setVar $s "ab"'#13#10'center $s 7'#13#10'write "out.txt" "[" $s "]"'#13#10 +
    'setVar $s "ab"'#13#10'center $s 8 "-="'#13#10'write "out.txt" "[" $s "]"'#13#10 +
    'setVar $s "abcdef"'#13#10'center $s 3'#13#10'write "out.txt" "[" $s "]"'#13#10 + 'halt'#13#10;
  Want := Want + '[   ab]'#13#10'[  ab   ]'#13#10'[-=-=-=ab-=-=-=]'#13#10'[abcdef]'#13#10;
  AssertEquals(Want, RunScript(S));
end;

procedure TTestBigText.TestHugeCountStopsTheScript;
const
  Cmds: array[0..4] of string = ('padLeft $s 2147483647', 'padRight $s 2147483647', 'center $s 2147483647',
    'repeat $s 2147483647 "x"', 'repeat $s 2147483647 "xy"');
var
  I: Integer;
begin
  for I := Low(Cmds) to High(Cmds) do
    AssertEquals(Cmds[I], 'before'#13#10,
      RunScript('write "out.txt" "before"'#13#10'setVar $s "ab"'#13#10 + Cmds[I] + #13#10 +
        'write "out.txt" "after"'#13#10'halt'#13#10));
end;

initialization
  RegisterTest(TTestBigText);

end.
