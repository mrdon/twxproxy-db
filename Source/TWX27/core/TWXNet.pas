{
TWXNet: the networking edge of the port (port-plan §9 Phase 2).

TCP.pas was written against the VCL ScktComp components (TServerSocket, TClientSocket,
TCustomWinSocket), which do not exist in FPC. This unit declares the subset of that API TCP.pas
uses, with the same names, members and event signatures, so TCP.pas keeps its original call
structure and only its `uses` line changes.

Phase 1: there is no implementation. Opening a listener or a connection calls NotPorted and
leaves the component inactive; nothing is ever connected, so no event fires. Phase 2 implements
these classes on lNet (single-threaded, events dispatched from the event loop).
}
unit TWXNet;

interface

uses
  Classes;

type
  TErrorEvent = (eeGeneral, eeSend, eeReceive, eeConnect, eeDisconnect, eeAccept, eeLookup);

  TCustomWinSocket = class;

  TSocketNotifyEvent = procedure(Sender: TObject; Socket: TCustomWinSocket) of object;
  TSocketErrorEvent = procedure(Sender: TObject; Socket: TCustomWinSocket; ErrorEvent: TErrorEvent;
    var ErrorCode: Integer) of object;

  // One connection (ScktComp.TCustomWinSocket).
  TCustomWinSocket = class(TObject)
  private
    FRemoteAddress: string;
    FConnected: Boolean;
  public
    function SendText(const S: string): Integer;
    function ReceiveText: string;
    function ReceiveBuf(var Buf; Count: Integer): Integer;
    procedure Close;

    property RemoteAddress: string read FRemoteAddress;
    property Connected: Boolean read FConnected;
  end;

  TClientWinSocket = class(TCustomWinSocket);

  // The listening socket and its accepted connections (ScktComp.TServerWinSocket).
  TServerWinSocket = class(TCustomWinSocket)
  private
    FConnections: TList;
    function GetConnection(Index: Integer): TCustomWinSocket;
    function GetActiveConnections: Integer;
  public
    constructor Create;
    destructor Destroy; override;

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
    FOnClientRead: TSocketNotifyEvent;
    FOnClientError: TSocketErrorEvent;
    procedure SetActive(Value: Boolean);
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

implementation

uses
  SysUtils,
  TWXPlat;

// ------------------------------------------------------------------------- TCustomWinSocket

function TCustomWinSocket.SendText(const S: string): Integer;
begin
  NotPorted('TWXNet send (networking is Phase 2)');
  Result := 0;
end;

function TCustomWinSocket.ReceiveText: string;
begin
  NotPorted('TWXNet receive (networking is Phase 2)');
  Result := '';
end;

function TCustomWinSocket.ReceiveBuf(var Buf; Count: Integer): Integer;
begin
  NotPorted('TWXNet receive (networking is Phase 2)');
  Result := 0;
end;

procedure TCustomWinSocket.Close;
begin
  // closing a socket that never connected does nothing, as in ScktComp
  if FConnected then
    NotPorted('TWXNet close (networking is Phase 2)');
  FConnected := FALSE;
end;

// ------------------------------------------------------------------------- TServerWinSocket

constructor TServerWinSocket.Create;
begin
  inherited Create;
  FConnections := TList.Create;
end;

destructor TServerWinSocket.Destroy;
begin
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

// ---------------------------------------------------------------------------- TServerSocket

constructor TServerSocket.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FSocket := TServerWinSocket.Create;
end;

destructor TServerSocket.Destroy;
begin
  FSocket.Free;
  inherited;
end;

procedure TServerSocket.SetActive(Value: Boolean);
begin
  if Value and not FActive then
    NotPorted('TWXNet listen on port ' + IntToStr(FPort) + ' (networking is Phase 2)');
  // never becomes active: nothing listens, so no client can connect
  FActive := FALSE;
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
  FSocket := TClientWinSocket.Create;
end;

destructor TClientSocket.Destroy;
begin
  FSocket.Free;
  inherited;
end;

procedure TClientSocket.SetActive(Value: Boolean);
begin
  if Value and not FActive then
    NotPorted('TWXNet connect to ' + FHost + ':' + IntToStr(FPort) + ' (networking is Phase 2)');
  FActive := FALSE;
end;

procedure TClientSocket.Open;
begin
  Active := TRUE;
end;

procedure TClientSocket.Close;
begin
  Active := FALSE;
end;

end.
