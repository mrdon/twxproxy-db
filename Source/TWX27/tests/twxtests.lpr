{ FPCUnit tests for the TWX27 port. Built and run by `make -f build.mk test` (see build.mk). }
program twxtests;

{$APPTYPE CONSOLE}

uses
  SysUtils,
  Classes,
  consoletestrunner,
  TWXNet,
  TestTWXFiles,
  TestCompilerStrings,
  TestLayouts,
  TestPersistence,
  TestScriptTraps,
  TestGlobals,
  TestOpenArray,
  TestTWXCollate,
  TestTWXExtended,
  TestEventLoop,
  TestTWXNet,
  TestTWXPlat,
  TestDelphiIO,
  TestLongPaths,
  TestTrace,
  TestHeadless,
  TestScriptReload,
  TestScriptPaths,
  TestQuickText,
  TestBigText
{$IFDEF UNIX}
  , TestTelnet // reads replies from a socketpair (AF_UNIX): Unix only
{$ENDIF}
  ;

var
  App: TTestRunner;

// TestTWXNet's fake resolver helper: `twxtests --fake-resolve DELAYMS NAME` waits DELAYMS, then
// answers "OK a.b.c.d" for NAME = ip-a.b.c.d, "ERR 11001" otherwise, and "" (no answer, exit 3)
// for NAME = silent. NAME = junk-REST first prints other lines on stdout and stderr (they share
// the pipe), as a GUI build's toolkit warning does, then answers for REST
procedure FakeResolver;
var
  Name: string;
begin
  Sleep(StrToIntDef(ParamStr(2), 0));
  Name := ParamStr(3);
  if (Copy(Name, 1, 5) = 'junk-') then
  begin
    Delete(Name, 1, 5);
    WriteLn(StdErr, 'QStandardPaths: XDG_RUNTIME_DIR not set, defaulting to ''/tmp/runtime-x''');
    Flush(StdErr);
    WriteLn('OKAY this is not an answer');
    WriteLn('');
    Flush(Output);
    Sleep(300); // the junk arrives on its own, before the answer
  end;
  if (Copy(Name, 1, 3) = 'ip-') then
    WriteLn('OK ' + Copy(Name, 4, MaxInt))
  else if (Name = 'silent') then
    Halt(3)
  else
    WriteLn('ERR 11001');
  Flush(Output);
  Halt(0);
end;

begin
  HandleResolverMode;
  if (ParamCount = 3) and (ParamStr(1) = '--fake-resolve') then
    FakeResolver;
{$IFNDEF UNIX}
  WriteLn('SKIPPED: TestTelnet (reads replies from a socketpair, AF_UNIX): not built on this OS');
{$ENDIF}
  DefaultRunAllTests := TRUE;
  DefaultFormat := fPlain;
  App := TTestRunner.Create(nil);
  try
    App.Initialize;
    App.Title := 'twxtests';
    App.Run;
  finally
    App.Free;
  end;
end.
