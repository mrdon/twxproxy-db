{
LclEventLoop: the core's event loop (TWXEvents) run on the LCL main loop, for the GUI program.

The original ran everything on the VCL message pump of one thread (TWXP.dpr: `repeat
Application.HandleMessage until Application.Terminated`): PostMessage(WM_USER) notifications,
WM_TIMER ticks and ScktComp's socket messages all came out of the same queue. The headless
program reproduces that queue in THeadlessEventLoop (TWXEvents), whose round is: the posted events
queued so far (FIFO), one socket poll, then at most one due timer, and only when nothing else was
waiting. The replay tests (T3/T5/T6) pin that ordering against the original.

TLclEventLoop keeps exactly that machinery and those semantics -- it IS a THeadlessEventLoop -- and
only changes who runs the rounds and how waiting is done, so the GUI build orders events exactly
as twxpd does:

  posted events   PostAsync queues in the loop's own FIFO (as headless) and wakes the LCL loop
                  with Application.QueueAsyncCall (at most one wake call pending). LCL runs async
                  calls after the widgetset's pending messages, so GUI input stays responsive.
  timers          TTWXTimer keeps its VCL semantics (re-arm on every change, 10 ms minimum, one
                  pending tick, lowest priority) from the inherited timer heap; one LCL TTimer is
                  armed for the earliest due core timer and runs a round when it fires.
  sockets         the lNet eventer is polled non-blockingly (the installed TIOPoller with a
                  0 ms timeout) inside every round. Readiness is not signalled to the LCL loop by
                  the core today (TWXNet keeps its eventer private), so while any socket is
                  registered a round is also scheduled every POLL_MS from the same LCL TTimer.
                  TEMPORARY SHIM: with the core patch "NetWaitHandle" (see the Phase 4 report)
                  the eventer's epoll/kqueue descriptor is watched with LCL AddEventHandler and
                  the 1 ms poll goes away (latency then only bounded by the widgetset).
  Terminate       sets the loop's flag and calls Application.Terminate (Run returns).

No threads: everything runs on the LCL main thread.
}
unit LclEventLoop;

interface

uses
  Classes,
  ExtCtrls,
  TWXEvents;

const
  // socket poll period while sockets are registered (see "sockets" above)
  POLL_MS = 1;

type
  TLclEventLoop = class(THeadlessEventLoop, ITWXEventLoop)
  private
    FWake: TTimer;
    FWakeQueued: Boolean;
    FDepth: Integer;
    FRounds: Int64;
    procedure QueueWake;
    procedure AsyncRound(Data: PtrInt);
    procedure WakeTimer(Sender: TObject);
    procedure AppIdle(Sender: TObject; var Done: Boolean);
    procedure Round;
    procedure Reschedule;
  public
    constructor Create;
    destructor Destroy; override;
    { ITWXEventLoop }
    procedure PostAsync(Event: TPostedEvent; Param: Pointer);
    procedure TimerChanged(Timer: TTWXTimer);
    procedure TimerDestroyed(Timer: TTWXTimer);
    procedure Run;
    procedure Terminate;
    function Terminated: Boolean;
    property Rounds: Int64 read FRounds;
  end;

// install a TLclEventLoop as the core's event loop (before the modules are created)
function InstallLclEventLoop: TLclEventLoop;

implementation

uses
  Forms,
  TWXNet;

function InstallLclEventLoop: TLclEventLoop;
var
  Intf: ITWXEventLoop;
begin
  Result := TLclEventLoop.Create;
  // SetHeadlessEventLoop hands it the I/O poller TWXNet registered...
  SetHeadlessEventLoop(Result);
  // ...but converts it to the interface as a THeadlessEventLoop (static type), i.e. with the
  // inherited methods; install the TLclEventLoop implementation of ITWXEventLoop instead
  Intf := Result;
  SetEventLoop(Intf);
end;

constructor TLclEventLoop.Create;
begin
  inherited Create;
  FWake := TTimer.Create(nil);
  FWake.Enabled := FALSE;
  FWake.OnTimer := WakeTimer;
end;

destructor TLclEventLoop.Destroy;
begin
  FWake.Free;
  FWake := nil;
  if FWakeQueued and (Application <> nil) then
    Application.RemoveAsyncCalls(Self);
  inherited;
end;

procedure TLclEventLoop.QueueWake;
begin
  if not FWakeQueued then
  begin
    FWakeQueued := TRUE;
    Application.QueueAsyncCall(AsyncRound, 0);
  end;
end;

procedure TLclEventLoop.AsyncRound(Data: PtrInt);
begin
  FWakeQueued := FALSE;
  Round;
end;

procedure TLclEventLoop.WakeTimer(Sender: TObject);
begin
  Round;
end;

procedure TLclEventLoop.AppIdle(Sender: TObject; var Done: Boolean);
begin
  // GUI event handlers call the core directly (menu items, Setup's OK: a socket starts
  // listening, a connection opens); re-arm the wake timer for what they changed before the
  // LCL loop goes to sleep. Done is left as it is (the loop may wait for messages).
  if (FDepth = 0) then
    Reschedule;
end;

procedure TLclEventLoop.Round;
begin
  // A modal dialog opened by an event handler (MessageDlg) runs the LCL loop inside this round,
  // which then runs nested rounds: the VCL modal loop of the original dispatched WM_USER,
  // WM_TIMER and socket messages the same way.
  Inc(FDepth);
  try
    Inc(FRounds);
    // the headless round, never blocking: posted events, poll(0), one due timer
    RunOnce(0);
  finally
    Dec(FDepth);
  end;
  Reschedule;
end;

procedure TLclEventLoop.Reschedule;
var
  Wait: Integer;
begin
  if inherited Terminated or (FWake = nil) then
    Exit;
  if (PendingEvents > 0) then
  begin
    FWake.Enabled := FALSE;
    QueueWake;
    Exit;
  end;

  Wait := MsUntilNextTimer;  // -1: no core timer armed
  if (NetHandleCount > 0) and ((Wait < 0) or (Wait > POLL_MS)) then
    Wait := POLL_MS;

  if (Wait < 0) then
    FWake.Enabled := FALSE
  else if (Wait = 0) then
  begin
    FWake.Enabled := FALSE;
    QueueWake;
  end
  else
  begin
    // TTimer re-creates the widgetset timer on every change: only touch it when needed
    if (FWake.Interval <> Cardinal(Wait)) then
      FWake.Interval := Wait;
    if not FWake.Enabled then
      FWake.Enabled := TRUE;
  end;
end;

procedure TLclEventLoop.PostAsync(Event: TPostedEvent; Param: Pointer);
begin
  inherited PostAsync(Event, Param);
  QueueWake;
end;

procedure TLclEventLoop.TimerChanged(Timer: TTWXTimer);
begin
  inherited TimerChanged(Timer);
  if (FDepth = 0) then
    Reschedule;
end;

procedure TLclEventLoop.TimerDestroyed(Timer: TTWXTimer);
begin
  inherited TimerDestroyed(Timer);
end;

procedure TLclEventLoop.Run;
begin
  // TWXP.dpr: "we don't use the TApplication message loop, as it requires a main form"
  Application.AddOnIdleHandler(AppIdle);
  Reschedule;
  repeat
    Application.HandleMessage;
  until Application.Terminated or inherited Terminated;
  Application.RemoveOnIdleHandler(AppIdle);
end;

procedure TLclEventLoop.Terminate;
begin
  inherited Terminate;
  if (Application <> nil) then
    Application.Terminate;
end;

function TLclEventLoop.Terminated: Boolean;
begin
  Result := inherited Terminated or ((Application <> nil) and Application.Terminated);
end;

end.
