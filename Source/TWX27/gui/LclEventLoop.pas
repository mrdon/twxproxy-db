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
                  0 ms timeout) inside every round. The eventer's waitable handle
                  (TWXNet.NetWaitHandle: the epoll descriptor on Linux, the kqueue descriptor on
                  BSD/macOS, a WSA event that every socket signals on Windows) is watched by the
                  LCL main loop (AddEventHandler: a QSocketNotifier on Qt, a GIOChannel watch on
                  GTK, MsgWaitForMultipleObjects next to the window messages on win32), which
                  runs a round when it becomes ready; nothing is polled while idle. Only without
                  a handle (no epoll, no kqueue: not a target) a TTimer polls every POLL_MS.
                  Inside a modal loop opened by a round the same watch keeps running.
  exceptions      an exception escaping an event handler shows the VCL default box
                  (Application.ShowException: the message, the application title, a stop icon),
                  as the original's Application.HandleException did (it set no OnException);
                  the line also goes to stderr, and the loop carries on.
  Terminate       sets the loop's flag and calls Application.Terminate (Run returns).

No threads: everything runs on the LCL main thread.
}
unit LclEventLoop;

interface

uses
  Classes,
  ExtCtrls,
  InterfaceBase,
  TWXEvents;

const
  // socket poll period while sockets are registered and there is no handle to watch
  // (see "sockets" above)
  POLL_MS = 1;
  // AddEventHandler's read flag (G_IO_IN on GTK; the Qt widgetset uses the same values; win32
  // ignores it and waits for the handle to be signalled)
  IO_READ = 1;

type
  TLclEventLoop = class(THeadlessEventLoop, ITWXEventLoop)
  private
    FWake: TTimer;
    FWakeQueued: Boolean;
    FDepth: Integer;
    FRounds: Int64;
    FNetWatch: PEventHandler;
    procedure NetReadable(AData: PtrInt; AFlags: dword);
    procedure WatchNet;
    procedure UnwatchNet;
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
    // the eventer's descriptor is watched (no polling)
    function NetWatched: Boolean;
  end;

// install a TLclEventLoop as the core's event loop (before the modules are created)
function InstallLclEventLoop: TLclEventLoop;

// Unix: SIGINT, SIGTERM and SIGHUP end the program through the normal exit path (EventLoop.Terminate,
// as the tray menu's Exit); SIGUSR1, SIGUSR2, SIGALRM and SIGPIPE are ignored, as twxpd does. The
// handler only writes a byte to a pipe whose read end the LCL main loop watches (AddEventHandler,
// like the eventer's handle); no threads. Call after Application.Initialize and
// InstallLclEventLoop. Elsewhere it does nothing (Windows: the console of a GUI program is none).
procedure InstallStopSignals;

implementation

uses
{$IFDEF UNIX}
  BaseUnix,
  Unix,
{$ENDIF}
  SysUtils,
  LCLIntf,
  Forms,
  TWXPlat,
  TWXNet;

procedure LclLoopException(E: TObject);
begin
  // stderr first (twxp-console.log on Windows): the box blocks
  if (E is Exception) then
    WriteStdErr('*** Exception in event handler (' + E.ClassName + '): ' + Exception(E).Message)
  else
    WriteStdErr('*** Exception in event handler (' + E.ClassName + ')');
  if (E is Exception) and (Application <> nil) then
    Application.ShowException(Exception(E));
end;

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
  LoopExceptionHandler := LclLoopException;
end;

{$IFDEF UNIX}
const
  FD_CLOEXEC = 1;

type
  TStopWatcher = class
    procedure Readable(AData: PtrInt; AFlags: dword);
  end;

var
  StopPipe: TFilDes = (-1, -1);
  StopWatch: PEventHandler = nil;
  StopWatcher: TStopWatcher = nil;

procedure OnStopSignal(Sig: cint); cdecl;
var
  B: Byte;
begin
  // async-signal-safe: one write to the self-pipe, errno kept for the interrupted code
  B := Byte(Sig);
  fpWrite(StopPipe[1], B, 1);
end;

procedure TStopWatcher.Readable(AData: PtrInt; AFlags: dword);
var
  B: array[0..15] of Byte;
begin
  while (fpRead(StopPipe[0], B, SizeOf(B)) > 0) do
    ;
  if (EventLoop <> nil) then
    EventLoop.Terminate;
end;

procedure InstallStopSignals;
var
  Act: SigActionRec;
begin
  if (StopPipe[0] >= 0) then
    Exit;
  if (fpPipe(StopPipe) <> 0) then
  begin
    WriteStdErr('twxp: no signal pipe (' + IntToStr(fpGetErrno) + '): SIGTERM/SIGHUP/SIGINT keep their default action');
    StopPipe[0] := -1;
    Exit;
  end;
  fpFcntl(StopPipe[0], F_SETFL, fpFcntl(StopPipe[0], F_GETFL) or O_NONBLOCK);
  fpFcntl(StopPipe[1], F_SETFL, fpFcntl(StopPipe[1], F_GETFL) or O_NONBLOCK);
  fpFcntl(StopPipe[0], F_SETFD, FD_CLOEXEC);
  fpFcntl(StopPipe[1], F_SETFD, FD_CLOEXEC);
  StopWatcher := TStopWatcher.Create;
  StopWatch := AddEventHandler(StopPipe[0], IO_READ, StopWatcher.Readable, 0);
  FillChar(Act, SizeOf(Act), 0);
  Act.sa_handler := SigActionHandler(@OnStopSignal);
  Act.sa_flags := SA_RESTART;
  fpSigAction(SIGINT, @Act, nil);
  fpSigAction(SIGTERM, @Act, nil);
  fpSigAction(SIGHUP, @Act, nil);  // the session ends / the terminal closes: a clean stop
  FillChar(Act, SizeOf(Act), 0);
  Act.sa_handler := SigActionHandler(SIG_IGN);
  fpSigAction(SIGPIPE, @Act, nil);
  // their default action ends the process with nothing saved; the program gives them no meaning
  fpSigAction(SIGUSR1, @Act, nil);
  fpSigAction(SIGUSR2, @Act, nil);
  fpSigAction(SIGALRM, @Act, nil);
end;
{$ELSE}
procedure InstallStopSignals;
begin
end;
{$ENDIF}

constructor TLclEventLoop.Create;
begin
  inherited Create;
  FWake := TTimer.Create(nil);
  FWake.Enabled := FALSE;
  FWake.OnTimer := WakeTimer;
end;

destructor TLclEventLoop.Destroy;
begin
  UnwatchNet;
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

procedure TLclEventLoop.NetReadable(AData: PtrInt; AFlags: dword);
begin
  // the eventer has something: one round (posted events, poll(0), one due timer), as the
  // headless loop does when its wait returns
  Round;
end;

procedure TLclEventLoop.WatchNet;
var
  H: THandle;
begin
  if (FNetWatch <> nil) then
    Exit;
  H := NetWaitHandle;
  if (H <> THandle(-1)) then
    FNetWatch := AddEventHandler(H, IO_READ, NetReadable, 0);
end;

procedure TLclEventLoop.UnwatchNet;
begin
  if (FNetWatch <> nil) then
    RemoveEventHandler(FNetWatch);
  FNetWatch := nil;
end;

function TLclEventLoop.NetWatched: Boolean;
begin
  Result := (FNetWatch <> nil);
end;

procedure TLclEventLoop.AppIdle(Sender: TObject; var Done: Boolean);
begin
  // GUI event handlers call the core directly (menu items, Setup's OK: a socket starts
  // listening, a connection opens); re-arm the wake timer for what they changed before the
  // LCL loop goes to sleep. Done is left as it is (the loop may wait for messages).
  if (FDepth > 0) then
    Exit;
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
  if (FNetWatch = nil) and (NetHandleCount > 0) and ((Wait < 0) or (Wait > POLL_MS)) then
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
  WatchNet;
  Reschedule;
  repeat
    Application.HandleMessage;
  until Application.Terminated or inherited Terminated;
  Application.RemoveOnIdleHandler(AppIdle);
  UnwatchNet;
end;

procedure TLclEventLoop.Terminate;
begin
  inherited Terminate;
  if (Application <> nil) then
  begin
    Application.Terminate;
    // HandleMessage in Run may be asleep waiting for a message (Cocoa does not wake it for
    // Terminate, Qt and GTK do): queue one so that Run sees the flag
    QueueWake;
  end;
end;

function TLclEventLoop.Terminated: Boolean;
begin
  Result := inherited Terminated or ((Application <> nil) and Application.Terminated);
end;

end.
