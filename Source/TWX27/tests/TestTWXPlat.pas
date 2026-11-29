{ plat/TWXPlat.pas: the test clock opt-in (TWXP_FAKE_NOW needs TWXP_TEST_MODE=1). }
unit TestTWXPlat;

interface

uses
{$IFDEF UNIX}
  BaseUnix,
{$ENDIF}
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
    procedure TestResetSharesLikeDelphi;
    procedure TestOpenDatabaseShowsAsInUse;
    procedure TestUserDataDir;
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

procedure TTestTWXPlat.TestResetSharesLikeDelphi;
{$IFDEF MSWINDOWS}
var
  Name: string;
  F1, F2: File;
  B: Byte;
begin
  // Delphi's Reset (FileMode 2) shares read and write: the same file opens twice
  AssertEquals(fmOpenReadWrite or fmShareDenyNone, FileMode);
  Name := GetTempDir(FALSE) + 'twxplat-share-' + IntToStr(GetProcessID) + '.bin';
  {$I-}
  AssignFile(F1, Name);
  Rewrite(F1, 1);
  AssertEquals('Rewrite', 0, IOResult);
  B := 7;
  BlockWrite(F1, B, 1);
  AssignFile(F2, Name);
  Reset(F2, 1);
  AssertEquals('second open while the first is open', 0, IOResult);
  BlockRead(F2, B, 1);
  AssertEquals(0, IOResult);
  CloseFile(F2);
  Reset(F2, 1);
  AssertEquals('Reset while Rewrite''s handle is open', 0, IOResult);
  CloseFile(F2);
  CloseFile(F1);
  IOResult;
  {$I+}
  DeleteFile(Name);
end;
{$ELSE}
begin
  WriteLn('SKIPPED: TestTWXPlat TestResetSharesLikeDelphi: Windows share modes only');
end;
{$ENDIF}

// tests/traps/instances (the original under Wine): a second instance started without a database
// skips one another instance has open (FileOpenExclusive fails), but one it names opens (shared)
procedure TTestTWXPlat.TestOpenDatabaseShowsAsInUse;
var
  Name: string;
  F1, F2: File;
  B: Byte;
begin
  Name := GetTempDir(FALSE) + 'twxplat-inuse-' + IntToStr(GetProcessID) + '.xdb';
  {$I-}
  AssignFile(F1, Name);
  Rewrite(F1, 1);
  B := 7;
  BlockWrite(F1, B, 1);
  CloseFile(F1);
  AssertEquals(0, IOResult);
  AssertTrue('a file nobody holds is free', FileOpenExclusive(Name));
  // as Database.OpenDataBase: Reset, then HoldOpenFile
  Reset(F1, 1);
  AssertEquals(0, IOResult);
  HoldOpenFile(FileRec(F1).Handle);
  AssertFalse('the open database is in use', FileOpenExclusive(Name));
  AssignFile(F2, Name);
  Reset(F2, 1);
  AssertEquals('a second instance naming it still opens it', 0, IOResult);
  HoldOpenFile(FileRec(F2).Handle);
  BlockRead(F2, B, 1);
  AssertEquals(0, IOResult);
  AssertEquals(7, B);
  CloseFile(F1);
  AssertFalse('still in use while the second holds it', FileOpenExclusive(Name));
  CloseFile(F2);
  IOResult;
  {$I+}
  AssertTrue('free again once both are closed', FileOpenExclusive(Name));
  DeleteFile(Name);
end;

// port-plan Phase 3: XDG (Linux) / Application Support (macOS) as an option (twxpd --user-data)
procedure TTestTWXPlat.TestUserDataDir;
{$IFDEF UNIX}
var
  Dir: string;
  St: Stat;
{$ENDIF}
begin
{$IF DEFINED(DARWIN)}
  AssertEquals('/Users/u/Library/Application Support/TWX Proxy', UserDataDirFor('/x/data', '/Users/u'));
  AssertEquals('/Users/u/Library/Application Support/TWX Proxy', UserDataDirFor('', '/Users/u/'));
  AssertEquals('', UserDataDirFor('', ''));
{$ELSEIF DEFINED(UNIX)}
  AssertEquals('XDG_DATA_HOME', '/x/data/twxproxy', UserDataDirFor('/x/data', '/home/u'));
  AssertEquals('XDG_DATA_HOME with a slash', '/x/data/twxproxy', UserDataDirFor('/x/data/', '/home/u'));
  AssertEquals('unset', '/home/u/.local/share/twxproxy', UserDataDirFor('', '/home/u'));
  AssertEquals('relative: ignored (XDG spec)', '/home/u/.local/share/twxproxy', UserDataDirFor('rel/data', '/home/u'));
  AssertEquals('no home', '', UserDataDirFor('', ''));
  AssertEquals('no home, XDG_DATA_HOME', '/x/twxproxy', UserDataDirFor('/x', ''));
{$ELSE}
  AssertEquals('none on Windows', '', UserDataDirFor('C:\x', 'C:\Users\u'));
{$ENDIF}
{$IFDEF UNIX}
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxplat-ud-' + IntToStr(GetProcessID) + '/share/twxproxy';
  AssertTrue('made', CreateUserDataDir(Dir));
  AssertTrue(DirectoryExists(Dir));
  AssertTrue('already there', CreateUserDataDir(Dir));
  AssertEquals('stat', 0, fpStat(Dir, St));
  AssertEquals('mode 0700', &700, St.st_mode and &777);
  RemoveDir(Dir);
  RemoveDir(ExtractFileDir(Dir));
  RemoveDir(ExtractFileDir(ExtractFileDir(Dir)));
{$ENDIF}
end;

initialization
  RegisterTest(TTestTWXPlat);

end.
