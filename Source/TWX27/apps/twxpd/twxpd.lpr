{
twxpd: headless TWX Proxy (port-plan §9 Phase 3).

Phase 1 skeleton only: it proves that the whole core links without the LCL. The module set is
created exactly like apps/twxproxy/twxproxy.lpr (same classes, same order: the order is the
module index used by Persistence and is therefore file-format relevant, breakdown §0.7), with
the TNullGUI backend. There is no event loop and no networking yet (Phase 2/3).

  twxpd --version     print the version and exit
  twxpd --selftest    create the modules, create and open a 1000-sector database in a
                      temporary directory, close it, free the modules, exit 0
}
program twxpd;

{$APPTYPE CONSOLE}

uses
  SysUtils,
  Classes,
  Core,
  TWXGUIIntf,
  Persistence,
  Global,
  GUI,
  Database,
  Bubble,
  Process,
  Menu,
  TCP,
  Script,
  Log,
  ScriptCmd,
  TWXExport;

type
  TModuleClass = class of TTWXModule;
  TModuleType = (mtDatabase, mtBubble, mtExtractor, mtMenu, mtServer, mtInterpreter, mtClient, mtLog, mtGUI);

const
  // ModuleClasses: as apps/twxproxy/twxproxy.lpr (must line up with TModuleType)
  ModuleClasses: array[TModuleType] of TModuleClass = (TModDatabase, TModBubble, TModExtractor, TModMenu, TModServer, TModInterpreter, TModClient, TModLog, TModGUI);

var
  ProgramDir: string;

function ModuleFactory(Module: TModuleType): TTWXModule;
var
  Globals: ITWXGlobals;
begin
  // twxproxy.lpr: ModuleClasses[Module].Create(Application, PersistenceManager); the modules
  // are freed explicitly below in FinaliseModules' order, so no owner is needed here
  Result := ModuleClasses[Module].Create(nil, PersistenceManager);

  if (Result.GetInterface(ITWXGlobals, Globals)) then
    Globals.ProgramDir := ProgramDir;

  case Module of
    mtMenu: TWXMenu               := Result as TModMenu;
    mtDatabase: TWXDatabase       := Result as TModDatabase;
    mtLog: TWXLog                 := Result as TModLog;
    mtExtractor: TWXExtractor     := Result as TModExtractor;
    mtInterpreter: TWXInterpreter := Result as TModInterpreter;
    mtServer: TWXServer           := Result as TModServer;
    mtClient: TWXClient           := Result as TModClient;
    mtBubble: TWXBubble           := Result as TModBubble;
    mtGUI: TWXGUI                 := Result as TModGUI;
  end;
end;

procedure InitModules;
var
  ModuleType: TModuleType;
begin
  SetTWXGUIBackend(TNullGUI.Create);
  ProgramDir := GetCurrentDir;

  TWXGlobalVars := TList.Create;
  TWXTimers := TList.Create;

  PersistenceManager := TPersistenceManager.Create(nil);
  PersistenceManager.OutputFile := SetupFile;

  for ModuleType := Low(TModuleType) to High(TModuleType) do
    ModuleFactory(ModuleType);
end;

procedure FinaliseModules;
var
  I: Integer;
begin
  // twxproxy.lpr FinaliseProgram's destruction order
  TWXInterpreter.Free;
  TWXGUI.Free;
  TWXClient.Free;
  TWXServer.Free;
  TWXLog.Free;
  TWXMenu.Free;
  TWXDatabase.Free;
  TWXBubble.Free;
  TWXExtractor.Free;
  PersistenceManager.Free;

  for I := 0 to TWXGlobalVars.Count - 1 do
    TGlobalVarItem(TWXGlobalVars[I]).Destroy;
  TWXGlobalVars.Free;

  for I := 0 to TWXTimers.Count - 1 do
    TTimerItem(TWXTimers[I]).Destroy;
  TWXTimers.Free;
end;

function SelfTest: Integer;
var
  Dir, OldDir: string;
  Head: PDataHeader;
begin
  Result := 1;
  OldDir := GetCurrentDir;
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxpd-selftest-' + IntToStr(GetProcessID);
  if not ForceDirectories(Dir + PathDelim + 'data') then // lint:file-ok real temp path, not a logical name
  begin
    WriteLn(StdErr, 'selftest: cannot create ' + Dir);
    Exit;
  end;
  SetCurrentDir(Dir); // lint:file-ok real temp path, not a logical name

  InitModules;
  try
    Head := GetBlankHeader;
    try
      Head^.Sectors := 1000;
      TWXDatabase.CreateDatabase('data\selftest.xdb', Head^);
    finally
      FreeMem(Head);
    end;

    TWXDatabase.OpenDataBase('data\selftest.xdb', 0);
    if not TWXDatabase.DataBaseOpen then
      WriteLn(StdErr, 'selftest: database did not open')
    else if (TWXDatabase.DBHeader.Sectors <> 1000) then
      WriteLn(StdErr, 'selftest: wrong sector count ', TWXDatabase.DBHeader.Sectors)
    else
      Result := 0;
    TWXDatabase.CloseDataBase;
  finally
    FinaliseModules;
    SetCurrentDir(OldDir); // lint:file-ok real path
    DeleteFile(Dir + PathDelim + 'data' + PathDelim + 'selftest.xdb'); // lint:file-ok real temp path
    RemoveDir(Dir + PathDelim + 'data'); // lint:file-ok real temp path
    RemoveDir(Dir); // lint:file-ok real temp path
  end;

  if (Result = 0) then
    WriteLn('selftest: OK');
end;

begin
  if (ParamCount = 1) and (ParamStr(1) = '--version') then
  begin
    WriteLn('twxpd (TWX Proxy ' + ProgramVersion + ' port, headless; Phase 1 skeleton)');
    Halt(0);
  end;

  if (ParamCount = 1) and (ParamStr(1) = '--selftest') then
    Halt(SelfTest);

  WriteLn(StdErr, 'usage: twxpd --version | --selftest');
  WriteLn(StdErr, '(the headless runtime is Phase 3: no event loop or networking yet)');
  Halt(2);
end.
