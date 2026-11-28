{
twxc-only stand-in for core/ScriptCmd.pas ("Track A", docs/research/phase1/breakdown.md §3a).

The compiler needs only the command and system-constant tables (names, parameter counts and
kinds, and their registration order, which IS the ID stored in .cts files). Both come verbatim
from core/ScriptTable.inc, the same file core/ScriptCmd.pas includes, so the IDs cannot drift.
The handlers are never called by the compiler: build.mk generates ScriptCmdStubs.inc with a nil
constant for every handler the table names.

Found only by the lite twxc build (-Fu apps/twxc/lite in build.mk), never by the full core
programs (twxc-full, twxpd, twxdump, the tests).
}
unit ScriptCmd;

interface

uses
  ScriptRef;

procedure BuildSysConstList(ScriptRef : TScriptRef);
procedure BuildCommandList(ScriptRef : TScriptRef);

implementation

uses
  Math;

{$I ScriptCmdStubs.inc}

{$I ScriptTable.inc}

initialization
  SetRoundMode(rmDown); // as core/ScriptCmd.pas

end.
