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
TWXProcPlat: the short-lived helper processes of core/TWXNet (the non-blocking host name lookup,
docs/decisions.md 2026-11-29): spawn a program with its standard output on a pipe, read that pipe
without blocking, and kill/reap the process. No threads; nothing here waits except ProcKill's
reap of a process it has just killed.

  ProcSpawn        start Exe with Args, stdout (and stderr) on a fresh pipe whose read end only
                   the parent holds; stdin is the null device. FALSE (with a reason) when the
                   program cannot be started: missing or not executable, no pipe, fork/CreateProcess
                   refused. The child inherits nothing else: on Unix it closes every descriptor
                   above 2 before exec (and runs in its own session, so a terminal's Ctrl+C reaches
                   the parent only); on Windows the only inheritable handles at CreateProcess time
                   are the pipe's write end and the null device (TWXNet's sockets are made
                   non-inheritable, TWXSockPlat.SockSetNoInherit).
  ProcRead         append what the pipe holds now: >0 bytes read, 0 nothing yet, -1 end of file
                   (the child closed it: exited).
  ProcTryReap      TRUE once the child has exited (Unix waitpid WNOHANG / Windows wait 0); it is
                   reaped then, with its exit code (128+signal when a signal ended it on Unix).
  ProcKill         kill (SIGKILL / TerminateProcess) unless already reaped, reap, and close the
                   pipe. Idempotent; leaves no zombie and no descriptor.
  ProcSelfExe      the running executable's full path (Linux /proc/self/exe, Windows
                   GetModuleFileName via ParamStr(0), elsewhere ParamStr(0) made absolute at
                   start-up, searched in PATH when it has no directory part).
  ProcWriteStdout  write bytes straight to the process's standard output handle (a GUI program
                   has no Output text file worth trusting).
  ProcExitNow      end the process at once, without unit finalization (the helper mode of a GUI
                   program must not run the LCL's).
}
unit TWXProcPlat;

interface

type
  TProcHandle = record
    Pid: Integer;        // OS process id (0 = none)
    Proc: PtrInt;        // Unix: = Pid; Windows: the process handle
    ReadFD: PtrInt;      // the pipe's read end (-1 = closed)
    Reaped: Boolean;
    ExitCode: Integer;
  end;

function ProcSpawn(const Exe: string; const Args: array of string; out P: TProcHandle;
  out Reason: string): Boolean;
function ProcRead(var P: TProcHandle; var Buf: string): Integer;
function ProcTryReap(var P: TProcHandle): Boolean;
procedure ProcKill(var P: TProcHandle);
function ProcSelfExe: string;
procedure ProcWriteStdout(const S: string);
procedure ProcExitNow(Code: Integer);

implementation

uses
{$IFDEF MSWINDOWS}
  Windows,
{$ENDIF}
{$IFDEF UNIX}
  BaseUnix,
  Unix,
{$ENDIF}
{$IFDEF LINUX}
  Syscall,
{$ENDIF}
  SysUtils;

var
  StartExe: string;

procedure ClearHandle(out P: TProcHandle);
begin
  P.Pid := 0;
  P.Proc := 0;
  P.ReadFD := -1;
  P.Reaped := TRUE;
  P.ExitCode := 0;
end;

{$IFDEF UNIX}
// ---------------------------------------------------------------------------------- Unix

procedure CloseFromThree;
var
  RL: TRLimit;
  Max, I: cint;
begin
{$IFDEF LINUX}
  // close_range(3, ~0, 0) (Linux 5.9+); older kernels: ENOSYS, fall through to the loop
  if (do_syscall(436, 3, TSysParam(High(Cardinal)), 0) = 0) then
    Exit;
{$ENDIF}
  Max := 1024;
  if (FpGetRLimit(RLIMIT_NOFILE, @RL) = 0) and (RL.rlim_cur > 0) then
  begin
    if (RL.rlim_cur > 65536) then
      Max := 65536
    else
      Max := cint(RL.rlim_cur);
  end;
  for I := 3 to Max - 1 do
    FpClose(I);
end;

function ProcSpawn(const Exe: string; const Args: array of string; out P: TProcHandle;
  out Reason: string): Boolean;
var
  Fds: TFilDes;
  Argv: array of PChar;
  Pid: TPid;
  I, Flags, NulFD: cint;
begin
  Result := FALSE;
  ClearHandle(P);
  Reason := '';
  if (Exe = '') or (FpAccess(PChar(Exe), X_OK) <> 0) then
  begin
    Reason := 'cannot execute ' + Exe;
    Exit;
  end;
  if (FpPipe(Fds) <> 0) then
  begin
    Reason := 'pipe failed (errno ' + IntToStr(fpgeterrno) + ')';
    Exit;
  end;
  SetLength(Argv, Length(Args) + 2);
  Argv[0] := PChar(Exe);
  for I := 0 to High(Args) do
    Argv[I + 1] := PChar(Args[I]);
  Argv[Length(Args) + 1] := nil;

  Pid := FpFork;
  if (Pid < 0) then
  begin
    Reason := 'fork failed (errno ' + IntToStr(fpgeterrno) + ')';
    FpClose(Fds[0]);
    FpClose(Fds[1]);
    Exit;
  end;
  if (Pid = 0) then
  begin
    // the child: only async-signal-safe calls from here to exec
{$IFDEF LINUX}
    do_syscall(syscall_nr_setsid);
{$ELSE}
    FpSetsid;
{$ENDIF}
    NulFD := FpOpen('/dev/null', O_RDONLY);
    if (NulFD >= 0) then
      FpDup2(NulFD, 0);
    FpDup2(Fds[1], 1);
    FpDup2(Fds[1], 2);
    CloseFromThree;
    FpExecve(Argv[0], @Argv[0], envp);
    FpExit(127);
  end;

  FpClose(Fds[1]);
  Flags := FpFcntl(Fds[0], F_GETFL);
  if (Flags >= 0) then
    FpFcntl(Fds[0], F_SETFL, Flags or O_NONBLOCK);
  FpFcntl(Fds[0], F_SETFD, 1); // FD_CLOEXEC
  P.Pid := Pid;
  P.Proc := Pid;
  P.ReadFD := Fds[0];
  P.Reaped := FALSE;
  Result := TRUE;
end;

function ProcRead(var P: TProcHandle; var Buf: string): Integer;
var
  Chunk: array[0..511] of Char;
  N: TSsize;
  S: string;
begin
  Result := 0;
  if (P.ReadFD < 0) then
    Exit(-1);
  repeat
    N := FpRead(cint(P.ReadFD), Chunk, SizeOf(Chunk));
    if (N > 0) then
    begin
      SetString(S, Chunk, N);
      Buf := Buf + S;
      Inc(Result, N);
    end
    else if (N = 0) then
    begin
      if (Result = 0) then
        Result := -1;
      Exit;
    end
    else if (fpgeterrno <> ESysEINTR) then
      Exit; // EAGAIN: nothing more now
  until FALSE;
end;

function ProcTryReap(var P: TProcHandle): Boolean;
var
  Status: cint;
  R: TPid;
begin
  if P.Reaped then
    Exit(TRUE);
  Result := FALSE;
  Status := 0;
  R := FpWaitPid(P.Pid, @Status, WNOHANG);
  if (R = P.Pid) then
  begin
    P.Reaped := TRUE;
    if wifexited(Status) then
      P.ExitCode := wexitstatus(Status)
    else
      P.ExitCode := 128 + (Status and $7F);
    Result := TRUE;
  end
  else if (R < 0) and (fpgeterrno = ESysECHILD) then
  begin
    // someone else reaped it (a SIGCHLD handler): nothing left to wait for
    P.Reaped := TRUE;
    P.ExitCode := -1;
    Result := TRUE;
  end;
end;

procedure ProcKill(var P: TProcHandle);
var
  Status: cint;
  R: TPid;
begin
  if not P.Reaped and (P.Pid > 0) then
  begin
    FpKill(P.Pid, SIGKILL);
    repeat
      R := FpWaitPid(P.Pid, @Status, 0);
    until (R >= 0) or (fpgeterrno <> ESysEINTR);
    P.Reaped := TRUE;
    P.ExitCode := 128 + SIGKILL;
  end;
  if (P.ReadFD >= 0) then
  begin
    FpClose(cint(P.ReadFD));
    P.ReadFD := -1;
  end;
end;

procedure ProcWriteStdout(const S: string);
var
  Off, N: Integer;
begin
  Off := 0;
  while (Off < Length(S)) do
  begin
    N := FpWrite(1, PChar(S)[Off], Length(S) - Off);
    if (N <= 0) then
    begin
      if (N < 0) and (fpgeterrno = ESysEINTR) then
        Continue;
      Exit;
    end;
    Inc(Off, N);
  end;
end;

procedure ProcExitNow(Code: Integer);
begin
  FpExit(Code);
end;

function ProcSelfExe: string;
begin
{$IFDEF LINUX}
  Result := FpReadLink('/proc/self/exe');
  if (Result <> '') then
    Exit;
{$ENDIF}
  Result := StartExe;
end;

{$ENDIF}

{$IFDEF MSWINDOWS}
// ------------------------------------------------------------------------------- Windows

// one argument as CommandLineToArgvW / the MS C runtime parse it
function QuoteArg(const A: string): string;
var
  I, Slashes: Integer;
begin
  if (A <> '') and (LastDelimiter(' '#9'"', A) = 0) then
    Exit(A);
  Result := '"';
  Slashes := 0;
  for I := 1 to Length(A) do
  begin
    if (A[I] = '\') then
      Inc(Slashes)
    else
    begin
      // backslashes before a quote are doubled, and the quote escaped
      if (A[I] = '"') then
        Result := Result + StringOfChar('\', Slashes + 1);
      Slashes := 0;
    end;
    Result := Result + A[I];
  end;
  Result := Result + StringOfChar('\', Slashes) + '"';
end;

function ProcSpawn(const Exe: string; const Args: array of string; out P: TProcHandle;
  out Reason: string): Boolean;
var
  SA: TSecurityAttributes;
  RdH, WrH, NulH: THandle;
  SI: TStartupInfo;
  PI: TProcessInformation;
  Cmd: string;
  I: Integer;
begin
  Result := FALSE;
  ClearHandle(P);
  Reason := '';
  if (Exe = '') or not SysUtils.FileExists(Exe) then
  begin
    Reason := 'cannot execute ' + Exe;
    Exit;
  end;
  FillChar(SA, SizeOf(SA), 0);
  SA.nLength := SizeOf(SA);
  SA.bInheritHandle := TRUE;
  if not CreatePipe(RdH, WrH, @SA, 0) then
  begin
    Reason := 'CreatePipe failed (' + IntToStr(GetLastError) + ')';
    Exit;
  end;
  SetHandleInformation(RdH, HANDLE_FLAG_INHERIT, 0);
  NulH := CreateFile('NUL', GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE, @SA, OPEN_EXISTING, 0, 0);

  Cmd := QuoteArg(Exe);
  for I := 0 to High(Args) do
    Cmd := Cmd + ' ' + QuoteArg(Args[I]);
  UniqueString(Cmd);

  FillChar(SI, SizeOf(SI), 0);
  SI.cb := SizeOf(SI);
  SI.dwFlags := STARTF_USESTDHANDLES;
  if (NulH <> INVALID_HANDLE_VALUE) then
    SI.hStdInput := NulH;
  SI.hStdOutput := WrH;
  SI.hStdError := WrH;
  FillChar(PI, SizeOf(PI), 0);
  if not CreateProcess(PChar(Exe), PChar(Cmd), nil, nil, TRUE, CREATE_NO_WINDOW, nil, nil, SI, PI) then
  begin
    Reason := 'CreateProcess failed (' + IntToStr(GetLastError) + ')';
    CloseHandle(RdH);
    CloseHandle(WrH);
    if (NulH <> INVALID_HANDLE_VALUE) then
      CloseHandle(NulH);
    Exit;
  end;
  // the parent keeps only the read end: the pipe breaks when the child exits
  CloseHandle(WrH);
  if (NulH <> INVALID_HANDLE_VALUE) then
    CloseHandle(NulH);
  CloseHandle(PI.hThread);
  P.Pid := PI.dwProcessId;
  P.Proc := PtrInt(PI.hProcess);
  P.ReadFD := PtrInt(RdH);
  P.Reaped := FALSE;
  Result := TRUE;
end;

function ProcRead(var P: TProcHandle; var Buf: string): Integer;
var
  Avail, Got: DWORD;
  S: string;
begin
  Result := 0;
  if (P.ReadFD = -1) then
    Exit(-1);
  repeat
    Avail := 0;
    if not PeekNamedPipe(THandle(P.ReadFD), nil, 0, nil, @Avail, nil) then
    begin
      // ERROR_BROKEN_PIPE: the child closed its end (exited)
      if (Result = 0) then
        Result := -1;
      Exit;
    end;
    if (Avail = 0) then
      Exit;
    SetLength(S, Avail);
    Got := 0;
    if not ReadFile(THandle(P.ReadFD), S[1], Avail, Got, nil) or (Got = 0) then
      Exit;
    SetLength(S, Got);
    Buf := Buf + S;
    Inc(Result, Got);
  until FALSE;
end;

function ProcTryReap(var P: TProcHandle): Boolean;
var
  Code: DWORD;
begin
  if P.Reaped then
    Exit(TRUE);
  Result := (WaitForSingleObject(THandle(P.Proc), 0) = WAIT_OBJECT_0);
  if Result then
  begin
    Code := 0;
    GetExitCodeProcess(THandle(P.Proc), Code);
    P.ExitCode := Integer(Code);
    CloseHandle(THandle(P.Proc));
    P.Proc := 0;
    P.Reaped := TRUE;
  end;
end;

procedure ProcKill(var P: TProcHandle);
begin
  if not P.Reaped and (P.Proc <> 0) then
  begin
    TerminateProcess(THandle(P.Proc), 1);
    WaitForSingleObject(THandle(P.Proc), 5000);
    CloseHandle(THandle(P.Proc));
    P.Proc := 0;
    P.Reaped := TRUE;
    P.ExitCode := 1;
  end;
  if (P.ReadFD <> -1) then
  begin
    CloseHandle(THandle(P.ReadFD));
    P.ReadFD := -1;
  end;
end;

procedure ProcWriteStdout(const S: string);
var
  W: DWORD;
begin
  if (S <> '') then
    WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), S[1], Length(S), W, nil);
end;

procedure ProcExitNow(Code: Integer);
begin
  ExitProcess(UINT(Code));
end;

function ProcSelfExe: string;
begin
  Result := StartExe;
end;

{$ENDIF}

procedure CaptureStartExe;
var
  S: string;
begin
  S := ParamStr(0);
{$IFNDEF MSWINDOWS}
  // before any SetCurrentDir: a relative argv[0] is relative to the start-up directory
  if (S <> '') and (Pos('/', S) = 0) then
    S := ExeSearch(S, GetEnvironmentVariable('PATH'));
{$ENDIF}
  if (S <> '') then
    S := ExpandFileName(S);
  StartExe := S;
end;

initialization
  CaptureStartExe;

end.
