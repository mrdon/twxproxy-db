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
                               mode 0 on Windows; no mandatory locks elsewhere (NotPorted)
  TerminateProcessID           OpenProcess + TerminateProcess (CLOSEINSTANCE); NotPorted
                               off Windows
  htonl/ntohl/htons/ntohs       the Winsock byte-order helpers with Winsock's parameter types
                               (u_long = Longint, u_short = Word), used by TWXExport
Paths given to these are real paths (already resolved by TWXFiles.ResolvePath).
}
unit TWXPlat;

interface

procedure NotPorted(const Name: string);

procedure ZeroMemory(Destination: Pointer; Length: PtrUInt);
procedure CopyMemory(Destination: Pointer; Source: Pointer; Length: PtrUInt);
function QueryPerformanceCounter(var Count: Int64): Boolean;
function QueryPerformanceFrequency(var Frequency: Int64): Boolean;
function GetTickCount: Cardinal;
procedure OutputDebugString(Text: PChar);
function FileWriteTime(const RealPath: string; out Time: Int64): Boolean;
function FileOpenExclusive(const RealPath: string): Boolean;
function TerminateProcessID(ProcessID: Cardinal): Boolean;

function htonl(HostLong: Longint): Longint;
function ntohl(NetLong: Longint): Longint;
function htons(HostShort: Word): Word;
function ntohs(NetShort: Word): Word;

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
  SysUtils;

procedure NotPorted(const Name: string);
begin
  try
    WriteLn(StdErr, '*** NOT PORTED: ' + Name + ' (see docs/not-ported.md)');
    Flush(StdErr);
    IOResult; // built with $I-: never leave an I/O error pending for the caller
  except
    // never let logging itself break the caller
  end;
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
  try
    WriteLn(StdErr, '[debug] ' + StrPas(Text));
    IOResult;
  except
  end;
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
  NotPorted('exclusive-open probe (no share-mode locks: another instance using the file is not detected)');
  H := FileOpen(RealPath, fmOpenReadWrite);
  Result := (H <> THandle(-1));
  if Result then
    FileClose(H);
end;
{$ENDIF}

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

end.
