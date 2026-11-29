unit Plat;
interface
uses
  {$IFDEF MSWINDOWS}
  Windows, WinSock2, Forms,
  {$ENDIF}
  {$IFNDEF MSWINDOWS}
  BaseUnix,
  {$ELSE}
  Messages,
  {$ENDIF}
  {$IF DEFINED(UNIX)}
  Registry,
  {$ENDIF}
  SysUtils;
implementation
uses
  ShellAPI, LCLIntf;
end.
