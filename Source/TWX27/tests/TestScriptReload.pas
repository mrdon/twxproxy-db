{ Loading a script file that is already running (TModInterpreter.Load stops the earlier instance
  first, as the original's "MB - Stop script if it is already running" does).

  An instance that has halted is only stopped when its posted termination notice runs (TScript.
  SelfTerminate). The original posts a notice bound to the script object itself; when Load stops
  (frees) that instance before the notice runs, the notice later runs on the freed object: its
  StopByHandle(freed) is Stop(-1) (EListError; the original shows an error dialog and stalls) or,
  when a later script was allocated at the same address, stops that one. Owner decision
  2026-11-29 (docs/decisions.md): the port makes this safe; a notice whose script was already
  stopped does nothing. }
unit TestScriptReload;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestScriptReload = class(TTestCase)
  published
    // the same sub-script loaded twice; both instances halt
    procedure TestReloadHaltedScript;
    // the same sub-script loaded twice; the first halts, the second keeps running
    procedure TestReloadKeepsNewInstance;
  end;

implementation

uses
  Global,
  Script,
  TWXEvents,
  TestModules;

var
  LoopErrors: string;

procedure RecordLoopException(E: TObject);
begin
  if (E is Exception) then
    LoopErrors := LoopErrors + E.ClassName + ': ' + Exception(E).Message + '; '
  else
    LoopErrors := LoopErrors + E.ClassName + '; ';
end;

const
  MainScript =
    'load "scripts\child.ts"'#13#10 +
    'load "scripts\child.ts"'#13#10 +
    'waitFor "never arrives"'#13#10 +
    'halt'#13#10;
  // halts every time
  HaltScript =
    'halt'#13#10;
  // the first instance halts, a later one waits
  OnceScript =
    'fileExists $e "once.txt"'#13#10 +
    'if ($e)'#13#10 +
    '  waitFor "never arrives"'#13#10 +
    'end'#13#10 +
    'write "once.txt" "1"'#13#10 +
    'halt'#13#10;

// Load main.ts (which loads child.ts twice and then waits), run the posted events, and return the
// file names of the scripts still running, the exceptions the event loop caught in LoopErrors.
function RunReload(const Child: string; out Before: string): string;
var
  Dir: string;
  I, Rounds: Integer;
begin
  Dir := MakeTempDir('twxreload');
  ForceDirectories(Dir + '/scripts');
  WriteFileBytes(Dir + '/scripts/main.ts', MainScript);
  WriteFileBytes(Dir + '/scripts/child.ts', Child);
  // a fresh queue (earlier tests leave posted notifications of scripts they freed without a loop)
  SetHeadlessEventLoop(THeadlessEventLoop.Create);
  LoopErrors := '';
  LoopExceptionHandler := @RecordLoopException;
  CreateModules(Dir);
  try
    TWXInterpreter.Load(Dir + '\scripts\main.ts', TRUE);
    Before := '';
    for I := 0 to TWXInterpreter.Count - 1 do
      Before := Before + ExtractFileName(StringReplace(TWXInterpreter.Scripts[I].Cmp.ScriptFile, '\', '/', [rfReplaceAll])) + ' ';
    Rounds := 0;
    while (HeadlessLoop.PendingEvents > 0) and (Rounds < 10) do
    begin
      HeadlessLoop.ProcessPostedEvents;
      Inc(Rounds);
    end;
    Result := '';
    for I := 0 to TWXInterpreter.Count - 1 do
      Result := Result + ExtractFileName(StringReplace(TWXInterpreter.Scripts[I].Cmp.ScriptFile, '\', '/', [rfReplaceAll])) + ' ';
  finally
    FreeModules;
    LoopExceptionHandler := nil;
    // drop anything FreeModules posted
    SetHeadlessEventLoop(THeadlessEventLoop.Create);
    DeleteTree(Dir);
  end;
end;

procedure TTestScriptReload.TestReloadHaltedScript;
var
  Before, After: string;
begin
  After := RunReload(HaltScript, Before);
  // the first child was stopped by the second load; the second halted (its notice is pending)
  AssertEquals('running after load', 'main.ts child.ts ', Before);
  AssertEquals('no exception from a posted termination notice', '', LoopErrors);
  AssertEquals('running after the notices', 'main.ts ', After);
end;

procedure TTestScriptReload.TestReloadKeepsNewInstance;
var
  Before, After: string;
begin
  After := RunReload(OnceScript, Before);
  AssertEquals('running after load', 'main.ts child.ts ', Before);
  AssertEquals('no exception from a posted termination notice', '', LoopErrors);
  // the first instance's notice must not stop the second instance
  AssertEquals('running after the notices', 'main.ts child.ts ', After);
end;

initialization
  RegisterTest(TTestScriptReload);

end.
