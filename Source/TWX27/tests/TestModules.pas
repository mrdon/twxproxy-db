{ Test helpers: the module set as apps/twxpd/twxpd.lpr (and apps/twxproxy/twxproxy.lpr) create
  it, with the TNullGUI backend, in a scratch program directory. }
unit TestModules;

interface

uses
  SysUtils,
  Classes;

// Create the nine modules in the original order with ProgramDir = Dir (also made the cwd), as its
// logical name (TWXFiles.LogicalPath), which is what the programs set.
procedure CreateModules(const Dir: string);
// Free them in twxproxy.lpr FinaliseProgram's order and restore the cwd.
procedure FreeModules;

// Make Dir the current directory again after a test ran in a temporary directory it is about to
// delete. On Windows (and under Wine) each drive keeps a current directory: leaving the deleted
// temp directory as the temp drive's would make FPC's ForceDirectories (it checks
// DirectoryExists('C:')) fail for every later temporary directory. Hop through the temp root first.
procedure RestoreCurrentDir(const Dir: string);
function MakeTempDir(const Prefix: string): string;
procedure DeleteTree(const Dir: string);
function ReadFileBytes(const FileName: string): string;
procedure WriteFileBytes(const FileName, Data: string);

implementation

uses
  Core,
  TWXGUIIntf,
  Persistence,
  Global,
  GUI,
  Database,
  Bubble,
  TWXProcess,
  Menu,
  TCP,
  Script,
  Log,
  TWXFiles;

type
  TModuleClass = class of TTWXModule;
  TModuleType = (mtDatabase, mtBubble, mtExtractor, mtMenu, mtServer, mtInterpreter, mtClient, mtLog, mtGUI);

const
  ModuleClasses: array[TModuleType] of TModuleClass = (TModDatabase, TModBubble, TModExtractor, TModMenu, TModServer, TModInterpreter, TModClient, TModLog, TModGUI);

var
  OldDir: string;

procedure CreateModules(const Dir: string);
var
  M: TModuleType;
  Module: TTWXModule;
  Globals: ITWXGlobals;
begin
  OldDir := GetCurrentDir;
  SetCurrentDir(Dir);
  SetTWXGUIBackend(TNullGUI.Create);
  TWXGlobalVars := TList.Create;
  TWXTimers := TList.Create;
  PersistenceManager := TPersistenceManager.Create(nil);
  PersistenceManager.OutputFile := SetupFile;
  for M := Low(TModuleType) to High(TModuleType) do
  begin
    Module := ModuleClasses[M].Create(nil, PersistenceManager);
    if Module.GetInterface(ITWXGlobals, Globals) then
      Globals.ProgramDir := LogicalPath(Dir); // as the programs set it
    Globals := nil;
    case M of
      mtMenu: TWXMenu := Module as TModMenu;
      mtDatabase: TWXDatabase := Module as TModDatabase;
      mtLog: TWXLog := Module as TModLog;
      mtExtractor: TWXExtractor := Module as TModExtractor;
      mtInterpreter: TWXInterpreter := Module as TModInterpreter;
      mtServer: TWXServer := Module as TModServer;
      mtClient: TWXClient := Module as TModClient;
      mtBubble: TWXBubble := Module as TModBubble;
      mtGUI: TWXGUI := Module as TModGUI;
    end;
  end;
end;

procedure FreeModules;
var
  I: Integer;
begin
  FreeAndNil(TWXInterpreter);
  FreeAndNil(TWXGUI);
  FreeAndNil(TWXClient);
  FreeAndNil(TWXServer);
  FreeAndNil(TWXLog);
  FreeAndNil(TWXMenu);
  FreeAndNil(TWXDatabase);
  FreeAndNil(TWXBubble);
  FreeAndNil(TWXExtractor);
  FreeAndNil(PersistenceManager);
  // as twxpd's FreeModulesAndGlobals: the global variables (and their array copies) are freed once
  for I := 0 to TWXGlobalVars.Count - 1 do
    TGlobalVarItem(TWXGlobalVars[I]).Free;
  FreeAndNil(TWXGlobalVars);
  for I := 0 to TWXTimers.Count - 1 do
    TTimerItem(TWXTimers[I]).Free;
  FreeAndNil(TWXTimers);
  RestoreCurrentDir(OldDir);
end;

procedure RestoreCurrentDir(const Dir: string);
begin
  SetCurrentDir(GetTempDir(FALSE));
  SetCurrentDir(Dir);
end;

function MakeTempDir(const Prefix: string): string;
begin
  Result := ExcludeTrailingPathDelimiter(GetTempDir(FALSE)) + PathDelim + Prefix + '-' +
    IntToStr(GetProcessID) + '-' + IntToStr(Random(1000000));
  ForceDirectories(Result + PathDelim + 'data');
end;

procedure DeleteTree(const Dir: string);
var
  SR: TSearchRec;
begin
  if SysUtils.FindFirst(Dir + PathDelim + '*', faAnyFile or faDirectory, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then
        Continue;
      if (SR.Attr and faDirectory) <> 0 then
        DeleteTree(Dir + PathDelim + SR.Name)
      else
        SysUtils.DeleteFile(Dir + PathDelim + SR.Name);
    until SysUtils.FindNext(SR) <> 0;
  finally
    SysUtils.FindClose(SR);
  end;
  RemoveDir(Dir);
end;

function ReadFileBytes(const FileName: string): string;
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if (F.Size > 0) then
      F.ReadBuffer(Result[1], F.Size);
  finally
    F.Free;
  end;
end;

procedure WriteFileBytes(const FileName, Data: string);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmCreate);
  try
    if (Data <> '') then
      F.WriteBuffer(Data[1], Length(Data));
  finally
    F.Free;
  end;
end;

end.
