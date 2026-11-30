{
Copyright (C) 2005  Remco Mulder

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; if not, write to the Free Software
Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA

For source notes please refer to Notes.txt
For license terms please refer to GPL.txt.

These files should be stored in the root of the compression you
received this source in.
}
program TWXP;

// Port (Phase 4): the GUI program, TWXP.dpr on the LCL. Same module creation order (the module
// index is part of the settings file), same start-up and shutdown sequence, same command line
// switches. What changed, and why:
//   * TMessageHandler/Application.OnMessage (WM_USER notifications) is replaced by the core's
//     event loop running on the LCL main loop (gui/LclEventLoop.pas); the GUI backend of the
//     core is gui/LclGUI.pas (installed before the modules are created).
//   * file access goes through ResolvePath (logical Windows-style names, case-insensitive), the
//     exclusive-open probe through TWXPlat.FileOpenExclusive (was CreateFile with share mode 0).
//   * FinaliseProgram frees TWXInterpreter and TWXGUI after TWXClient and leaves no freed
//     StartupScripts list behind, as twxpd does (docs/decisions.md: the original's order is a
//     use-after-free; its saves often fail silently).

uses
  Interfaces,
  Forms,
  Classes,
  SysUtils,
  IniFiles,
  FormMain,
  FormSetup,
  TWXProcess,
  Script,
  Menu,
  Database,
  Utility,
  FormHistory,
  Bubble,
  Log,
  ScriptCmd,
  TWXExport,
  ScriptCmp,
  Ansi,
  ScriptRef,
  FormAbout,
  TWXBrand,
  TCP,
  FormScript,
  Core,
  Global,
  Persistence,
  GUI,
  Observer,
  Encryptor,
  TWXGUIIntf,
  TWXEvents,
  TWXNet,
  TWXPlat,
  TWXFiles,
  TWXTrace,
  LclEventLoop,
  LclGUI,
  UILook
{$IFDEF TWXP_LAYOUTCHECK}
  // test builds only (build-gui.mk layoutcheck, tests/gui/check_clipping.py)
  , LayoutCheck
{$ENDIF}
  ;

// Port: the program's icon (MAINICON) on every OS, not only Windows: Application.Icon, which the
// tray shows until a database is opened, also when twxp.dll is missing
{$R ..\..\TWXP.res}

type
  TModuleClass = class of TTWXModule;
  TModuleType = (mtDatabase, mtBubble, mtExtractor, mtMenu, mtServer, mtInterpreter, mtClient, mtLog, mtGUI);

const
  // ModuleClasses: Must line up with TModuleType for constructors to work properly
  ModuleClasses: array[TModuleType] of TModuleClass = (TModDatabase, TModBubble, TModExtractor, TModMenu, TModServer, TModInterpreter, TModClient, TModLog, TModGUI);

var
// MB - Moved to global, so that we can save object states in Setup Form
//  PersistenceManager: TPersistenceManager;
  ProgramDir: string;

function ModuleFactory(Module: TModuleType): TTWXModule;
var
  Globals: ITWXGlobals;
begin
  Result := ModuleClasses[Module].Create(Application, PersistenceManager);

  if (Result.GetInterface(ITWXGlobals, Globals)) then
  begin
    // set globals for this module
    Globals.ProgramDir := ProgramDir;
  end;

  // Not ideal.  This completely breaks the idea behind the factory method.  Having
  // all of these objects existing in a global scope destroys the modularity of
  // the application but is unfortunately necessary because of their current
  // interdependency.  The vision was to have each module abstracted through the
  // use of interfaces - I just never had time to pull this off.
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
{$HINTS OFF}
procedure InitProgram;
var
  I, J,
  Sectors   : Integer;
  DBName,
  Usage,
  Switch    : string;
  NewDB     : Boolean;
  ModuleType: TModuleType;
  S         : TSearchRec;
begin
  Randomize;
  ProgramDir := LogicalPath(GetCurrentDir); // lint:file-ok the program directory itself

  TWXGlobalVars := TList.Create;
  TWXTimers := TList.Create;

  // was: MessageHandler := TMessageHandler.Create; Application.OnMessage := ...
  // (the core's event loop and GUI backend are installed in the main block, before this)

  // Create dirs if they aren't there
  if not (DirectoryExists(ResolvePath(ProgramDir + '\data'))) then
  begin
    CreateDir(ResolveCreatePath(ProgramDir + '\data'));

    MessageDlg('Welcome to ' + ProductName + '!' + endl + endl +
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

  // TODO: Register .xdb with proxy. May require Win32 API call.
  // TODO: Set TWXProxy as the devault Telnet application in the registry.

  PersistenceManager := TPersistenceManager.Create(Application);
  PersistenceManager.OutputFile := SetupFile;

  // call object constructors
  for ModuleType := Low(TModuleType) to High(TModuleType) do
    ModuleFactory(ModuleType);

  PersistenceManager.LoadStateValues;
  TWXGUI.DatabaseName := '';
  TWXGUI.ListenPort := 0;
  TWXGUI.StartupScripts := TStringList.Create;
  // check command line values
  I := 1;
  while (I <= ParamCount) do
  begin
    Usage := 'Usage:/ntwxp [database] /p <port#> /dblist';
    Switch := UpperCase(ParamStr(I));
    //WriteLn(Switch + endl);

    // port: --trace FILE and --trace-redact belong to the trace file (StartTrace, docs/trace.md): skipped here
    // (--user-data: the main block's EnterUserDataDir)
    if (Switch = '--TRACE') or (Switch = '--TRACE-REDACT') or (Switch = '--TRACE-NOTE') or
       (Switch = '--TRACE-NOTE-KEY') or (Switch = '--USER-DATA') then
    begin
      if (Switch <> '--TRACE-REDACT') and (Switch <> '--USER-DATA') then
        Inc(I);
    end

    // MB - Set Database name from first paramater
    //      for windows file association.
    else if (Copy(Switch, 1, 1) <> '/') and (Length(Switch) > 0) then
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
          while (J <= ParamCount) do
          begin
            if (Copy(ParamStr(J), 1, 1) = '/') then
              break;

            TWXGUI.CmdLine := TWXGUI.CmdLine + ParamStr(J) + ' ';

            Inc(J)
          end;
          TWXGUI.CmdLine := Trim(TWXGUI.CmdLine);
        end;
      end;

    end
// MB - duplicat this switch is defined below
//    else if (Copy(Switch, 1, 2) = '/P') and (Length(Switch) > 2) then
//    begin
//      TWXDatabase.ListenPort := StrToIntSafe(Copy(Switch, 4, Length(Switch)));
//    end

    // EP - New Switches
    // Single Parameters
    else if (Switch = '/DBLIST') then
    begin
      // List Database Files
      WriteLn('You specified /dblist' + endl);
      //Exit;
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
    else if (ParamCount > I) then
    begin
      Inc(I);
      // Alternate syntax for listening port, e.g. "twxp /p 2002"
      if Switch = '/P' then
      begin
        TWXGUI.ListenPort := StrToIntSafe(ParamStr(I));
      end
      else if Switch = '/DBCREATE' then // Create a new Database
      begin
        // Get Database Name
        DBName := ParamStr(I);
        NewDB := TRUE;
      end
      else if Switch = '/SECTORS' then
      begin
        try
          Sectors := StrToIntSafe(ParamStr(I));
          NewDB := TRUE;
        except
          TWXServer.Broadcast(Usage);
        end;
      end
      else if Switch = '/SCRIPT' then
      begin
        // Launch the specified script
        TWXGUI.StartupScripts.Add(ParamStr(I));
        TWXGUI.CmdLine := '';
        J := I;
        while (J <= ParamCount) do
        begin
          if (Copy(ParamStr(J), 1, 1) = '/') then
            break;

          TWXGUI.CmdLine := TWXGUI.CmdLine + ParamStr(J) + ' ';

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
  ObjectName : String;
  I          : Integer;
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

  // More hacks ... force a destruction order using global variables to prevent
  // AVs on exit (some modules have extra processing on shutdown)
  // Note that modules not freed here are owned by the application object anyway -
  // so they will be freed implicitly.
  // Port: TWXInterpreter and TWXGUI are freed after TWXClient, as in twxpd (the original freed
  // them first and TWXClient's destructor then called both through freed pointers); the
  // scripts are still stopped first (StopAll is the first thing the interpreter's destructor did).
  try
    ObjectName := 'TWXInterpreter';
    TWXInterpreter.StopAll(TRUE);
    ObjectName := 'TWXClient';
    TWXClient.Free;
    ObjectName := 'TWXInterpreter';
    TWXInterpreter.Free;
    ObjectName := 'TWXGUI';
    TWXGUI.Free;
    ObjectName := 'TWXServer';
    TWXServer.Free;
    ObjectName := 'TWXLog';
    TWXLog.Free;
    ObjectName := 'TWXMenu';
    TWXMenu.Free;
    ObjectName := 'TWXDatabase';
    TWXDatabase.Free;
    ObjectName := 'TWXBubble';
    TWXBubble.Free;
    ObjectName := 'TWXExtractor';
    TWXExtractor.Free;

  except
    on E: Exception do
    begin
      // Port: the reason also goes to stderr (the box shows only the module, as the original)
      WriteStdErr('*** Exception freeing ' + ObjectName + ' (' + E.ClassName + '): ' + E.Message);
      DumpExceptionBacktrace(StdErr);
      // MB - Trying to localize crash when closing.
      MessageDlg('Exception occured trying to free ' + ObjectName, mtError, [mbOK], 0);
    end;
  end;

  for I := 0 to TWXGlobalVars.Count - 1 do
    TGlobalVarItem(TWXGlobalVars[I]).Destroy;
  TWXGlobalVars.Free;

  for I := 0 to TWXTimers.Count - 1 do
    TTimerItem(TWXTimers[I]).Destroy;
  TWXTimers.Free;
end;

procedure CreateConfig();
var
   IniFile     : TIniFile;
   Upgrade     : String;
begin
  ProgramDir := LogicalPath(GetCurrentDir); // lint:file-ok the program directory itself

  if not FileExists(ProgramDir + '\twxp.cfg') then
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

{$IFDEF WINDOWS}
// Port: a Windows GUI program has no console, and the RTL shows every line written to Output or
// StdErr in a message box. The core writes its diagnostics there (NotPorted, exceptions caught by
// the event loop, the test clock notice), so on Windows they go to twxp-console.log next to the
// program instead (the original wrote no such lines).
procedure RedirectConsole;
var
  F: string;
begin
  if IsConsole then
    Exit;
  F := ExtractFilePath(ParamStr(0)) + 'twxp-console.log';
  AssignFile(StdErr, F);
  {$I-}
  Rewrite(StdErr);
  {$I+}
  if (IOResult = 0) then
  begin
    AssignFile(Output, F);
    {$I-}
    Append(Output);
    {$I+}
    IOResult;
  end;
end;
{$ENDIF}

// The trace file (docs/trace.md): --trace FILE or TWXP_TRACE=FILE, relative to the program directory;
// --trace-redact or TWXP_TRACE_REDACT=1. Nothing runs, and nothing is written, unless one is given.
var
  PrevExitProc: CodePointer;

procedure TraceExit;
begin
  ExitProc := PrevExitProc;
  if TraceOn then
  begin
    Trace.Rec('exit', ['code', ExitCode, 'clean', (ExitCode = 0) and (ErrorAddr = nil),
      'runtime_error', ErrorAddr <> nil]);
    TraceClose;
  end;
end;

var
  TraceNoteText: string = '';

procedure StartTrace;
var
  Name, Err: string;
  NoteKey, NoteKeyGiven: Integer;
  I: Integer;
  Redact: Boolean;
  All: TStringList;
begin
  Name := '';
  Redact := FALSE;
  NoteKeyGiven := -1;
  for I := 1 to ParamCount do
    if (ParamStr(I) = '--trace') and (I < ParamCount) then
      Name := ParamStr(I + 1)
    else if (ParamStr(I) = '--trace-redact') then
      Redact := TRUE
    else if (ParamStr(I) = '--trace-note') and (I < ParamCount) then
      TraceNoteText := ParamStr(I + 1)
    else if (ParamStr(I) = '--trace-note-key') and (I < ParamCount) then
    begin
      if TraceParseNoteKey(ParamStr(I + 1), NoteKey) then
      begin
        TraceNoteKey := NoteKey;
        NoteKeyGiven := NoteKey;
      end
      else
        WriteLn(StdErr, 'twxp: --trace-note-key needs a byte value 1..31 (0 = no note key)');
    end;
  if (Name = '') then
    Name := TraceEnvFile;
  if (Name = '') then
    Exit;
  if not TraceOpen(Name, GetCurrentDir, Redact or TraceEnvRedact, Err) then // lint:file-ok the program directory itself
  begin
    WriteLn(StdErr, 'twxp: ' + Err + ' (continuing without a trace)');
    Exit;
  end;
  if (NoteKeyGiven < 0) and (TraceEnvNoteKey >= 0) then
    TraceNoteKey := TraceEnvNoteKey;
  All := TStringList.Create;
  try
    for I := 1 to ParamCount do
      All.Add(ParamStr(I));
    TraceStart('twxp', ProductIdentity, TraceScrubArgs(All), GetCurrentDir); // lint:file-ok the program directory itself
  finally
    All.Free;
  end;
  PrevExitProc := ExitProc;
  ExitProc := @TraceExit;
end;

{$IFDEF DARWIN}
// Port (macOS): the program directory is the folder next to the executable ("next to the binary").
// Inside a bundle (Name.app/Contents/MacOS/twxp) that is the folder CONTAINING the .app: a signed
// bundle must not be written to. Owner decision on the real location pending (docs/not-ported.md).
function ProgramHomeDir: string;
var
  P: Integer;
begin
  Result := ExtractFilePath(Application.ExeName);
  P := Pos('.app/Contents/MacOS/', Result);
  if (P > 0) then
    Result := ExtractFilePath(Copy(Result, 1, P + 3));
end;
{$ENDIF}

// Port: the per-user data directory as the program directory (opt-in: --user-data or
// TWXP_USER_DATA=1), for an install that cannot be written to (a package under /usr, a signed
// .app). Same directory and rules as twxpd --user-data (plat/TWXPlat.pas UserDataDir); the icons
// of twxp.dll are then read from beside the executable (gui/ProgramFiles.pas). Without
// the option nothing changes: the program directory is the executable's, as the original's.
function UserDataWanted: Boolean;
var
  I: Integer;
  V: string;
begin
  V := GetEnvironmentVariable('TWXP_USER_DATA');
  Result := (V <> '') and (V <> '0');
  for I := 1 to ParamCount do
    if (ParamStr(I) = '--user-data') then
      Result := TRUE;
end;

// one message on stderr and in a box, then exit status 2
procedure Refuse(const Msg: string);
begin
  WriteLn(StdErr, 'twxp: ' + Msg);
  Flush(StdErr);
  // MessageDlg is the core's: stderr only until the LCL backend is installed (it is not yet, when
  // --user-data fails before the event loop is set up)
  SetTWXGUIBackend(LclGUIBackend);
  MessageDlg(Msg, mtError, [mbOk], 0);
  Halt(2);
end;

procedure EnterUserDataDir;
var
  Dir, Err: string;
begin
  Dir := UserDataDir;
  Err := '';
  if (Dir = '') then
    Err := 'no per-user data directory on this system (HOME unset, or Windows)'
  else if not CreateUserDataDir(Dir) then
    Err := 'cannot create the data directory ' + Dir
  else if not SetCurrentDir(Dir) then // lint:file-ok a native path (UserDataDir)
    Err := 'cannot enter the data directory ' + Dir;
  if (Err = '') then
    Exit;
  Refuse('--user-data: ' + Err);
end;

// Port: the program directory must be writable (settings, data\, logs\, twxp.cfg). The original
// starts anyway and crashes (EExternalException boxes); here one message names the directory.
function DirWritable(const Dir: string): Boolean;
var
  F: string;
  H: THandle;
begin
  F := IncludeTrailingPathDelimiter(Dir) + '.twxp-write-test-' + IntToStr(GetProcessID);
  H := FileCreate(F); // lint:file-ok a native probe file in the program directory
  Result := (H <> THandle(-1));
  if Result then
  begin
    FileClose(H);
    DeleteFile(F); // lint:file-ok
  end;
end;

procedure CheckProgramDir;
var
  Dir, Msg: string;
begin
  Dir := GetCurrentDir; // lint:file-ok the program directory itself
  if DirWritable(Dir) then
    Exit;
  if UserDataWanted then
    Msg := 'Cannot write to the data directory ' + Dir + '.'
  else
  begin
    Msg := 'Cannot write to the program directory ' + Dir + '.';
{$IFNDEF WINDOWS}
    Msg := Msg + endl + endl + 'Start it with --user-data to keep its settings and data in your own data directory' +
      ' (' + UserDataDir + '), or run it from a directory you can write to.';
{$ELSE}
    Msg := Msg + endl + endl + 'Install it in a directory you can write to.';
{$ENDIF}
  end;
  Refuse(Msg);
end;

var
  I          : Integer;
  S          : TSearchRec;
  fileDate   : Longint;
  FileName,
  dbFile     : string;
begin
  HandleResolverMode; // --resolve NAME: TWXNet's host lookup helper; exits here (before any UI)
//{$IFNDEF RELEASE}
//  MemChk;
//{$ENDIF}

{$IFDEF WINDOWS}
  RedirectConsole;
{$ENDIF}
  Application.Initialize;
  Application.Title := ProductName;
  // Port: fonts and dialog look where the widgetset is not Windows (gui/UILook.pas)
  InitUILook;
  //Application.CreateForm(TfrmChangeIcon, FormChangeIcon);
  if UserDataWanted then
    EnterUserDataDir
  else
{$IFDEF DARWIN}
  SetCurrentDir(ProgramHomeDir); // lint:file-ok the executable's (or its .app's) directory
{$ELSE}
  SetCurrentDir(ExtractFilePath(Application.ExeName)); // lint:file-ok the executable's directory
{$ENDIF}

  // the core's event loop on the LCL main loop, and its GUI backend (were TMessageHandler and
  // the forms inside GUI.pas)
  StartTrace;
  InstallLclEventLoop;
  InstallStopSignals; // Unix: SIGTERM/SIGHUP/SIGINT leave through the normal exit path
  SetTWXGUIBackend(LclGUIBackend);
  CheckProgramDir;

  InitProgram;

{$IFDEF TWXP_LAYOUTCHECK}
  if RunLayoutCheck then
    Halt(0);
{$ENDIF}

  if TWXGUI.DatabaseName <> '' then
    TWXDatabase.OpenDataBase( 'data\' + TWXGUI.DatabaseName + '.xdb', TWXGUI.ListenPort)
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

    if dbFile <> '' then
      TWXDatabase.OpenDataBase(dbFile, TWXGUI.ListenPort)
    else
      TWXGUI.ShowForm(gfSetup);

  end;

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
    if (TraceNoteText <> '') then
      TraceNote('cmdline', 0, TraceNoteText);
  end;

  try
    // we don't use the TApplication message loop, as it requires a main form
    // (TLclEventLoop.Run: repeat Application.HandleMessage until Application.Terminated)
    EventLoop.Run;
  finally
    if TraceOn then
      Trace.Rec('shutdown', ['why', 'event loop ended']);
    FinaliseProgram;
  end;


end.
