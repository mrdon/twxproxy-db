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
  TestTWXCollate,
  TestTWXExtended,
  TestEventLoop,
  TestTWXNet
{$IFDEF UNIX}
  , TestTelnet // reads replies from a socketpair (AF_UNIX): Unix only
{$ENDIF}
  ;

var
  App: TTestRunner;

begin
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
