{ The headless program's own behaviour (port-plan Phase 3): script windows routed to the log
  (core/TWXGUIIntf.pas TLogScriptWindow); twxpd's start-up on a settings file with a property it
  cannot use (tests/traps/settings-garbage), run as a process. }
unit TestHeadless;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry,
  process,
{$IFDEF UNIX}
  BaseUnix,
{$ENDIF}
  TWXGUIIntf;

type
  TTestHeadless = class(TTestCase)
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestWindowLinesAsTheFormPaintsThem;
    procedure TestScriptWindowTextGoesToTheLog;
    procedure TestGarbageStartupScriptsSettingIsSkipped;
    procedure TestStopSignalsShutDownCleanly;
    procedure TestOtherSignalsAreIgnored;
    procedure TestSectorsOutOfRangeRefused;
    procedure TestIgnoredCreateOptionsWarn;
    procedure TestVersionAndHelpWithOtherOptions;
    procedure TestLogFileGetsEveryStderrLine;
    procedure TestLogFileThatCannotBeOpenedStopsTheStart;
    procedure TestDatabaseNotOpenedAtStartIsReported;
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

function ReadAll(const Name: string): string;
var
  F: TFileStream;
begin
  F := TFileStream.Create(Name, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if (F.Size > 0) then
      F.ReadBuffer(Result[1], F.Size);
  finally
    F.Free;
  end;
end;

procedure WriteAll(const Name, Data: string);
var
  F: TFileStream;
begin
  F := TFileStream.Create(Name, fmCreate);
  try
    if (Length(Data) > 0) then
      F.WriteBuffer(Data[1], Length(Data));
  finally
    F.Free;
  end;
end;

// The original, given this TWX2401.dat (which it wrote itself), shows "Exception EReadError in module
// twxp.exe at ...: Error reading TModGUI.StartupScripts.Strings: Invalid property path." and exits
// with 1, never listening (tests/traps/settings-garbage/oracle-report.txt). twxpd did the same until
// docs/decisions.md 2026-11-29 (owner): it starts, says what it skipped, and saves at exit as usual.
procedure TTestHeadless.TestGarbageStartupScriptsSettingIsSkipped;
var
  Exe, Dir, Garbage, Err, Saved: string;
  P: TProcess;
  Buf: array[0..4095] of Char;
  N: Integer;
  Sent: Boolean;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  Garbage := ExpandFileName('tests/traps/settings-garbage/TWX2401-garbage.dat');
  if not FileExists(Exe) or (FileAge(Exe) < FileAge(ParamStr(0))) then
  begin
    WriteLn('  SKIPPED: TestHeadless TestGarbageStartupScriptsSettingIsSkipped: no up-to-date ', Exe);
    Exit;
  end;
  AssertTrue(Garbage, FileExists(Garbage));
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxheadless-' + IntToStr(GetProcessID);
  ForceDirectories(Dir + PathDelim + 'data');
  WriteAll(Dir + PathDelim + 'TWX2401.dat', ReadAll(Garbage));
  P := TProcess.Create(nil);
  try
    P.Executable := Exe;
    P.Parameters.Add('--dir');
    P.Parameters.Add(Dir);
    P.Options := [poUsePipes, poStderrToOutPut];
    P.Execute;
    Err := '';
    Sent := FALSE;
    repeat
      N := P.Output.Read(Buf, SizeOf(Buf));
      if (N > 0) then
        Err := Err + Copy(Buf, 0, N);
      // the start went on to the end: with no database it says so and waits
      if not Sent and (Pos('no database to open', Err) > 0) then
      begin
{$IFDEF UNIX}
        fpKill(P.ProcessID, SIGTERM);
{$ELSE}
        P.Terminate(0);
{$ENDIF}
        Sent := TRUE;
      end;
    until (N <= 0);
    P.WaitOnExit;
    AssertTrue('the start-up was completed; output: ' + Err, Sent);
{$IFDEF UNIX}
    AssertEquals('exit code; output: ' + Err, 0, P.ExitStatus);
{$ENDIF}
  finally
    P.Free;
  end;
  AssertTrue(Err, Pos('*** settings file TWX2401.dat: skipped TModGUI.StartupScripts.Strings: Invalid property path', Err) > 0);
  AssertEquals('no exception: ' + Err, 0, Pos('exception', LowerCase(Err)));
{$IFDEF UNIX}
  // the usual save at exit writes the file without the list
  Saved := ReadAll(Dir + PathDelim + 'TWX2401.dat');
  AssertEquals('saved without the garbage list', 0, Pos('StartupScripts', Saved));
  AssertTrue('saved with the other modules', Pos('TModGUI', Saved) > 0);
{$ELSE}
  Saved := '';
{$ENDIF}
  DeleteFile(Dir + PathDelim + 'TWX2401.dat');
  DeleteFile(Dir + PathDelim + 'twxp.cfg');
  RemoveDir(Dir + PathDelim + 'data');
  RemoveDir(Dir + PathDelim + 'scripts');
  RemoveDir(Dir + PathDelim + 'logs');
  RemoveDir(Dir);
end;

{$IFDEF UNIX}
// Runs twxpd in an empty program directory, waits until it is up (it says "no database to open" after
// the signal handlers are installed), sends the signals of Before and then Sig, and returns the exit
// code and what it wrote.
function RunAndSignal(const Before: array of Integer; const Sig: Integer; out Err: string;
  out SavedSettings: Boolean): Integer;
var
  Exe, Dir: string;
  P: TProcess;
  Buf: array[0..4095] of Char;
  N, I: Integer;
  Sent: Boolean;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxsig-' + IntToStr(GetProcessID) + '-' + IntToStr(Sig);
  ForceDirectories(Dir + PathDelim + 'data');
  P := TProcess.Create(nil);
  try
    P.Executable := Exe;
    P.Parameters.Add('--dir');
    P.Parameters.Add(Dir);
    P.Options := [poUsePipes, poStderrToOutPut];
    P.Execute;
    Err := '';
    Sent := FALSE;
    repeat
      N := P.Output.Read(Buf, SizeOf(Buf));
      if (N > 0) then
        Err := Err + Copy(Buf, 0, N);
      if not Sent and (Pos('no database to open', Err) > 0) then
      begin
        for I := Low(Before) to High(Before) do
          fpKill(P.ProcessID, Before[I]);
        fpKill(P.ProcessID, Sig);
        Sent := TRUE;
      end;
    until (N <= 0);
    P.WaitOnExit;
    Result := P.ExitStatus;
    if not Sent then
      Result := -1000;
  finally
    P.Free;
  end;
  SavedSettings := FileExists(Dir + PathDelim + 'TWX2401.dat');
  DeleteFile(Dir + PathDelim + 'TWX2401.dat');
  DeleteFile(Dir + PathDelim + 'twxp.cfg');
  RemoveDir(Dir + PathDelim + 'data');
  RemoveDir(Dir + PathDelim + 'scripts');
  RemoveDir(Dir + PathDelim + 'logs');
  RemoveDir(Dir);
end;
{$ENDIF}

// SIGINT and SIGTERM always ended the loop; SIGHUP killed the process (rc 129) and SIGQUIT was
// ignored before they shared the handler.
procedure TTestHeadless.TestStopSignalsShutDownCleanly;
{$IFDEF UNIX}
const
  Sigs: array[0..3] of Integer = (SIGINT, SIGTERM, SIGHUP, SIGQUIT);
var
  Exe, Err: string;
  I, Rc: Integer;
  Saved: Boolean;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  if not FileExists(Exe) or (FileAge(Exe) < FileAge(ParamStr(0))) then
  begin
    WriteLn('  SKIPPED: TestHeadless TestStopSignalsShutDownCleanly: no up-to-date ', Exe);
    Exit;
  end;
  for I := Low(Sigs) to High(Sigs) do
  begin
    Rc := RunAndSignal([], Sigs[I], Err, Saved);
    AssertEquals('exit code after signal ' + IntToStr(Sigs[I]) + '; output: ' + Err, 0, Rc);
    AssertTrue('settings saved after signal ' + IntToStr(Sigs[I]), Saved);
  end;
end;
{$ELSE}
begin
  WriteLn('  SKIPPED: TestHeadless TestStopSignalsShutDownCleanly: Unix signals only');
end;
{$ENDIF}

// SIGUSR1, SIGUSR2 and SIGALRM ended twxpd at once (their default action), nothing saved. They are
// ignored: twxpd goes on, and the SIGTERM after them is the usual clean stop.
procedure TTestHeadless.TestOtherSignalsAreIgnored;
{$IFDEF UNIX}
const
  Sigs: array[0..2] of Integer = (SIGUSR1, SIGUSR2, SIGALRM);
var
  Exe, Err: string;
  I, Rc: Integer;
  Saved: Boolean;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  if not FileExists(Exe) or (FileAge(Exe) < FileAge(ParamStr(0))) then
  begin
    WriteLn('  SKIPPED: TestHeadless TestOtherSignalsAreIgnored: no up-to-date ', Exe);
    Exit;
  end;
  for I := Low(Sigs) to High(Sigs) do
  begin
    Rc := RunAndSignal([Sigs[I], Sigs[I]], SIGTERM, Err, Saved);
    AssertEquals('exit code after signal ' + IntToStr(Sigs[I]) + ' and SIGTERM; output: ' + Err, 0, Rc);
    AssertTrue('settings saved after signal ' + IntToStr(Sigs[I]) + ' and SIGTERM', Saved);
  end;
end;
{$ELSE}
begin
  WriteLn('  SKIPPED: TestHeadless TestOtherSignalsAreIgnored: Unix signals only');
end;
{$ENDIF}

// The Setup form keeps the sector count in a Word: 0..65535. 99999999 used to wrap to 57599.
procedure TTestHeadless.TestSectorsOutOfRangeRefused;
const
  Bad: array[0..3] of string = ('99999999', '65536', '-1', 'abc');
var
  Exe, Dir, Err, Value: string;
  I, N: Integer;
  P: TProcess;
  Buf: array[0..4095] of Char;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  if not FileExists(Exe) or (FileAge(Exe) < FileAge(ParamStr(0))) then
  begin
    WriteLn('  SKIPPED: TestHeadless TestSectorsOutOfRangeRefused: no up-to-date ', Exe);
    Exit;
  end;
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxsect-' + IntToStr(GetProcessID);
  ForceDirectories(Dir);
  for I := Low(Bad) to High(Bad) do
  begin
    Value := Bad[I];
    P := TProcess.Create(nil);
    try
      P.Executable := Exe;
      P.Parameters.Add('--dir');
      P.Parameters.Add(Dir);
      P.Parameters.Add('--db');
      P.Parameters.Add('t');
      P.Parameters.Add('--create');
      P.Parameters.Add('--server-host');
      P.Parameters.Add('localhost');
      P.Parameters.Add('--sectors');
      P.Parameters.Add(Value);
      P.Options := [poUsePipes, poStderrToOutPut];
      P.Execute;
      Err := '';
      repeat
        N := P.Output.Read(Buf, SizeOf(Buf));
        if (N > 0) then
          Err := Err + Copy(Buf, 0, N);
      until (N <= 0);
      P.WaitOnExit;
      AssertEquals('exit code for --sectors ' + Value + '; output: ' + Err, 1, P.ExitStatus);
    finally
      P.Free;
    end;
    AssertTrue(Err, Pos('twxpd: --sectors ' + Value + ': the number of sectors must be', Err) > 0);
    AssertTrue(Err, Pos('0 to 65535', Err) > 0);
    AssertFalse('nothing created for --sectors ' + Value, DirectoryExists(Dir + PathDelim + 'data'));
    AssertFalse('no database for --sectors ' + Value, FileExists(Dir + PathDelim + 'TWX2401.dat'));
  end;
  RemoveDir(Dir);
end;

{$IFDEF UNIX}
// Runs twxpd with Args in Dir; when `Wait` shows up on stderr, sends SIGTERM (Wait = '': waits for exit).
function RunTwxpd(const Dir: string; Args: array of string; const Wait: string; out Err: string): Integer;
var
  Exe: string;
  P: TProcess;
  Buf: array[0..4095] of Char;
  N, I: Integer;
  Sent: Boolean;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  P := TProcess.Create(nil);
  try
    P.Executable := Exe;
    P.Parameters.Add('--dir');
    P.Parameters.Add(Dir);
    for I := Low(Args) to High(Args) do
      P.Parameters.Add(Args[I]);
    P.Options := [poUsePipes, poStderrToOutPut];
    P.Execute;
    Err := '';
    Sent := (Wait = '');
    repeat
      N := P.Output.Read(Buf, SizeOf(Buf));
      if (N > 0) then
        Err := Err + Copy(Buf, 0, N);
      if not Sent and (Pos(Wait, Err) > 0) then
      begin
        fpKill(P.ProcessID, SIGTERM);
        Sent := TRUE;
      end;
    until (N <= 0);
    P.WaitOnExit;
    Result := P.ExitStatus;
    if not Sent then
      Result := -1000;
  finally
    P.Free;
  end;
end;
{$ENDIF}

// --create and --listen-port do nothing for a database that exists; each says so on stderr.
procedure TTestHeadless.TestIgnoredCreateOptionsWarn;
{$IFDEF UNIX}
var
  Exe, Dir, Err: string;
  Rc: Integer;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  if not FileExists(Exe) or (FileAge(Exe) < FileAge(ParamStr(0))) then
  begin
    WriteLn('  SKIPPED: TestHeadless TestIgnoredCreateOptionsWarn: no up-to-date ', Exe);
    Exit;
  end;
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxwarn-' + IntToStr(GetProcessID);
  ForceDirectories(Dir);
  try
    // first run makes the database: no warning
    Rc := RunTwxpd(Dir, ['--db', 't', '--create', '--server-host', 'localhost', '--sectors', '20',
      '--listen-port', '0'], 'tray icon', Err);
    AssertEquals('first run exit code; output: ' + Err, 0, Rc);
    AssertTrue('database made', FileExists(Dir + PathDelim + 'data' + PathDelim + 't.xdb'));
    AssertEquals('no warning when the database is made: ' + Err, 0, Pos('ignored', Err));
    // second run: both options are ignored
    Rc := RunTwxpd(Dir, ['--db', 't', '--create', '--listen-port', '5'], 'tray icon', Err);
    AssertEquals('second run exit code; output: ' + Err, 0, Rc);
    AssertTrue(Err, Pos('twxpd: --create ignored: database data\t.xdb already exists', Err) > 0);
    AssertTrue(Err, Pos('twxpd: --listen-port ignored: database data\t.xdb already exists', Err) > 0);
    // without --listen-port only the --create line
    Rc := RunTwxpd(Dir, ['--db', 't', '--create'], 'tray icon', Err);
    AssertEquals('third run exit code; output: ' + Err, 0, Rc);
    AssertTrue(Err, Pos('--create ignored', Err) > 0);
    AssertEquals(Err, 0, Pos('--listen-port ignored', Err));
  finally
    DeleteFile(Dir + PathDelim + 'data' + PathDelim + 't.xdb');
    DeleteFile(Dir + PathDelim + 'data' + PathDelim + 't.cfg');
    DeleteFile(Dir + PathDelim + 'TWX2401.dat');
    DeleteFile(Dir + PathDelim + 'twxp.cfg');
    RemoveDir(Dir + PathDelim + 'data');
    RemoveDir(Dir + PathDelim + 'scripts');
    RemoveDir(Dir + PathDelim + 'logs');
    RemoveDir(Dir);
  end;
end;
{$ELSE}
begin
  WriteLn('  SKIPPED: TestHeadless TestIgnoredCreateOptionsWarn: Unix signals only');
end;
{$ENDIF}

// --version and --help work next to any valid option (they used to work only alone).
procedure TTestHeadless.TestVersionAndHelpWithOtherOptions;
const
  Combos: array[0..3] of string = ('--user-data --version', '--version --db x --create --sectors 20',
    '--dir . --help', '-h --accept-external');
var
  Exe, Out_: string;
  I: Integer;
  P: TProcess;
  Buf: array[0..4095] of Char;
  N: Integer;
  Words: TStringList;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  if not FileExists(Exe) or (FileAge(Exe) < FileAge(ParamStr(0))) then
  begin
    WriteLn('  SKIPPED: TestHeadless TestVersionAndHelpWithOtherOptions: no up-to-date ', Exe);
    Exit;
  end;
  for I := Low(Combos) to High(Combos) do
  begin
    Words := TStringList.Create;
    P := TProcess.Create(nil);
    try
      Words.Delimiter := ' ';
      Words.StrictDelimiter := TRUE;
      Words.DelimitedText := Combos[I];
      P.Executable := Exe;
      P.Parameters.AddStrings(Words);
      P.Options := [poUsePipes, poStderrToOutPut];
      P.Execute;
      Out_ := '';
      repeat
        N := P.Output.Read(Buf, SizeOf(Buf));
        if (N > 0) then
          Out_ := Out_ + Copy(Buf, 0, N);
      until (N <= 0);
      P.WaitOnExit;
      AssertEquals(Combos[I] + ': exit code; output: ' + Out_, 0, P.ExitStatus);
    finally
      P.Free;
      Words.Free;
    end;
    AssertTrue(Combos[I] + ': ' + Out_, Pos('twxpd: ', Out_) = 1);
    if (Pos('help', Combos[I]) > 0) or (Pos('-h', Combos[I]) = 1) then
      AssertTrue(Combos[I] + ': usage; ' + Out_, Pos('usage: twxpd', Out_) > 0)
    else
      AssertEquals(Combos[I] + ': version only; ' + Out_, 0, Pos('usage:', Out_));
  end;
end;

// Runs twxpd in Dir with the test clock pinned, Args and (when LogEnv <> '') TWXP_LOG_FILE; stops it
// once it said UpText (SIGTERM on Unix: a clean exit; elsewhere the process is ended).
// Wait = FALSE: just waits for it to exit.
function RunWithLog(const Dir: string; Args: array of string; const LogEnv: string; Wait: Boolean;
  out Err: string; const UpText: string = 'no database to open'): Integer;
var
  P: TProcess;
  Buf: array[0..4095] of Char;
  N, I: Integer;
  Sent: Boolean;
begin
  P := TProcess.Create(nil);
  try
    P.Executable := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
    P.Parameters.Add('--dir');
    P.Parameters.Add(Dir);
    for I := Low(Args) to High(Args) do
      P.Parameters.Add(Args[I]);
    for I := 1 to GetEnvironmentVariableCount do
      if (Pos('TWXP_', GetEnvironmentString(I)) <> 1) then
        P.Environment.Add(GetEnvironmentString(I));
    P.Environment.Add('TWXP_TEST_MODE=1');
    P.Environment.Add('TWXP_FAKE_NOW=2026-03-14 12:00:00');
    if (LogEnv <> '') then
      P.Environment.Add('TWXP_LOG_FILE=' + LogEnv);
    P.Options := [poUsePipes, poStderrToOutPut];
    P.Execute;
    Err := '';
    Sent := not Wait;
    repeat
      N := P.Output.Read(Buf, SizeOf(Buf));
      if (N > 0) then
        Err := Err + Copy(Buf, 0, N);
      if not Sent and (Pos(UpText, Err) > 0) then
      begin
{$IFDEF UNIX}
        fpKill(P.ProcessID, SIGTERM);
{$ELSE}
        P.Terminate(0);
{$ENDIF}
        Sent := TRUE;
      end;
    until (N <= 0);
    P.WaitOnExit;
    Result := P.ExitStatus;
    if not Sent then
      Result := -1000;
  finally
    P.Free;
  end;
end;

// what the log file must hold for the stderr text Err: each line with the pinned time in front
function Stamped(const Err: string): string;
var
  L: TStringList;
  I: Integer;
begin
  Result := '';
  L := TStringList.Create;
  try
    L.Text := Err;
    for I := 0 to L.Count - 1 do
      Result := Result + '2026-03-14 12:00:00 ' + L[I] + LineEnding;
  finally
    L.Free;
  end;
end;

// docs/decisions.md 2026-11-29 (owner): --log-file FILE / TWXP_LOG_FILE=FILE. Every line twxpd writes
// to stderr is also appended to FILE with the local time in front; stderr is unchanged.
procedure TTestHeadless.TestLogFileGetsEveryStderrLine;
var
  Exe, Dir, LogName, Err1, Err2, Log: string;
  Rc: Integer;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  if not FileExists(Exe) or (FileAge(Exe) < FileAge(ParamStr(0))) then
  begin
    WriteLn('  SKIPPED: TestHeadless TestLogFileGetsEveryStderrLine: no up-to-date ', Exe);
    Exit;
  end;
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxlog-' + IntToStr(GetProcessID);
  ForceDirectories(Dir);
  LogName := Dir + PathDelim + 'own.log';
  try
    // a relative name is relative to the program directory
    Rc := RunWithLog(Dir, ['--log-file', 'own.log'], '', TRUE, Err1);
    AssertTrue('first run started; output: ' + Err1, Rc <> -1000);
    AssertTrue('log file made in the program directory', FileExists(LogName));
    Log := ReadAll(LogName);
    AssertTrue(Err1, Pos('twxpd: no database to open', Err1) > 0);
    AssertTrue(Err1, Pos(': log file own.log', Err1) > 0);
{$IFDEF UNIX}
    AssertEquals('exit code; output: ' + Err1, 0, Rc);
    AssertEquals('stderr, line by line, with the time in front', Stamped(Err1), Log);
    // the same through the environment: appended to
    Rc := RunWithLog(Dir, [], LogName, TRUE, Err2);
    AssertEquals('second run exit code; output: ' + Err2, 0, Rc);
    AssertEquals('the second run is appended', Stamped(Err1) + Stamped(Err2), ReadAll(LogName));
{$ELSE}
    // the process was ended, not stopped: what it had written by then is there
    AssertTrue(Log, Pos('2026-03-14 12:00:00 twxpd: no database to open', Log) > 0);
    Err2 := '';
{$ENDIF}
  finally
    DeleteFile(LogName);
    DeleteFile(Dir + PathDelim + 'TWX2401.dat');
    DeleteFile(Dir + PathDelim + 'twxp.cfg');
    RemoveDir(Dir + PathDelim + 'data');
    RemoveDir(Dir + PathDelim + 'scripts');
    RemoveDir(Dir + PathDelim + 'logs');
    RemoveDir(Dir);
  end;
end;

// a log file that cannot be opened: one line on stderr, exit 2, nothing created
procedure TTestHeadless.TestLogFileThatCannotBeOpenedStopsTheStart;
var
  Exe, Dir, Err: string;
  Rc: Integer;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  if not FileExists(Exe) or (FileAge(Exe) < FileAge(ParamStr(0))) then
  begin
    WriteLn('  SKIPPED: TestHeadless TestLogFileThatCannotBeOpenedStopsTheStart: no up-to-date ', Exe);
    Exit;
  end;
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxnolog-' + IntToStr(GetProcessID);
  ForceDirectories(Dir);
  try
    Rc := RunWithLog(Dir, ['--log-file', 'missing' + PathDelim + 'own.log'], '', FALSE, Err);
    AssertEquals('exit code; output: ' + Err, 2, Rc);
    AssertTrue(Err, Pos('twxpd: cannot open log file missing' + PathDelim + 'own.log', Err) = 1);
    AssertFalse('nothing created', DirectoryExists(Dir + PathDelim + 'data'));
    AssertFalse('no settings file', FileExists(Dir + PathDelim + 'TWX2401.dat'));
    // the environment variable alone does the same
    Rc := RunWithLog(Dir, [], Dir + PathDelim + 'missing' + PathDelim + 'own.log', FALSE, Err);
    AssertEquals('exit code (environment); output: ' + Err, 2, Rc);
    AssertTrue(Err, Pos('twxpd: cannot open log file ', Err) = 1);
    AssertFalse('nothing created (environment)', DirectoryExists(Dir + PathDelim + 'data'));
  finally
    RemoveDir(Dir);
  end;
end;

// A database named at start that cannot be opened: the original tells only the terminals (none is
// connected yet) and runs on without a database. twxpd also says which file and why on stderr, and
// so in the log file. Before, nothing was written.
procedure TTestHeadless.TestDatabaseNotOpenedAtStartIsReported;
const
  Names: array[0..2] of string = ('garbage', 'short', 'nothere');
  Why: array[0..2] of string = (
    'not a TWX Proxy database (its header does not start with "TWX DATABASE")',
    'the file is too short to hold a database header',
    'the file does not exist');
var
  Exe, Dir, LogName, Err, Line, Tail, Log, Bytes: string;
  I, Rc, P: Integer;
  F: TFileStream;
begin
  Exe := ExtractFilePath(ParamStr(0)) + 'twxpd' + ExtractFileExt(ParamStr(0));
  if not FileExists(Exe) or (FileAge(Exe) < FileAge(ParamStr(0))) then
  begin
    WriteLn('  SKIPPED: TestHeadless TestDatabaseNotOpenedAtStartIsReported: no up-to-date ', Exe);
    Exit;
  end;
  Dir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxbaddb-' + IntToStr(GetProcessID);
  ForceDirectories(Dir + PathDelim + 'data');
  LogName := Dir + PathDelim + 'own.log';
  try
    SetLength(Bytes, 5000);
    for I := 1 to Length(Bytes) do
      Bytes[I] := Chr((I * 7) mod 251);
    F := TFileStream.Create(Dir + PathDelim + 'data' + PathDelim + 'garbage.xdb', fmCreate);
    try
      F.WriteBuffer(Bytes[1], Length(Bytes));
    finally
      F.Free;
    end;
    F := TFileStream.Create(Dir + PathDelim + 'data' + PathDelim + 'short.xdb', fmCreate);
    try
      F.WriteBuffer(Bytes[1], 5);
    finally
      F.Free;
    end;
    for I := Low(Names) to High(Names) do
    begin
      DeleteFile(LogName);
      Rc := RunWithLog(Dir, ['--db', Names[I], '--log-file', 'own.log'], '', TRUE, Err, 'was not opened');
      AssertTrue(Names[I] + ': said so and went on running; output: ' + Err, Rc <> -1000);
{$IFDEF UNIX}
      AssertEquals(Names[I] + ': exit code; output: ' + Err, 0, Rc);
{$ENDIF}
      // one line: the logical name, the full path, the reason
      P := Pos('twxpd: database data\' + Names[I] + '.xdb (', Err);
      AssertTrue(Names[I] + ': the file is named; output: ' + Err, P > 0);
      Line := Copy(Err, P, MaxInt);
      Line := Copy(Line, 1, Pos(LineEnding, Line) - 1);
      Tail := PathDelim + 'data' + PathDelim + Names[I] + '.xdb) was not opened: ' + Why[I] +
        '; running without a database, not listening';
      AssertEquals(Names[I] + ': the full path and the reason: ' + Line, Tail, Copy(Line, Length(Line) - Length(Tail) + 1, MaxInt));
      AssertEquals(Names[I] + ': only one such line', 0, Pos('was not opened', Copy(Err, P + Length(Line), MaxInt)));
      Log := ReadAll(LogName);
      AssertTrue(Names[I] + ': the line is in the log file: ' + Log,
        Pos('2026-03-14 12:00:00 ' + Line + LineEnding, Log) > 0);
    end;
  finally
    DeleteFile(LogName);
    DeleteFile(Dir + PathDelim + 'data' + PathDelim + 'garbage.xdb');
    DeleteFile(Dir + PathDelim + 'data' + PathDelim + 'short.xdb');
    DeleteFile(Dir + PathDelim + 'TWX2401.dat');
    DeleteFile(Dir + PathDelim + 'twxp.cfg');
    RemoveDir(Dir + PathDelim + 'data');
    RemoveDir(Dir + PathDelim + 'scripts');
    RemoveDir(Dir + PathDelim + 'logs');
    RemoveDir(Dir);
  end;
end;

initialization
  RegisterTest(TTestHeadless);

end.
