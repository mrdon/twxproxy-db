{ plat/TWXPlat.pas: the test clock opt-in (TWXP_FAKE_NOW needs TWXP_TEST_MODE=1). }
unit TestTWXPlat;

interface

uses
  SysUtils,
  fpcunit,
  testregistry,
  TWXPlat;

type
  TTestTWXPlat = class(TTestCase)
  published
    procedure TestClockHonouredWithOptIn;
    procedure TestClockIgnoredWithoutOptIn;
    procedure TestClockMalformedIgnored;
    procedure TestClockUnsetIsSilent;
    procedure TestRunnerUsesRealClock;
  end;

implementation

procedure TTestTWXPlat.TestClockHonouredWithOptIn;
var
  V: TDateTime;
  Notice: string;
begin
  AssertTrue(ParseTestClock('2026-03-14 12:00:00', '1', V, Notice));
  AssertEquals('2026-03-14 12:00:00', FormatDateTime('yyyy-mm-dd hh:nn:ss', V));
  AssertTrue('loud notice', Pos('TEST CLOCK', Notice) > 0);
end;

procedure TTestTWXPlat.TestClockIgnoredWithoutOptIn;
var
  V: TDateTime;
  Notice: string;
begin
  AssertFalse('no opt-in', ParseTestClock('2026-03-14 12:00:00', '', V, Notice));
  AssertTrue(Notice, Pos('ignored', Notice) > 0);
  AssertTrue(Notice, Pos('TWXP_TEST_MODE=1', Notice) > 0);
  AssertFalse('only exactly 1 opts in', ParseTestClock('2026-03-14 12:00:00', 'yes', V, Notice));
  AssertFalse(ParseTestClock('2026-03-14 12:00:00', '0', V, Notice));
end;

procedure TTestTWXPlat.TestClockMalformedIgnored;
var
  V: TDateTime;
  Notice: string;
begin
  AssertFalse(ParseTestClock('2026-03-14', '1', V, Notice));
  AssertTrue(Notice, Pos('expected YYYY-MM-DD HH:MM:SS', Notice) > 0);
  AssertFalse(ParseTestClock('2026-13-14 12:00:00', '1', V, Notice));
  AssertFalse(ParseTestClock('2026-03-14 25:00:00', '1', V, Notice));
end;

procedure TTestTWXPlat.TestClockUnsetIsSilent;
var
  V: TDateTime;
  Notice: string;
begin
  AssertFalse(ParseTestClock('', '1', V, Notice));
  AssertEquals('', Notice);
  AssertFalse(ParseTestClock('', '', V, Notice));
  AssertEquals('', Notice);
end;

procedure TTestTWXPlat.TestRunnerUsesRealClock;
begin
  // the test runner is started without the opt-in (build.mk): the real clock, no notice
  if (GetEnvironmentVariable('TWXP_FAKE_NOW') <> '') and (GetEnvironmentVariable('TWXP_TEST_MODE') = '1') then
  begin
    WriteLn('SKIPPED: TestTWXPlat TestRunnerUsesRealClock: the runner was started with the test clock');
    Exit;
  end;
  AssertFalse(FakeClockActive);
  AssertEquals('', TestClockNotice);
  AssertTrue('Now follows SysUtils.Now', Abs(TWXNow - SysUtils.Now) < 1 / 86400 * 5);
end;

initialization
  RegisterTest(TTestTWXPlat);

end.
