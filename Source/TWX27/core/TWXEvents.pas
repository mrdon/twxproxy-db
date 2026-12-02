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
TWXEvents: the event loop of the port (port-plan §9 Phase 2), replacing the Windows message pump
the original ran on (TWXP.dpr: `repeat Application.HandleMessage until Application.Terminated`).

What the original relied on, and how it is kept here:

  PostMessage(WM_USER)   Core.PostNotification posted a message that TWXP.dpr's OnMessage
                         dispatched later. Here: PostEvent appends to a FIFO; the loop runs the
                         queued events strictly in order, never inside the poster. Events posted
                         while the queue is being drained run in the next round (after socket
                         events that arrived meanwhile), as later-posted messages would.
  TTimer (WM_TIMER)      TTWXTimer: Interval/Enabled/OnTimer with ExtCtrls defaults (Enabled,
                         1000 ms). Like VCL TTimer.UpdateTimer, every change of Interval, Enabled
                         or OnTimer re-arms the timer from now (KillTimer + SetTimer). Windows
                         clamps an interval below USER_TIMER_MINIMUM to 10 ms; so does this. A
                         timer has at most one pending tick (WM_TIMER is a flag, not a queue):
                         if the loop was busy for several intervals the timer fires once, then
                         continues on its original phase. Timer ticks have the lowest priority:
                         they run only when no posted event and no socket event is waiting
                         (GetMessage synthesises WM_TIMER only for an empty queue), one tick per
                         round, the earliest due first. A timer may disable or free itself (or
                         others) from OnTimer.
  socket messages        TWXNet registers an I/O poller (lNet eventer). A round of the loop is:
                         run the posted events, poll the sockets (waiting until the next timer
                         is due when nothing is queued) and dispatch their events, then run at
                         most one due timer.
  Application.Terminate  Terminate: the loop returns after the current round.

Single-threaded: no locking, no threads. ITWXEventLoop is the interface the program sees; the
headless implementation is THeadlessEventLoop. A GUI build (Phase 4) can install its own
ITWXEventLoop (Application.QueueAsyncCall + LCL timers) with SetEventLoop.
}
unit TWXEvents;

interface

uses
  Classes;

type
  // same shape as Core.TNotificationEvent
  TPostedEvent = procedure(Param: Pointer) of object;

  TTWXTimer = class;

  // One round of I/O: wait at most TimeoutMs (0 = do not wait, -1 = no limit) for socket events
  // and dispatch them. Returns TRUE when something was dispatched.
  TIOPoller = function(TimeoutMs: Integer): Boolean of object;

  ITWXEventLoop = interface
    ['{9C1B6E44-3F7A-4A0D-8E52-6B2D9F1C7A35}']
    procedure PostAsync(Event: TPostedEvent; Param: Pointer);
    // a timer's Interval/Enabled/OnTimer changed (re-arm or disarm it)
    procedure TimerChanged(Timer: TTWXTimer);
    procedure TimerDestroyed(Timer: TTWXTimer);
    procedure Run;
    procedure Terminate;
    function Terminated: Boolean;
  end;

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
    // loop bookkeeping (THeadlessEventLoop)
    Armed: Boolean;
    Due: Int64;       // MonotonicMs of the next tick
    Period: Int64;    // effective interval in ms
    Seq: Int64;       // arming order, breaks ties between equal due times
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    function IsArmed: Boolean;
    property Enabled: Boolean read FEnabled write SetEnabled;
    property Interval: Cardinal read FInterval write SetInterval;
    property OnTimer: TNotifyEvent read FOnTimer write SetOnTimer;
  end;

  THeadlessEventLoop = class(TInterfacedObject, ITWXEventLoop)
  private
    FQueue: array of record
      Event: TPostedEvent;
      Param: Pointer;
    end;
    FHead, FTail: Integer;
    FTimers: TList;
    FSeq: Int64;
    FTerminated: Boolean;
    FPoller: TIOPoller;
    function NextTimer: TTWXTimer;
  public
    constructor Create;
    destructor Destroy; override;
    procedure PostAsync(Event: TPostedEvent; Param: Pointer);
    procedure TimerChanged(Timer: TTWXTimer);
    procedure TimerDestroyed(Timer: TTWXTimer);
    procedure Run;
    procedure Terminate;
    function Terminated: Boolean;

    // the pieces of one round, public for the unit tests
    function PendingEvents: Integer;
    function ProcessPostedEvents: Integer;
    function RunDueTimer: Boolean;
    function MsUntilNextTimer: Integer; // -1: no timer armed
    procedure RunOnce(MaxWaitMs: Integer);
    property Poller: TIOPoller read FPoller write FPoller;
  end;

const
  USER_TIMER_MINIMUM = 10; // ms, WinUser.h

// install a non-headless loop (Phase 4 GUI); nil reverts to a fresh headless loop on next use
procedure SetEventLoop(const Loop: ITWXEventLoop);
// install (or replace) the headless loop, e.g. a fresh one per unit test
procedure SetHeadlessEventLoop(Loop: THeadlessEventLoop);
function EventLoop: ITWXEventLoop;
// the headless loop (nil when another loop was installed)
function HeadlessLoop: THeadlessEventLoop;

procedure SetIOPoller(Poller: TIOPoller);

type
  TLoopExceptionHandler = procedure(E: TObject);

var
  // When assigned (a GUI build: Application.HandleException's dialog or log), HandleLoopException
  // calls it instead of writing to stderr. It must not raise; anything it raises is swallowed.
  LoopExceptionHandler: TLoopExceptionHandler = nil;

// Application.HandleException: an exception escaping an event handler is reported (stderr in
// headless, or LoopExceptionHandler) and the loop carries on.
procedure HandleLoopException(E: TObject);

// Core.PostNotification
procedure PostEvent(Event: TPostedEvent; Param: Pointer);

// Dispatch the queued events in FIFO order (headless loop). Returns the number dispatched.
function ProcessPostedEvents: Integer;

implementation

uses
  SysUtils,
  TWXTrace,
  TWXPlat;

var
  Loop: ITWXEventLoop;
  Headless: THeadlessEventLoop;
  IOPoller: TIOPoller;

procedure SetEventLoop(const Loop: ITWXEventLoop);
begin
  Headless := nil;
  TWXEvents.Loop := Loop;
end;

procedure SetHeadlessEventLoop(Loop: THeadlessEventLoop);
begin
  Headless := Loop;
  if (Loop <> nil) then
    Loop.Poller := IOPoller;
  TWXEvents.Loop := Loop;
end;

function EventLoop: ITWXEventLoop;
begin
  if (Loop = nil) then
  begin
    Headless := THeadlessEventLoop.Create;
    Headless.Poller := IOPoller;
    Loop := Headless;
  end;
  Result := Loop;
end;

function HeadlessLoop: THeadlessEventLoop;
begin
  EventLoop;
  Result := Headless;
end;

procedure SetIOPoller(Poller: TIOPoller);
begin
  IOPoller := Poller;
  if (Headless <> nil) then
    Headless.Poller := Poller;
end;

procedure PostEvent(Event: TPostedEvent; Param: Pointer);
begin
  EventLoop.PostAsync(Event, Param);
end;

procedure HandleLoopException(E: TObject);
var
  Msg: string;
begin
  if TraceOn then
    Trace.Rec('loop.exception', ['class', E.ClassName, 'message', TraceExc(E)]);
  if Assigned(LoopExceptionHandler) then
  begin
    try
      LoopExceptionHandler(E);
    except
    end;
    Exit;
  end;
  if (E is Exception) then
    Msg := Exception(E).Message
  else
    Msg := E.ClassName;
  WriteStdErr('*** Exception (' + E.ClassName + '): ' + Msg);
end;

function ProcessPostedEvents: Integer;
begin
  if (HeadlessLoop <> nil) then
    Result := HeadlessLoop.ProcessPostedEvents
  else
    Result := 0;
end;

// ------------------------------------------------------------------------------- TTWXTimer

constructor TTWXTimer.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  // ExtCtrls.TTimer defaults
  FEnabled := TRUE;
  FInterval := 1000;
end;

destructor TTWXTimer.Destroy;
begin
  // TTimer.Destroy: FEnabled := False; UpdateTimer (KillTimer)
  FEnabled := FALSE;
  if (Loop <> nil) then
    Loop.TimerDestroyed(Self);
  inherited;
end;

function TTWXTimer.IsArmed: Boolean;
begin
  // the VCL's condition for SetTimer
  Result := (FInterval <> 0) and FEnabled and Assigned(FOnTimer);
end;

procedure TTWXTimer.UpdateTimer;
begin
  // TTimer.UpdateTimer: KillTimer, then SetTimer if armed
  EventLoop.TimerChanged(Self);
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

// ---------------------------------------------------------------------- THeadlessEventLoop

constructor THeadlessEventLoop.Create;
begin
  inherited Create;
  FTimers := TList.Create;
end;

destructor THeadlessEventLoop.Destroy;
var
  I: Integer;
begin
  for I := 0 to FTimers.Count - 1 do
    TTWXTimer(FTimers[I]).Armed := FALSE;
  FTimers.Free;
  inherited;
end;

procedure THeadlessEventLoop.PostAsync(Event: TPostedEvent; Param: Pointer);
begin
  if (FTail >= Length(FQueue)) then
  begin
    if (FHead > 0) then
    begin
      // compact
      Move(FQueue[FHead], FQueue[0], (FTail - FHead) * SizeOf(FQueue[0]));
      FillChar(FQueue[FTail - FHead], FHead * SizeOf(FQueue[0]), 0);
      Dec(FTail, FHead);
      FHead := 0;
    end;
    if (FTail >= Length(FQueue)) then
      SetLength(FQueue, Length(FQueue) * 2 + 16);
  end;
  FQueue[FTail].Event := Event;
  FQueue[FTail].Param := Param;
  Inc(FTail);
end;

function THeadlessEventLoop.PendingEvents: Integer;
begin
  Result := FTail - FHead;
end;

function THeadlessEventLoop.ProcessPostedEvents: Integer;
var
  N: Integer;
  E: TPostedEvent;
  P: Pointer;
begin
  // only the events queued now; later ones wait for the next round
  Result := 0;
  N := FTail - FHead;
  while (N > 0) and (FHead < FTail) do
  begin
    E := FQueue[FHead].Event;
    P := FQueue[FHead].Param;
    FQueue[FHead].Event := nil;
    Inc(FHead);
    Dec(N);
    Inc(Result);
    try
      E(P);
    except
      HandleLoopException(ExceptObject);
    end;
  end;
  if (FHead = FTail) then
  begin
    FHead := 0;
    FTail := 0;
  end;
end;

procedure THeadlessEventLoop.TimerChanged(Timer: TTWXTimer);
begin
  if Timer.IsArmed then
  begin
    Timer.Period := Timer.Interval;
    if (Timer.Period < USER_TIMER_MINIMUM) then
      Timer.Period := USER_TIMER_MINIMUM;
    Timer.Due := MonotonicMs + Timer.Period;
    Inc(FSeq);
    Timer.Seq := FSeq;
    if not Timer.Armed then
    begin
      Timer.Armed := TRUE;
      FTimers.Add(Timer);
    end;
  end
  else if Timer.Armed then
  begin
    Timer.Armed := FALSE;
    FTimers.Remove(Timer);
  end;
end;

procedure THeadlessEventLoop.TimerDestroyed(Timer: TTWXTimer);
begin
  if Timer.Armed then
  begin
    Timer.Armed := FALSE;
    FTimers.Remove(Timer);
  end;
end;

function THeadlessEventLoop.NextTimer: TTWXTimer;
var
  I: Integer;
  T: TTWXTimer;
begin
  Result := nil;
  for I := 0 to FTimers.Count - 1 do
  begin
    T := TTWXTimer(FTimers[I]);
    if (Result = nil) or (T.Due < Result.Due) or ((T.Due = Result.Due) and (T.Seq < Result.Seq)) then
      Result := T;
  end;
end;

function THeadlessEventLoop.MsUntilNextTimer: Integer;
var
  T: TTWXTimer;
  D: Int64;
begin
  T := NextTimer;
  if (T = nil) then
    Result := -1
  else
  begin
    D := T.Due - MonotonicMs;
    if (D < 0) then
      D := 0;
    if (D > High(Integer)) then
      D := High(Integer);
    Result := D;
  end;
end;

function THeadlessEventLoop.RunDueTimer: Boolean;
var
  T: TTWXTimer;
  NowMs, Next: Int64;
begin
  Result := FALSE;
  T := NextTimer;
  if (T = nil) then
    Exit;
  NowMs := MonotonicMs;
  if (T.Due > NowMs) then
    Exit;

  // one pending tick at most: the next tick keeps the timer's phase, after now
  Next := T.Due + T.Period;
  if (Next <= NowMs) then
    Next := NowMs + T.Period - ((NowMs - T.Due) mod T.Period);
  T.Due := Next;
  Inc(FSeq);
  T.Seq := FSeq;
  Result := TRUE;
  // OnTimer may disable or free T: T is not touched afterwards
  try
    T.OnTimer(T);
  except
    HandleLoopException(ExceptObject);
  end;
end;

procedure THeadlessEventLoop.RunOnce(MaxWaitMs: Integer);
var
  Wait: Integer;
  IO: Boolean;
begin
  // 1. posted messages (FIFO)
  ProcessPostedEvents;
  if FTerminated then
    Exit;

  // 2. sockets: wait for I/O until the next timer is due (no wait when events are queued)
  if (PendingEvents > 0) then
    Wait := 0
  else
  begin
    Wait := MsUntilNextTimer;
    if (Wait < 0) or (Wait > MaxWaitMs) then
      Wait := MaxWaitMs;
  end;
  if Assigned(FPoller) then
    IO := FPoller(Wait)
  else
  begin
    IO := FALSE;
    if (Wait > 0) then
      Sleep(Wait);
  end;
  if FTerminated then
    Exit;

  // 3. one timer tick, only when nothing else is waiting
  if not IO and (PendingEvents = 0) then
    RunDueTimer;
end;

procedure THeadlessEventLoop.Run;
begin
  while not FTerminated do
    RunOnce(1000);
end;

procedure THeadlessEventLoop.Terminate;
begin
  FTerminated := TRUE;
end;

function THeadlessEventLoop.Terminated: Boolean;
begin
  Result := FTerminated;
end;

end.
