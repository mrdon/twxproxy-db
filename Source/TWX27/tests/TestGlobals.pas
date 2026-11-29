{ saveGlobal/loadGlobal/clearGlobals/listGlobals on ARRAY variables (owner decision 2026-11-29: the port
  makes array globals work; the original double-frees a shared element list, see core/ScriptCmd.pas
  CmdLoadGlobal and tests/traps/README.md). PORT-DEFINED behaviour: the script-visible results are
  compared by TestScriptTraps against tests/traps/port-defined/ (probes d_globarr, h_globarr); these
  tests check ownership:

  - TestStoredCopyIsIndependent: the stored global, the saving variable and every loaded variable
    hold distinct element objects at every depth (no shared object, so nothing can be freed twice).
  - TestNoLeakOrDoubleFree: a script that saves, re-saves, loads (also into variables that already
    have elements, from a script loaded while another holds a copy), lists and clears array globals
    many times, run in full module cycles; the heap in use after a cycle equals the heap before it
    (no leak), and the run must not raise (a double free raises in FPC's heap manager or, in the
    heaptrc build `twxtests-heap` that `make test` runs for this suite, is reported by heaptrc and
    fails the run). }
unit TestGlobals;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestGlobals = class(TTestCase)
  published
    procedure TestStoredCopyIsIndependent;
    procedure TestNoLeakOrDoubleFree;
  end;

implementation

uses
  Global,
  Script,
  ScriptRef,
  ScriptCmp,
  TWXEvents,
  TestModules;

// the command handlers as the interpreter calls them (from the command table)
procedure RunCmd(const Name: string; V: TVarParam);
var
  Params: array of TCmdParam;
begin
  SetLength(Params, 1);
  Params[0] := V;
  TWXInterpreter.ScriptRef.Cmds[TWXInterpreter.ScriptRef.FindCmd(Name)].onCmd(nil, Params);
end;

procedure CollectVars(V: TVarParam; List: TList);
var
  I: Integer;
begin
  List.Add(V);
  for I := 0 to V.ArrayData.Count - 1 do
    CollectVars(TVarParam(V.ArrayData[I]), List);
end;

function FindGlobal(const Name: string): TGlobalVarItem;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to TWXGlobalVars.Count - 1 do
    if (TGlobalVarItem(TWXGlobalVars[I]).Name = Name) then
      Result := TGlobalVarItem(TWXGlobalVars[I]);
end;

function Idx(const A: array of string): TStringArray;
var
  I: Integer;
begin
  SetLength(Result, Length(A));
  for I := 0 to High(A) do
    Result[I] := A[I];
end;

procedure TTestGlobals.TestStoredCopyIsIndependent;
var
  Dir: string;
  Src, Dst, Other: TVarParam;
  Item: TGlobalVarItem;
  A, B: TList;
  I: Integer;
begin
  Dir := MakeTempDir('twxglob');
  CreateModules(Dir);
  A := TList.Create;
  B := TList.Create;
  Src := TVarParam.Create;
  Dst := TVarParam.Create;
  Other := TVarParam.Create;
  try
    Src.Name := '$ARR';
    Src.SetArray([2, 3]);
    Src.GetIndexVar(Idx(['2', '3'])).Value := 'deep';
    Src.GetIndexVar(Idx(['1'])).GetIndexVar(Idx(['2'])).GetIndexVar(Idx(['dyn'])).Value := 'sparse';
    RunCmd('SAVEGLOBAL', Src);
    Src.GetIndexVar(Idx(['2', '3'])).Value := 'changed after save';

    Item := FindGlobal('$ARR');
    AssertNotNull('global stored', Item);
    AssertEquals('static size stored', 2, Item.ArraySize);
    AssertEquals('elements stored', 2, Item.ArrayData.Count);
    AssertEquals('deep element copied, not referenced', 'deep',
      TVarParam(TVarParam(Item.ArrayData[1]).ArrayData[2]).Value);

    // a variable that already has elements: they are replaced (freed, not leaked)
    Dst.Name := '$ARR';
    Dst.SetArray([5]);
    RunCmd('LOADGLOBAL', Dst);
    Other.Name := '$ARR';
    RunCmd('LOADGLOBAL', Other);
    AssertEquals('loaded size', 2, Dst.ArraySize);
    AssertEquals('loaded elements', 2, Dst.ArrayData.Count);
    AssertEquals('loaded deep value', 'deep', Dst.GetIndexVar(Idx(['2', '3'])).Value);
    AssertEquals('loaded sparse nested value', 'sparse', Other.GetIndexVar(Idx(['1', '2', 'dyn'])).Value);

    // no element object is shared between the source, the global and the two loaded variables
    CollectVars(Src, A);
    CollectVars(Dst, A);
    CollectVars(Other, A);
    for I := 0 to Item.ArrayData.Count - 1 do
      CollectVars(TVarParam(Item.ArrayData[I]), A);
    for I := 0 to A.Count - 1 do
    begin
      AssertTrue('an element object is shared', B.IndexOf(A[I]) < 0);
      B.Add(A[I]);
      AssertTrue('an element list is shared', B.IndexOf(TVarParam(A[I]).ArrayData) < 0);
      B.Add(TVarParam(A[I]).ArrayData);
    end;

    // changing a loaded copy changes neither the global nor the other copy
    Dst.GetIndexVar(Idx(['1', '1'])).Value := 'mine';
    AssertEquals('other copy unchanged', '0', Other.GetIndexVar(Idx(['1', '1'])).Value);
    AssertEquals('global unchanged', '0', TVarParam(TVarParam(Item.ArrayData[0]).ArrayData[0]).Value);

    // re-saving replaces the stored copy
    RunCmd('SAVEGLOBAL', Dst);
    AssertEquals('re-saved', 'mine', TVarParam(TVarParam(FindGlobal('$ARR').ArrayData[0]).ArrayData[0]).Value);
    AssertEquals('still one global', 1, TWXGlobalVars.Count);
  finally
    Src.Free;
    Dst.Free;
    Other.Free;
    A.Free;
    B.Free;
    FreeModules;
    DeleteTree(Dir);
  end;
end;

const
  // the scenario: every array-global path, many times; results go to glob-out.txt
  MainScript =
    'clearGlobals'#13#10 +
    'setVar $i 0'#13#10 +
    'while ($i < 40)'#13#10 +
    '  load "scripts\glob_save.ts"'#13#10 +
    '  load "scripts\glob_load.ts"'#13#10 +
    '  add $i 1'#13#10 +
    'end'#13#10 +
    'listGlobals $n $v'#13#10 +
    'write "glob-out.txt" "n=" & $n'#13#10 +
    'clearGlobals'#13#10 +
    'clearGlobals'#13#10 +
    'halt'#13#10;
  SaveScript =
    'setArray $a 3 2'#13#10 +
    'setVar $a[1][1] "x"'#13#10 +
    'setVar $a[3][2] "y"'#13#10 +
    'setVar $a[2][1][deep] "z"'#13#10 +
    'saveGlobal $a'#13#10 +
    'setVar $a[1][1] "x2"'#13#10 +
    'saveGlobal $a'#13#10 +
    'setVar $d[7] "seven"'#13#10 +
    'setVar $d[7][k] "kay"'#13#10 +
    'setVar $d "top"'#13#10 +
    'saveGlobal $d'#13#10 +
    'setVar $s "scalar"'#13#10 +
    'saveGlobal $s'#13#10 +
    'listGlobals $gn $gv'#13#10 +
    'halt'#13#10;
  LoadScript =
    'setArray $a 9'#13#10 +
    'loadGlobal $a'#13#10 +
    'loadGlobal $a'#13#10 +
    'setVar $d[old] "o"'#13#10 +
    'loadGlobal $d'#13#10 +
    'setArray $s 2'#13#10 +
    'loadGlobal $s'#13#10 +
    'load "scripts\glob_load2.ts"'#13#10 +
    'write "glob-out.txt" $a[1][1] & " " & $a[3][2] & " " & $a[2][1][deep] & " " & $d & " " & $d[7][k] & " " & $s'#13#10 +
    'halt'#13#10;
  Load2Script =
    'loadGlobal $a'#13#10 +
    'setVar $a[1][1] "theirs"'#13#10 +
    'saveGlobal $a'#13#10 +
    'loadGlobal $d'#13#10 +
    'halt'#13#10;

procedure RunCycle(const Dir: string);
begin
  // a fresh queue (earlier tests leave posted notifications of scripts they freed without a loop)
  SetHeadlessEventLoop(THeadlessEventLoop.Create);
  CreateModules(Dir);
  try
    TWXInterpreter.Load(Dir + '\scripts\glob_main.ts', TRUE);
    // the posted terminations are NOT processed: every script here is freed by Load (a script file
    // loaded again stops its earlier instance) or by FreeModules (StopAll), and the earlier instances'
    // pending NotifyTerminate would run on the freed script (the original's behaviour: it reads the freed
    // object and raises EListError from Stop(-1); under heaptrc an access violation). The fresh queue
    // of the next cycle drops them.
  finally
    FreeModules;
  end;
end;

procedure TTestGlobals.TestNoLeakOrDoubleFree;
var
  Dir, Out: string;
  Before, After: PtrUInt;
  Lines: TStringList;
begin
  Dir := MakeTempDir('twxglobheap');
  ForceDirectories(Dir + '/scripts');
  WriteFileBytes(Dir + '/scripts/glob_main.ts', MainScript);
  WriteFileBytes(Dir + '/scripts/glob_save.ts', SaveScript);
  WriteFileBytes(Dir + '/scripts/glob_load.ts', LoadScript);
  WriteFileBytes(Dir + '/scripts/glob_load2.ts', Load2Script);
  Lines := TStringList.Create;
  try
    RunCycle(Dir); // warm-up: one-time allocations (RTL, resource strings)
    DeleteFile(Dir + '/glob-out.txt');
    Before := GetFPCHeapStatus.CurrHeapUsed;
    RunCycle(Dir);
    After := GetFPCHeapStatus.CurrHeapUsed;
    Out := ReadFileBytes(Dir + '/glob-out.txt');
    Lines.Text := Out;
    AssertEquals('result lines (40 loads + the count)', 41, Lines.Count);
    // each round's glob_save re-saves $a (so glob_load2's save of the round before is replaced), and
    // glob_load2 changing ITS copy while glob_load holds one leaves glob_load's copy alone
    AssertEquals('first round', 'x2 y z top kay scalar', Lines[0]);
    AssertEquals('last round', 'x2 y z top kay scalar', Lines[39]);
    AssertEquals('globals listed', 'n=3', Lines[40]);
    AssertEquals('heap in use after a full cycle (bytes leaked)', 0, Int64(After) - Int64(Before));
  finally
    Lines.Free;
    DeleteTree(Dir);
  end;
end;

initialization
  RegisterTest(TTestGlobals);

end.
