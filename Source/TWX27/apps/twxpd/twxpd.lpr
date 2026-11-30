{
twxpd: headless TWX Proxy (port-plan §9 Phase 2/3).

The program follows TWXP.dpr: InitProgram (directories, modules, settings file, the original
command line switches), open the database, start the listener, run the start-up scripts, write
twxp.cfg, run the event loop until the terminal menu's Exit ($ X) or SIGINT/SIGTERM/SIGHUP/SIGQUIT, then
FinaliseProgram. The terminal `$` menu is the user interface; GUI actions report NotPorted.

  twxpd [options] [original TWXP switches]

Headless options (they stand in for the Setup form; everything else is the original's):
  --dir DIR               program directory (data\, scripts\, logs\, TWX2401.dat, twxp.cfg);
                          default: the directory of the executable, as the original
  --user-data             use the per-user data directory as the program directory instead
                          (made when missing; same layout): Linux $XDG_DATA_HOME/twxproxy, by
                          default ~/.local/share/twxproxy; macOS ~/Library/Application Support/
                          TWX Proxy; not on Windows (plat/TWXPlat.pas UserDataDir)
  --db NAME               open data\NAME.xdb (same as the original's "NAME.xdb" argument, but the
                          name keeps its case)
  --create                if data\NAME.xdb does not exist, create it as the Setup form does
                          ("Add", then "OK": TWXDatabase.CreateDatabase with the form's header)
  --sectors N             sectors for --create (Setup default 5000; 0..65535, the form's Word)
  --server-host HOST      server address for --create (required with --create)
  --server-port PORT      server port for --create (Setup default 2002)
  --listen-port PORT      listen port for --create (Setup default 2300), stored in the new database;
                          for an existing database use the original's /p PORT
  --use-login             Setup "Use Login Script" for --create (default off)
  --login-name NAME       Setup "Login Name" for --create (default empty)
  --password PASS         Setup "Password" for --create (default empty)
  --game LETTER           Setup "Game" letter for --create (first character; default ' ')
  --login-script FILE     Setup "Login Script" for --create (default Login.ts)
  --accept-external       Setup "Program" tab: accept external connections
  --external-address LIST Setup "Program" tab: external address list ("10.* 192.168.*")
                          The "Program" tab options are applied like the Setup form's OK
                          button, which also saves the settings file.
  --log-file FILE         append twxpd's own messages (everything it writes to stderr: start-up,
                          warnings, script window text, errors) to FILE as well, each line with a
                          local time stamp in front; also TWXP_LOG_FILE=FILE. A relative FILE is
                          relative to the program directory. If FILE cannot be opened twxpd says so
                          and exits with 2 before it creates or opens anything. This is not the
                          game session log (logs\) and not the trace (--trace).
  --version | --selftest | --help
Original switches: [NAME.xdb] [script [args]] /p PORT /script NAME [args] /dblist
  (/dbcreate and /sectors are accepted and ignored, as in the original)
  /p PORT                 listen on PORT instead of the database's port (not stored)

A second instance on the same directory behaves as the original's (tests/traps/instances): without a
database name it skips the databases another instance has open (none left: no database, no listener);
a database named on the command line opens even when another instance has it open (shared, as the
original), and listens on its own port or the /p PORT given.

Environment: TWXP_FAKE_NOW='YYYY-MM-DD HH:MM:SS' together with TWXP_TEST_MODE=1 pins the wall
clock (TESTS ONLY; see plat/TWXPlat.pas TWXNow).
}
program twxpd;

{$APPTYPE CONSOLE}

uses
{$IFDEF UNIX}
  BaseUnix,
{$ENDIF}
  SysUtils,
  Classes,
  IniFiles,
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
  ScriptCmd,
  TWXExport,
  Utility,
  Ansi,
  TWXEvents,
  TWXNet,
  TWXPlat,
  TWXFiles,
  TWXTrace,
  TWXBrand;

type
  TModuleClass = class of TTWXModule;
  TModuleType = (mtDatabase, mtBubble, mtExtractor, mtMenu, mtServer, mtInterpreter, mtClient, mtLog, mtGUI);

  // the Setup form's actions, run from the event loop like the form's button handlers
  THeadlessSetup = class(TObject)
  public
    procedure Run(Param: Pointer);
  end;

const
  // ModuleClasses: as TWXP.dpr (must line up with TModuleType; the order is the module index
  // used by Persistence, i.e. part of the settings file format)
  ModuleClasses: array[TModuleType] of TModuleClass = (TModDatabase, TModBubble, TModExtractor, TModMenu, TModServer, TModInterpreter, TModClient, TModLog, TModGUI);

var
  ProgramDir: string;
  Args: TStringList;          // the command line minus the headless options (the original parser's input)
  OptDir: string = '';
  OptUserData: Boolean = FALSE;
  OptDB: string = '';
  OptCreate: Boolean = FALSE;
  OptSectors: string = '5000';
  OptSectorsGiven: Boolean = FALSE;
  OptServerHost: string = '';
  OptServerPort: string = '2002';
  OptListenPort: string = '2300';
  OptListenGiven: Boolean = FALSE;
  OptUseLogin: Boolean = FALSE;
  OptLoginName: string = '';
  OptPassword: string = '';
  OptGame: string = '';
  OptLoginScript: string = 'Login.ts';
  OptAcceptExternal: Boolean = FALSE;
  OptTrace: string = '';
  OptTraceRedact: Boolean = FALSE;
  OptTraceNoteKey: Integer = -1;
  OptTraceNote: string = '';
  OptLogFile: string = '';
  OptExternalAddress: string = '';
  OptExternalGiven: Boolean = FALSE;
  HeadlessSetup: THeadlessSetup;
  // what the start-up was doing, for the message when it fails (StartupFailed)
  StartupStage: string = '';

function ParamCountX: Integer;
begin
  Result := Args.Count;
end;

function ParamStrX(I: Integer): string;
begin
  Result := Args[I - 1];
end;

function ModuleFactory(Module: TModuleType): TTWXModule;
var
  Globals: ITWXGlobals;
begin
  // TWXP.dpr: ModuleClasses[Module].Create(Application, PersistenceManager); the modules are
  // freed explicitly in FinaliseProgram, so no owner is needed here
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

procedure CreateModules;
var
  ModuleType: TModuleType;
begin
  SetTWXGUIBackend(TNullGUI.Create);
  TWXGlobalVars := TList.Create;
  TWXTimers := TList.Create;

  PersistenceManager := TPersistenceManager.Create(nil);
  PersistenceManager.OutputFile := SetupFile;

  for ModuleType := Low(TModuleType) to High(TModuleType) do
    ModuleFactory(ModuleType);
end;

procedure FreeModulesAndGlobals;
var
  I: Integer;
begin
  // TWXP.dpr FinaliseProgram's destruction order, except: TWXInterpreter and TWXGUI are freed
  // after TWXClient. The original frees them first and TWXClient's destructor (CloseClient ->
  // OnDisconnect when a server is connected) then calls TWXGUI.Connected and
  // TWXInterpreter.ProgramEvent on the freed objects. The interpreter's scripts are stopped at
  // the same point as in the original (StopAll is the first thing its destructor does), so the
  // late ProgramEvent finds no script, as the original's read of freed memory did.
  TWXInterpreter.StopAll(TRUE);
  TWXClient.Free;
  TWXInterpreter.Free;
  TWXGUI.Free;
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

{$HINTS OFF}
procedure InitProgram;
var
  I, J,
  Sectors   : Integer;
  DBName,
  Usage,
  Switch    : string;
  NewDB     : Boolean;
  S         : TSearchRec;
begin
  Randomize;
  ProgramDir := LogicalPath(GetCurrentDir); // lint:file-ok the program directory itself

  // Create dirs if they aren't there
  if not (DirectoryExists(ResolvePath(ProgramDir + '\data'))) then
  begin
    CreateDir(ResolveCreatePath(ProgramDir + '\data'));

    MessageDlg('Welcome to TWX Proxy!' + endl + endl +
    'This helper does not have a graphical terminal as usual' + endl +
    'Helpers do, so it is strongly recommended that you visit' + endl +
    'the WIKI before Continuing:' + endl + endl +
    'https://github.com/TW2002/twxp/wiki/Getting-Started' + endl + endl +
    'You will need to create a new database' + endl +
    'before connecting to a server.', mtInformation, [mbOk], 0);
  end;

  if not (DirectoryExists(ResolvePath(ProgramDir + '\scripts'))) then
    CreateDir(ResolveCreatePath(ProgramDir + '\scripts'));

  if not (DirectoryExists(ResolvePath(ProgramDir + '\logs'))) then
    CreateDir(ResolveCreatePath(ProgramDir + '\logs'));

  CreateModules;

  StartupStage := 'reading the settings file ' + SetupFile;
  PersistenceManager.LoadStateValues;
  StartupStage := '';
  TWXGUI.DatabaseName := '';
  TWXGUI.ListenPort := 0;
  TWXGUI.StartupScripts := TStringList.Create;
  // check command line values
  I := 1;
  while (I <= ParamCountX) do
  begin
    Usage := 'Usage:/ntwxp [database] /p <port#> /dblist';
    Switch := UpperCase(ParamStrX(I));

    // MB - Set Database name from first paramater
    //      for windows file association.
    if (Copy(Switch, 1, 1) <> '/') and (Length(Switch) > 0) then
    begin
      if ExtractFileExt(Switch) = '.XDB' then
        TWXGUI.DatabaseName := StripFileExtension(ShortFilename(Switch))
      else
      begin
        if (I = 1) then
        begin
          TWXGUI.StartupScripts.Add(Switch);
          TWXGUI.CmdLine := '';
          J := I;
          while (J <= ParamCountX) do
          begin
            if (Copy(ParamStrX(J), 1, 1) = '/') then
              break;

            TWXGUI.CmdLine := TWXGUI.CmdLine + ParamStrX(J) + ' ';

            Inc(J)
          end;
          TWXGUI.CmdLine := Trim(TWXGUI.CmdLine);
        end;
      end;

    end

    // EP - New Switches
    // Single Parameters
    else if (Switch = '/DBLIST') then
    begin
      // List Database Files
      WriteLn('You specified /dblist' + endl);
      SetCurrentDir(ResolvePath(ProgramDir));
      if (TWXFiles.FindFirst('data\*.xdb', faAnyFile, S) = 0) then
      begin
        repeat
          WriteLn(S.Name);
        until (TWXFiles.FindNext(S) <> 0);
        TWXFiles.FindClose(S);
      end;
      Exit;
    end

    // Multiple Parameters
    else if (ParamCountX > I) then
    begin
      Inc(I);
      // Alternate syntax for listening port, e.g. "twxproxy /p 2002"
      if Switch = '/P' then
      begin
        TWXGUI.ListenPort := StrToIntSafe(ParamStrX(I));
      end
      else if Switch = '/DBCREATE' then // Create a new Database
      begin
        // Get Database Name (unused by the original)
        DBName := ParamStrX(I);
        NewDB := TRUE;
      end
      else if Switch = '/SECTORS' then
      begin
        try
          Sectors := StrToIntSafe(ParamStrX(I));
          NewDB := TRUE;
        except
          TWXServer.Broadcast(Usage);
        end;
      end
      else if Switch = '/SCRIPT' then
      begin
        // Launch the specified script
        TWXGUI.StartupScripts.Add(ParamStrX(I));
        TWXGUI.CmdLine := '';
        J := I;
        while (J <= ParamCountX) do
        begin
          if (Copy(ParamStrX(J), 1, 1) = '/') then
            break;

          TWXGUI.CmdLine := TWXGUI.CmdLine + ParamStrX(J) + ' ';

          Inc(J)
        end;
        TWXGUI.CmdLine := Trim(TWXGUI.CmdLine);
      end;
    end; // End Multi-Parameters
  Inc(I);
  end; // End While (I <= ParamCount)
end;
{$HINTS ON}

procedure FinaliseProgram;
var
  IniFile     : TIniFile;
begin
  try
    // MB - Save the current database name amd Clost the database.
    TWXGUI.DatabaseName := StripFileExtension(ShortFilename(TWXDatabase.DatabaseName));
    TWXDatabase.CloseDatabase;

    IniFile := TIniFile.Create(ResolvePath(ProgramDir + '\twxp.cfg'));
    try
      Inifile.DeleteKey('Instances', StripFileExtension(ShortFilename(TWXGUI.DatabaseName)));
    finally
      Inifile.Free;
    end;

    PersistenceManager.SaveStateValues;
  except
    TWXServer.ClientMessage('Errror - Unable to save program state.');
  end;

  TWXServer.ClientMessage('TWXProxy is shutting down. Goodbye!');
  Sleep(500);

  try
    FreeModulesAndGlobals;
  except
    on E: Exception do
      MessageDlg('Exception occured trying to free modules: ' + E.Message, mtError, [mbOK], 0);
  end;
end;

procedure CreateConfig();
var
   IniFile     : TIniFile;
   Upgrade     : String;
begin
  ProgramDir := LogicalPath(GetCurrentDir); // lint:file-ok the program directory itself

  if not TWXFiles.FileExists(ProgramDir + '\twxp.cfg') then
  begin
    IniFile := TIniFile.Create(ResolveCreatePath(ProgramDir + '\twxp.cfg'));

    try
      IniFile.WriteString('TWX Proxy', 'Upgrade', '230401');  // YYMMDD
      if TWXGUI.DatabaseName <> '' then
        IniFile.WriteString('Instances', StripFileExtension(ShortFilename(TWXGUI.DatabaseName)), IntToStr(GetProcessID()));

      IniFile.WriteString('Bot:Mom', 'Name', 'Mind Over Matter Bot');
      IniFile.WriteString('Bot:Mom', 'Script', 'Mombot\mombot.cts');
      IniFile.WriteString('Bot:Mom', 'NameVar', '$BOT~BOT_NAME');
      IniFile.WriteString('Bot:Mom', 'CommsVar', '$SWITCHBOARD~BOT_NAME');
      IniFile.WriteString('Bot:Mom', 'LoginScript', 'Disabled');
      IniFile.WriteString('Bot:1045', 'Name', 'Legacy Mombot 3.1045');
      IniFile.WriteString('Bot:1045', 'Script', 'Mombot3\__mom_bot3_1045.cts');
      IniFile.WriteString('Bot:1045', 'NameVar', 'FILE:_MOM_{GAME}.bot');
      IniFile.WriteString('Bot:1045', 'LoginScript', 'Disabled');
      IniFile.WriteString('Bot:Zed', 'Name', 'Zed Bot Unleashed');
      IniFile.WriteString('Bot:Zed', 'Script', 'z-bot.cts');
      IniFile.WriteString('Bot:Zed', 'NameVar', '$Z_BOTNAME');
      IniFile.WriteString('Bot:Zed', 'LoginScript', 'z-login.cts');

      IniFile.WriteString('Bot:Mom',    'Theme', '8|~A[~CMombot~A]~5|^[0m^[1;36m|^[0m^[1;35m|^[0m^[32m|^[0m^[35m|^[0m^[1;33m');
      IniFile.WriteString('Bot:1045', 'Theme', '10|~A[~DMom 1044~A]~5|^[0m^[1;36m|^[0m^[1;35m|^[0m^[31m|^[0m^[33m|^[0m^[1;31m');
      IniFile.WriteString('Bot:Zed', 'Theme', '9|~B<<-=Z=->>|^[0m^[1;37m|^[0m^[1;37m|^[0m^[1;37m|^[0m^[1;37m|^[0m^[1;37m');

      IniFile.WriteString('QuickLoad', 'Ignore', 'LIBRARY,SOURCE,COMMAND');
      IniFile.WriteString('QuickLoadc', '1_', 'Xide Pack1');
      IniFile.WriteString('QuickLoad', '2_', 'Xide Pack2');
      IniFile.WriteString('QuickLoad', 'Al_', 'Alexio');
      IniFile.WriteString('QuickLoad', 'end_', 'Ender');
      IniFile.WriteString('QuickLoad', 'ep_', 'ElderProphit');
      IniFile.WriteString('QuickLoad', 'ck_', 'Cherokee');
      IniFile.WriteString('QuickLoad', 'dny_', 'Dynarri');
      IniFile.WriteString('QuickLoad', 'Kaus_', 'Kaus');
      IniFile.WriteString('QuickLoad', 'ls_', 'Lonestar');
      IniFile.WriteString('QuickLoad', 'oz_', 'Ozz');
      IniFile.WriteString('QuickLoad', 'ph_', 'Parrothead');
      IniFile.WriteString('QuickLoad', 'pro_', 'Promethies');
      IniFile.WriteString('QuickLoad', 'ram_', 'Rammer');
      IniFile.WriteString('QuickLoad', 'rin_', 'Rincrast');
      IniFile.WriteString('QuickLoad', 'vid_', 'Vid Kid');
      IniFile.WriteString('QuickLoad', 'wild_', 'Wildstar');
      IniFile.WriteString('QuickLoad', 'z_', 'Zed / Archie');
    finally
      IniFile.Free;
    end;
  end
  else
  begin
    IniFile := TIniFile.Create(ResolvePath(ProgramDir + '\twxp.cfg'));

    try
      Upgrade := IniFile.ReadString('TWX Proxy', 'Upgrade', '');

      if Upgrade <> '230401' then
      begin

        IniFile.WriteString('TWX Proxy', 'Upgrade', '230318');  // YYMMDD
        if TWXGUI.DatabaseName <> '' then
          IniFile.WriteString('Instances', StripFileExtension(ShortFilename(TWXGUI.DatabaseName)), IntToStr(GetProcessID()));

        IniFile.WriteString('Bot:Mom', 'Name', 'Mind Over Matter Bot');
        IniFile.WriteString('Bot:Mom', 'Script', 'Mombot\mombot.cts');
        IniFile.WriteString('Bot:Mom', 'NameVar', 'FILE:scripts\Mombot\games\{GAME}\bot.cfg');
        IniFile.WriteString('Bot:Mom', 'CommsVar', '$SWITCHBOARD~BOT_NAME');
        IniFile.WriteString('Bot:Mom', 'LoginScript', 'Disabled');
        IniFile.WriteString('Bot:1045', 'NameVar', 'FILE:_MOM_{GAME}.bot');
        IniFile.WriteString('Bot:1045', 'LoginScript', 'Disabled');
        IniFile.WriteString('Bot:Zed', 'NameVar', '$Z_BOTNAME');
        IniFile.WriteString('Bot:Zed', 'Script', 'z-bot.cts');
        IniFile.WriteString('Bot:Zed', 'LoginScript', 'z-login.cts');


        IniFile.WriteString('Bot:Mom',    'Theme', '8|~A[~CMombot~A]~5|^[0m^[1;36m|^[0m^[1;35m|^[0m^[32m|^[0m^[35m|^[0m^[1;33m');
        IniFile.WriteString('Bot:1045', 'Theme', '10|~A[~DMom 1044~A]~5|^[0m^[1;36m|^[0m^[1;35m|^[0m^[31m|^[0m^[33m|^[0m^[1;31m');
        IniFile.WriteString('Bot:Zed', 'Theme', '9|~B<<-=Z=->>|^[0m^[1;37m|^[0m^[1;37m|^[0m^[1;37m|^[0m^[1;37m|^[0m^[1;37m');

        IniFile.WriteString('QuickLoad', 'Ignore', 'LIBRARY,SOURCE,COMMAND');

      end;
    finally
      IniFile.Free;
    end;
  end

end;

// --------------------------------------------------------------------------- headless Setup

// FormSetup.btnSaveClick for a new game ("Add": the form's defaults, then the given values),
// FormSetup.btnOKMainClick for the "Program" tab. Values come from the command line.
procedure THeadlessSetup.Run(Param: Pointer);
var
  Error,
  S, DB    : string;
  Port,
  ListenPort,
  Sectors  : Word;
  I        : Integer;
  Head     : PDataHeader;
begin
  if OptCreate then
  begin
    // btnAddClick defaults: '<New Game>', '<Address>', 2002, 2300, 5000, no login, 'Login.ts'
    // btnSaveClick: verify values
    S := OptDB;
    StripChar(S, ';');
    StripChar(S, ':');
    StripChar(S, '?');

    Error := '';
    if ((S = '') or (Pos('<', S) > 0) or (Pos('>', S) > 0)) then
      Error := 'You must enter a valid name'
    else if (OptServerHost = '') then
      Error := 'You must enter a valid host';

    Val(OptServerPort, Port, I);
    if (I <> 0) then
      Error := 'You must enter a valid server port number';
    Val(OptListenPort, ListenPort, I);
    if (I <> 0) then
      Error := 'You must enter a valid listen port number';
    Val(OptSectors, Sectors, I);
    if (I <> 0) then
      Error := 'You must enter a valid number of sectors';

    if (Error <> '') then
    begin
      MessageDlg(Error, mtError, [mbOk], 0);
      Exit;
    end;

    Head := GetBlankHeader;
    Head^.Address := OptServerHost;
    Head^.Sectors := Sectors;
    Head^.ServerPort := Port;
    Head^.ListenPort := ListenPort;
    // btnSaveClick: the login fields as typed (string[40] fields truncate as the form's do)
    Head^.UseLogin := OptUseLogin;
    Head^.UseRLogin := FALSE;
    Head^.LoginName := OptLoginName;
    Head^.Password := OptPassword;
    Head^.LoginScript := OptLoginScript;
    Head^.IconFile := '';
    if (Length(OptGame) > 0) then
      Head^.Game := OptGame[1]
    else
      Head^.Game := ' ';

    // create new database
    SetCurrentDir(ResolvePath(ProgramDir));
    DB := 'data\' + S + '.xdb';
    if TWXFiles.FileExists(DB) then
      // the form asks "Replace existing file?"; headless never replaces
      MessageDlg(DB + #13 + 'This database already exists.' + #13 + 'Not replaced.', mtWarning, [mbOk], 0)
    else
    begin
      try
        TWXDatabase.CreateDatabase(DB, Head^);
      except
        MessageDlg('An error occured while trying to create the database', mtError, [mbOK], 0);
        FreeMem(Head);
        Exit;
      end;
    end;
    FreeMem(Head);
  end
  else
    DB := TWXDatabase.DatabaseName;

  // btnOKMainClick ("OK"): copy the Program-tab settings into the modules
  if OptExternalGiven or OptAcceptExternal then
  begin
    if (TWXServer.AcceptExternal <> OptAcceptExternal) or
       (OptExternalGiven and (TWXServer.ExternalAddress <> OptExternalAddress)) then
    begin
      TWXServer.AcceptExternal := OptAcceptExternal;
      if OptExternalGiven then
        TWXServer.ExternalAddress := OptExternalAddress;

      TWXServer.Broadcast(ANSI_15 + 'Closing all client connections... Goodbye!' + endl);
      TWXServer.Deactivate();
      TWXServer.Activate()
    end;
  end;

  // setup has changed, so update terminal menu
  TWXMenu.ApplySetup;

  // MB - Save object states to TWXS.dat
  try
    TWXDatabase.CloseDatabase;
    PersistenceManager.SaveStateValues;
  except
    TWXServer.ClientMessage('Errror - Unable to save program state.');
  end;

  // the selected game (UpdateGameList: 'data\' + the file's name)
  if (DB <> '') then
    TWXDatabase.DatabaseName := DB;
end;

// ----------------------------------------------------------------------- command line, signals

procedure Usage; forward;

function TakeOptions: Boolean;
var
  I, ErrPos: Integer;
  SectorsValue: Int64;
  WantVersion, WantHelp: Boolean;
  A: string;

  function Next: string;
  begin
    Inc(I);
    if (I > ParamCount) then
    begin
      WriteLn(StdErr, 'twxpd: ' + A + ' needs a value');
      Halt(2);
    end;
    Result := ParamStr(I);
  end;

begin
  Result := TRUE;
  WantVersion := FALSE;
  WantHelp := FALSE;
  Args := TStringList.Create;
  I := 1;
  while (I <= ParamCount) do
  begin
    A := ParamStr(I);
    if (A = '--dir') then OptDir := Next
    else if (A = '--user-data') then OptUserData := TRUE
    else if (A = '--version') then WantVersion := TRUE
    else if (A = '--help') or (A = '-h') then WantHelp := TRUE
    else if (A = '--db') then OptDB := Next
    else if (A = '--create') then OptCreate := TRUE
    else if (A = '--sectors') then
    begin
      OptSectors := Next;
      OptSectorsGiven := TRUE;
    end
    else if (A = '--server-host') then OptServerHost := Next
    else if (A = '--server-port') then OptServerPort := Next
    else if (A = '--listen-port') then
    begin
      OptListenPort := Next;
      OptListenGiven := TRUE;
    end
    else if (A = '--use-login') then OptUseLogin := TRUE
    else if (A = '--login-name') then OptLoginName := Next
    else if (A = '--password') then OptPassword := Next
    else if (A = '--game') then OptGame := Next
    else if (A = '--login-script') then OptLoginScript := Next
    else if (A = '--accept-external') then OptAcceptExternal := TRUE
    else if (A = '--trace') then OptTrace := Next
    else if (A = '--log-file') then OptLogFile := Next
    else if (A = '--trace-redact') then OptTraceRedact := TRUE
    else if (A = '--trace-note') then OptTraceNote := Next
    else if (A = '--trace-note-key') then
    begin
      if not TraceParseNoteKey(Next, OptTraceNoteKey) then
      begin
        WriteLn(StdErr, 'twxpd: --trace-note-key needs a byte value 1..31 (0 = no note key)');
        Halt(2);
      end;
    end
    else if (A = '--external-address') then
    begin
      OptExternalAddress := Next;
      OptExternalGiven := TRUE;
    end
    else if (Copy(A, 1, 2) = '--') then
    begin
      WriteLn(StdErr, 'twxpd: unknown option ' + A + ' (see --help)');
      Halt(2);
    end
    else
      Args.Add(A);
    Inc(I);
  end;
  // --version and --help answer whatever else was given (--help first, as before: it needs no state)
  if WantHelp then
  begin
    Usage;
    Halt(0);
  end;
  if WantVersion then
  begin
    WriteLn('twxpd: ' + ProductIdentity + ', headless');
    Halt(0);
  end;
  // FormSetup.btnSaveClick keeps the sector count in a Word (Val(tbSectors.Text, Sectors, I) with
  // Sectors: Word; Delphi's Val refuses a value that does not fit): 0..65535. FPC's Val into a Word
  // wraps instead, so the range is checked here, before anything is created.
  if OptSectorsGiven then
  begin
    Val(OptSectors, SectorsValue, ErrPos);
    if (ErrPos <> 0) or (SectorsValue < 0) or (SectorsValue > 65535) then
    begin
      WriteLn(StdErr, 'twxpd: --sectors ' + OptSectors + ': the number of sectors must be a whole ' +
        'number from 0 to 65535 (the original''s Setup form keeps it in a Word)');
      Halt(1);
    end;
  end;
  if OptCreate and (OptDB = '') then
  begin
    WriteLn(StdErr, 'twxpd: --create needs --db NAME');
    Halt(2);
  end;
  if OptListenGiven and not OptCreate then
    WriteLn(StdErr, 'twxpd: --listen-port only sets the port of a database made with --create; ' +
      'it is ignored (use the original''s /p PORT to listen on another port)');
end;

// ---------------------------------------------------------------------------------- log file

// --log-file FILE or TWXP_LOG_FILE=FILE: every line twxpd writes to stderr also goes to FILE, with
// the local time in front. StdErr's text driver is replaced by one that writes the bytes to the
// real stderr as before and hands them to the log line by line, so WriteLn(StdErr, ...) here, the
// core's WriteStdErr and the RTL's own messages are all covered. Nothing here runs without the option.
var
  LogHandle: THandle = feInvalidHandle;
  LogPending: string = ''; // the bytes of a line that has not ended yet

procedure LogWriteLine(const Line: string);
var
  S: string;
begin
  S := FormatDateTime('yyyy"-"mm"-"dd hh":"nn":"ss', Now) + ' ' + Line + LineEnding;
  FileSeek(LogHandle, 0, fsFromEnd); // appended even when the file was cut meanwhile (log rotation)
  FileWrite(LogHandle, S[1], Length(S));
end;

function LogTeeWrite(var T: TextRec): Integer;
var
  P: Integer;
  Line: string;
begin
  Result := 0;
  if (T.BufPos = 0) then
    Exit;
  FileWrite(T.Handle, T.BufPtr^, T.BufPos);
  SetLength(Line, T.BufPos);
  Move(T.BufPtr^, Line[1], T.BufPos);
  T.BufPos := 0;
  if (LogHandle <> feInvalidHandle) then
  begin
    LogPending := LogPending + Line;
    P := Pos(#10, LogPending);
    while (P > 0) do
    begin
      Line := Copy(LogPending, 1, P - 1);
      Delete(LogPending, 1, P);
      if (Line <> '') and (Line[Length(Line)] = #13) then
        SetLength(Line, Length(Line) - 1);
      LogWriteLine(Line);
      P := Pos(#10, LogPending);
    end;
  end;
end;

procedure StartLogFile;
var
  Name: string;
begin
  Name := OptLogFile;
  if (Name = '') then
    Name := GetEnvironmentVariable('TWXP_LOG_FILE');
  if (Name = '') then
    Exit;
  if FileExists(Name) then // lint:file-ok real path given by the user
    LogHandle := FileOpen(Name, fmOpenWrite or fmShareDenyNone) // lint:file-ok real path given by the user
  else
    LogHandle := FileCreate(Name, fmShareDenyNone, 438); // lint:file-ok real path given by the user
  if (LogHandle = feInvalidHandle) then
  begin
    WriteLn(StdErr, 'twxpd: cannot open log file ' + Name + ' (' + SysErrorMessage(GetLastOSError) + ')');
    Halt(2);
  end;
  Flush(StdErr);
  TextRec(StdErr).InOutFunc := @LogTeeWrite;
  TextRec(StdErr).FlushFunc := @LogTeeWrite;
  Now; // the test clock's notice (TWXPlat), if any, is written now and not from inside a log line
  WriteLn(StdErr, 'twxpd: ' + ProductIdentity + ', headless: log file ' + Name);
end;

procedure CloseLogFile;
begin
  if (LogHandle = feInvalidHandle) then
    Exit;
  if (LogPending <> '') then
    LogWriteLine(LogPending);
  LogPending := '';
  FileClose(LogHandle);
  LogHandle := feInvalidHandle;
end;

// The trace file (docs/trace.md): --trace FILE or TWXP_TRACE=FILE, relative to the program directory.
// Nothing here runs, and nothing is written, unless one of them is given.
procedure StartTrace;
var
  Name, Err: string;
  I: Integer;
  All: TStringList;
begin
  Name := OptTrace;
  if (Name = '') then
    Name := TraceEnvFile;
  if (Name = '') then
    Exit;
  if not TraceOpen(Name, GetCurrentDir, OptTraceRedact or TraceEnvRedact, Err) then // lint:file-ok the program directory itself
  begin
    WriteLn(StdErr, 'twxpd: ' + Err + ' (continuing without a trace)');
    Exit;
  end;
  if (OptTraceNoteKey >= 0) then
    TraceNoteKey := OptTraceNoteKey
  else if (TraceEnvNoteKey >= 0) then
    TraceNoteKey := TraceEnvNoteKey;
  All := TStringList.Create;
  try
    for I := 1 to ParamCount do
      All.Add(ParamStr(I));
    TraceStart('twxpd', ProductIdentity, TraceScrubArgs(All), GetCurrentDir); // lint:file-ok the program directory itself
  finally
    All.Free;
  end;
  Trace.Rec('options', ['db', OptDB, 'create', OptCreate, 'sectors', OptSectors, 'server_host', OptServerHost,
    'server_port', OptServerPort, 'listen_port', OptListenPort, 'use_login', OptUseLogin,
    'login_name', TRACE_REDACTED, 'password', TRACE_REDACTED, 'game', OptGame, 'login_script', OptLoginScript,
    'accept_external', OptAcceptExternal, 'external_address', OptExternalAddress, 'user_data', OptUserData]);
end;

{$IFDEF UNIX}
procedure OnStopSignal(Sig: cint); cdecl;
begin
  // only a flag: the loop finishes its round and FinaliseProgram runs on the main path
  EventLoop.Terminate;
end;

procedure InstallSignals;
var
  Act: SigActionRec;
begin
  FillChar(Act, SizeOf(Act), 0);
  Act.sa_handler := SigActionHandler(@OnStopSignal);
  Act.sa_flags := 0; // no SA_RESTART: the poll returns EINTR at once
  fpSigAction(SIGINT, @Act, nil);
  fpSigAction(SIGTERM, @Act, nil);
  fpSigAction(SIGHUP, @Act, nil);  // terminal closed / daemon reload: a clean stop, as SIGTERM
  fpSigAction(SIGQUIT, @Act, nil); // Ctrl+\: also a clean stop (no core dump)
  FillChar(Act, SizeOf(Act), 0);
  Act.sa_handler := SigActionHandler(SIG_IGN);
  fpSigAction(SIGPIPE, @Act, nil);
  // their default action ends the process with nothing saved; twxpd gives them no meaning
  fpSigAction(SIGUSR1, @Act, nil);
  fpSigAction(SIGUSR2, @Act, nil);
  fpSigAction(SIGALRM, @Act, nil);
end;
{$ELSE}
procedure InstallSignals;
begin
  // Windows: Ctrl+C ends the process (the original had no console); $ X is the clean exit. Every
  // console control event is reported on stderr first.
  ReportConsoleControlEvents('twxpd');
end;
{$ENDIF}

// every non-zero exit says why on stderr: Halt(N) and run-time errors (ErrorAddr) pass through here;
// an unhandled exception is reported where the main program catches it
var
  PrevExitProc: CodePointer;

procedure ReportExit;
begin
  ExitProc := PrevExitProc;
  if TraceOn then
  begin
    Trace.Rec('exit', ['code', ExitCode, 'clean', (ExitCode = 0) and (ErrorAddr = nil),
      'runtime_error', ErrorAddr <> nil]);
    TraceClose;
  end;
  if (ExitCode <> 0) then
  try
    if (ErrorAddr <> nil) then
      WriteLn(StdErr, 'twxpd: run-time error ', ExitCode, ' at $', HexStr(ErrorAddr), ': exiting with code ', ExitCode)
    else
      WriteLn(StdErr, 'twxpd: exiting with code ', ExitCode);
    Flush(StdErr);
    IOResult;
  except
  end;
  CloseLogFile;
end;

// The database named at start. When it cannot be opened the original only tells the connected
// terminals (there are none yet) and goes on without a database and without listening; twxpd does
// the same and says on stderr which file and why.
procedure OpenStartDatabase(const FileName: string);
begin
  TWXDatabase.OpenDataBase(FileName, TWXGUI.ListenPort);
  if not TWXDatabase.DataBaseOpen then
    WriteStdErr('twxpd: database ' + FileName + ' (' + ExpandFileName(ResolvePath(FileName)) +
      ') was not opened: ' + TWXDatabase.OpenFailure + '; running without a database, not listening');
end;

// An exception that escapes the start-up (before the event loop). TWXP.dpr has no handler there:
// the Delphi RTL's top-level handler shows "Exception <class> in module twxp.exe at <address>.
// <message>" and ends the program with exit code 1, nothing saved. twxpd says the same on stderr
// and exits with 1; the settings file is not touched. (A settings property that cannot be used no
// longer comes here: Persistence skips it and says so, docs/decisions.md 2026-11-29.)
procedure StartupFailed(E: Exception);
begin
  if TraceOn then
    Trace.Rec('startup.exception', ['stage', StartupStage, 'class', E.ClassName, 'message', TraceExc(E)]);
  if (StartupStage <> '') then
    WriteStdErr('twxpd: Exception ' + E.ClassName + ' while ' + StartupStage + ': ' + E.Message)
  else
    WriteStdErr('twxpd: Exception ' + E.ClassName + ' during start-up: ' + E.Message);
  if (Pos('settings file', StartupStage) > 0) then
    WriteStdErr('twxpd: the original stops here too and starts again only once ' + SetupFile +
      ' is moved away (the settings are then the defaults); the file is left as it is');
  Halt(1);
end;

// --------------------------------------------------------------------------------- selftest

function SelfTest: Integer;
var
  Dir, OldDir: string;
  Head: PDataHeader;
begin
  Result := 1;
  OldDir := GetCurrentDir; // lint:file-ok real path
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxpd-selftest-' + IntToStr(GetProcessID);
  if not ForceDirectories(Dir + PathDelim + 'data') then // lint:file-ok real temp path, not a logical name
  begin
    WriteLn(StdErr, 'selftest: cannot create ' + Dir);
    Exit;
  end;
  SetCurrentDir(Dir); // lint:file-ok real temp path, not a logical name
  ProgramDir := LogicalPath(Dir);

  CreateModules;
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
    FreeModulesAndGlobals;
    SetCurrentDir(OldDir); // lint:file-ok real path
    DeleteFile(Dir + PathDelim + 'data' + PathDelim + 'selftest.xdb'); // lint:file-ok real temp path
    RemoveDir(Dir + PathDelim + 'data'); // lint:file-ok real temp path
    RemoveDir(Dir); // lint:file-ok real temp path
  end;

  if (Result = 0) then
    WriteLn('selftest: OK');
end;

procedure Usage;
begin
  WriteLn('twxpd: ' + ProductIdentity + ', headless');
  WriteLn('usage: twxpd [--dir DIR | --user-data] [--db NAME [--create --server-host HOST [--server-port N]');
  WriteLn('             [--listen-port N] [--sectors N] [--use-login] [--login-name NAME]');
  WriteLn('             [--password PASS] [--game LETTER] [--login-script FILE]]]');
  WriteLn('             [--accept-external] [--external-address LIST] [--log-file FILE]');
  WriteLn('             [NAME.xdb] [script [args]] [/p PORT] [/script NAME [args]] [/dblist]');
  WriteLn('  --listen-port N is the new database''s port (--create only); /p PORT listens on PORT');
  WriteLn('  for any database without storing it (the original''s switch)');
  WriteLn('  --trace FILE        write a debug trace (every byte from the game server, scripts, menus) to FILE;');
  WriteLn('                      same as TWXP_TRACE=FILE; --trace-redact hides the stored password (docs/trace.md)');
  WriteLn('  --trace-note-key N  with a trace on, byte N (1..31, default 20 = Ctrl-T; 0 = none) typed in a terminal');
  WriteLn('                      adds a note to the trace (not sent to the server); TWXP_TRACE_NOTE_KEY=N');
  WriteLn('  --trace-note TEXT   write TEXT as a note record at start (a session label)');
  WriteLn('  --log-file FILE     append twxpd''s own messages (all it writes to stderr) to FILE as well, each line');
  WriteLn('                      with the local time in front; same as TWXP_LOG_FILE=FILE; relative to the program');
  WriteLn('                      directory; exit 2 if it cannot be opened. Not the session log or the trace');
  WriteLn('       twxpd --version | --selftest | --help');
  WriteLn('env: TWXP_FAKE_NOW=''YYYY-MM-DD HH:MM:SS'' with TWXP_TEST_MODE=1 freezes the wall clock (tests only)');
  WriteLn('env: TWXP_TRACE=FILE, TWXP_TRACE_REDACT=1 (see --trace; the trace file is private, docs/trace.md)');
  WriteLn('env: TWXP_LOG_FILE=FILE (see --log-file)');
end;

// ------------------------------------------------------------------------------------- main

var
  I          : Integer;
  S          : TSearchRec;
  fileDate   : Longint;
  FileName,
  dbFile     : string;
begin
  // `twxpd --resolve NAME`: the host name lookup helper of TWXNet (internal; it exits here)
  HandleResolverMode;
  PrevExitProc := ExitProc;
  ExitProc := @ReportExit;
  if (ParamCount = 1) and (ParamStr(1) = '--selftest') then
    Halt(SelfTest);

  TakeOptions;
  if OptUserData then
  begin
    if (OptDir <> '') then
    begin
      WriteLn(StdErr, 'twxpd: --dir and --user-data cannot be used together');
      Halt(2);
    end;
    OptDir := UserDataDir;
    if (OptDir = '') then
    begin
      WriteLn(StdErr, 'twxpd: --user-data: no per-user data directory on this system (HOME unset, or ' +
        'Windows); use --dir DIR');
      Halt(2);
    end;
    if not CreateUserDataDir(OptDir) then
    begin
      WriteLn(StdErr, 'twxpd: cannot create the data directory ' + OptDir);
      Halt(2);
    end;
    WriteLn(StdErr, 'twxpd: program directory ' + OptDir);
  end;
  if (OptDir = '') then
    OptDir := ExtractFilePath(ParamStr(0));
  if not SetCurrentDir(OptDir) then // lint:file-ok real path given by the user
  begin
    WriteLn(StdErr, 'twxpd: cannot enter program directory ' + OptDir);
    Halt(2);
  end;

  StartLogFile;
  StartTrace;
  InstallSignals;
  HeadlessSetup := THeadlessSetup.Create;
  try
  InitProgram;

  // --db NAME: the database to open (the original's "NAME.xdb" argument)
  if (OptDB <> '') and (TWXGUI.DatabaseName = '') then
    if TWXFiles.FileExists('data\' + OptDB + '.xdb') or not OptCreate then
      TWXGUI.DatabaseName := OptDB;

  if TWXGUI.DatabaseName <> '' then
    OpenStartDatabase('data\' + TWXGUI.DatabaseName + '.xdb')
  else
  begin
    dbFile := '';
    fileDate := 0;

    // MB - Load the last databse that isn't open
    if (TWXFiles.FindFirst('data\*.xdb', faAnyfile, S) = 0) then
    begin
    repeat
      // MB - Check to see if the file is open
      if FileOpenExclusive(ResolvePath('data\' + S.Name)) then
      Begin
        // MB - set the file name if it is newer
        if FileAge(ResolvePath('data\' + S.Name)) > fileDate then
        Begin
          fileDate := FileAge(ResolvePath('data\' + S.Name));
          dbFile := 'data\' + S.Name;
        End;
      End;
    until (TWXFiles.FindNext(S) <> 0);
    TWXFiles.FindClose(S);
    end;

    if OptCreate then
      // the Setup form, filled in from the command line, "clicked" from the event loop
      PostEvent(HeadlessSetup.Run, nil)
    else if dbFile <> '' then
      OpenStartDatabase(dbFile)
    else
    begin
      // the original shows its Setup form and waits there, with no database and no listener
      WriteStdErr('twxpd: no database to open (no data\*.xdb, or every one is open in another ' +
        'instance): not listening; give --db NAME (with --create for a new one)');
      TWXGUI.ShowForm(gfSetup);
    end;

  end;

  // the Setup form is never run for a database that exists: say so for each option it would have used
  if OptCreate and (TWXGUI.DatabaseName <> '') then
  begin
    WriteLn(StdErr, 'twxpd: --create ignored: database data\' + TWXGUI.DatabaseName +
      '.xdb already exists (nothing is created or changed)');
    if OptListenGiven then
      WriteLn(StdErr, 'twxpd: --listen-port ignored: database data\' + TWXGUI.DatabaseName +
        '.xdb already exists (use the original''s /p PORT to listen on another port)');
  end;

  // the Program-tab options for an existing database (Setup form opened later, then OK)
  if not OptCreate and (OptAcceptExternal or OptExternalGiven) then
    PostEvent(HeadlessSetup.Run, nil);

  if TWXDatabase.DataBaseOpen then
    TWXServer.Activate;

  for I := 0 to TWXGUI.StartupScripts.Count - 1 do
  begin
    Filename := ProgramDir + '\scripts\' + TWXGUI.StartupScripts[i];

    if (Pos('bot', LowerCase(ExtractFileName(Filename))) > 0) and
       (Pos('switchbot', LowerCase(ExtractFileName(Filename))) = 0)
    then
      TWXInterpreter.SwitchBot(Filename, '', True)
    else
      TWXInterpreter.Load(Filename, False)
  end;

  TWXGUI.StartupScripts.Free;
  // the original leaves the freed list in TWXGUI (a later save crashes or streams nothing);
  // nil streams the bytes of the original's successful saves (docs/decisions.md)
  TWXGUI.StartupScripts := nil;
  CreateConfig();
  if TraceOn then
  begin
    TraceSettings('startup complete');
    if (OptTraceNote <> '') then
      TraceNote('cmdline', 0, OptTraceNote);
  end;
  except
    on E: Exception do
      StartupFailed(E);
  end;

  try
    try
      // TWXP.dpr: repeat Application.HandleMessage until Application.Terminated
      EventLoop.Run;
    except
      // the loop reports what its handlers raise (HandleLoopException); this is the loop itself
      on E: Exception do
      begin
        if TraceOn then
          Trace.Rec('loop.unhandled_exception', ['class', E.ClassName, 'message', TraceExc(E)]);
        WriteLn(StdErr, 'twxpd: unhandled exception (' + E.ClassName + '): ' + E.Message);
        Flush(StdErr);
        ExitCode := 1;
      end;
    end;
  finally
    if TraceOn then
      Trace.Rec('shutdown', ['why', 'event loop ended']);
    FinaliseProgram;
  end;

  HeadlessSetup.Free;
  Args.Free;
end.
