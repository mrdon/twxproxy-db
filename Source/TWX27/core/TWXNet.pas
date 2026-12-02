{
Copyright (C) 2026  Don Brown

Part of twxproxy-db, a port of TWX Proxy (Copyright (C) 2005 Remco Mulder
and later contributors).

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; see the LICENSE file in the root of the source.
}
{
TWXNet: the networking edge of the port (port-plan §9 Phase 2).

TCP.pas was written against the VCL ScktComp components (TServerSocket, TClientSocket,
TCustomWinSocket) in their default non-blocking mode, which do not exist in FPC. This unit
declares the subset of that API TCP.pas uses, with the same names, members and event signatures,
and implements it on lNet's event layer (lEvents: epoll on Linux, kqueue on macOS/BSD, select on
Windows; third_party/lnet). Everything runs on the single thread of the event loop (TWXEvents):
socket events are dispatched from its I/O poll, never from a thread.

The ScktComp behaviour reproduced (ScktComp in non-blocking mode: WSAAsyncSelect messages
FD_ACCEPT/FD_CONNECT/FD_READ/FD_WRITE/FD_CLOSE handled by CMSocketMessage):

  listen        TServerSocket.Active := TRUE binds INADDR_ANY:Port and listens at once; a
                failure raises ESocketError (TCP.pas catches it). Active is TRUE after that.
  accept        one connection per FD_ACCEPT: the new TCustomWinSocket is added to
                Socket.Connections first, then OnClientConnect fires (inside the accept), so
                GetSocketIndex finds it. RemoteAddress is the peer's dotted IPv4 address.
  read          FD_READ while bytes are waiting: OnClientRead / OnRead. ReceiveText reads what
                FIONREAD reports; ReceiveBuf returns the bytes read, 0 when not connected or at
                end of stream, SOCKET_ERROR (-1) when nothing is waiting (WSAEWOULDBLOCK).
  close         FD_CLOSE once the peer's data is consumed: OnClientDisconnect / OnDisconnect,
                then the handle is closed. A server connection stays in Connections (and in
                ActiveConnections) until its deferred free runs (ScktComp DeferFree, a posted
                message), so TCP.pas still finds it by index inside the disconnect handler.
                A reset (FD_CLOSE with an error) reports OnClientError/OnError(eeDisconnect)
                only, as CheckError does; the socket then stays "connected" until a send fails.
  Close         Socket.Close (and TClientSocket.Close on a connected socket) disconnects
                synchronously: the disconnect handler runs inside the Close call (TCP.pas
                closes a rejected client inside OnClientConnect). Sends and reads on a closed
                socket return 0. TClientSocket.Close on a socket that is still connecting does
                nothing (ScktComp: Active <> Connected is false); freeing it never fires events.
  send          SendText/SendBuf: the bytes accepted by the kernel (a partial count is possible),
                SOCKET_ERROR (-1) on WSAEWOULDBLOCK (after which one FD_WRITE / OnWrite follows
                when the socket can send again), 0 when not connected. Any other error:
                OnError(eeSend), then Disconnect (OnDisconnect), then ESocketError unless the
                handler zeroed ErrorCode.
  connect       TClientSocket.Active := TRUE (Open) returns at once; the name lookup and the
                connect run later from the event loop (WSAAsyncGetHostByName + non-blocking
                connect; a host name is looked up by a helper process, see HandleResolverMode).
                Success: Active becomes TRUE, OnConnect fires, then one OnWrite
                (FD_WRITE follows FD_CONNECT). Failure (refused, unreachable, or no answer within
                21 s, the Windows SYN-retry time): OnError(eeConnect, WSA code). A failed name
                lookup: OnError(eeLookup, WSAHOST_NOT_FOUND) then OnDisconnect. The handlers may
                free the socket component; nothing touches it afterwards.
  errors        Error codes are Winsock numbers (WSAECONNREFUSED, ...). When a handler leaves
                ErrorCode non-zero, ESocketError is raised as in ScktComp; the event loop reports
                it like Application.HandleException and carries on.
}
unit TWXNet;

interface

uses
  Classes,
  SysUtils,
  TWXEvents;

type
  TErrorEvent = (eeGeneral, eeSend, eeReceive, eeConnect, eeDisconnect, eeAccept, eeLookup);
  TSocketEvent = (seLookup, seConnecting, seConnect, seDisconnect, seListen, seAccept, seWrite, seRead);

  ESocketError = class(Exception);

  TCustomWinSocket = class;

  TSocketNotifyEvent = procedure(Sender: TObject; Socket: TCustomWinSocket) of object;
  TSocketErrorEvent = procedure(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent;
    var ErrorCode: Integer) of object;
  TSocketEventEvent = procedure(Sender: TObject; Socket: TCustomWinSocket; SocketEvent: TSocketEvent) of object;

  // One socket (ScktComp.TCustomWinSocket).
  TCustomWinSocket = class(TObject)
  private
    FSocket: PtrInt;             // -1 = INVALID_SOCKET
    FHandle: TObject;            // the lNet handle (TTWXSockHandle) while registered
    FRemoteAddress: string;
    FRemotePort: Integer;
    FConnected: Boolean;
    FOnSocketEvent: TSocketEventEvent;
    FOnErrorEvent: TSocketErrorEvent;
    FDead: Boolean;              // reset seen: no more reads (CheckError path)
    FReadPosted: Boolean;        // a re-posted FD_READ is queued
    FReadBlocked: Boolean;       // FD_READ delivered, no recv yet (Winsock: not re-enabled)
    FTraceId: Integer;           // the connection id in the trace file (TWXTrace), 0 = none yet
    procedure SetRemote(const Addr: Pointer);
  protected
    procedure Event(SocketEvent: TSocketEvent); virtual;
    procedure Error(ErrorEvent: TErrorEvent; var ErrorCode: Integer); virtual;
    procedure RaiseIfError(ErrorCode: Integer; const Op: string);
    procedure Register(WatchRead, WatchWrite: Boolean);
    procedure Unregister;
    procedure ArmWrite;
    // ScktComp Disconnect(Socket): fires seDisconnect, then closes the handle
    procedure Disconnect; virtual;
    // lNet handle callbacks
    procedure HandleReadable; virtual;
    procedure RecvDone(GotData: Boolean);
    procedure PostedReadEvent;
    procedure AfterReadEvent;
    procedure HandleWritable; virtual;
    procedure HandleError; virtual;
  public
    constructor Create(ASocket: PtrInt);
    destructor Destroy; override;

    function SendText(const S: string): Integer;
    function SendBuf(var Buf; Count: Integer): Integer;
    function ReceiveText: string;
    function ReceiveBuf(var Buf; Count: Integer): Integer;
    procedure Close;

    property SocketHandle: PtrInt read FSocket;
    property RemoteAddress: string read FRemoteAddress;
    property RemotePort: Integer read FRemotePort;
    property Connected: Boolean read FConnected;
    property OnSocketEvent: TSocketEventEvent read FOnSocketEvent write FOnSocketEvent;
    property OnErrorEvent: TSocketErrorEvent read FOnErrorEvent write FOnErrorEvent;
  end;

  TServerWinSocket = class;

  // An accepted connection (ScktComp.TServerClientWinSocket).
  TServerClientWinSocket = class(TCustomWinSocket)
  private
    FServerWinSocket: TServerWinSocket;
  protected
    procedure Disconnect; override;
  public
    constructor Create(ASocket: PtrInt; AServerWinSocket: TServerWinSocket);
    destructor Destroy; override;
    property ServerWinSocket: TServerWinSocket read FServerWinSocket;
  end;

  // The client connection (ScktComp.TClientWinSocket).
  TClientWinSocket = class(TCustomWinSocket)
  private
    FConnecting: Boolean;
    FLookingUp: Boolean;
    FHost, FAddress: string;
    FPort: Integer;
    FConnectTimer: TTWXTimer;
    FLookupJob: TObject;         // the resolver helper while a name is looked up (TResolveJob)
    procedure LookupDone(Param: Pointer);
    procedure LookupComplete(const IP: string; ElapsedMs: Int64);
    procedure CancelLookup;
    procedure ConnectTimeout(Sender: TObject);
    procedure ConnectFailed(ErrorCode: Integer);
    procedure CheckConnect;
  protected
    procedure HandleReadable; override;
    procedure HandleWritable; override;
    procedure HandleError; override;
    procedure Disconnect; override;
  public
    destructor Destroy; override;
    procedure Open(const Host, Address: string; Port: Integer);
    property Connecting: Boolean read FConnecting;
  end;

  // The listening socket and its accepted connections (ScktComp.TServerWinSocket).
  TServerWinSocket = class(TCustomWinSocket)
  private
    FConnections: TList;
    FOnClientEvent: TSocketEventEvent;
    FOnClientError: TSocketErrorEvent;
    function GetConnection(Index: Integer): TCustomWinSocket;
    function GetActiveConnections: Integer;
    procedure ClientEvent(Sender: TObject; Socket: TCustomWinSocket; SocketEvent: TSocketEvent);
    procedure ClientError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
  protected
    procedure HandleReadable; override;
    procedure Disconnect; override;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Listen(Port: Integer);

    property Connections[Index: Integer]: TCustomWinSocket read GetConnection;
    property ActiveConnections: Integer read GetActiveConnections;
  end;

  // ScktComp.TServerSocket
  TServerSocket = class(TComponent)
  private
    FPort: Integer;
    FActive: Boolean;
    FSocket: TServerWinSocket;
    FOnClientConnect,
    FOnClientDisconnect,
    FOnClientRead,
    FOnClientWrite: TSocketNotifyEvent;
    FOnClientError: TSocketErrorEvent;
    procedure SetActive(Value: Boolean);
    procedure SocketEvent(Sender: TObject; Socket: TCustomWinSocket; SocketEvent: TSocketEvent);
    procedure ClientEvent(Sender: TObject; Socket: TCustomWinSocket; SocketEvent: TSocketEvent);
    procedure ClientError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure Open;
    procedure Close;

    property Socket: TServerWinSocket read FSocket;
    property Port: Integer read FPort write FPort;
    property Active: Boolean read FActive write SetActive;
    property OnClientConnect: TSocketNotifyEvent read FOnClientConnect write FOnClientConnect;
    property OnClientDisconnect: TSocketNotifyEvent read FOnClientDisconnect write FOnClientDisconnect;
    property OnClientRead: TSocketNotifyEvent read FOnClientRead write FOnClientRead;
    property OnClientWrite: TSocketNotifyEvent read FOnClientWrite write FOnClientWrite;
    property OnClientError: TSocketErrorEvent read FOnClientError write FOnClientError;
  end;

  // ScktComp.TClientSocket
  TClientSocket = class(TComponent)
  private
    FHost: string;
    FAddress: string;
    FPort: Integer;
    FActive: Boolean;
    FSocket: TClientWinSocket;
    FOnConnect,
    FOnDisconnect,
    FOnRead,
    FOnWrite: TSocketNotifyEvent;
    FOnError: TSocketErrorEvent;
    procedure SetActive(Value: Boolean);
    procedure SocketEvent(Sender: TObject; Socket: TCustomWinSocket; SocketEvent: TSocketEvent);
    procedure SocketError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure Open;
    procedure Close;

    property Socket: TClientWinSocket read FSocket;
    property Host: string read FHost write FHost;
    property Address: string read FAddress write FAddress;
    property Port: Integer read FPort write FPort;
    property Active: Boolean read FActive write SetActive;
    property OnConnect: TSocketNotifyEvent read FOnConnect write FOnConnect;
    property OnDisconnect: TSocketNotifyEvent read FOnDisconnect write FOnDisconnect;
    property OnRead: TSocketNotifyEvent read FOnRead write FOnRead;
    property OnWrite: TSocketNotifyEvent read FOnWrite write FOnWrite;
    property OnError: TSocketErrorEvent read FOnError write FOnError;
  end;

const
  CONNECT_TIMEOUT_MS = 21000; // Windows: SYN + 2 retransmissions (3 + 6 + 12 s)
  RESOLVER_SWITCH = '--resolve';
  RESOLVER_POLL_MS = 10;      // how often the loop looks at a running resolver helper

// The resolver helper (docs/decisions.md 2026-11-29: host name lookup must not block the loop,
// as WSAAsyncGetHostByName did not). A host NAME is looked up by a short-lived helper process:
// this same executable (TWXProcPlat.ProcSelfExe, never a PATH search) run as `EXE --resolve NAME`.
// The helper resolves NAME with the system resolver exactly as the synchronous lookup did (lNet
// GetHostIP), writes one line, "OK a.b.c.d" or "ERR 11001", and exits. The loop polls the
// helper's pipe from a RESOLVER_POLL_MS timer, so timers, posted events and sockets keep running
// meanwhile. The lookup counts toward the CONNECT_TIMEOUT_MS limit: a helper that has not
// answered by then is killed and the lookup fails (eeLookup, WSAHOST_NOT_FOUND, then
// OnDisconnect); after an answer the connect gets what is left of the limit. Closing or freeing
// the socket during the lookup kills the helper (WSACancelAsyncRequest); helpers still running
// at exit are killed by the unit's finalization. Each is reaped (no zombie) and its pipe closed.
// When no helper can be started (missing executable, no fork/exec), the name is looked up
// synchronously as before, and stderr says so once. Numeric hosts never reach the resolver.
//
// HandleResolverMode is the helper's side: every program that links TWXNet calls it first in its
// main. When the command line is exactly `--resolve NAME` it does the lookup, writes the answer,
// and ends the process (it does not return then, and no unit finalization runs); otherwise it
// returns FALSE at once. Not listed in any --help: it is internal.
function HandleResolverMode: Boolean;

var
  // TEST HOOKS. The lookup limit (CONNECT_TIMEOUT_MS) and counters for the unit tests.
  LookupTimeoutMs: Integer = CONNECT_TIMEOUT_MS;
  ResolverSpawnCount: Integer = 0;   // helpers started
  LastResolverPid: Integer = 0;      // OS process id of the last helper started
// TEST HOOK: run Exe with Args + [NAME] as the helper instead of `<self> --resolve NAME`
// (Exe = '' restores the default). The environment can do the same for end-to-end tests:
// TWXP_RESOLVER_HELPER=PATH together with TWXP_TEST_MODE=1 runs `PATH --resolve NAME`.
procedure SetResolverHelper(const Exe: string; const Args: array of string);
// helpers running now (tests)
function ResolverJobCount: Integer;

// One I/O round for the event loop (installed with TWXEvents.SetIOPoller at start-up).
function NetPoll(TimeoutMs: Integer): Boolean;
// the socket's connection id in the trace file (0 while not tracing)
function SocketTraceId(S: TCustomWinSocket): Integer;
// number of sockets registered with the eventer (tests)
function NetHandleCount: Integer;
// The eventer's pollable descriptor, for a main loop (GUI) that sleeps in its own wait call and
// runs NetPoll(0) when this becomes readable instead of polling every millisecond: the epoll fd
// on Linux, the kqueue fd on BSD/macOS, and on Windows a WSA event object (WSAEventSelect on
// every socket, reset by each NetPoll; wait on it with MsgWaitForMultipleObjects). The first call
// on Windows enrols the sockets; headless programs never call it. THandle(-1) where the select
// eventer is used elsewhere (Linux without epoll): poll NetPoll(0) instead. The descriptor stays
// the same for the life of the program. kqueue applies watch changes only inside NetPoll, so the
// loop must also call NetPoll(0) after it dispatched any event, not only on readiness. A socket
// whose FD_READ the port holds back (a read handler that did not recv) does not wake the waiter,
// as Winsock re-enables FD_READ only on recv.
function NetWaitHandle: THandle;
// Winsock inet_addr: 'a.b.c.d', 'a.b.c', 'a.b' or 'a', each part decimal, octal (0..) or hex
// (0x..). TRUE with the address in host byte order. A name that parses is used as is: no
// resolver call, so a numeric host never blocks the loop (gethostbyname does the same).
function WinInetAddr(const S: string; out Addr: Cardinal): Boolean;

implementation

uses
  TWXPlat,
  TWXTrace,
  lEvents,
  lCommon,
  Sockets,
  TWXSockPlat,
  TWXProcPlat;

type
  TTWXSockHandle = class(TLHandle)
  public
    Owner: TCustomWinSocket;
  end;

  // lNet's select and kqueue eventers store a millisecond timeout as micro-/nanoseconds of the
  // wrong magnitude (lEvents SetTimeout); these subclasses store it correctly.
  TTWXSelectEventer = class(TLSelectEventer)
  protected
    procedure SetTimeout(const Value: Integer); override;
{$IFDEF MSWINDOWS}
  public
    // NetWaitHandle on Windows: one WSA event that every registered socket signals
    // (WSAEventSelect), reset before each select; 0 until NetWaitHandle is first called
    WaitEvent: THandle;
    procedure EnableWaitEvent;
    function AddHandle(aHandle: TLHandle): Boolean; override;
    function CallAction: Boolean; override;
{$ENDIF}
  end;

{$IFDEF BSD}
  TTWXKQueueEventer = class(TLKQueueEventer)
  protected
    procedure SetTimeout(const Value: Integer); override;
    // a freed handle must leave the change list (see the implementation)
    procedure InternalUnplugHandle(aHandle: TLHandle); override;
  end;
{$ENDIF}

{$IFDEF LINUX}
  // reaches the protected master descriptor (NetWaitHandle)
  TTWXEpollAccess = class(TLEpollEventer)
  end;
{$ENDIF}

  // routes lNet callbacks and posted events to the sockets; one instance
  TNetDispatcher = class(TObject)
  public
    Live: TList;          // every TCustomWinSocket alive (a posted event may outlive one)
    Dispatched: Integer;
    constructor Create;
    destructor Destroy; override;
    function IsLive(S: Pointer): Boolean;
    procedure OnRead(aHandle: TLHandle);
    procedure OnWrite(aHandle: TLHandle);
    procedure OnError(aHandle: TLHandle; const Msg: string);
    procedure DeferFree(Param: Pointer);
    procedure PostedWrite(Param: Pointer);
    procedure Recheck(Param: Pointer);
    procedure PostedRead(Param: Pointer);
    function Poll(TimeoutMs: Integer): Boolean;
  end;

  // one running resolver helper, owned by the socket that is looking a name up
  TResolveJob = class(TObject)
  public
    Owner: TClientWinSocket;
    Name: string;
    Proc: TProcHandle;
    Timer: TTWXTimer;
    Started: Int64;
    Output: string;
    constructor Create(AOwner: TClientWinSocket; const AName: string);
    destructor Destroy; override;
    function Start: Boolean;
    procedure Tick(Sender: TObject);
  end;

var
  Eventer: TLEventer;
  Dispatcher: TNetDispatcher;
  Jobs: TList;                       // every TResolveJob alive (finalization kills them)
  HelperExe: string = '';            // SetResolverHelper
  HelperArgs: array of string;
  SyncFallbackNoticed: Boolean = FALSE;
  EnvHelperRead: Boolean = FALSE;
  EnvHelper: string = '';

procedure SyncFallbackNotice(const Reason: string);
begin
  if SyncFallbackNoticed then
    Exit;
  SyncFallbackNoticed := TRUE;
  WriteStdErr('*** resolver helper unavailable (' + Reason + '): host names are looked up ' +
    'synchronously, the event loop waits while the resolver answers');
end;

function HandleResolverMode: Boolean;
var
  IP: string;
begin
  Result := FALSE;
  if (ParamCount <> 2) or (ParamStr(1) <> RESOLVER_SWITCH) then
    Exit;
  IP := '';
  if (ParamStr(2) <> '') then
    IP := GetHostIP(ParamStr(2));
  if (IP <> '') then
    ProcWriteStdout('OK ' + IP + #10)
  else
    ProcWriteStdout('ERR ' + IntToStr(WSAHOST_NOT_FOUND) + #10);
  ProcExitNow(0);
  Result := TRUE;
end;

procedure SetResolverHelper(const Exe: string; const Args: array of string);
var
  I: Integer;
begin
  HelperExe := Exe;
  SetLength(HelperArgs, Length(Args));
  for I := 0 to High(Args) do
    HelperArgs[I] := Args[I];
end;

function ResolverJobCount: Integer;
begin
  Result := Jobs.Count;
end;

// the helper command for NAME
procedure HelperCommand(const Name: string; out Exe: string; out Args: TStringArray);
var
  I: Integer;
begin
  if not EnvHelperRead then
  begin
    EnvHelperRead := TRUE;
    if (GetEnvironmentVariable('TWXP_TEST_MODE') = '1') then
      EnvHelper := GetEnvironmentVariable('TWXP_RESOLVER_HELPER');
    if (EnvHelper <> '') then
      WriteStdErr('*** TEST: resolver helper TWXP_RESOLVER_HELPER=' + EnvHelper);
  end;
  if (HelperExe <> '') then
  begin
    Exe := HelperExe;
    SetLength(Args, Length(HelperArgs) + 1);
    for I := 0 to High(HelperArgs) do
      Args[I] := HelperArgs[I];
    Args[High(Args)] := Name;
    Exit;
  end;
  if (EnvHelper <> '') then
    Exe := EnvHelper
  else
    Exe := ProcSelfExe;
  SetLength(Args, 2);
  Args[0] := RESOLVER_SWITCH;
  Args[1] := Name;
end;

// ------------------------------------------------------------------------------- TResolveJob

function ResolverAnswer(const Output: string; Final: Boolean; out Line: string): Boolean;
var
  P: Integer;
  Rest: string;
begin
  // the first complete line of Output that starts with "OK " or "ERR " (trimmed); with Final (the
  // helper is gone) an unterminated last line counts too. Other lines are ignored.
  Result := FALSE;
  Line := '';
  Rest := Output;
  while (Rest <> '') do
  begin
    P := Pos(#10, Rest);
    if (P = 0) and not Final then
      Exit;
    if (P = 0) then
      P := Length(Rest) + 1;
    Line := Trim(Copy(Rest, 1, P - 1));
    Delete(Rest, 1, P);
    if (Copy(Line, 1, 3) = 'OK ') or (Copy(Line, 1, 4) = 'ERR ') then
      Exit(TRUE);
  end;
  Line := '';
end;

constructor TResolveJob.Create(AOwner: TClientWinSocket; const AName: string);
begin
  inherited Create;
  Owner := AOwner;
  Name := AName;
  Proc.Reaped := TRUE;
  Proc.ReadFD := -1;
  Jobs.Add(Self);
end;

destructor TResolveJob.Destroy;
begin
  Jobs.Remove(Self);
  // freed from its own OnTimer too (allowed: the loop does not touch a timer after OnTimer)
  FreeAndNil(Timer);
  ProcKill(Proc);
  inherited;
end;

function TResolveJob.Start: Boolean;
var
  Exe, Reason: string;
  Args: TStringArray;
begin
  HelperCommand(Name, Exe, Args);
  Result := ProcSpawn(Exe, Args, Proc, Reason);
  if not Result then
  begin
    SyncFallbackNotice(Reason);
    Exit;
  end;
  Inc(ResolverSpawnCount);
  LastResolverPid := Proc.Pid;
  Started := TWXPlat.MonotonicMs;
  Timer := TTWXTimer.Create(nil);
  Timer.Interval := RESOLVER_POLL_MS;
  Timer.OnTimer := Tick;
end;

procedure TResolveJob.Tick(Sender: TObject);
var
  S: TClientWinSocket;
  N: Integer;
  Done, NoAnswer: Boolean;
  Line, IP: string;
  Elapsed: Int64;
begin
  N := ProcRead(Proc, Output);
  // the answer is the first "OK " or "ERR " line: the helper's stderr shares the pipe, so other
  // lines may come first (a Qt warning from the GUI binary)
  Done := ResolverAnswer(Output, FALSE, Line) or (N < 0);
  if not Done and ProcTryReap(Proc) then
  begin
    // exited: what it wrote is in the pipe now
    ProcRead(Proc, Output);
    Done := TRUE;
  end;
  Elapsed := TWXPlat.MonotonicMs - Started;
  if not Done and (Elapsed < LookupTimeoutMs) then
    Exit;

  IP := '';
  NoAnswer := FALSE;
  if Done then
  begin
    ResolverAnswer(Output, TRUE, Line);
    if (Copy(Line, 1, 3) = 'OK ') then
      IP := Trim(Copy(Line, 4, MaxInt))
    else if (Line = '') then
    begin
      // no answer: exec failed (127), or the helper died; the exit status tells which
      if not Proc.Reaped then
        ProcTryReap(Proc);
      NoAnswer := Proc.Reaped and (Proc.ExitCode = 127);
    end;
  end;
  // a timeout leaves IP empty: the lookup failed

  S := Owner;
  Line := Name;
  S.FLookupJob := nil;
  Owner := nil;
  Free; // kills (if it still runs) and reaps the helper, frees the timer: Self is gone
  if NoAnswer then
  begin
    SyncFallbackNotice('the helper program could not be run');
    IP := GetHostIP(Line);
  end;
  S.FLookingUp := FALSE;
  S.LookupComplete(IP, Elapsed);
end;

procedure TTWXSelectEventer.SetTimeout(const Value: Integer);
begin
  if (Value >= 0) then
  begin
    FTimeout.tv_sec := Value div 1000;
    FTimeout.tv_usec := (Value mod 1000) * 1000;
  end
  else
  begin
    FTimeout.tv_sec := -1;
    FTimeout.tv_usec := 0;
  end;
end;

{$IFDEF MSWINDOWS}
procedure TTWXSelectEventer.EnableWaitEvent;
var
  H: TLHandle;
begin
  if (WaitEvent <> 0) then
    Exit;
  WaitEvent := SockWaitEventCreate;
  if (WaitEvent = 0) then
    Exit;
  H := FRoot;
  while Assigned(H) do
  begin
    if not H.Dispose then
      SockWaitEventSelect(H.Handle, WaitEvent);
    H := H.Next;
  end;
  // a condition that was already true when the sockets were enrolled may not signal again
  SockWaitEventSet(WaitEvent);
end;

function TTWXSelectEventer.AddHandle(aHandle: TLHandle): Boolean;
begin
  Result := inherited AddHandle(aHandle);
  if Result and (WaitEvent <> 0) then
  begin
    // WSAEventSelect also makes the socket non-blocking: every socket here already is. Readiness
    // that predates the call (an accepted connection's first bytes) wakes the waiter once.
    SockWaitEventSelect(aHandle.Handle, WaitEvent);
    SockWaitEventSet(WaitEvent);
  end;
end;

function TTWXSelectEventer.CallAction: Boolean;
begin
  // reset first: anything that arrives from here on sets it again; what arrived before is still
  // seen by this select (level-triggered)
  if (WaitEvent <> 0) then
    SockWaitEventReset(WaitEvent);
  Result := inherited CallAction;
end;
{$ENDIF}

{$IFDEF BSD}
procedure TTWXKQueueEventer.InternalUnplugHandle(aHandle: TLHandle);
var
  I, J: Integer;
begin
  // lNet's kqueue eventer queues every registration in FChanges, each record carrying the handle as
  // its user data, and hands the list to the kernel in the next CallAction. A handle freed before
  // that (a socket opened and closed, or freed from an error handler, with no poll in between) left
  // its records behind: the next poll then registered or reported them with a pointer to freed
  // memory (heap blocks reused by anything: an access violation with a garbage address, seen on
  // macOS in the unit tests). The records of the handle being freed are dropped here. While the
  // loop runs the handle is only marked and freed later, through here again.
  if not FInLoop then
  begin
    J := 0;
    for I := 0 to FFreeSlot - 1 do
      if (FChanges[I].uData <> Pointer(aHandle)) then
      begin
        if (J <> I) then
          FChanges[J] := FChanges[I];
        Inc(J);
      end;
    FFreeSlot := J;
  end;
  inherited InternalUnplugHandle(aHandle);
end;

procedure TTWXKQueueEventer.SetTimeout(const Value: Integer);
begin
  if (Value >= 0) then
  begin
    FTimeout.tv_sec := Value div 1000;
    FTimeout.tv_nsec := (Value mod 1000) * 1000000;
  end
  else
  begin
    FTimeout.tv_sec := -1;
    FTimeout.tv_nsec := 0;
  end;
end;
{$ENDIF}

function NetEventer: TLEventer;
begin
  if (Eventer = nil) then
  begin
{$IF DEFINED(LINUX)}
    if (BestEventerClass = TLEpollEventer) then
      Eventer := TLEpollEventer.Create
    else
      Eventer := TTWXSelectEventer.Create;
{$ELSEIF DEFINED(BSD)}
    Eventer := TTWXKQueueEventer.Create;
{$ELSE}
    Eventer := TTWXSelectEventer.Create;
{$ENDIF}
  end;
  Result := Eventer;
end;

procedure ReportLoopException(E: Exception);
begin
  // lNet's loop must never see an exception (it would stay "in loop" forever)
  HandleLoopException(E);
end;

// ---------------------------------------------------------------------------- TNetDispatcher

constructor TNetDispatcher.Create;
begin
  inherited Create;
  Live := TList.Create;
end;

destructor TNetDispatcher.Destroy;
begin
  Live.Free;
  inherited;
end;

function TNetDispatcher.IsLive(S: Pointer): Boolean;
begin
  Result := (S <> nil) and (Live.IndexOf(S) >= 0);
end;

procedure TNetDispatcher.OnRead(aHandle: TLHandle);
var
  S: TCustomWinSocket;
begin
  S := TTWXSockHandle(aHandle).Owner;
  if (S = nil) then
    Exit;
  Inc(Dispatched);
  try
    S.HandleReadable;
  except
    on E: Exception do
      ReportLoopException(E);
  end;
end;

procedure TNetDispatcher.OnWrite(aHandle: TLHandle);
var
  S: TCustomWinSocket;
begin
  S := TTWXSockHandle(aHandle).Owner;
  if (S = nil) then
    Exit;
  Inc(Dispatched);
  try
    S.HandleWritable;
  except
    on E: Exception do
      ReportLoopException(E);
  end;
end;

procedure TNetDispatcher.OnError(aHandle: TLHandle; const Msg: string);
var
  S: TCustomWinSocket;
begin
  S := TTWXSockHandle(aHandle).Owner;
  if (S = nil) then
    Exit;
  Inc(Dispatched);
  try
    S.HandleError;
  except
    on E: Exception do
      ReportLoopException(E);
  end;
end;

procedure TNetDispatcher.DeferFree(Param: Pointer);
begin
  // CM_DEFERFREE: dropped when the socket is already gone (its window was destroyed)
  if IsLive(Param) then
    TCustomWinSocket(Param).Free;
end;

procedure TNetDispatcher.PostedWrite(Param: Pointer);
begin
  // the FD_WRITE that follows FD_CONNECT
  if IsLive(Param) and TCustomWinSocket(Param).Connected then
    TCustomWinSocket(Param).Event(seWrite);
end;

procedure TNetDispatcher.Recheck(Param: Pointer);
begin
  // a re-posted FD_READ / FD_CLOSE (see HandleReadable)
  if IsLive(Param) then
    try
      TCustomWinSocket(Param).HandleReadable;
    except
      on E: Exception do
        ReportLoopException(E);
    end;
end;

procedure TNetDispatcher.PostedRead(Param: Pointer);
begin
  if IsLive(Param) then
    try
      TCustomWinSocket(Param).PostedReadEvent;
    except
      on E: Exception do
        ReportLoopException(E);
    end;
end;

function TNetDispatcher.Poll(TimeoutMs: Integer): Boolean;
begin
  if (Eventer = nil) or (Eventer.Count = 0) then
  begin
{$IFDEF MSWINDOWS}
    // no socket left: an event the last one signalled (FD_CLOSE) must not keep waking the waiter
    if (Eventer <> nil) and (TTWXSelectEventer(Eventer).WaitEvent <> 0) then
      SockWaitEventReset(TTWXSelectEventer(Eventer).WaitEvent);
{$ENDIF}
    if (TimeoutMs > 0) then
      Sleep(TimeoutMs);
    Result := FALSE;
    Exit;
  end;
  Dispatched := 0;
  Eventer.Timeout := TimeoutMs;
  Eventer.CallAction;
  Result := (Dispatched > 0);
end;

function NetPoll(TimeoutMs: Integer): Boolean;
begin
  Result := Dispatcher.Poll(TimeoutMs);
end;

function NetHandleCount: Integer;
begin
  if (Eventer = nil) then
    Result := 0
  else
    Result := Eventer.Count;
end;

function WinInetAddr(const S: string; out Addr: Cardinal): Boolean;
var
  Parts: array[0..3] of QWord;
  N, I, Base, D: Integer;
  V: QWord;
  Digits: Boolean;
begin
  Result := FALSE;
  Addr := 0;
  if (S = '') then
    Exit;
  N := 0;
  I := 1;
  while TRUE do
  begin
    if (N > 3) or (I > Length(S)) then
      Exit;
    Base := 10;
    if (S[I] = '0') then
    begin
      Base := 8;
      if (I < Length(S)) and (S[I + 1] in ['x', 'X']) then
      begin
        Base := 16;
        Inc(I, 2);
      end;
    end;
    V := 0;
    Digits := (Base = 8); // a lone '0' is a part
    while (I <= Length(S)) and (S[I] <> '.') do
    begin
      case S[I] of
        '0'..'9': D := Ord(S[I]) - Ord('0');
        'a'..'f': D := Ord(S[I]) - Ord('a') + 10;
        'A'..'F': D := Ord(S[I]) - Ord('A') + 10;
      else
        Exit;
      end;
      if (D >= Base) then
        Exit;
      V := V * QWord(Base) + QWord(D);
      if (V > $FFFFFFFF) then
        Exit;
      Digits := TRUE;
      Inc(I);
    end;
    if not Digits then
      Exit;
    Parts[N] := V;
    Inc(N);
    if (I > Length(S)) then
      Break;
    Inc(I); // '.'
  end;
  case N of
    1: V := Parts[0];
    2: if (Parts[0] > $FF) or (Parts[1] > $FFFFFF) then Exit
       else V := (Parts[0] shl 24) or Parts[1];
    3: if (Parts[0] > $FF) or (Parts[1] > $FF) or (Parts[2] > $FFFF) then Exit
       else V := (Parts[0] shl 24) or (Parts[1] shl 16) or Parts[2];
  else
    if (Parts[0] > $FF) or (Parts[1] > $FF) or (Parts[2] > $FF) or (Parts[3] > $FF) then Exit
    else V := (Parts[0] shl 24) or (Parts[1] shl 16) or (Parts[2] shl 8) or Parts[3];
  end;
  Addr := V;
  Result := TRUE;
end;

function NetWaitHandle: THandle;
var
  E: TLEventer;
begin
  E := NetEventer;
  Result := THandle(-1);
{$IF DEFINED(LINUX)}
  // the master epoll set holds the edge-triggered set and the level-triggered read set
  if (E is TLEpollEventer) then
    Result := TTWXEpollAccess(E).FEpollMasterFD;
{$ELSEIF DEFINED(BSD)}
  if (E is TTWXKQueueEventer) then
    Result := TTWXKQueueEventer(E).FQueue;
{$ELSEIF DEFINED(MSWINDOWS)}
  if (E is TTWXSelectEventer) then
  begin
    TTWXSelectEventer(E).EnableWaitEvent;
    if (TTWXSelectEventer(E).WaitEvent <> 0) then
      Result := TTWXSelectEventer(E).WaitEvent;
  end;
{$ENDIF}
end;

// -------------------------------------------------------------------------------------- trace
// The network hooks of the trace file (docs/trace.md): the narrowest points, every socket passes them.
// conn is the socket's id in the trace, role says what it is: 'server' (the connection to the game
// server), 'client' (a terminal that connected to the proxy), 'listener'.

function NetRole(S: TCustomWinSocket): string;
begin
  if (S is TServerClientWinSocket) then
    Result := 'client'
  else if (S is TClientWinSocket) then
    Result := 'server'
  else if (S is TServerWinSocket) then
    Result := 'listener'
  else
    Result := 'socket';
end;

function NetConn(S: TCustomWinSocket): Integer;
begin
  if (S.FTraceId = 0) then
    S.FTraceId := Trace.NewConnId;
  Result := S.FTraceId;
end;

function SocketTraceId(S: TCustomWinSocket): Integer;
begin
  if TraceOn then
    Result := NetConn(S)
  else
    Result := 0;
end;

procedure NetTrace(S: TCustomWinSocket; const Ev: string; const KV: array of const);
begin
  Trace.Rec2(Ev, ['conn', NetConn(S), 'role', NetRole(S), 'remote',
    S.FRemoteAddress + ':' + IntToStr(S.FRemotePort)], KV);
end;

procedure NetTraceData(S: TCustomWinSocket; const Ev: string; const KV: array of const; const Buf; Len: Integer);
var
  Role: string;
begin
  Role := NetRole(S);
  // --trace-redact: what goes to the game server and what a terminal types
  Trace.Data2(Ev, ['conn', NetConn(S), 'role', Role], KV, Buf, Len, (Role = 'server') or (Role = 'client'));
  if (Role = 'server') and (Ev = 'net.recv') then
    TraceLastServerSeq := Trace.Seq;
end;

const
  SocketEventNames: array[TSocketEvent] of string =
    ('lookup', 'connecting', 'connect', 'disconnect', 'listen', 'accept', 'write', 'read');
  ErrorEventNames: array[TErrorEvent] of string =
    ('general', 'send', 'receive', 'connect', 'disconnect', 'accept', 'lookup');

// -------------------------------------------------------------------------- TCustomWinSocket

constructor TCustomWinSocket.Create(ASocket: PtrInt);
begin
  inherited Create;
  FSocket := ASocket;
  FConnected := (FSocket <> -1);
  Dispatcher.Live.Add(Self);
end;

destructor TCustomWinSocket.Destroy;
begin
  // ScktComp: events are disabled first, then the handle is closed without notifications
  FOnSocketEvent := nil;
  FOnErrorEvent := nil;
  Dispatcher.Live.Remove(Self);
  Unregister;
  if (FSocket <> -1) then
  begin
    if TraceOn then
      NetTrace(Self, 'net.close', ['how', 'destroyed']);
    CloseSocket(FSocket);
    FSocket := -1;
  end;
  FConnected := FALSE;
  inherited;
end;

procedure TCustomWinSocket.SetRemote(const Addr: Pointer);
begin
  FRemoteAddress := NetAddrToStr(PInetSockAddr(Addr)^.sin_addr);
  FRemotePort := ntohs(PInetSockAddr(Addr)^.sin_port);
end;

procedure TCustomWinSocket.Event(SocketEvent: TSocketEvent);
begin
  if TraceOn and (SocketEvent <> seWrite) then
    NetTrace(Self, 'net.event', ['event', SocketEventNames[SocketEvent]]);
  if Assigned(FOnSocketEvent) then
    FOnSocketEvent(Self, Self, SocketEvent);
end;

procedure TCustomWinSocket.Error(ErrorEvent: TErrorEvent; var ErrorCode: Integer);
begin
  if TraceOn then
    NetTrace(Self, 'net.error', ['event', ErrorEventNames[ErrorEvent], 'code', ErrorCode]);
  if Assigned(FOnErrorEvent) then
    FOnErrorEvent(Self, Self, ErrorEvent, ErrorCode);
end;

procedure TCustomWinSocket.RaiseIfError(ErrorCode: Integer; const Op: string);
begin
  if (ErrorCode <> 0) then
  begin
    if TraceOn then
      NetTrace(Self, 'net.exception', ['code', ErrorCode, 'api', Op]);
    raise ESocketError.CreateFmt('Windows socket error: (%d), on API ''%s''', [ErrorCode, Op]);
  end;
end;

procedure TCustomWinSocket.Register(WatchRead, WatchWrite: Boolean);
var
  H: TTWXSockHandle;
begin
  if (FHandle <> nil) or (FSocket = -1) then
    Exit;
  H := TTWXSockHandle.Create;
  H.Owner := Self;
  H.Handle := FSocket;
  H.OnRead := Dispatcher.OnRead;
  H.OnWrite := Dispatcher.OnWrite;
  H.OnError := Dispatcher.OnError;
  H.IgnoreRead := not WatchRead;
  H.IgnoreWrite := not WatchWrite;
  NetEventer.AddHandle(H);
  FHandle := H;
end;

procedure TCustomWinSocket.Unregister;
var
  H: TTWXSockHandle;
begin
  if (FHandle = nil) then
    Exit;
  H := TTWXSockHandle(FHandle);
  FHandle := nil;
  H.Owner := nil;
  H.OnRead := nil;
  H.OnWrite := nil;
  H.OnError := nil;
  H.Dispose := TRUE;
  H.Free; // lNet defers this while its loop runs
end;

procedure TCustomWinSocket.ArmWrite;
begin
  if (FHandle <> nil) then
    TTWXSockHandle(FHandle).IgnoreWrite := FALSE;
end;

procedure TCustomWinSocket.Disconnect;
begin
  if (FSocket = -1) then
    Exit;
  Event(seDisconnect);
  // the handler may have closed it already (re-entrant Close)
  if (FSocket = -1) then
    Exit;
  Unregister;
  if TraceOn then
    NetTrace(Self, 'net.close', ['how', 'disconnect']);
  CloseSocket(FSocket);
  FSocket := -1;
  FConnected := FALSE;
end;

procedure TCustomWinSocket.Close;
begin
  Disconnect;
end;

procedure TCustomWinSocket.HandleReadable;
var
  N, Err: Integer;
  B: Byte;
begin
  // the poller saw the socket readable (FD_READ / FD_CLOSE); a re-posted FD_READ is pending
  // while FReadPosted, and it has to come first
  if (FSocket = -1) or FDead or not FConnected or FReadPosted then
    Exit;
  N := SockBytesAvailable(FSocket);
  if (N <= 0) then
    N := fpRecv(FSocket, @B, 1, MSG_PEEK);
  if (N > 0) then
  begin
    FReadBlocked := TRUE;  // no further FD_READ until the handler calls recv
    Event(seRead); // FD_READ
    AfterReadEvent;
  end
  else if (N = 0) then
    Disconnect // FD_CLOSE
  else
  begin
    Err := SockLastError;
    if SockIsWouldBlock(Err) then
      Exit;
    // FD_CLOSE with an error (connection reset): CheckError reports it and skips Disconnect
    FDead := TRUE;
    if (FHandle <> nil) then
      TTWXSockHandle(FHandle).IgnoreRead := TRUE;
    Err := SockToWSAError(Err);
    Error(eeDisconnect, Err);
    RaiseIfError(Err, 'FD_CLOSE');
  end;
end;

procedure TCustomWinSocket.RecvDone(GotData: Boolean);
begin
  // recv is the FD_READ re-enabling call: if bytes are still waiting after it, Winsock posts
  // the next FD_READ at once, i.e. behind the one being handled and ahead of anything the
  // handler posts later. TCP.pas reads the server 256 bytes per ReceiveBuf until nothing is
  // left, so a read of more than 256 bytes leaves such an FD_READ queued, and its handler then
  // finds nothing to read: with a menu or script prompt open that empty read is visible (every
  // server read is wrapped), as the oracle shows. Reproduced here.
  FReadBlocked := FALSE;
  if FReadPosted then
    Exit;
  if GotData and (SockBytesAvailable(FSocket) > 0) then
  begin
    FReadPosted := TRUE;
    if (FHandle <> nil) then
      TTWXSockHandle(FHandle).IgnoreRead := TRUE;
    PostEvent(Dispatcher.PostedRead, Self);
  end
  else if (FHandle <> nil) then
    TTWXSockHandle(FHandle).IgnoreRead := FALSE;
end;

procedure TCustomWinSocket.PostedReadEvent;
begin
  FReadPosted := FALSE;
  if (FSocket = -1) or FDead or not FConnected then
    Exit;
  if (FHandle <> nil) then
    TTWXSockHandle(FHandle).IgnoreRead := FALSE;
  FReadBlocked := TRUE;
  Event(seRead); // the queued FD_READ, whether or not bytes are waiting
  AfterReadEvent;
end;

procedure TCustomWinSocket.AfterReadEvent;
var
  N: Integer;
  B: Byte;
begin
  if not Dispatcher.IsLive(Self) then
    Exit;
  if FReadBlocked and (FHandle <> nil) then
    TTWXSockHandle(FHandle).IgnoreRead := TRUE; // the handler did not read: not re-enabled
  if FReadPosted or FReadBlocked or FDead or (FSocket = -1) or not FConnected then
    Exit;
  // data or the peer's close may be waiting without a new edge for the poller (lNet's epoll
  // eventer nests a level-triggered read set under an edge-triggered master): look now
  N := SockBytesAvailable(FSocket);
  if (N <= 0) then
    N := fpRecv(FSocket, @B, 1, MSG_PEEK);
  if (N >= 0) then
    PostEvent(Dispatcher.Recheck, Self);
end;

procedure TCustomWinSocket.HandleWritable;
begin
  if (FHandle <> nil) then
    TTWXSockHandle(FHandle).IgnoreWrite := TRUE;
  if (FSocket <> -1) and FConnected then
    Event(seWrite); // FD_WRITE
end;

procedure TCustomWinSocket.HandleError;
begin
  // EPOLLERR / exceptfds on a connected socket: the read side reports the condition
end;

function TCustomWinSocket.SendText(const S: string): Integer;
begin
  Result := SendBuf(Pointer(S)^, Length(S));
end;

function TCustomWinSocket.SendBuf(var Buf; Count: Integer): Integer;
var
  ErrorCode: Integer;
begin
  Result := 0;
  if not FConnected or (FSocket = -1) then
    Exit;
  if (Count <= 0) then
    Exit;
  Result := fpSend(FSocket, @Buf, Count, SockSendFlags);
  if TraceOn then
  begin
    // the bytes the socket took (a partial send is shown with requested > len)
    if (Result >= 0) then
      NetTraceData(Self, 'net.send', ['requested', Count], Buf, Result)
    else
      NetTrace(Self, 'net.send_failed', ['requested', Count]); // the error code follows in net.error (not read here: errno must stay as send left it)
  end;
  if (Result < 0) then
  begin
    Result := -1; // SOCKET_ERROR
    ErrorCode := SockLastError;
    if SockIsWouldBlock(ErrorCode) then
      ArmWrite // an FD_WRITE follows once the socket can send again
    else
    begin
      ErrorCode := SockToWSAError(ErrorCode);
      Error(eeSend, ErrorCode);
      Disconnect;
      RaiseIfError(ErrorCode, 'send');
    end;
  end;
end;

function TCustomWinSocket.ReceiveBuf(var Buf; Count: Integer): Integer;
var
  ErrorCode: Integer;
begin
  Result := 0;
  if (Count = -1) then
  begin
    if FConnected and (FSocket <> -1) then
    begin
      Result := SockBytesAvailable(FSocket);
      if (Result < 0) then
        Result := 0;
    end;
    Exit;
  end;
  if not FConnected or (FSocket = -1) then
    Exit;
  if (Count = 0) then
  begin
    RecvDone(FALSE); // recv(s, buf, 0): still re-enables FD_READ
    Exit;
  end;
  Result := fpRecv(FSocket, @Buf, Count, 0);
  if TraceOn then
  begin
    // exactly what recv returned, before anything looks at it
    if (Result > 0) then
      NetTraceData(Self, 'net.recv', ['asked', Count], Buf, Result)
    else if (Result = 0) then
      NetTrace(Self, 'net.recv_eof', ['asked', Count])
    else
      NetTrace(Self, 'net.recv_failed', ['asked', Count]); // would-block or the error in net.error
  end;
  RecvDone(Result > 0);
  if (Result < 0) then
  begin
    Result := -1; // SOCKET_ERROR
    ErrorCode := SockLastError;
    if not SockIsWouldBlock(ErrorCode) then
    begin
      ErrorCode := SockToWSAError(ErrorCode);
      Error(eeReceive, ErrorCode);
      Disconnect;
      RaiseIfError(ErrorCode, 'recv');
    end;
  end;
end;

function TCustomWinSocket.ReceiveText: string;
var
  N: Integer;
begin
  // ScktComp: SetLength(Result, ReceiveBuf(nil^, -1)); SetLength(Result, ReceiveBuf(Result[1], Length))
  Result := '';
  N := ReceiveBuf(Pointer(nil)^, -1);
  if (N <= 0) then
  begin
    ReceiveBuf(Pointer(nil)^, 0); // ScktComp then calls recv with length 0
    Exit;
  end;
  SetLength(Result, N);
  N := ReceiveBuf(Pointer(Result)^, N);
  if (N < 0) then
    N := 0;
  SetLength(Result, N);
end;

// -------------------------------------------------------------------- TServerClientWinSocket

constructor TServerClientWinSocket.Create(ASocket: PtrInt; AServerWinSocket: TServerWinSocket);
begin
  FServerWinSocket := AServerWinSocket;
  inherited Create(ASocket);
  // AddClient before the connect event, as ScktComp
  FServerWinSocket.FConnections.Add(Self);
  OnSocketEvent := FServerWinSocket.ClientEvent;
  OnErrorEvent := FServerWinSocket.ClientError;
end;

destructor TServerClientWinSocket.Destroy;
begin
  if (FServerWinSocket <> nil) then
    FServerWinSocket.FConnections.Remove(Self);
  inherited;
end;

procedure TServerClientWinSocket.Disconnect;
var
  WasOpen: Boolean;
begin
  WasOpen := (FSocket <> -1);
  inherited Disconnect;
  // TServerWinSocket.ClientDisconnect: Socket.DeferFree (a posted message)
  if WasOpen then
    PostEvent(Dispatcher.DeferFree, Self);
end;

// ---------------------------------------------------------------------------- TClientWinSocket

destructor TClientWinSocket.Destroy;
begin
  CancelLookup;
  FConnectTimer.Free;
  FConnectTimer := nil;
  inherited;
end;

procedure TClientWinSocket.Open(const Host, Address: string; Port: Integer);
begin
  if FConnected or FConnecting or FLookingUp then
    Exit;
  FSocket := fpSocket(AF_INET, SOCK_STREAM, 0);
  if (FSocket < 0) then
  begin
    FSocket := -1;
    if TraceOn then
      NetTrace(Self, 'net.open_failed', ['why', 'cannot create socket']);
    raise ESocketError.Create('Cannot create socket');
  end;
  SockSetNonBlocking(FSocket);
  SockSetNoSigPipe(FSocket);
  SockSetNoInherit(FSocket);
  FHost := Host;
  FAddress := Address;
  FPort := Port;
  if TraceOn then
    NetTrace(Self, 'net.open', ['host', Host, 'address', Address, 'port', Port]);
  FLookingUp := TRUE;
  Event(seLookup);
  // WSAAsyncGetHostByName: the result arrives as a message
  PostEvent(LookupDone, nil);
end;

procedure TClientWinSocket.LookupDone(Param: Pointer);
var
  Name, IP: string;
  A: Cardinal;
  Job: TResolveJob;
begin
  if not FLookingUp or (FSocket = -1) or (FLookupJob <> nil) then
    Exit;

  if (FAddress <> '') then
    Name := FAddress
  else
    Name := FHost;
  if WinInetAddr(Name, A) then
    IP := Format('%d.%d.%d.%d', [A shr 24, (A shr 16) and $FF, (A shr 8) and $FF, A and $FF])
  else if (Name <> '') then
  begin
    // WSAAsyncGetHostByName: a helper process looks the name up, the loop goes on (see the
    // interface); its answer continues below in LookupComplete
    Job := TResolveJob.Create(Self, Name);
    if Job.Start then
    begin
      FLookupJob := Job;
      Exit;
    end;
    Job.Free;
    // no helper: the synchronous lookup (blocks the loop while the resolver answers)
    IP := GetHostIP(Name);
  end
  else
    IP := '';
  FLookingUp := FALSE;
  LookupComplete(IP, 0);
end;

procedure TClientWinSocket.CancelLookup;
var
  Job: TObject;
begin
  // WSACancelAsyncRequest: the helper is killed and reaped, no answer is delivered
  Job := FLookupJob;
  FLookupJob := nil;
  if (Job <> nil) then
  begin
    TResolveJob(Job).Owner := nil;
    Job.Free;
  end;
end;

procedure TClientWinSocket.LookupComplete(const IP: string; ElapsedMs: Int64);
var
  Addr: TInetSockAddr;
  R, Err: Integer;
  Remaining: Int64;
begin
  if (FSocket = -1) then
    Exit;
  if TraceOn then
    NetTrace(Self, 'net.lookup', ['name', FHost, 'address', FAddress, 'ip', IP, 'ok', IP <> '',
      'elapsed_ms', ElapsedMs]);
  if (IP = '') then
  begin
    // CMLookupComplete with an error: Error(eeLookup), Disconnect
    Err := WSAHOST_NOT_FOUND;
    Error(eeLookup, Err);
    // the handler may have freed us: only continue if we are still alive
    if not Dispatcher.IsLive(Self) then
      Exit;
    Disconnect;
    RaiseIfError(Err, 'ASync Lookup');
    Exit;
  end;

  FillChar(Addr, SizeOf(Addr), 0);
  Addr.sin_family := AF_INET;
  Addr.sin_port := htons(Word(FPort));
  Addr.sin_addr := StrToNetAddr(IP);
  SetRemote(@Addr);

  Event(seConnecting);
  FConnecting := TRUE;
  R := fpConnect(FSocket, @Addr, SizeOf(Addr));
  if (R <> 0) then
  begin
    Err := SockLastError;
    if not SockIsInProgress(Err) then
    begin
      // reported asynchronously (FD_CONNECT with an error)
      Register(FALSE, FALSE);
      ConnectFailed(SockToWSAError(Err));
      Exit;
    end;
  end;
  Register(TRUE, TRUE);

  // the lookup took part of the limit (0 ms for a numeric host)
  Remaining := CONNECT_TIMEOUT_MS - ElapsedMs;
  if (Remaining < 1) then
    Remaining := 1;
  FConnectTimer := TTWXTimer.Create(nil);
  FConnectTimer.Interval := Remaining;
  FConnectTimer.OnTimer := ConnectTimeout;
end;

procedure TClientWinSocket.ConnectTimeout(Sender: TObject);
begin
  FConnectTimer.Enabled := FALSE;
  if FConnecting then
    ConnectFailed(WSAETIMEDOUT);
end;

procedure TClientWinSocket.ConnectFailed(ErrorCode: Integer);
begin
  if TraceOn then
    NetTrace(Self, 'net.connect_failed', ['code', ErrorCode]);
  FConnecting := FALSE;
  if (FConnectTimer <> nil) then
    FConnectTimer.Enabled := FALSE;
  if (FHandle <> nil) then
  begin
    TTWXSockHandle(FHandle).IgnoreWrite := TRUE;
    TTWXSockHandle(FHandle).IgnoreRead := TRUE;
  end;
  // FD_CONNECT with an error: CheckError -> Error(eeConnect); the handler may free us
  Error(eeConnect, ErrorCode);
  RaiseIfError(ErrorCode, 'FD_CONNECT');
end;

procedure TClientWinSocket.CheckConnect;
var
  Err: Longint;
  Len: TSocklen;
  Peer: TInetSockAddr;
begin
  if not FConnecting or (FSocket = -1) then
    Exit;
  Err := 0;
  Len := SizeOf(Err);
  if (fpGetSockOpt(FSocket, SOL_SOCKET, SO_ERROR, @Err, @Len) <> 0) then
    Err := SockLastError;
  if (Err <> 0) then
  begin
    if SockIsInProgress(Err) then
      Exit;
    ConnectFailed(SockToWSAError(Err));
    Exit;
  end;
  Len := SizeOf(Peer);
  if (fpGetPeerName(FSocket, @Peer, @Len) <> 0) then
    Exit; // not connected yet

  FConnecting := FALSE;
  if (FConnectTimer <> nil) then
    FConnectTimer.Enabled := FALSE;
  if (FHandle <> nil) then
    TTWXSockHandle(FHandle).IgnoreWrite := TRUE;
  // FD_CONNECT: FConnected := True; Event(seConnect); then the FD_WRITE that follows it
  FConnected := TRUE;
  PostEvent(Dispatcher.PostedWrite, Self);
  Event(seConnect);
end;

procedure TClientWinSocket.Disconnect;
begin
  CancelLookup;
  FConnecting := FALSE;
  FLookingUp := FALSE;
  if (FConnectTimer <> nil) then
    FConnectTimer.Enabled := FALSE;
  inherited;
end;

procedure TClientWinSocket.HandleReadable;
begin
  if FConnecting then
    CheckConnect
  else
    inherited;
end;

procedure TClientWinSocket.HandleWritable;
begin
  if FConnecting then
    CheckConnect
  else
    inherited;
end;

procedure TClientWinSocket.HandleError;
begin
  if FConnecting then
    CheckConnect;
end;

// ---------------------------------------------------------------------------- TServerWinSocket

constructor TServerWinSocket.Create;
begin
  inherited Create(-1);
  FConnections := TList.Create;
end;

destructor TServerWinSocket.Destroy;
begin
  Disconnect;
  FConnections.Free;
  inherited;
end;

function TServerWinSocket.GetConnection(Index: Integer): TCustomWinSocket;
begin
  Result := TCustomWinSocket(FConnections[Index]);
end;

function TServerWinSocket.GetActiveConnections: Integer;
begin
  Result := FConnections.Count;
end;

procedure TServerWinSocket.ClientEvent(Sender: TObject; Socket: TCustomWinSocket; SocketEvent: TSocketEvent);
begin
  if Assigned(FOnClientEvent) then
    FOnClientEvent(Self, Socket, SocketEvent);
end;

procedure TServerWinSocket.ClientError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
begin
  if Assigned(FOnClientError) then
    FOnClientError(Self, Socket, ErrorEvent, ErrorCode);
end;

procedure TServerWinSocket.Listen(Port: Integer);
var
  Addr: TInetSockAddr;
  S: PtrInt;
  Err: Integer;
begin
  if FConnected then
    Exit;
  S := fpSocket(AF_INET, SOCK_STREAM, 0);
  if (S < 0) then
    raise ESocketError.Create('Cannot create socket');
  SockSetReuseAddr(S);
  SockSetNoInherit(S);
  FillChar(Addr, SizeOf(Addr), 0);
  Addr.sin_family := AF_INET;
  Addr.sin_port := htons(Word(Port));
  Addr.sin_addr.s_addr := 0; // INADDR_ANY
  if (fpBind(S, @Addr, SizeOf(Addr)) <> 0) then
  begin
    Err := SockToWSAError(SockLastError);
    CloseSocket(S);
    if TraceOn then
      NetTrace(Self, 'net.listen_failed', ['port', Port, 'api', 'bind', 'code', Err]);
    raise ESocketError.CreateFmt('Windows socket error: (%d), on API ''bind''', [Err]);
  end;
  if (fpListen(S, 5) <> 0) then // SOMAXCONN on Winsock 1.1 = 5
  begin
    Err := SockToWSAError(SockLastError);
    CloseSocket(S);
    if TraceOn then
      NetTrace(Self, 'net.listen_failed', ['port', Port, 'api', 'listen', 'code', Err]);
    raise ESocketError.CreateFmt('Windows socket error: (%d), on API ''listen''', [Err]);
  end;
  SockSetNonBlocking(S);
  FSocket := S;
  FConnected := TRUE;
  if TraceOn then
    NetTrace(Self, 'net.listen', ['port', Port]);
  Register(TRUE, FALSE);
  Event(seListen);
end;

procedure TServerWinSocket.HandleReadable;
var
  Addr: TInetSockAddr;
  Len: TSocklen;
  C: PtrInt;
  Client: TServerClientWinSocket;
begin
  // FD_ACCEPT: one connection per message
  if (FSocket = -1) then
    Exit;
  Len := SizeOf(Addr);
  FillChar(Addr, SizeOf(Addr), 0);
  C := fpAccept(FSocket, @Addr, @Len);
  if (C < 0) then
  begin
    if TraceOn then
      NetTrace(Self, 'net.accept_failed', ['oserror', SockLastError]);
    Exit;
  end;
  SockSetNonBlocking(C);
  SockSetNoSigPipe(C);
  SockSetNoInherit(C);
  Client := TServerClientWinSocket.Create(C, Self);
  Client.SetRemote(@Addr);
  Client.Register(TRUE, FALSE);
  if TraceOn then
    NetTrace(Client, 'net.accept', ['listener', NetConn(Self)]);
  Event(seAccept);
  // TServerClientWinSocket.Create: if FConnected then Event(Self, seConnect)
  Client.Event(seConnect);
end;

procedure TServerWinSocket.Disconnect;
begin
  // ScktComp: free every connection (no events), then close the listener
  while (FConnections.Count > 0) do
    TCustomWinSocket(FConnections[FConnections.Count - 1]).Free;
  inherited Disconnect;
end;

// ------------------------------------------------------------------------------ TServerSocket

constructor TServerSocket.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FSocket := TServerWinSocket.Create;
  FSocket.OnSocketEvent := SocketEvent;
  FSocket.FOnClientEvent := ClientEvent;
  FSocket.FOnClientError := ClientError;
end;

destructor TServerSocket.Destroy;
begin
  FSocket.OnSocketEvent := nil;
  FSocket.FOnClientEvent := nil;
  FSocket.FOnClientError := nil;
  FSocket.Free;
  inherited;
end;

procedure TServerSocket.SocketEvent(Sender: TObject; Socket: TCustomWinSocket; SocketEvent: TSocketEvent);
begin
  case SocketEvent of
    seListen: FActive := TRUE;
    seDisconnect: FActive := FALSE;
  end;
end;

procedure TServerSocket.ClientEvent(Sender: TObject; Socket: TCustomWinSocket; SocketEvent: TSocketEvent);
begin
  case SocketEvent of
    seConnect: if Assigned(FOnClientConnect) then FOnClientConnect(Self, Socket);
    seDisconnect: if Assigned(FOnClientDisconnect) then FOnClientDisconnect(Self, Socket);
    seRead: if Assigned(FOnClientRead) then FOnClientRead(Self, Socket);
    seWrite: if Assigned(FOnClientWrite) then FOnClientWrite(Self, Socket);
  end;
end;

procedure TServerSocket.ClientError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
begin
  if Assigned(FOnClientError) then
    FOnClientError(Self, Socket, ErrorEvent, ErrorCode);
end;

procedure TServerSocket.SetActive(Value: Boolean);
begin
  // TCustomServerSocket.DoActivate: Value <> Connected -> Listen or Disconnect
  if (Value <> FSocket.Connected) then
  begin
    if FSocket.Connected then
      FSocket.Disconnect
    else
      FSocket.Listen(FPort);
  end;
end;

procedure TServerSocket.Open;
begin
  Active := TRUE;
end;

procedure TServerSocket.Close;
begin
  Active := FALSE;
end;

// ---------------------------------------------------------------------------- TClientSocket

constructor TClientSocket.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FSocket := TClientWinSocket.Create(-1);
  FSocket.OnSocketEvent := SocketEvent;
  FSocket.OnErrorEvent := SocketError;
end;

destructor TClientSocket.Destroy;
begin
  FSocket.Free;
  inherited;
end;

procedure TClientSocket.SocketEvent(Sender: TObject; Socket: TCustomWinSocket; SocketEvent: TSocketEvent);
begin
  // TCustomSocket.Event
  case SocketEvent of
    seConnect:
      begin
        FActive := TRUE;
        if Assigned(FOnConnect) then FOnConnect(Self, Socket);
      end;
    seDisconnect:
      begin
        FActive := FALSE;
        if Assigned(FOnDisconnect) then FOnDisconnect(Self, Socket);
      end;
    seRead: if Assigned(FOnRead) then FOnRead(Self, Socket);
    seWrite: if Assigned(FOnWrite) then FOnWrite(Self, Socket);
  end;
end;

procedure TClientSocket.SocketError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
begin
  if Assigned(FOnError) then
    FOnError(Self, Socket, ErrorEvent, ErrorCode);
end;

procedure TClientSocket.SetActive(Value: Boolean);
begin
  // TClientSocket.DoActivate: Value <> Connected -> Open or Disconnect
  if (Value <> FSocket.Connected) then
  begin
    if FSocket.Connected then
      FSocket.Disconnect
    else
      FSocket.Open(FHost, FAddress, FPort);
  end;
end;

procedure TClientSocket.Open;
begin
  Active := TRUE;
end;

procedure TClientSocket.Close;
begin
  Active := FALSE;
end;

initialization
  Dispatcher := TNetDispatcher.Create;
  Jobs := TList.Create;
  SetIOPoller(Dispatcher.Poll);

finalization
  SetIOPoller(nil);
  // resolver helpers still running: killed and reaped (their sockets are left to the OS)
  while (Jobs.Count > 0) do
  begin
    if (TResolveJob(Jobs[Jobs.Count - 1]).Owner <> nil) then
      TResolveJob(Jobs[Jobs.Count - 1]).Owner.FLookupJob := nil;
    TResolveJob(Jobs[Jobs.Count - 1]).Free;
  end;
  // sockets still alive at exit are left to the OS

end.
