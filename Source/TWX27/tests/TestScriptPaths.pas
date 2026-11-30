{ Scripts loaded by a full path, as the GUI's Load Script dialog, its Quick Load menu and the
  start-up script arguments give them.

  The original hands core what the Windows dialog returns, 'C:\TWX27\Scripts\x.ts', and builds the
  others as ProgramDir + '\scripts\x.ts'. Core takes these apart as Windows names: the short name
  is what follows the last '\' (listActiveScripts, the Stop Script menu, error texts), and the bot
  loader keeps a name as it is when it has 'scripts\' in it. Off Windows the port turns the native
  path into that form with TWXFiles.LogicalPath ('/tmp/prog/scripts/x.ts' is
  '\tmp\prog\scripts\x.ts') before core sees it (docs/decisions.md 2026-11-29 "Native paths"). }
unit TestScriptPaths;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestScriptPaths = class(TTestCase)
  private
    FDir: string;
    // the logical name of a file in the scratch program directory (Rel with '/')
    function Logical(const Rel: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    // Load Script dialog, ordinary script
    procedure TestLoadByFullPath;
    // Load Script dialog, a name with "bot" in it (TModInterpreter.SwitchBot)
    procedure TestBotByFullPath;
    // Quick Load menu and start-up arguments: ProgramDir + '\' + '\scripts\x.ts'
    procedure TestLoadFromProgramDir;
    // a script outside the program directory
    procedure TestLoadOutsideProgramDir;
  end;

implementation

uses
  Global,
  Script,
  TWXEvents,
  TWXFiles,
  TestModules;

const
  WaitScript =
    'waitFor "never arrives"'#13#10 +
    'halt'#13#10;

procedure TTestScriptPaths.SetUp;
begin
  FDir := MakeTempDir('twxpaths');
  ForceDirectories(FDir + PathDelim + 'scripts');
  ForceDirectories(FDir + PathDelim + 'elsewhere');
  WriteFileBytes(FDir + PathDelim + 'scripts' + PathDelim + 'plain.ts', WaitScript);
  WriteFileBytes(FDir + PathDelim + 'scripts' + PathDelim + 'mybot.ts', WaitScript);
  WriteFileBytes(FDir + PathDelim + 'elsewhere' + PathDelim + 'far.ts', WaitScript);
  SetHeadlessEventLoop(THeadlessEventLoop.Create);
  CreateModules(FDir);
end;

procedure TTestScriptPaths.TearDown;
begin
  FreeModules;
  SetHeadlessEventLoop(THeadlessEventLoop.Create);
  DeleteTree(FDir);
end;

function TTestScriptPaths.Logical(const Rel: string): string;
begin
  Result := LogicalPath(FDir + PathDelim + StringReplace(Rel, '/', PathDelim, [rfReplaceAll]));
end;

procedure TTestScriptPaths.TestLoadByFullPath;
var
  Name: string;
begin
  Name := Logical('scripts/plain.ts');
  AssertEquals('only Windows separators in ' + Name, 0, Pos('/', Name));
  TWXInterpreter.Load(Name, TRUE);
  AssertEquals('running', 1, TWXInterpreter.Count);
  AssertEquals(Name, TWXInterpreter.Scripts[0].Cmp.ScriptFile);
  AssertEquals('plain.ts', TWXInterpreter.Scripts[0].ScriptName);
end;

procedure TTestScriptPaths.TestBotByFullPath;
var
  Name: string;
begin
  Name := Logical('scripts/mybot.ts');
  TWXInterpreter.SwitchBot(Name, '', TRUE);
  AssertEquals('running', 1, TWXInterpreter.Count);
  AssertEquals(Name, TWXInterpreter.Scripts[0].Cmp.ScriptFile);
  AssertEquals('mybot.ts', TWXInterpreter.Scripts[0].ScriptName);
  // SwitchBot cuts ProgramDir + '\scripts\' off the name (the directory is spelled 'scripts' here)
  AssertEquals('mybot.ts', TWXInterpreter.ActiveBotScript);
end;

procedure TTestScriptPaths.TestLoadFromProgramDir;
begin
  // FormMain.OnQuickMenuItemClick: FProgramDir + '\' + ScriptName, ScriptName = '\scripts\<file>'
  TWXInterpreter.Load(TWXInterpreter.ProgramDir + '\' + '\scripts\plain.ts', TRUE);
  AssertEquals('running', 1, TWXInterpreter.Count);
  AssertEquals(Logical('scripts/plain.ts'), TWXInterpreter.Scripts[0].Cmp.ScriptFile);
  AssertEquals('plain.ts', TWXInterpreter.Scripts[0].ScriptName);
  AssertEquals('the program directory has only Windows separators', 0, Pos('/', TWXInterpreter.ProgramDir));
end;

procedure TTestScriptPaths.TestLoadOutsideProgramDir;
var
  Name: string;
begin
  Name := Logical('elsewhere/far.ts');
  TWXInterpreter.Load(Name, TRUE);
  AssertEquals('running', 1, TWXInterpreter.Count);
  AssertEquals('far.ts', TWXInterpreter.Scripts[0].ScriptName);
end;

initialization
  RegisterTest(TTestScriptPaths);

end.
