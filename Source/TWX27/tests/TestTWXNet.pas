{ TWXNet (ScktComp on lNet) over loopback, driven by the headless event loop. }
unit TestTWXNet;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry,
  TWXEvents,
  TWXNet;

type
  TTestTWXNet = class(TTestCase)
  private
    FLoop: THeadlessEventLoop;
    FServer: TServerSocket;
    FClient: TClientSocket;
    FLog: TStringList;
    FPort: Integer;
    FServerGot, FClientGot: string;
    FCloseOnRead: Boolean;
    FFreeClientOnError: Boolean;
    FLastError: Integer;
    FWrites: Integer;
    FClient2: TClientSocket;
    FTicks, FPosted: Integer;
    FTickTimer: TTWXTimer;
    procedure C2Connect(Sender: TObject; Socket: TCustomWinSocket);
    procedure C2Error(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
    procedure OnTick(Sender: TObject);
    procedure OnPosted(Param: Pointer);
    procedure UseFakeResolver(DelayMs: Integer);
    procedure AssertHelperGone(Pid: Integer);
    procedure SrvConnect(Sender: TObject; Socket: TCustomWinSocket);
    procedure SrvDisconnect(Sender: TObject; Socket: TCustomWinSocket);
    procedure SrvRead(Sender: TObject; Socket: TCustomWinSocket);
    procedure SrvError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
    procedure CliConnect(Sender: TObject; Socket: TCustomWinSocket);
    procedure CliDisconnect(Sender: TObject; Socket: TCustomWinSocket);
    procedure CliRead(Sender: TObject; Socket: TCustomWinSocket);
    procedure CliWrite(Sender: TObject; Socket: TCustomWinSocket);
    procedure CliError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
    function Pump(const UntilText: string; Ms: Integer = 3000): Boolean;
    procedure StartServer;
    procedure StartClient(const Host: string; Port: Integer);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestListenAcceptOrder;
    procedure TestSendReceiveBothWays;
    procedure TestOpenReturnsBeforeConnect;
    procedure TestPeerCloseFiresDisconnectAfterData;
    procedure TestCloseInsideOwnReadHandler;
    procedure TestServerConnectionFreedDeferred;
    procedure TestPartialSendAndOnWrite;
    procedure TestConnectRefused;
    procedure TestLookupFailure;
    procedure TestFreeClientInsideErrorHandler;
    procedure TestBindFailureRaises;
    procedure TestNotConnectedSendsReturnZero;
    procedure TestNetWaitHandle;
    procedure TestFreedBeforeFirstPoll;
    procedure TestNumericHostsNeedNoLookup;
    procedure TestLookupByNameUsesHelper;
    procedure TestSlowLookupKeepsLoopRunning;
    procedure TestHelperAnswersError;
    procedure TestHelperWithoutAnswer;
    procedure TestHelperJunkBeforeAnswer;
    procedure TestLookupTimeoutKillsHelper;
    procedure TestCloseDuringLookup;
    procedure TestFreeDuringLookup;
    procedure TestConcurrentLookups;
    procedure TestMissingHelperFallsBack;
    procedure TestHelperHoldsNoSocket;
  end;

implementation

uses
{$IFDEF UNIX}
  BaseUnix,
{$ENDIF}
{$IFDEF MSWINDOWS}
  Windows,
{$ENDIF}
  TWXPlat;

var
  NextPort: Integer = 0;

// descriptors open in process Pid (Linux /proc), -1 elsewhere
function FdCount(const Pid: string): Integer;
{$IFDEF LINUX}
var
  R: TSearchRec;
begin
  Result := 0;
  if (FindFirst('/proc/' + Pid + '/fd/*', faAnyFile, R) = 0) then
  begin
    repeat
      if (R.Name <> '.') and (R.Name <> '..') then
        Inc(Result);
    until (FindNext(R) <> 0);
    FindClose(R);
  end;
end;
{$ELSE}
begin
  Result := -1;
end;
{$ENDIF}

procedure TTestTWXNet.SetUp;
begin
  if (NextPort = 0) then
    NextPort := 20000 + (GetProcessID mod 20000);
  Inc(NextPort);
  FPort := NextPort;
  FLoop := THeadlessEventLoop.Create;
  SetHeadlessEventLoop(FLoop);
  FLog := TStringList.Create;
  FServerGot := '';
  FClientGot := '';
  FCloseOnRead := FALSE;
  FFreeClientOnError := FALSE;
  FLastError := 0;
  FWrites := 0;
end;

procedure TTestTWXNet.TearDown;
begin
  FreeAndNil(FTickTimer);
  FreeAndNil(FClient2);
  SetResolverHelper('', []);
  LookupTimeoutMs := CONNECT_TIMEOUT_MS;
  FreeAndNil(FClient);
  FreeAndNil(FServer);
  // let deferred frees run
  FLoop.RunOnce(0);
  FLog.Free;
  SetHeadlessEventLoop(THeadlessEventLoop.Create);
  FLoop := nil;
end;

procedure TTestTWXNet.SrvConnect(Sender: TObject; Socket: TCustomWinSocket);
begin
  FLog.Add('srv-connect ' + Socket.RemoteAddress + ' n=' + IntToStr(FServer.Socket.ActiveConnections));
end;

procedure TTestTWXNet.SrvDisconnect(Sender: TObject; Socket: TCustomWinSocket);
begin
  FLog.Add('srv-disconnect n=' + IntToStr(FServer.Socket.ActiveConnections));
end;

procedure TTestTWXNet.SrvRead(Sender: TObject; Socket: TCustomWinSocket);
begin
  FServerGot := FServerGot + Socket.ReceiveText;
  FLog.Add('srv-read');
  if FCloseOnRead then
  begin
    Socket.Close;
    FLog.Add('after-close connected=' + BoolToStr(Socket.Connected, TRUE) + ' send=' + IntToStr(Socket.SendText('x')));
  end;
end;

procedure TTestTWXNet.SrvError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
begin
  FLog.Add('srv-error ' + IntToStr(Ord(ErrorEvent)) + ' ' + IntToStr(ErrorCode));
  ErrorCode := 0;
end;

procedure TTestTWXNet.CliConnect(Sender: TObject; Socket: TCustomWinSocket);
begin
  FLog.Add('cli-connect active=' + BoolToStr(FClient.Active, TRUE));
end;

procedure TTestTWXNet.CliDisconnect(Sender: TObject; Socket: TCustomWinSocket);
begin
  FLog.Add('cli-disconnect active=' + BoolToStr(FClient.Active, TRUE));
end;

procedure TTestTWXNet.CliRead(Sender: TObject; Socket: TCustomWinSocket);
var
  Buf: array[0..255] of Char;
  N: Integer;
  S: string;
begin
  // TCP.pas tcpClientOnRead: ReceiveBuf(256) until it returns <= 0
  N := Socket.ReceiveBuf(Buf, 256);
  while (N > 0) do
  begin
    SetString(S, Buf, N);
    FClientGot := FClientGot + S;
    N := Socket.ReceiveBuf(Buf, 256);
  end;
  FLog.Add('cli-read last=' + IntToStr(N));
end;

procedure TTestTWXNet.CliWrite(Sender: TObject; Socket: TCustomWinSocket);
begin
  Inc(FWrites);
  FLog.Add('cli-write');
end;

procedure TTestTWXNet.CliError(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
begin
  FLog.Add('cli-error ' + IntToStr(Ord(ErrorEvent)) + ' ' + IntToStr(ErrorCode));
  FLastError := ErrorCode;
  ErrorCode := 0;
  if FFreeClientOnError then
    FreeAndNil(FClient); // TCP.pas: tcpClientOnError -> CloseClient frees the socket component
end;

function TTestTWXNet.Pump(const UntilText: string; Ms: Integer): Boolean;
var
  T0: Int64;
begin
  T0 := MonotonicMs;
  repeat
    FLoop.RunOnce(5);
    if (UntilText <> '') and (Pos(UntilText, FLog.Text) > 0) then
      Exit(TRUE);
  until (MonotonicMs - T0 > Ms);
  Result := (UntilText = '');
end;

procedure TTestTWXNet.StartServer;
begin
  FServer := TServerSocket.Create(nil);
  FServer.OnClientConnect := SrvConnect;
  FServer.OnClientDisconnect := SrvDisconnect;
  FServer.OnClientRead := SrvRead;
  FServer.OnClientError := SrvError;
  FServer.Port := FPort;
  FServer.Active := TRUE;
end;

procedure TTestTWXNet.StartClient(const Host: string; Port: Integer);
begin
  FClient := TClientSocket.Create(nil);
  FClient.OnConnect := CliConnect;
  FClient.OnDisconnect := CliDisconnect;
  FClient.OnRead := CliRead;
  FClient.OnWrite := CliWrite;
  FClient.OnError := CliError;
  FClient.Host := Host;
  FClient.Port := Port;
  FClient.Open;
end;

procedure TTestTWXNet.C2Connect(Sender: TObject; Socket: TCustomWinSocket);
begin
  FLog.Add('c2-connect');
end;

procedure TTestTWXNet.C2Error(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent; var ErrorCode: Integer);
begin
  FLog.Add('c2-error ' + IntToStr(Ord(ErrorEvent)) + ' ' + IntToStr(ErrorCode));
  ErrorCode := 0;
end;

procedure TTestTWXNet.OnTick(Sender: TObject);
begin
  Inc(FTicks);
  PostEvent(OnPosted, nil);
end;

procedure TTestTWXNet.OnPosted(Param: Pointer);
begin
  Inc(FPosted);
end;

procedure TTestTWXNet.UseFakeResolver(DelayMs: Integer);
begin
  // twxtests.lpr: `twxtests --fake-resolve DELAYMS NAME`
  SetResolverHelper(ParamStr(0), ['--fake-resolve', IntToStr(DelayMs)]);
end;

procedure TTestTWXNet.AssertHelperGone(Pid: Integer);
{$IFDEF MSWINDOWS}
var
  H: THandle;
{$ENDIF}
begin
  AssertTrue('a helper was started', Pid > 0);
  AssertEquals('no helper left running', 0, ResolverJobCount);
{$IFDEF UNIX}
  // killed AND reaped: a zombie would still answer kill(pid, 0)
  AssertEquals('helper process gone (no zombie)', -1, fpKill(Pid, 0));
  AssertEquals(ESysESRCH, fpgeterrno);
{$ENDIF}
{$IFDEF MSWINDOWS}
  H := OpenProcess(SYNCHRONIZE, FALSE, DWORD(Pid));
  if (H <> 0) then
  begin
    AssertEquals('helper process ended', WAIT_OBJECT_0, WaitForSingleObject(H, 0));
    CloseHandle(H);
  end;
{$ENDIF}
end;

procedure TTestTWXNet.TestListenAcceptOrder;
begin
  StartServer;
  AssertTrue('Active after listen', FServer.Active);
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('srv-connect'));
  AssertTrue(Pump('cli-connect'));
  // the connection is in Connections before OnClientConnect fires
  AssertTrue(FLog.Text, Pos('srv-connect 127.0.0.1 n=1', FLog.Text) > 0);
  AssertTrue('Active is TRUE inside OnConnect', Pos('cli-connect active=True', FLog.Text) > 0);
  AssertTrue('FD_WRITE follows FD_CONNECT', Pump('cli-write'));
  AssertEquals('127.0.0.1', FClient.Socket.RemoteAddress);
end;

procedure TTestTWXNet.TestSendReceiveBothWays;
begin
  StartServer;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('cli-connect'));
  AssertTrue(Pump('srv-connect'));
  AssertEquals(5, FClient.Socket.SendText('hello'));
  AssertTrue(Pump('srv-read'));
  AssertEquals('hello', FServerGot);
  AssertEquals(6, FServer.Socket.Connections[0].SendText(#255#253#246'abc'));
  AssertTrue(Pump('cli-read'));
  AssertEquals(#255#253#246'abc', FClientGot);
  AssertTrue('ReceiveBuf returns SOCKET_ERROR when nothing waits', Pos('cli-read last=-1', FLog.Text) > 0);
end;

procedure TTestTWXNet.TestOpenReturnsBeforeConnect;
begin
  StartServer;
  StartClient('127.0.0.1', FPort);
  // Open is asynchronous: no event yet, not Active
  AssertEquals(0, FLog.Count);
  AssertFalse(FClient.Active);
  AssertEquals('send before connect', 0, FClient.Socket.SendText('x'));
  AssertTrue(Pump('cli-connect'));
end;

procedure TTestTWXNet.TestPeerCloseFiresDisconnectAfterData;
begin
  StartServer;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('srv-connect'));
  AssertTrue(Pump('cli-connect'));
  FServer.Socket.Connections[0].SendText('bye');
  FServer.Socket.Connections[0].Close;
  AssertTrue(Pump('cli-disconnect'));
  AssertEquals('data before FD_CLOSE', 'bye', FClientGot);
  AssertTrue(FLog.Text, Pos('cli-read', FLog.Text) < Pos('cli-disconnect', FLog.Text));
  AssertTrue('Active is FALSE in OnDisconnect', Pos('cli-disconnect active=False', FLog.Text) > 0);
  AssertFalse(FClient.Active);
end;

procedure TTestTWXNet.TestCloseInsideOwnReadHandler;
begin
  StartServer;
  FCloseOnRead := TRUE;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('cli-connect'));
  FClient.Socket.SendText('x');
  AssertTrue(Pump('after-close'));
  // Close disconnects synchronously: OnClientDisconnect ran inside the read handler, before
  // Close returned; the socket is still listed (deferred free); sends on it return 0
  AssertTrue(FLog.Text, Pos('srv-read', FLog.Text) < Pos('srv-disconnect n=1', FLog.Text));
  AssertTrue(FLog.Text, Pos('srv-disconnect', FLog.Text) < Pos('after-close connected=False send=0', FLog.Text));
  AssertTrue(Pump('cli-disconnect'));
end;

procedure TTestTWXNet.TestServerConnectionFreedDeferred;
begin
  StartServer;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('srv-connect'));
  AssertTrue(Pump('cli-connect'));
  FClient.Close; // connected: OnDisconnect fires inside Close
  AssertTrue(FLog.Text, Pos('cli-disconnect', FLog.Text) > 0);
  AssertTrue(Pump('srv-disconnect'));
  AssertTrue('still listed inside OnClientDisconnect', Pos('srv-disconnect n=1', FLog.Text) > 0);
  Pump('', 50);
  AssertEquals('removed by the deferred free', 0, FServer.Socket.ActiveConnections);
end;

procedure TTestTWXNet.TestPartialSendAndOnWrite;
var
  Chunk: string;
  N, Total, Got: Integer;
begin
  StartServer;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('srv-connect'));
  AssertTrue(Pump('cli-write'));
  FLog.Clear;
  // the server never reads: fill the socket buffers until send reports WSAEWOULDBLOCK
  FServer.OnClientRead := nil;
  Chunk := StringOfChar('z', 65536);
  Total := 0;
  repeat
    N := FClient.Socket.SendText(Chunk);
    if (N > 0) then
      Inc(Total, N);
    // a partial count is possible before the buffer is full; FD_WRITE only follows a
    // send that failed with WSAEWOULDBLOCK (SOCKET_ERROR)
  until (N = -1) or (Total > 256 * 1024 * 1024);
  AssertEquals('SOCKET_ERROR once the buffers are full', -1, N);
  AssertEquals('no OnWrite yet', 0, FLog.Count);
  // drain the server side: the client then gets exactly one FD_WRITE
  Got := 0;
  repeat
    Inc(Got, Length(FServer.Socket.Connections[0].ReceiveText));
    FLoop.RunOnce(2);
  until (Pos('cli-write', FLog.Text) > 0) or (Got >= Total);
  AssertTrue('OnWrite after the buffer drained', Pump('cli-write'));
end;

procedure TTestTWXNet.TestConnectRefused;
begin
  StartClient('127.0.0.1', FPort); // nothing listens
  AssertTrue(Pump('cli-error'));
  AssertTrue(FLog.Text, Pos('cli-error 3 10061', FLog.Text) > 0); // eeConnect, WSAECONNREFUSED
  AssertFalse(FClient.Active);
  AssertTrue('no OnDisconnect for a failed connect', Pos('cli-disconnect', FLog.Text) = 0);
end;

procedure TTestTWXNet.TestLookupFailure;
var
  N: Integer;
begin
  N := ResolverSpawnCount;
  StartClient('no-such-host.invalid', 23); // the real helper: twxtests --resolve NAME
  AssertTrue(Pump('cli-disconnect', 25000));
  AssertEquals('looked up by a helper', N + 1, ResolverSpawnCount);
  AssertHelperGone(LastResolverPid);
  // CMLookupComplete: Error(eeLookup), then Disconnect (OnDisconnect)
  AssertTrue(FLog.Text, Pos('cli-error 6 11001', FLog.Text) > 0);
  AssertTrue(FLog.Text, Pos('cli-error', FLog.Text) < Pos('cli-disconnect', FLog.Text));
end;

procedure TTestTWXNet.TestFreeClientInsideErrorHandler;
begin
  FFreeClientOnError := TRUE;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('cli-error'));
  AssertNull(FClient);
  Pump('', 100); // nothing may touch the freed socket afterwards
  AssertEquals(1, FLog.Count);
end;

procedure TTestTWXNet.TestBindFailureRaises;
var
  Second: TServerSocket;
  Raised: Boolean;
begin
  StartServer;
  Second := TServerSocket.Create(nil);
  try
    Second.Port := FPort;
    Raised := FALSE;
    try
      Second.Active := TRUE;
    except
      on E: ESocketError do
        Raised := TRUE;
    end;
    AssertTrue('bind on a used port raises ESocketError', Raised);
    AssertFalse(Second.Active);
  finally
    Second.Free;
  end;
end;

procedure TTestTWXNet.TestNotConnectedSendsReturnZero;
var
  C: TClientSocket;
  Buf: array[0..3] of Char;
begin
  C := TClientSocket.Create(nil);
  try
    AssertEquals(0, C.Socket.SendText('abc'));
    AssertEquals(0, C.Socket.ReceiveBuf(Buf, 4));
    AssertEquals('', C.Socket.ReceiveText);
    C.Close; // not connected: nothing happens
    AssertFalse(C.Active);
  finally
    C.Free;
  end;
end;

procedure TTestTWXNet.TestNetWaitHandle;
var
  H: THandle;
{$IFDEF UNIX}
  P: TPollFd;
{$ENDIF}
begin
  H := NetWaitHandle;
  AssertEquals('stable', Int64(H), Int64(NetWaitHandle));
{$IF DEFINED(LINUX) or DEFINED(BSD)}
  AssertTrue('a pollable descriptor', H <> THandle(-1));
  StartServer;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('srv-connect'));
  AssertTrue(Pump('cli-connect'));
  Pump('', 50);
  AssertEquals(4, FClient.Socket.SendText('ping'));
  // a GUI loop waits on the descriptor, then runs NetPoll(0)
  P.fd := H;
  P.events := POLLIN;
  P.revents := 0;
  AssertEquals('readable when data arrives', 1, fpPoll(@P, 1, 3000));
  AssertTrue((P.revents and POLLIN) <> 0);
  AssertTrue('NetPoll(0) dispatches it', NetPoll(0));
  AssertTrue(Pump('srv-read'));
  AssertEquals('ping', FServerGot);
{$ELSEIF DEFINED(MSWINDOWS)}
  // a WSA event object every socket signals (WSAEventSelect), reset by each NetPoll
  AssertTrue('a waitable event', H <> THandle(-1));
  StartServer;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('srv-connect'));
  AssertTrue(Pump('cli-connect'));
  Pump('', 50);
  AssertEquals(4, FClient.Socket.SendText('ping'));
  AssertEquals('signalled when data arrives', WAIT_OBJECT_0, WaitForSingleObject(H, 3000));
  AssertTrue('NetPoll(0) dispatches it', NetPoll(0));
  AssertTrue(Pump('srv-read'));
  AssertEquals('ping', FServerGot);
  // nothing pending: a poll resets it and it stays unsignalled
  Pump('', 50);
  NetPoll(0);
  AssertEquals('reset by the poll', WAIT_TIMEOUT, WaitForSingleObject(H, 100));
  // the other direction too
  AssertEquals(4, FServer.Socket.Connections[0].SendText('pong'));
  AssertEquals(WAIT_OBJECT_0, WaitForSingleObject(H, 3000));
  AssertTrue(Pump('cli-read'));
  AssertEquals('pong', FClientGot);
{$ELSE}
  AssertTrue('select eventer: nothing to wait on', H = THandle(-1));
{$ENDIF}
end;

procedure TTestTWXNet.TestFreedBeforeFirstPoll;
var
  I: Integer;
  S: TServerSocket;
begin
  // sockets registered and freed with no poll in between (a connection dropped from an error
  // handler, a server that is switched off at once): the eventer must keep nothing of them. On
  // kqueue (macOS) their queued registrations pointed at freed handles and the next poll crashed.
  for I := 1 to 20 do
  begin
    S := TServerSocket.Create(nil);
    S.Port := FPort;
    S.Active := TRUE;
    S.Free;
  end;
  StartServer;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('srv-connect'));
  AssertTrue(Pump('cli-connect'));
  AssertEquals(4, FClient.Socket.SendText('ping'));
  AssertTrue(Pump('srv-read'));
  AssertEquals('ping', FServerGot);
end;

procedure TTestTWXNet.TestNumericHostsNeedNoLookup;
var
  A: Cardinal;
  T0: Int64;
  N: Integer;
begin
  AssertTrue(WinInetAddr('127.0.0.1', A)); AssertEquals(Int64($7F000001), Int64(A));
  AssertTrue(WinInetAddr('0.0.0.0', A)); AssertEquals(0, Int64(A));
  AssertTrue('a.b form', WinInetAddr('127.1', A)); AssertEquals(Int64($7F000001), Int64(A));
  AssertTrue('a.b.c form', WinInetAddr('10.1.258', A)); AssertEquals(Int64($0A010102), Int64(A));
  AssertTrue('hex and octal', WinInetAddr('0x7f.0.0.01', A)); AssertEquals(Int64($7F000001), Int64(A));
  AssertTrue('one number', WinInetAddr('2130706433', A)); AssertEquals(Int64($7F000001), Int64(A));
  AssertFalse(WinInetAddr('256.0.0.1', A));
  AssertFalse(WinInetAddr('1.2.3.4.5', A));
  AssertFalse(WinInetAddr('1..2', A));
  AssertFalse(WinInetAddr('08.1.1.1', A));
  AssertFalse(WinInetAddr('localhost', A));
  AssertFalse(WinInetAddr('', A));
  // a numeric host goes straight to connect: refused at once, no resolver
  T0 := MonotonicMs;
  N := ResolverSpawnCount;
  StartClient('127.1', FPort); // nothing listens
  AssertTrue(Pump('cli-error'));
  AssertTrue(FLog.Text, Pos('cli-error 3 10061', FLog.Text) > 0);
  // Windows retries a refused connect (about 2 s before it reports WSAECONNREFUSED); a name lookup
  // that wrongly ran would add its own delay and spawn a helper, which is checked below
{$IFDEF MSWINDOWS}
  AssertTrue('no lookup delay: ' + IntToStr(MonotonicMs - T0), MonotonicMs - T0 < 8000);
{$ELSE}
  AssertTrue('no lookup delay: ' + IntToStr(MonotonicMs - T0), MonotonicMs - T0 < 2000);
{$ENDIF}
  AssertEquals('no helper for a numeric host', N, ResolverSpawnCount);
end;

procedure TTestTWXNet.TestLookupByNameUsesHelper;
var
  N, I: Integer;
begin
  N := ResolverSpawnCount;
  StartServer;
  StartClient('localhost', FPort); // the real helper: twxtests --resolve localhost
  AssertTrue(FLog.Text, Pump('cli-connect', 15000));
  AssertEquals(N + 1, ResolverSpawnCount);
  AssertEquals('127.0.0.1', FClient.Socket.RemoteAddress);
  AssertTrue('FD_WRITE follows FD_CONNECT', Pump('cli-write'));
  AssertTrue(Pump('srv-connect'));
  // the client's events are those of a numeric host: OnConnect, then one OnWrite
  for I := FLog.Count - 1 downto 0 do
    if (Copy(FLog[I], 1, 4) <> 'cli-') then
      FLog.Delete(I);
  AssertEquals('the same events as a numeric host', 'cli-connect active=True' + LineEnding + 'cli-write' + LineEnding,
    FLog.Text);
  AssertHelperGone(LastResolverPid);
end;

procedure TTestTWXNet.TestSlowLookupKeepsLoopRunning;
var
  T0, TConnect: Int64;
  Fds: Integer;
begin
  Fds := FdCount('self');
  StartServer;
  UseFakeResolver(1000);
  FTickTimer := TTWXTimer.Create(nil);
  FTickTimer.Interval := 20;
  FTickTimer.OnTimer := OnTick;
  T0 := MonotonicMs;
  StartClient('ip-127.0.0.1', FPort);
  AssertFalse('still looking up', Pump('cli-connect', 500));
  // the loop ran timers and posted events while the helper was answering
  AssertTrue('timers ran during the lookup: ' + IntToStr(FTicks), FTicks >= 10);
  AssertTrue('posted events ran during the lookup: ' + IntToStr(FPosted), FPosted >= 10);
{$IFDEF LINUX}
  // the helper holds stdin, stdout, stderr only: no socket, eventer or file of the parent
  AssertEquals('helper descriptors', 3, FdCount(IntToStr(LastResolverPid)));
{$ENDIF}
  AssertTrue(Pump('cli-connect', 15000));
  TConnect := MonotonicMs - T0;
  AssertTrue('connected after the answer: ' + IntToStr(TConnect), TConnect >= 900);
  AssertEquals('127.0.0.1', FClient.Socket.RemoteAddress);
  AssertTrue(Pump('cli-write'));
  AssertHelperGone(LastResolverPid);
{$IFDEF LINUX}
  // the pipe is closed and every socket freed: the descriptors the test started with remain
  FreeAndNil(FTickTimer);
  FreeAndNil(FClient);
  FreeAndNil(FServer);
  FLoop.RunOnce(0);
  AssertEquals('no descriptor leaked', Fds, FdCount('self'));
{$ENDIF}
end;

procedure TTestTWXNet.TestHelperAnswersError;
begin
  UseFakeResolver(0);
  StartClient('fail', 23);
  AssertTrue(Pump('cli-disconnect', 15000));
  AssertEquals('eeLookup, WSAHOST_NOT_FOUND, then OnDisconnect',
    'cli-error 6 11001' + LineEnding + 'cli-disconnect active=False' + LineEnding, FLog.Text);
  AssertHelperGone(LastResolverPid);
end;

procedure TTestTWXNet.TestHelperWithoutAnswer;
begin
  // the helper exits (status 3) without a line: a failed lookup, no synchronous retry
  UseFakeResolver(0);
  StartClient('silent', 23);
  AssertTrue(Pump('cli-disconnect', 15000));
  AssertEquals('cli-error 6 11001' + LineEnding + 'cli-disconnect active=False' + LineEnding, FLog.Text);
  AssertHelperGone(LastResolverPid);
end;

procedure TTestTWXNet.TestHelperJunkBeforeAnswer;
begin
  // the helper's stderr shares the pipe: lines that are not "OK "/"ERR " are skipped (the GUI
  // binary as helper printed a Qt warning first and every lookup by name failed)
  UseFakeResolver(0);
  StartClient('junk-fail', 23);
  AssertTrue(Pump('cli-disconnect', 15000));
  AssertEquals('cli-error 6 11001' + LineEnding + 'cli-disconnect active=False' + LineEnding, FLog.Text);
  AssertHelperGone(LastResolverPid);
  FreeAndNil(FClient);
  FLog.Clear;
  StartServer;
  StartClient('junk-ip-127.0.0.1', FPort);
  AssertTrue(FLog.Text, Pump('cli-connect', 15000));
  AssertEquals('127.0.0.1', FClient.Socket.RemoteAddress);
  AssertHelperGone(LastResolverPid);
end;

procedure TTestTWXNet.TestLookupTimeoutKillsHelper;
var
  T0, T: Int64;
begin
  LookupTimeoutMs := 400;
  UseFakeResolver(20000);
  T0 := MonotonicMs;
  StartClient('ip-127.0.0.1', 23);
  AssertTrue(Pump('cli-disconnect', 10000));
  T := MonotonicMs - T0;
  AssertTrue('failed at the limit: ' + IntToStr(T), (T >= 380) and (T < 5000));
  AssertEquals('cli-error 6 11001' + LineEnding + 'cli-disconnect active=False' + LineEnding, FLog.Text);
  AssertHelperGone(LastResolverPid);
end;

procedure TTestTWXNet.TestCloseDuringLookup;
begin
  UseFakeResolver(20000);
  StartClient('ip-127.0.0.1', 23);
  Pump('', 200);
  AssertEquals('looking up', 1, ResolverJobCount);
  // TClientSocket.Close does nothing while not connected (as ScktComp); the socket's Close
  // disconnects: the lookup is cancelled, OnDisconnect fires
  FClient.Close;
  AssertEquals(1, ResolverJobCount);
  FClient.Socket.Close;
  AssertEquals('cli-disconnect active=False' + LineEnding, FLog.Text);
  AssertHelperGone(LastResolverPid);
  Pump('', 300);
  AssertEquals('nothing after the cancel', 'cli-disconnect active=False' + LineEnding, FLog.Text);
end;

procedure TTestTWXNet.TestFreeDuringLookup;
begin
  UseFakeResolver(20000);
  StartClient('ip-127.0.0.1', 23);
  Pump('', 200);
  AssertEquals('looking up', 1, ResolverJobCount);
  FreeAndNil(FClient);
  AssertHelperGone(LastResolverPid);
  Pump('', 300);
  AssertEquals('no events from a freed socket', 0, FLog.Count);
end;

procedure TTestTWXNet.TestConcurrentLookups;
var
  Pid1: Integer;
begin
  StartServer;
  UseFakeResolver(1200);
  StartClient('ip-127.0.0.1', FPort);
  FLoop.RunOnce(0); // the posted lookup starts the slow helper
  Pid1 := LastResolverPid;
  UseFakeResolver(100);
  FClient2 := TClientSocket.Create(nil);
  FClient2.OnConnect := C2Connect;
  FClient2.OnError := C2Error;
  FClient2.Host := 'ip-127.0.0.1';
  FClient2.Port := FPort;
  FClient2.Open;
  FLoop.RunOnce(0);
  AssertEquals('two helpers at once', 2, ResolverJobCount);
  AssertTrue(Pid1 <> LastResolverPid);
  AssertTrue(FLog.Text, Pump('c2-connect', 15000));
  AssertTrue('the slow one is still looking up', Pos('cli-connect', FLog.Text) = 0);
  AssertTrue(FLog.Text, Pump('cli-connect', 15000));
  AssertTrue('the faster answer connected first', Pos('c2-connect', FLog.Text) < Pos('cli-connect', FLog.Text));
  Pump('', 100);
  AssertEquals(2, FServer.Socket.ActiveConnections);
  AssertHelperGone(Pid1);
end;

procedure TTestTWXNet.TestMissingHelperFallsBack;
var
  N: Integer;
begin
  // no helper can be started: the synchronous lookup, as before (stderr says so once)
{$IFDEF MSWINDOWS}
  SetResolverHelper('C:\no-such-dir\no-helper.exe', []);
{$ELSE}
  SetResolverHelper('/no-such-dir/no-helper', []);
{$ENDIF}
  N := ResolverSpawnCount;
  StartServer;
  StartClient('localhost', FPort);
  AssertTrue(FLog.Text, Pump('cli-connect', 15000));
  AssertEquals('no helper started', N, ResolverSpawnCount);
  AssertEquals(0, ResolverJobCount);
  AssertEquals('127.0.0.1', FClient.Socket.RemoteAddress);
end;

procedure TTestTWXNet.TestHelperHoldsNoSocket;
begin
  // a helper that inherited a socket would keep it open: the peer would see the close only when
  // the helper exits
  StartServer;
  StartClient('127.0.0.1', FPort);
  AssertTrue(Pump('srv-connect'));
  AssertTrue(Pump('cli-connect'));
  UseFakeResolver(20000);
  FClient2 := TClientSocket.Create(nil);
  FClient2.OnConnect := C2Connect;
  FClient2.OnError := C2Error;
  FClient2.Host := 'ip-127.0.0.1';
  FClient2.Port := FPort;
  FClient2.Open;
  Pump('', 200);
  AssertEquals('helper running', 1, ResolverJobCount);
  FServer.Socket.Connections[0].Close;
  AssertTrue('the close reaches the peer while the helper runs', Pump('cli-disconnect', 2000));
  AssertEquals('helper still running', 1, ResolverJobCount);
  FreeAndNil(FClient2);
  AssertHelperGone(LastResolverPid);
end;

initialization
  RegisterTest(TTestTWXNet);

end.
