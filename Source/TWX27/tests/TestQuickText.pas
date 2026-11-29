{ TModServer.ApplyQuickText (echo, echoEx, clientMessage, writeEx text): the original's StringReplace is
  Delphi 2007's, whose AnsiPos stops at the first #0, so nothing after a NUL byte is converted (oracle,
  fuzz finding echo_nul_tilde: "@1 "#0"0|~1red~2" is echoed unchanged after the NUL). }
unit TestQuickText;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestQuickText = class(TTestCase)
  published
    procedure TestNothingConvertedAfterNul;
  end;

implementation

uses
  Global,
  TestModules;

procedure TTestQuickText.TestNothingConvertedAfterNul;
var
  Dir: string;
begin
  Dir := MakeTempDir('twxquick');
  CreateModules(Dir);
  try
    AssertEquals(#27'[0m'#27'[1;36mred', TWXServer.ApplyQuickText('~1red'));
    AssertEquals('x~', TWXServer.ApplyQuickText('x~~'));
    // the finding: "@1 " #0 "0|~1red~2"
    AssertEquals('@1 '#0'0|~1red~2', TWXServer.ApplyQuickText('@1 '#0'0|~1red~2'));
    AssertEquals(#27'[0m'#27'[1;36ma~'#0'~1b~~^[', TWXServer.ApplyQuickText('~1a~~'#0'~1b~~^['));
  finally
    FreeModules;
    DeleteTree(Dir);
  end;
end;

initialization
  RegisterTest(TTestQuickText);

end.
