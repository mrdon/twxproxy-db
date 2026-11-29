{ FPCUnit tests for the TWX27 port. Built and run by `make -f build.mk test` (see build.mk). }
program twxtests;

{$APPTYPE CONSOLE}

uses
  SysUtils,
  Classes,
  consoletestrunner,
  TestTWXFiles,
  TestCompilerStrings,
  TestLayouts,
  TestPersistence,
  TestScriptTraps,
  TestGlobals,
  TestTWXCollate,
  TestTWXExtended,
  TestEventLoop,
  TestTWXNet,
  TestTWXPlat
{$IFDEF UNIX}
  , TestTelnet // reads replies from a socketpair (AF_UNIX): Unix only
{$ENDIF}
  ;

var
  App: TTestRunner;

begin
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
