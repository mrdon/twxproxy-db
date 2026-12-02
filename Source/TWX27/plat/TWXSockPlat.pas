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
TWXSockPlat: the few socket calls that differ per OS, for core/TWXNet.pas (core must not use
WinSock units; this unit may).

  SockBytesAvailable  ioctl FIONREAD / ioctlsocket FIONREAD: bytes that recv would return now
                      (-1 on error). ScktComp.ReceiveBuf(nil^, -1) is exactly this call.
  SockLastError       the last socket error (errno / WSAGetLastError)
  SockToWSAError      the Winsock number of an error (the original reported Winsock codes);
                      identity on Windows
  SockIsWouldBlock    EWOULDBLOCK/EAGAIN (WSAEWOULDBLOCK)
  SockIsInProgress    EINPROGRESS (non-blocking connect started); WSAEWOULDBLOCK on Windows
  SockSetNonBlocking  O_NONBLOCK / FIONBIO
  SockSetNoSigPipe    SO_NOSIGPIPE where it exists (macOS); Linux uses MSG_NOSIGNAL per send
  SockSendFlags       flags for send(): MSG_NOSIGNAL on Linux, 0 elsewhere
  SockSetNoInherit    not inherited by child processes (the resolver helper, TWXProcPlat):
                      FD_CLOEXEC on Unix, HANDLE_FLAG_INHERIT cleared on Windows (a socket
                      handle a child inherited would keep the connection open after the
                      program closed it)
  SockSetReuseAddr    SO_REUSEADDR on Unix only: a Winsock bind succeeds over TIME_WAIT
                      sockets, a Unix bind needs SO_REUSEADDR for that; on Windows the option
                      would allow port stealing, so it is not set there (as the original)
  SockWaitEvent...    Windows only (NetWaitHandle): WSACreateEvent, WSAEventSelect of a socket
                      for FD_READ/WRITE/ACCEPT/CONNECT/CLOSE, WSAResetEvent, WSASetEvent. 0 /
                      no-ops elsewhere.
}
unit TWXSockPlat;

interface

const
  WSAEWOULDBLOCK   = 10035;
  WSAEINPROGRESS   = 10036;
  WSAENETUNREACH   = 10051;
  WSAECONNABORTED  = 10053;
  WSAECONNRESET    = 10054;
  WSAESHUTDOWN     = 10058;
  WSAETIMEDOUT     = 10060;
  WSAECONNREFUSED  = 10061;
  WSAEHOSTUNREACH  = 10065;
  WSAEADDRINUSE    = 10048;
  WSAEACCES        = 10013;
  WSAHOST_NOT_FOUND = 11001;

function SockBytesAvailable(Sock: PtrInt): Integer;
function SockLastError: Integer;
function SockToWSAError(Err: Integer): Integer;
function SockIsWouldBlock(Err: Integer): Boolean;
function SockIsInProgress(Err: Integer): Boolean;
function SockSetNonBlocking(Sock: PtrInt): Boolean;
procedure SockSetNoSigPipe(Sock: PtrInt);
function SockSendFlags: Integer;
procedure SockSetReuseAddr(Sock: PtrInt);
procedure SockSetNoInherit(Sock: PtrInt);
function SockWaitEventCreate: THandle;
procedure SockWaitEventSelect(Sock: PtrInt; Ev: THandle);
procedure SockWaitEventReset(Ev: THandle);
procedure SockWaitEventSet(Ev: THandle);

implementation

uses
{$IFDEF MSWINDOWS}
  Windows,
  WinSock2,
{$ENDIF}
{$IFDEF UNIX}
  BaseUnix,
  termio,
{$ENDIF}
  Sockets;

{$IFDEF MSWINDOWS}
function SockWaitEventCreate: THandle;
begin
  Result := THandle(WSACreateEvent); // WSA_INVALID_EVENT is NULL
end;

procedure SockWaitEventSelect(Sock: PtrInt; Ev: THandle);
begin
  // also makes the socket non-blocking (every socket of TWXNet already is)
  WSAEventSelect(TSocket(Sock), WSAEVENT(Ev), FD_READ or FD_WRITE or FD_ACCEPT or FD_CONNECT or FD_CLOSE);
end;

procedure SockWaitEventReset(Ev: THandle);
begin
  WSAResetEvent(WSAEVENT(Ev));
end;

procedure SockWaitEventSet(Ev: THandle);
begin
  WSASetEvent(WSAEVENT(Ev));
end;
{$ELSE}
function SockWaitEventCreate: THandle;
begin
  Result := 0;
end;

procedure SockWaitEventSelect(Sock: PtrInt; Ev: THandle);
begin
end;

procedure SockWaitEventReset(Ev: THandle);
begin
end;

procedure SockWaitEventSet(Ev: THandle);
begin
end;
{$ENDIF}


function SockBytesAvailable(Sock: PtrInt): Integer;
var
{$IFDEF MSWINDOWS}
  N: u_long;
{$ELSE}
  N: cint;
{$ENDIF}
begin
  N := 0;
{$IFDEF MSWINDOWS}
  if (ioctlsocket(TSocket(Sock), FIONREAD, N) <> 0) then
    Result := -1
  else
    Result := Integer(N);
{$ELSE}
  if (fpIoctl(cint(Sock), FIONREAD, @N) <> 0) then
    Result := -1
  else
    Result := N;
{$ENDIF}
end;

function SockLastError: Integer;
begin
  Result := socketerror;
end;

function SockToWSAError(Err: Integer): Integer;
begin
{$IFDEF MSWINDOWS}
  Result := Err;
{$ELSE}
  case Err of
    ESysEWOULDBLOCK: Result := WSAEWOULDBLOCK;
    ESysEINPROGRESS: Result := WSAEINPROGRESS;
    ESysENETUNREACH: Result := WSAENETUNREACH;
    ESysECONNABORTED: Result := WSAECONNABORTED;
    ESysECONNRESET: Result := WSAECONNRESET;
    ESysEPIPE: Result := WSAESHUTDOWN;
    ESysETIMEDOUT: Result := WSAETIMEDOUT;
    ESysECONNREFUSED: Result := WSAECONNREFUSED;
    ESysEHOSTUNREACH: Result := WSAEHOSTUNREACH;
    ESysEADDRINUSE: Result := WSAEADDRINUSE;
    ESysEACCES: Result := WSAEACCES;
  else
    Result := Err;
  end;
{$ENDIF}
end;

function SockIsWouldBlock(Err: Integer): Boolean;
begin
{$IFDEF MSWINDOWS}
  Result := (Err = WSAEWOULDBLOCK);
{$ELSE}
  Result := (Err = ESysEWOULDBLOCK) or (Err = ESysEAGAIN);
{$ENDIF}
end;

function SockIsInProgress(Err: Integer): Boolean;
begin
{$IFDEF MSWINDOWS}
  Result := (Err = WSAEWOULDBLOCK) or (Err = WSAEINPROGRESS);
{$ELSE}
  Result := (Err = ESysEINPROGRESS) or (Err = ESysEWOULDBLOCK) or (Err = ESysEAGAIN);
{$ENDIF}
end;

function SockSetNonBlocking(Sock: PtrInt): Boolean;
{$IFDEF MSWINDOWS}
var
  Arg: u_long;
begin
  Arg := 1;
  Result := (ioctlsocket(TSocket(Sock), LongInt(FIONBIO), Arg) = 0);
end;
{$ELSE}
var
  Flags: cint;
begin
  Flags := fpFcntl(cint(Sock), F_GETFL);
  Result := (Flags >= 0) and (fpFcntl(cint(Sock), F_SETFL, Flags or O_NONBLOCK) >= 0);
end;
{$ENDIF}

procedure SockSetNoSigPipe(Sock: PtrInt);
{$IFDEF DARWIN}
const
  SO_NOSIGPIPE = $1022;
var
  Arg: cint;
begin
  Arg := 1;
  fpSetSockOpt(cint(Sock), SOL_SOCKET, SO_NOSIGPIPE, @Arg, SizeOf(Arg));
end;
{$ELSE}
begin
end;
{$ENDIF}

function SockSendFlags: Integer;
begin
{$IFDEF LINUX}
  Result := MSG_NOSIGNAL;
{$ELSE}
  Result := 0;
{$ENDIF}
end;

procedure SockSetReuseAddr(Sock: PtrInt);
{$IFDEF UNIX}
var
  Arg: cint;
begin
  Arg := 1;
  fpSetSockOpt(cint(Sock), SOL_SOCKET, SO_REUSEADDR, @Arg, SizeOf(Arg));
end;
{$ELSE}
begin
end;
{$ENDIF}

procedure SockSetNoInherit(Sock: PtrInt);
begin
{$IFDEF MSWINDOWS}
  SetHandleInformation(THandle(Sock), HANDLE_FLAG_INHERIT, 0);
{$ELSE}
  fpFcntl(cint(Sock), F_SETFD, 1); // FD_CLOEXEC
{$ENDIF}
end;

end.
