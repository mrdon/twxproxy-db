{ The headless event loop (core/TWXEvents.pas): posted-event FIFO and TTimer semantics. }
unit TestEventLoop;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry,
  TWXEvents;

type
  TTestEventLoop = class(TTestCase)
  private
    FLoop: THeadlessEventLoop;
    FLog: TStringList;
    FDepth: Integer;
    FFreeMe: TTWXTimer;
    procedure Ev(Param: Pointer);
    procedure EvPostMore(Param: Pointer);
    procedure EvTerminate(Param: Pointer);
    procedure EvRaise(Param: Pointer);
    procedure TickA(Sender: TObject);
    procedure TickB(Sender: TObject);
    procedure TickFreeSelf(Sender: TObject);
    procedure Spin(Ms: Integer);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestFifoOrder;
    procedure TestNoReentrancyInPoster;
    procedure TestPostedDuringDrainRunsNextRound;
    procedure TestTimerDefaultsAndArming;
    procedure TestTimerCoalescesToOneTick;
    procedure TestTimerKeepsPhase;
    procedure TestTimerMinimumInterval;
    procedure TestTimerWaitsBehindPostedEvents;
    procedure TestTimerOrderByDue;
    procedure TestTimerFreesItself;
    procedure TestIntervalChangeRestarts;
    procedure TestTerminate;
    procedure TestLoopExceptionHandler;
  end;

implementation

uses
  TWXPlat;

var
  Caught: string;
  RaiseInHandler: Boolean;

procedure RecordLoopException(E: TObject);
begin
  Caught := Caught + E.ClassName + ':' + Exception(E).Message + ';';
  if RaiseInHandler then
    raise Exception.Create('from the handler');
end;

procedure TTestEventLoop.SetUp;
begin
  FLoop := THeadlessEventLoop.Create;
  FLoop.Poller := nil; // no sockets: RunOnce sleeps instead of polling
  SetHeadlessEventLoop(FLoop);
  FLog := TStringList.Create;
  FDepth := 0;
end;

procedure TTestEventLoop.TearDown;
begin
  FLog.Free;
  // the interface reference owns the loop; install a fresh one for the other tests
  SetHeadlessEventLoop(THeadlessEventLoop.Create);
  FLoop := nil;
end;

procedure TTestEventLoop.Ev(Param: Pointer);
begin
  FLog.Add('e' + IntToStr(PtrInt(Param)));
end;

procedure TTestEventLoop.EvPostMore(Param: Pointer);
begin
  Inc(FDepth);
  FLog.Add('p' + IntToStr(PtrInt(Param)) + ':' + IntToStr(FDepth));
  PostEvent(Ev, Pointer(PtrInt(Param) + 100));
  FLog.Add('posted' + IntToStr(PtrInt(Param)));
  Dec(FDepth);
end;

procedure TTestEventLoop.EvTerminate(Param: Pointer);
begin
  FLog.Add('term');
  FLoop.Terminate;
end;

procedure TTestEventLoop.TickA(Sender: TObject);
begin
  FLog.Add('A');
end;

procedure TTestEventLoop.TickB(Sender: TObject);
begin
  FLog.Add('B');
end;

procedure TTestEventLoop.TickFreeSelf(Sender: TObject);
begin
  FLog.Add('F');
  // as TScript.DelayTimerEvent: the timer is freed inside its own OnTimer
  FreeAndNil(FFreeMe);
end;

procedure TTestEventLoop.Spin(Ms: Integer);
var
  T0: Int64;
begin
  T0 := MonotonicMs;
  while (MonotonicMs - T0 < Ms) do
    FLoop.RunOnce(1);
end;

procedure TTestEventLoop.TestFifoOrder;
var
  I: Integer;
begin
  for I := 1 to 50 do
    PostEvent(Ev, Pointer(PtrInt(I)));
  AssertEquals('nothing runs inside PostEvent', 0, FLog.Count);
  FLoop.RunOnce(0);
  AssertEquals(50, FLog.Count);
  for I := 1 to 50 do
    AssertEquals('e' + IntToStr(I), FLog[I - 1]);
end;

procedure TTestEventLoop.TestNoReentrancyInPoster;
begin
  PostEvent(EvPostMore, Pointer(1));
  FLoop.ProcessPostedEvents;
  // the event posted by the handler did not run inside it (depth stays 1, 'posted1' before 'e101')
  AssertEquals('p1:1', FLog[0]);
  AssertEquals('posted1', FLog[1]);
  AssertEquals(2, FLog.Count);
  FLoop.ProcessPostedEvents;
  AssertEquals('e101', FLog[2]);
end;

procedure TTestEventLoop.TestPostedDuringDrainRunsNextRound;
begin
  PostEvent(EvPostMore, Pointer(1));
  PostEvent(Ev, Pointer(2));
  AssertEquals(2, FLoop.ProcessPostedEvents);
  // strict FIFO: 1, 2, then what 1 posted
  AssertEquals('p1:1,posted1,e2', FLog[0] + ',' + FLog[1] + ',' + FLog[2]);
  AssertEquals(1, FLoop.PendingEvents);
  FLoop.ProcessPostedEvents;
  AssertEquals('e101', FLog[3]);
end;

procedure TTestEventLoop.TestTimerDefaultsAndArming;
var
  T: TTWXTimer;
begin
  T := TTWXTimer.Create(nil);
  try
    AssertTrue('Enabled by default', T.Enabled);
    AssertEquals('Interval 1000 by default', 1000, T.Interval);
    AssertFalse('not armed without OnTimer', T.Armed);
    T.OnTimer := TickA;
    AssertTrue('armed: enabled, interval, OnTimer', T.Armed);
    T.Enabled := FALSE;
    AssertFalse(T.Armed);
    T.Enabled := TRUE;
    T.Interval := 0;
    AssertFalse('interval 0 disarms', T.Armed);
  finally
    T.Free;
  end;
end;

procedure TTestEventLoop.TestTimerCoalescesToOneTick;
var
  T: TTWXTimer;
begin
  T := TTWXTimer.Create(nil);
  try
    T.Interval := 10;
    T.OnTimer := TickA;
    Sleep(120); // the loop is busy for 12 intervals
    FLoop.RunOnce(0);
    FLoop.RunOnce(0);
    FLoop.RunOnce(0);
    AssertEquals('one pending tick at most (WM_TIMER is a flag)', 1, FLog.Count);
  finally
    T.Free;
  end;
end;

procedure TTestEventLoop.TestTimerKeepsPhase;
var
  T: TTWXTimer;
  D0: Int64;
begin
  T := TTWXTimer.Create(nil);
  try
    T.Interval := 50;
    T.OnTimer := TickA;
    D0 := T.Due;
    Sleep(130);
    FLoop.RunOnce(0);
    AssertEquals(1, FLog.Count);
    AssertEquals('next tick on the original phase', 0, (T.Due - D0) mod 50);
    AssertTrue('next tick in the future', T.Due > MonotonicMs);
  finally
    T.Free;
  end;
end;

procedure TTestEventLoop.TestTimerMinimumInterval;
var
  T: TTWXTimer;
begin
  T := TTWXTimer.Create(nil);
  try
    T.Interval := 1;
    T.OnTimer := TickA;
    AssertEquals('USER_TIMER_MINIMUM', 10, T.Period);
    Spin(105);
    AssertTrue('about 10 ticks in 105 ms, not 100: ' + IntToStr(FLog.Count), (FLog.Count >= 5) and (FLog.Count <= 11));
  finally
    T.Free;
  end;
end;

procedure TTestEventLoop.TestTimerWaitsBehindPostedEvents;
var
  T: TTWXTimer;
begin
  T := TTWXTimer.Create(nil);
  try
    T.Interval := 10;
    T.OnTimer := TickA;
    Sleep(20);
    PostEvent(EvPostMore, Pointer(1));
    FLoop.RunOnce(0); // runs p1; e101 is still queued: no timer this round
    AssertEquals('p1:1,posted1', FLog[0] + ',' + FLog[1]);
    AssertEquals(2, FLog.Count);
    FLoop.RunOnce(0); // e101, then the queue is empty: the tick
    AssertEquals('e101', FLog[2]);
    AssertEquals('A', FLog[3]);
  finally
    T.Free;
  end;
end;

procedure TTestEventLoop.TestTimerOrderByDue;
var
  A, B: TTWXTimer;
begin
  A := TTWXTimer.Create(nil);
  B := TTWXTimer.Create(nil);
  try
    A.Interval := 40;
    A.OnTimer := TickA;
    B.Interval := 20;
    B.OnTimer := TickB;
    Sleep(50);
    FLoop.RunOnce(0);
    FLoop.RunOnce(0);
    AssertEquals('earliest due first, one tick per round', 'B,A', FLog[0] + ',' + FLog[1]);
  finally
    A.Free;
    B.Free;
  end;
end;

procedure TTestEventLoop.TestTimerFreesItself;
begin
  FFreeMe := TTWXTimer.Create(nil);
  FFreeMe.Interval := 10;
  FFreeMe.OnTimer := TickFreeSelf;
  Spin(60);
  AssertEquals('fired once, then gone', 1, FLog.Count);
  AssertNull(FFreeMe);
  AssertEquals(-1, FLoop.MsUntilNextTimer);
end;

procedure TTestEventLoop.TestIntervalChangeRestarts;
var
  T: TTWXTimer;
  D1: Int64;
begin
  T := TTWXTimer.Create(nil);
  try
    T.Interval := 100;
    T.OnTimer := TickA;
    Sleep(60);
    D1 := T.Due;
    T.Interval := 200; // UpdateTimer: KillTimer + SetTimer, counted from now
    AssertTrue('re-armed from now', T.Due >= D1 + 150);
    T.OnTimer := TickA; // assigning OnTimer re-arms too
    AssertTrue(T.Due >= MonotonicMs + 190);
  finally
    T.Free;
  end;
end;

procedure TTestEventLoop.TestTerminate;
begin
  PostEvent(EvTerminate, nil);
  PostEvent(Ev, Pointer(7)); // queued in the same round: still runs (whole round), then Run returns
  FLoop.Run;
  AssertTrue(FLoop.Terminated);
  AssertEquals('term', FLog[0]);
end;

procedure TTestEventLoop.EvRaise(Param: Pointer);
begin
  FLog.Add('raise' + IntToStr(PtrInt(Param)));
  raise EConvertError.Create('boom' + IntToStr(PtrInt(Param)));
end;

procedure TTestEventLoop.TestLoopExceptionHandler;
begin
  Caught := '';
  RaiseInHandler := FALSE;
  AssertFalse('unassigned by default', Assigned(LoopExceptionHandler));
  LoopExceptionHandler := @RecordLoopException;
  try
    PostEvent(EvRaise, Pointer(1));
    PostEvent(Ev, Pointer(2));
    AssertEquals(2, ProcessPostedEvents);
    AssertEquals('the handler got it, the loop carried on', 'EConvertError:boom1;', Caught);
    AssertEquals('raise1,e2', FLog.CommaText);
    // a handler that raises: swallowed, the loop still carries on
    RaiseInHandler := TRUE;
    PostEvent(EvRaise, Pointer(3));
    PostEvent(Ev, Pointer(4));
    AssertEquals(2, ProcessPostedEvents);
    AssertEquals('EConvertError:boom1;EConvertError:boom3;', Caught);
    AssertEquals('raise1,e2,raise3,e4', FLog.CommaText);
  finally
    LoopExceptionHandler := nil;
    RaiseInHandler := FALSE;
  end;
  // default again: reported on stderr, the loop carries on
  PostEvent(EvRaise, Pointer(5));
  PostEvent(Ev, Pointer(6));
  AssertEquals(2, ProcessPostedEvents);
  AssertEquals('EConvertError:boom1;EConvertError:boom3;', Caught);
  AssertEquals('raise1,e2,raise3,e4,raise5,e6', FLog.CommaText);
end;

initialization
  RegisterTest(TTestEventLoop);

end.
