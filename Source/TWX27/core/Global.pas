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
unit Global;

interface

uses
  GUI,
  Classes,
  TWXPlat,
  Bubble,
  Menu,
  Database,
  Log,
  TWXProcess,
  Script,
  TCP,
  Persistence;

type
  TTimerItem = class(TObject)
  public
    constructor Create(Name : String);

  protected
    FName : string;
    FStartTime : Int64;

  published
    property Name : string read FName write FName;
    property StartTime : Int64 read FStartTime write FStartTime;
  end;

  TGlobalVarItem = class(TObject)
  public
    constructor Create(Name, Value : String); overload;
    constructor Create(Name : String; ArrayData : TList);  overload;
    destructor Destroy(); override;

  protected
    FName, FValue : string;
    FArrayData    : TList;
    FArraySize    : Integer;

  published
    property Name : string read FName write FName;
    property Value : string read FValue write FValue;
    property ArrayData : TList read FArrayData write FArrayData;
    property ArraySize : Integer read FArraySize write FArraySize;
  end;

// Module variables:
var
  TWXMenu           : TModMenu;
  TWXDatabase       : TModDatabase;
  TWXLog            : TModLog;
  TWXExtractor      : TModExtractor;
  TWXInterpreter    : TModInterpreter;
  TWXServer         : TModServer;
  TWXClient         : TModClient;
  TWXBubble         : TModBubble;
  TWXGUI            : TModGUI;
  PersistenceManager: TPersistenceManager;

  TWXGlobalVars     : TList;
  TWXTimers         : TList;

// The settings in effect, as one `settings` record of the trace file (TWXTrace). The login name and
// password are always written as <redacted>. Call it only under `if TraceOn`.
procedure TraceSettings(const Reason: string);

// A `note` record: the player's own words, with a little context. Source is 'terminal', 'gui' or
// 'cmdline'; Conn the terminal's connection id (0 = none). Returns the record's seq. Call it only under
// `if TraceOn`.
function TraceNote(const Source: string; Conn: Integer; const Text: string): Int64;

implementation

uses
  TWXTrace,
  SysUtils;

function TraceNote(const Source: string; Conn: Integer; const Text: string): Int64;
var
  Shown, Running: string;
  Hit: Boolean;
  I: Integer;
begin
  Result := 0;
  try
    Shown := TraceMaskSecret(Text, Hit);
    Running := '';
    for I := 0 to TWXInterpreter.Count - 1 do
    begin
      if (Running <> '') then
        Running := Running + ', ';
      Running := Running + TWXInterpreter.Scripts[I].Cmp.ScriptFile;
    end;
    if (Conn > 0) then
      Trace.Rec('note', ['source', Source, 'conn', Conn, 'text', Shown, 'len', Length(Text), 'redacted', Hit,
        'last_server_seq', TraceLastServerSeq, 'last_line', TraceLastLine,
        'prompt', TWXExtractor.CurrentLine, 'sector', TWXExtractor.CurrentSector,
        'scripts', Running, 'connected', TWXClient.Connected])
    else
      Trace.Rec('note', ['source', Source, 'conn', nil, 'text', Shown, 'len', Length(Text), 'redacted', Hit,
        'last_server_seq', TraceLastServerSeq, 'last_line', TraceLastLine,
        'prompt', TWXExtractor.CurrentLine, 'sector', TWXExtractor.CurrentSector,
        'scripts', Running, 'connected', TWXClient.Connected]);
    Result := Trace.Seq;
  except
    on E: Exception do
      Trace.Rec('note', ['source', Source, 'text', Text, 'error', TraceExc(E)]);
  end;
end;

procedure TraceSettings(const Reason: string);
begin
  try
    Trace.Rec('settings', ['reason', Reason, 'program_dir', TWXGUI.ProgramDir,
      'db', TWXDatabase.DatabaseName, 'db_open', TWXDatabase.DataBaseOpen,
      'sectors', TWXDatabase.DBHeader.Sectors,
      'server_host', string(TWXDatabase.DBHeader.Address), 'server_port', TWXDatabase.DBHeader.ServerPort,
      'listen_port', TWXServer.ListenPort, 'accept_external', TWXServer.AcceptExternal,
      'external_address', TWXServer.ExternalAddress, 'allow_lerkers', TWXServer.AllowLerkers,
      'lerker_address', TWXServer.LerkerAddress, 'broadcast_msgs', TWXServer.BroadCastMsgs,
      'local_echo', TWXServer.LocalEcho, 'stream', TWXServer.StreamEnabled,
      'reconnect', TWXClient.Reconnect, 'reconnect_delay', TWXClient.ReconnectDelay,
      'connected', TWXClient.Connected, 'clients', TWXServer.ClientCount,
      'use_login', TWXDatabase.DBHeader.UseLogin, 'use_rlogin', TWXDatabase.DBHeader.UseRLogin,
      'login_script', string(TWXDatabase.DBHeader.LoginScript), 'game', string(TWXDatabase.DBHeader.Game),
      'login_name', TRACE_REDACTED, 'password', TRACE_REDACTED,
      'log_enabled', TWXLog.LogEnabled, 'log_ansi', TWXLog.LogANSI, 'log_data', TWXLog.LogData,
      'log_binary', TWXLog.BinaryLogs, 'log_file', TWXLog.LogFilename,
      'cache', TWXDatabase.UseCache, 'recording', TWXDatabase.Recording]);
  except
    on E: Exception do
      Trace.Rec('settings', ['reason', Reason, 'error', TraceExc(E)]);
  end;
end;

constructor TTimerItem.Create(Name : String);
begin
  FName  := Name;
  //QueryPerformanceFrequency(Int64(1000));
  QueryPerformanceCounter(FStartTime);
  //FTime  := Time;
end;

constructor TGlobalVarItem.Create(Name, Value : String);
begin
  FName  := Name;
  FValue := Value;

  FArrayData := TList.Create;
  FArraySize := 0;
end;

constructor TGlobalVarItem.Create(Name : String; ArrayData : TList);
begin
  FName  := Name;
  FValue := '';

  FArrayData := ArrayData;
  FArraySize := ArrayData.Count;
end;

destructor TGlobalVarItem.Destroy();
var
  I : Integer;
begin
  // port: the elements are the item's own deep copies (ScriptCmd CmdSaveGlobal), freed here once;
  // the original kept references to the saving script's elements and freed only the list
  for I := FArrayData.Count - 1 downto 0 do
    TObject(FArrayData[I]).Free;
  FArrayData.Free;
end;



end.

