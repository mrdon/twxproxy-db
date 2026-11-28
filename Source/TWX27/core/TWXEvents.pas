{
TWXEvents: posted (asynchronous) notifications, replacing the original
PostMessage(Application.Handle, WM_USER, ...) + Application.OnMessage pump (Core.pas
PostNotification, TWXP.dpr).

Phase 1 stand-in: events are queued FIFO, but nothing drains the queue until the Phase 2 event
loop calls ProcessPostedEvents, so PostEvent reports NotPorted every time. Single-threaded: no
locking.

TTWXTimer replaces the VCL ExtCtrls.TTimer used by core (Log, TCP, Script): same members
(Create(AOwner), Interval, Enabled, OnTimer) and the same defaults (Enabled = True,
Interval = 1000). Phase 1 has no event loop, so a timer never fires: arming one (enabled, non-zero
interval, OnTimer assigned: the VCL's condition for SetTimer) reports NotPorted. Phase 2 drives it
from the event loop.
}
unit TWXEvents;

interface

uses
  Classes;

type
  // same shape as Core.TNotificationEvent
  TPostedEvent = procedure(Param: Pointer) of object;

  TTWXTimer = class(TComponent)
  private
    FInterval: Cardinal;
    FEnabled: Boolean;
    FOnTimer: TNotifyEvent;
    procedure UpdateTimer;
    procedure SetEnabled(Value: Boolean);
    procedure SetInterval(Value: Cardinal);
    procedure SetOnTimer(Value: TNotifyEvent);
  public
    constructor Create(AOwner: TComponent); override;
    property Enabled: Boolean read FEnabled write SetEnabled;
    property Interval: Cardinal read FInterval write SetInterval;
    property OnTimer: TNotifyEvent read FOnTimer write SetOnTimer;
  end;

procedure PostEvent(Event: TPostedEvent; Param: Pointer);

// Dispatch every queued event in FIFO order (events posted while dispatching run in the same
// call, after the earlier ones). Returns the number dispatched.
function ProcessPostedEvents: Integer;

implementation

uses
  TWXPlat;

type
  TPosted = record
    Event: TPostedEvent;
    Param: Pointer;
  end;

var
  Queue: array of TPosted;
  Head, Tail: Integer;

procedure PostEvent(Event: TPostedEvent; Param: Pointer);
begin
  if (Tail >= Length(Queue)) then
    SetLength(Queue, Length(Queue) * 2 + 16);
  Queue[Tail].Event := Event;
  Queue[Tail].Param := Param;
  Inc(Tail);
  NotPorted('PostNotification dispatch (event queued, no event loop until Phase 2)');
end;

constructor TTWXTimer.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  // ExtCtrls.TTimer defaults
  FEnabled := TRUE;
  FInterval := 1000;
end;

procedure TTWXTimer.UpdateTimer;
begin
  if (FInterval <> 0) and FEnabled and Assigned(FOnTimer) then
    NotPorted('TTimer (timer armed, no event loop until Phase 2)');
end;

procedure TTWXTimer.SetEnabled(Value: Boolean);
begin
  if (Value <> FEnabled) then
  begin
    FEnabled := Value;
    UpdateTimer;
  end;
end;

procedure TTWXTimer.SetInterval(Value: Cardinal);
begin
  if (Value <> FInterval) then
  begin
    FInterval := Value;
    UpdateTimer;
  end;
end;

procedure TTWXTimer.SetOnTimer(Value: TNotifyEvent);
begin
  FOnTimer := Value;
  UpdateTimer;
end;

function ProcessPostedEvents: Integer;
var
  P: TPosted;
begin
  Result := 0;
  while (Head < Tail) do
  begin
    P := Queue[Head];
    Inc(Head);
    Inc(Result);
    P.Event(P.Param);
  end;
  Head := 0;
  Tail := 0;
end;

end.
