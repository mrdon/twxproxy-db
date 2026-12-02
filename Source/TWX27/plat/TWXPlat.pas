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
TWXPlat: small platform helpers for the FPC port (no LCL; the Windows unit only here, never in
core).

NotPorted(Name) is the only sanctioned way to leave original functionality out: it logs loudly
to stderr every time it is reached. Every call site has a line in docs/not-ported.md.

Win32 API stand-ins used by core, with the Windows signatures so call sites keep their shape:
  ZeroMemory, CopyMemory       FillChar / Move
  QueryPerformanceCounter/     a monotonic counter and its frequency (Windows: the real API;
  QueryPerformanceFrequency    elsewhere clock_gettime(CLOCK_MONOTONIC) in nanoseconds)
  GetTickCount                 milliseconds since an arbitrary start, wrapping at 2^32 like the
                               32-bit Windows tick (.cap timestamps, Log.pas)
  OutputDebugString            debugger output: invisible unless a debugger listens (Windows);
                               elsewhere written to stderr only when TWX_DEBUGLOG is set
  FileWriteTime                a file's last-write time at full resolution (FILETIME on
                               Windows, st_mtime + nanoseconds elsewhere); only compared
  FileOpenExclusive            the "is it open in another instance" probe: CreateFile with share
                               mode 0 on Windows (fails while any handle is open); elsewhere an
                               exclusive flock, which fails while a holder of HoldOpenFile
                               (the open database of this or another instance) exists
  HoldOpenFile                 marks an open file as open for FileOpenExclusive: a shared flock
                               off Windows (released when the file is closed); nothing on Windows,
                               where the open handle itself does it. Opening the file again
                               (a second instance naming the same database) still works, as with
                               the original's shared Reset (tests/traps/instances)
  TerminateProcessID           OpenProcess + TerminateProcess (CLOSEINSTANCE); NotPorted
                               off Windows
  UserDataDir                  the per-user data directory the headless program can use instead
                               of its own directory (port-plan Phase 3, opt-in): Linux and other
                               Unix $XDG_DATA_HOME/twxproxy (~/.local/share/twxproxy when that is
                               unset, empty or relative, per the XDG base directory spec), macOS
                               ~/Library/Application Support/TWX Proxy; '' on Windows (the
                               original's program directory is the only layout there).
                               UserDataDirFor is the same rule on given values (tests).
                               CreateUserDataDir makes it (the last level with mode 0700)
  htonl/ntohl/htons/ntohs       the Winsock byte-order helpers with Winsock's parameter types
                               (u_long = Longint, u_short = Word), used by TWXExport
Paths given to these are real paths (already resolved by TWXFiles.ResolvePath).

The wall clock (one function for all of core):
  TWXNow                       the only wall-clock source. Normally SysUtils.Now. TEST ONLY: when
                               the environment variable TWXP_FAKE_NOW='YYYY-MM-DD HH:MM:SS' is set
                               at start-up AND TWXP_TEST_MODE=1 is set as well (the explicit
                               opt-in only test runners pass), it returns that local time, frozen
                               (the replay goldens are made with the oracle's clock pinned the same
                               way). TWXP_FAKE_NOW without the opt-in, or a malformed value, is
                               reported on stderr and the real clock is used. A GUI has no stderr:
                               TestClockNotice gives the active state for its caption.
  Now, Date, Time              SysUtils' names, defined on TWXNow. A core unit that lists TWXPlat
                               after SysUtils (and DateUtils) in `uses` gets these instead of the
                               RTL's, so every Now/Date/Time in core goes through TWXNow.
  MonotonicMs                  milliseconds from a monotonic clock (the event loop's timers). Like
                               GetTickCount and QueryPerformanceCounter it is never faked: the
                               oracle's monotonic clocks were not pinned either.
}
unit TWXPlat;

interface

procedure NotPorted(const Name: string);

// One line of the port's own diagnostics on stderr. Written even while an I/O error is pending
// (built with $I-: FPC's WriteLn does nothing while InOutRes <> 0), and that error stays pending
// for the file code that left it: the original had no such output that could read it away.
procedure WriteStdErr(const Line: string);

procedure ZeroMemory(Destination: Pointer; Length: PtrUInt);
procedure CopyMemory(Destination: Pointer; Source: Pointer; Length: PtrUInt);
function QueryPerformanceCounter(var Count: Int64): Boolean;
function QueryPerformanceFrequency(var Frequency: Int64): Boolean;
function GetTickCount: Cardinal;
procedure OutputDebugString(Text: PChar);
function FileWriteTime(const RealPath: string; out Time: Int64): Boolean;
function FileOpenExclusive(const RealPath: string): Boolean;
procedure HoldOpenFile(Handle: THandle);
function TerminateProcessID(ProcessID: Cardinal): Boolean;
// Windows: report every console control event (Ctrl+C, Ctrl+Break, close, logoff, shutdown) on
// stderr as `Prefix: console control event NAME: the process ends`, then let the default action end
// the process (a headless program must never end without saying why). Elsewhere: nothing.
procedure ReportConsoleControlEvents(const Prefix: string);

function UserDataDir: string;
function UserDataDirFor(const XdgDataHome, Home: string): string;
function CreateUserDataDir(const Dir: string): Boolean;

function htonl(HostLong: Longint): Longint;
function ntohl(NetLong: Longint): Longint;
function htons(HostShort: Word): Word;
function ntohs(NetShort: Word): Word;

function TWXNow: TDateTime;
function Now: TDateTime;
function Date: TDateTime;
function Time: TDateTime;
function FakeClockActive: Boolean;
// '' with the real clock; otherwise a short notice for a caption ('TEST CLOCK 2026-03-14 12:00:00')
function TestClockNotice: string;
// The decision TWXNow makes at start-up, from the two variables' values (unit tests). TRUE: Value
// is the frozen time. Notice is the stderr line ('' when nothing was set).
function ParseTestClock(const FakeNow, TestMode: string; out Value: TDateTime; out Notice: string): Boolean;
function MonotonicMs: Int64;

implementation

uses
{$IFDEF MSWINDOWS}
  Windows,
{$ENDIF}
{$IFDEF UNIX}
  Unix,
  BaseUnix,
{$ENDIF}
{$IFDEF LINUX}
  Linux,
{$ENDIF}
  TWXTrace,
  SysUtils;

{$IFDEF MSWINDOWS}
var
  CtrlPrefix: string;

function CtrlReporter(CtrlType: DWORD): BOOL; stdcall;
var
  N: string;
begin
  case CtrlType of
    CTRL_C_EVENT: N := 'CTRL_C';
    CTRL_BREAK_EVENT: N := 'CTRL_BREAK';
    CTRL_CLOSE_EVENT: N := 'CTRL_CLOSE';
    CTRL_LOGOFF_EVENT: N := 'CTRL_LOGOFF';
    CTRL_SHUTDOWN_EVENT: N := 'CTRL_SHUTDOWN';
  else
    N := IntToStr(CtrlType);
  end;
  WriteStdErr(CtrlPrefix + ': console control event ' + N + ': the process ends');
  Result := FALSE; // the default handler ends the process
end;

procedure ReportConsoleControlEvents(const Prefix: string);
begin
  CtrlPrefix := Prefix;
  SetConsoleCtrlHandler(@CtrlReporter, TRUE);
end;
{$ELSE}
procedure ReportConsoleControlEvents(const Prefix: string);
begin
end;
{$ENDIF}

procedure WriteStdErr(const Line: string);
var
  Pending: Word;
begin
  Pending := IOResult;
  try
    WriteLn(StdErr, Line);
    Flush(StdErr);
  except
    // never let logging itself break the caller
  end;
  IOResult; // its own error (stderr closed) is dropped
  InOutRes := Pending;
end;

procedure NotPorted(const Name: string);
begin
  if TraceOn then
    Trace.Rec('notported', ['name', Name]);
  WriteStdErr('*** NOT PORTED: ' + Name + ' (see docs/not-ported.md)');
end;

procedure ZeroMemory(Destination: Pointer; Length: PtrUInt);
begin
  FillChar(Destination^, Length, 0);
end;

procedure CopyMemory(Destination: Pointer; Source: Pointer; Length: PtrUInt);
begin
  Move(Source^, Destination^, Length);
end;

function QueryPerformanceCounter(var Count: Int64): Boolean;
{$IF DEFINED(MSWINDOWS)}
begin
  Result := Windows.QueryPerformanceCounter(Count);
end;
{$ELSEIF DEFINED(LINUX)}
var
  T: TTimeSpec;
begin
  Result := (clock_gettime(CLOCK_MONOTONIC, @T) = 0);
  if Result then
    Count := Int64(T.tv_sec) * 1000000000 + T.tv_nsec
  else
    Count := 0;
end;
{$ELSE}
var
  TV: TTimeVal;
begin
  // wall clock in microseconds (no portable monotonic clock in the 3.2.2 RTL off Linux)
  Result := (fpgettimeofday(@TV, nil) = 0);
  if Result then
    Count := Int64(TV.tv_sec) * 1000000 + TV.tv_usec
  else
    Count := 0;
end;
{$ENDIF}

function QueryPerformanceFrequency(var Frequency: Int64): Boolean;
begin
{$IF DEFINED(MSWINDOWS)}
  Result := Windows.QueryPerformanceFrequency(Frequency);
{$ELSEIF DEFINED(LINUX)}
  Frequency := 1000000000;
  Result := TRUE;
{$ELSE}
  Frequency := 1000000;
  Result := TRUE;
{$ENDIF}
end;

function GetTickCount: Cardinal;
begin
  Result := Cardinal(GetTickCount64 and $FFFFFFFF);
end;

procedure OutputDebugString(Text: PChar);
begin
{$IFDEF MSWINDOWS}
  Windows.OutputDebugStringA(Text);
{$ELSE}
  if (GetEnvironmentVariable('TWX_DEBUGLOG') <> '') then
    WriteStdErr('[debug] ' + StrPas(Text));
{$ENDIF}
end;

function FileWriteTime(const RealPath: string; out Time: Int64): Boolean;
{$IF DEFINED(MSWINDOWS)}
var
  Data: WIN32_FILE_ATTRIBUTE_DATA;
begin
  Result := GetFileAttributesEx(PChar(RealPath), GetFileExInfoStandard, @Data);
  if Result then
    Time := Int64(Data.ftLastWriteTime)
  else
    Time := 0;
end;
{$ELSEIF DEFINED(UNIX)}
var
  Info: Stat;
begin
  Result := (fpStat(PChar(RealPath), Info) = 0);
  if Result then
{$IFDEF BSD}
    Time := Int64(Info.st_mtime) * 1000000000 + Info.st_mtimensec  // macOS/BSD name of the field
{$ELSE}
    Time := Int64(Info.st_mtime) * 1000000000 + Info.st_mtime_nsec
{$ENDIF}
  else
    Time := 0;
end;
{$ELSE}
begin
  Result := FileAge(RealPath) <> -1;
  Time := FileAge(RealPath);
end;
{$ENDIF}

function FileOpenExclusive(const RealPath: string): Boolean;
{$IFDEF MSWINDOWS}
var
  H: THandle;
begin
  H := CreateFile(PChar(RealPath), GENERIC_READ or GENERIC_WRITE, 0, nil, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
  Result := (H <> INVALID_HANDLE_VALUE);
  if Result then
    CloseHandle(H);
end;
{$ELSE}
var
  H: THandle;
begin
  H := FileOpen(RealPath, fmOpenReadWrite);
  Result := (H <> THandle(-1));
  if Result then
  begin
    // advisory: only HoldOpenFile's shared locks (the port's open databases) make it fail
    if (fpFlock(H, LOCK_EX or LOCK_NB) <> 0) and (fpgeterrno = ESysEWOULDBLOCK) then
      Result := FALSE;
    FileClose(H); // releases the lock
  end;
end;
{$ENDIF}

procedure HoldOpenFile(Handle: THandle);
begin
{$IFDEF UNIX}
  fpFlock(Handle, LOCK_SH or LOCK_NB); // a failure (no flock support) leaves the file unmarked
{$ENDIF}
end;

function TerminateProcessID(ProcessID: Cardinal): Boolean;
{$IFDEF MSWINDOWS}
var
  H: THandle;
begin
  H := OpenProcess(PROCESS_TERMINATE, FALSE, ProcessID);
  Result := (H > 0);
  if Result then
  begin
    TerminateProcess(H, 0);
    CloseHandle(H);
  end;
end;
{$ELSE}
begin
  NotPorted('TerminateProcess (CLOSEINSTANCE): process ' + IntToStr(ProcessID) + ' left running');
  Result := FALSE;
end;
{$ENDIF}

function ParseTestClock(const FakeNow, TestMode: string; out Value: TDateTime; out Notice: string): Boolean;
var
  S: string;
  Y, Mo, D, H, Mi, Se: Integer;
  T, TT: TDateTime;
begin
  Result := FALSE;
  Value := 0;
  Notice := '';
  S := FakeNow;
  if (S = '') then
    Exit;
  // the opt-in: a stray TWXP_FAKE_NOW (a shell profile, an inherited environment) does nothing
  if (TestMode <> '1') then
  begin
    Notice := '*** TWXP_FAKE_NOW=''' + S + ''' ignored: test clock needs TWXP_TEST_MODE=1';
    Exit;
  end;
  // exactly 'YYYY-MM-DD HH:MM:SS'
  if (Length(S) = 19) and (S[5] = '-') and (S[8] = '-') and (S[11] = ' ') and (S[14] = ':') and (S[17] = ':')
    and TryStrToInt(Copy(S, 1, 4), Y) and TryStrToInt(Copy(S, 6, 2), Mo) and TryStrToInt(Copy(S, 9, 2), D)
    and TryStrToInt(Copy(S, 12, 2), H) and TryStrToInt(Copy(S, 15, 2), Mi) and TryStrToInt(Copy(S, 18, 2), Se)
    and TryEncodeDate(Y, Mo, D, T) and TryEncodeTime(H, Mi, Se, 0, TT) then
  begin
    Value := T + TT;
    Notice := '*** TEST CLOCK: TWXP_FAKE_NOW=' + S + ' (frozen wall clock, test use only)';
    Result := TRUE;
    Exit;
  end;
  Notice := '*** TWXP_FAKE_NOW=''' + S + ''' ignored: expected YYYY-MM-DD HH:MM:SS';
end;

var
  FakeNowRead: Boolean = FALSE;
  FakeNowSet: Boolean = FALSE;
  FakeNowValue: TDateTime = 0;
  FakeNowText: string = '';

procedure ReadFakeNow;
var
  Notice: string;
begin
  FakeNowRead := TRUE;
  FakeNowSet := ParseTestClock(GetEnvironmentVariable('TWXP_FAKE_NOW'),
    GetEnvironmentVariable('TWXP_TEST_MODE'), FakeNowValue, Notice);
  if FakeNowSet then
    FakeNowText := GetEnvironmentVariable('TWXP_FAKE_NOW');
  if (Notice <> '') then
    WriteStdErr(Notice);
end;

function TWXNow: TDateTime;
begin
  if not FakeNowRead then
    ReadFakeNow;
  if FakeNowSet then
    Result := FakeNowValue
  else
    Result := SysUtils.Now;
end;

function Now: TDateTime;
begin
  Result := TWXNow;
end;

function Date: TDateTime;
begin
  // SysUtils.Date = Trunc(Now)
  Result := Trunc(TWXNow);
end;

function Time: TDateTime;
begin
  // SysUtils.Time = Frac(Now)
  Result := Frac(TWXNow);
end;

function FakeClockActive: Boolean;
begin
  if not FakeNowRead then
    ReadFakeNow;
  Result := FakeNowSet;
end;

function TestClockNotice: string;
begin
  if FakeClockActive then
    Result := 'TEST CLOCK ' + FakeNowText
  else
    Result := '';
end;

function MonotonicMs: Int64;
var
  C, F: Int64;
begin
  C := 0;
  F := 1;
  QueryPerformanceCounter(C);
  QueryPerformanceFrequency(F);
  if (F <= 0) then
    F := 1;
  Result := (C div F) * 1000 + ((C mod F) * 1000) div F;
end;

function UserDataDirFor(const XdgDataHome, Home: string): string;
begin
  // '' when there is no home directory to put it in
  Result := '';
{$IF DEFINED(DARWIN)}
  if (Home <> '') then
    Result := ExcludeTrailingPathDelimiter(Home) + '/Library/Application Support/TWX Proxy';
{$ELSEIF DEFINED(UNIX)}
  if (Copy(XdgDataHome, 1, 1) = '/') then
    Result := ExcludeTrailingPathDelimiter(XdgDataHome) + '/twxproxy'
  else if (Home <> '') then
    Result := ExcludeTrailingPathDelimiter(Home) + '/.local/share/twxproxy';
{$ENDIF}
end;

function UserDataDir: string;
begin
  Result := UserDataDirFor(GetEnvironmentVariable('XDG_DATA_HOME'), GetEnvironmentVariable('HOME'));
end;

function CreateUserDataDir(const Dir: string): Boolean;
begin
  Result := DirectoryExists(Dir); // lint:file-ok a native path, not a logical name
  if Result then
    Exit;
  if not ForceDirectories(ExtractFileDir(Dir)) then // lint:file-ok a native path
    Exit;
{$IFDEF UNIX}
  Result := (fpMkdir(Dir, &700) = 0);
{$ELSE}
  Result := CreateDir(Dir); // lint:file-ok a native path
{$ENDIF}
end;

function htonl(HostLong: Longint): Longint;
begin
  Result := NtoBE(HostLong);
end;

function ntohl(NetLong: Longint): Longint;
begin
  Result := BEtoN(NetLong);
end;

function htons(HostShort: Word): Word;
begin
  Result := NtoBE(HostShort);
end;

function ntohs(NetShort: Word): Word;
begin
  Result := BEtoN(NetShort);
end;

{$IFDEF MSWINDOWS}
initialization
  // Delphi 2007's Reset/Rewrite open with FILE_SHARE_READ or FILE_SHARE_WRITE for the default
  // FileMode 2 (share bits 0, "compat"); FPC's give FILE_SHARE_READ only, so a second Reset of a
  // file the program holds open (the database) failed. fmShareDenyNone makes FPC pass exactly
  // READ or WRITE (fmShareDenyNoneFlags = 3), as the oracle's CreateFile calls show.
  FileMode := fmOpenReadWrite or fmShareDenyNone;
{$ENDIF}

end.
