{
TWXEvents: posted (asynchronous) notifications, replacing the original
PostMessage(Application.Handle, WM_USER, ...) + Application.OnMessage pump (Core.pas
PostNotification, TWXP.dpr).

Phase 1 stand-in: events are queued FIFO, but nothing drains the queue until the Phase 2 event
loop calls ProcessPostedEvents, so PostEvent reports NotPorted every time. Single-threaded: no
locking.
}
unit TWXEvents;

interface

type
  // same shape as Core.TNotificationEvent
  TPostedEvent = procedure(Param: Pointer) of object;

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
