{ The headless program's own behaviour (port-plan Phase 3): script windows routed to the log
  (core/TWXGUIIntf.pas TLogScriptWindow). }
unit TestHeadless;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry,
  TWXGUIIntf;

type
  TTestHeadless = class(TTestCase)
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestWindowLinesAsTheFormPaintsThem;
    procedure TestScriptWindowTextGoesToTheLog;
  end;

implementation

var
  Logged: TStringList;

procedure CaptureLine(const Line: string);
begin
  Logged.Add(Line);
end;

procedure TTestHeadless.SetUp;
begin
  Logged := TStringList.Create;
  ScriptWindowLog := @CaptureLine;
  SetTWXGUIBackend(TNullGUI.Create);
end;

procedure TTestHeadless.TearDown;
begin
  ScriptWindowLog := nil;
  FreeAndNil(Logged);
end;

procedure TTestHeadless.TestWindowLinesAsTheFormPaintsThem;
var
  L: TStringList;
begin
  // #13 separates lines, #10 is dropped, `~X` colour codes are not drawn, `~~x` drops the empty run
  L := ScriptWindowLines('~BRed~0 plain' + #13#10 + 'two~Cgreen' + #13 + #13 + 'a~~xb');
  try
    AssertEquals(4, L.Count);
    AssertEquals('Red plain', L[0]);
    AssertEquals('twogreen', L[1]);
    AssertEquals('', L[2]);
    AssertEquals('ab', L[3]);
  finally
    L.Free;
  end;
end;

procedure TTestHeadless.TestScriptWindowTextGoesToTheLog;
var
  W: TScriptWindow;
begin
  // CmdWindow: Create + Show; CmdSetWindowContents: TextContent; CmdAppendWindow; CmdKillWindow: Free
  W := TScriptWindow.Create('status', 'My Bot', 300, 200, FALSE, TRUE);
  try
    AssertEquals('nothing before the window is shown', 0, Logged.Count);
    W.Show;
    AssertEquals('twxpd: script window "status" shown: "My Bot", 300x200', Logged[0]);
    Logged.Clear;
    W.TextContent := '~CTurns:~H 120' + #13 + 'Sector 1';
    AssertEquals(3, Logged.Count);
    AssertEquals('twxpd: script window "status" text (2 lines):', Logged[0]);
    AssertEquals('twxpd:   | Turns: 120', Logged[1]);
    AssertEquals('twxpd:   | Sector 1', Logged[2]);
    Logged.Clear;
    W.TextContent := '~CTurns:~H 120' + #13 + 'Sector 1';
    AssertEquals('the same text again is not logged again', 0, Logged.Count);
    W.Append(#13 + 'more');
    AssertEquals(4, Logged.Count);
    AssertEquals('twxpd:   | more', Logged[3]);
    AssertEquals('the window keeps its text', '~CTurns:~H 120' + #13 + 'Sector 1' + #13 + 'more', W.TextContent);
    Logged.Clear;
    W.Clear;
    AssertEquals('twxpd: script window "status" text (0 lines):', Logged[0]);
    Logged.Clear;
  finally
    W.Free;
  end;
  AssertEquals('twxpd: script window "status" closed', Logged[0]);
end;

initialization
  RegisterTest(TTestHeadless);

end.
