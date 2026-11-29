{ The trace file (core/TWXTrace.pas, docs/trace.md): off writes nothing, on records the socket bytes exactly,
  every line is JSON, sequence numbers increase, settings and --trace-redact redact. }
unit TestTrace;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry,
  TWXEvents,
  TWXNet,
  TWXTrace;

type
  TTestTrace = class(TTestCase)
  private
    FDir: string;
    FFile: string;
    FLoop: THeadlessEventLoop;
    FServer: TServerSocket;
    FClient: TClientSocket;
    FClientGot: string;
    FServerGot: string;
    FConnected, FSrvConnected: Boolean;
    FPort: Integer;
    FSaved: TStringList;
    FOldKey: Integer;
    function NoteSave(const Text: string): Int64;
    procedure SrvConnect(Sender: TObject; Socket: TCustomWinSocket);
    procedure SrvRead(Sender: TObject; Socket: TCustomWinSocket);
    procedure CliConnect(Sender: TObject; Socket: TCustomWinSocket);
    procedure CliRead(Sender: TObject; Socket: TCustomWinSocket);
    procedure Pump(Ms: Integer; var Flag: Boolean);
    procedure PumpUntilGot(const Part: string; Server: Boolean);
    procedure Loopback;
    procedure OpenTrace(Redact: Boolean);
    function Records: TStringList;
    function Field(const Line, Key: string): string;
    function CountFiles: Integer;
    function FirstFile: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestOffWritesNothing;
    procedure TestOnRecordsServerBytesExactly;
    procedure TestEveryLineIsJsonAndSeqIncreases;
    procedure TestJsonStringEscapes;
    procedure TestAppendedRunsAndStartRecord;
    procedure TestScrubArgs;
    procedure TestSettingsRedact;
    procedure TestRedactModeReplacesStoredPassword;
    procedure TestNoRedactModeIsFaithful;
    procedure TestPendingIOErrorSurvivesTracing;
    procedure TestBadTraceFileLeavesTraceOff;
    procedure TestNoteKeyForwardedWhenTracingOff;
    procedure TestNoteKeyInterceptedWhenTracing;
    procedure TestNoteTypingBackspaceAndSave;
    procedure TestNoteEscCancels;
    procedure TestNoteBytesAfterCrAreForwarded;
    procedure TestNoteOtherTerminalKeepsFlowing;
    procedure TestNoteKeyConfigurable;
    procedure TestNoteKeyDisabled;
    procedure TestNoteKeyParse;
    procedure TestNoteRecordContent;
  end;

implementation

uses
  TWXPlat,
  Global,
  Database,
  TestModules;

var
  NextPort: Integer = 0;

// ----------------------------------------------------------------------------- a tiny JSON checker
// Validates one line as a JSON object and returns its top-level members as key=raw value lines
// (strings decoded; \uXXXX below 256 as that byte). Anything that is not valid JSON returns FALSE.

type
  TJ = record
    S: string;
    P: Integer;
  end;

procedure JSkip(var J: TJ);
begin
  while (J.P <= Length(J.S)) and (J.S[J.P] in [' ', #9]) do
    Inc(J.P);
end;

function JString(var J: TJ; out V: string): Boolean;
var
  C: Char;
  Code, I: Integer;
begin
  Result := FALSE;
  V := '';
  if (J.P > Length(J.S)) or (J.S[J.P] <> '"') then
    Exit;
  Inc(J.P);
  while (J.P <= Length(J.S)) do
  begin
    C := J.S[J.P];
    if (C = '"') then
    begin
      Inc(J.P);
      Exit(TRUE);
    end;
    if (C < ' ') then
      Exit; // a raw control character is not allowed in a JSON string
    if (C = '\') then
    begin
      Inc(J.P);
      if (J.P > Length(J.S)) then
        Exit;
      C := J.S[J.P];
      case C of
        '"', '\', '/': V := V + C;
        'b': V := V + #8;
        'f': V := V + #12;
        'n': V := V + #10;
        'r': V := V + #13;
        't': V := V + #9;
        'u':
          begin
            if (J.P + 4 > Length(J.S)) then
              Exit;
            Code := 0;
            for I := 1 to 4 do
            begin
              if not (J.S[J.P + I] in ['0'..'9', 'a'..'f', 'A'..'F']) then
                Exit;
              Code := Code * 16 + StrToInt('$' + J.S[J.P + I]);
            end;
            Inc(J.P, 4);
            if (Code < 256) then
              V := V + Chr(Code)
            else
              V := V + '?';
          end;
      else
        Exit;
      end;
    end
    else
      V := V + C;
    Inc(J.P);
  end;
end;

function JValue(var J: TJ; out V: string): Boolean;
var
  Start: Integer;
begin
  Result := FALSE;
  JSkip(J);
  if (J.P > Length(J.S)) then
    Exit;
  if (J.S[J.P] = '"') then
    Exit(JString(J, V));
  Start := J.P;
  while (J.P <= Length(J.S)) and not (J.S[J.P] in [',', '}', ' ']) do
    Inc(J.P);
  V := Copy(J.S, Start, J.P - Start);
  if (V = 'true') or (V = 'false') or (V = 'null') then
    Exit(TRUE);
  // a number
  Result := (V <> '') and (V[1] in ['-', '0'..'9']);
  if Result then
    try
      StrToFloat(V);
    except
      Result := FALSE;
    end;
end;

function ParseJsonObject(const Line: string; Members: TStringList): Boolean;
var
  J: TJ;
  K, V: string;
begin
  Result := FALSE;
  Members.Clear;
  J.S := Line;
  J.P := 1;
  JSkip(J);
  if (J.P > Length(J.S)) or (J.S[J.P] <> '{') then
    Exit;
  Inc(J.P);
  JSkip(J);
  if (J.P <= Length(J.S)) and (J.S[J.P] = '}') then
    Exit(TRUE);
  while TRUE do
  begin
    JSkip(J);
    if not JString(J, K) then
      Exit;
    JSkip(J);
    if (J.P > Length(J.S)) or (J.S[J.P] <> ':') then
      Exit;
    Inc(J.P);
    if not JValue(J, V) then
      Exit;
    Members.Values[K] := V;
    JSkip(J);
    if (J.P > Length(J.S)) then
      Exit;
    if (J.S[J.P] = ',') then
      Inc(J.P)
    else if (J.S[J.P] = '}') then
    begin
      Inc(J.P);
      JSkip(J);
      Exit(J.P > Length(J.S));
    end
    else
      Exit;
  end;
end;

function HexToBytes(const H: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to (Length(H) div 2) - 1 do
    Result := Result + Chr(StrToInt('$' + Copy(H, I * 2 + 1, 2)));
end;

// ------------------------------------------------------------------------------------------- tests

procedure TTestTrace.SetUp;
begin
  if (NextPort = 0) then
    NextPort := 30000 + (GetProcessID mod 20000);
  Inc(NextPort);
  FPort := NextPort;
  FDir := MakeTempDir('twxtrace');
  FFile := FDir + PathDelim + 'trace.jsonl';
  FLoop := THeadlessEventLoop.Create;
  SetHeadlessEventLoop(FLoop);
  FClientGot := '';
  FServerGot := '';
  FConnected := FALSE;
  FSrvConnected := FALSE;
  FSaved := TStringList.Create;
  FOldKey := TraceNoteKey;
end;

function TTestTrace.NoteSave(const Text: string): Int64;
begin
  FSaved.Add(Text);
  Result := 100 + FSaved.Count;
end;

procedure TTestTrace.TearDown;
begin
  TraceNoteKey := FOldKey;
  FSaved.Free;
  TraceClose;
  FreeAndNil(FClient);
  FreeAndNil(FServer);
  FLoop.RunOnce(0);
  SetHeadlessEventLoop(THeadlessEventLoop.Create);
  FLoop := nil;
  IOResult;
  DeleteTree(FDir);
end;

procedure TTestTrace.SrvConnect(Sender: TObject; Socket: TCustomWinSocket);
begin
  FSrvConnected := TRUE;
end;

procedure TTestTrace.SrvRead(Sender: TObject; Socket: TCustomWinSocket);
begin
  FServerGot := FServerGot + Socket.ReceiveText;
end;

procedure TTestTrace.CliConnect(Sender: TObject; Socket: TCustomWinSocket);
begin
  FConnected := TRUE;
end;

procedure TTestTrace.CliRead(Sender: TObject; Socket: TCustomWinSocket);
var
  Buf: array[0..255] of Char;
  N: Integer;
  S: string;
begin
  // TCP.pas tcpClientOnRead: ReceiveBuf(256) until it returns <= 0
  N := Socket.ReceiveBuf(Buf, 256);
  while (N > 0) do
  begin
    SetString(S, Buf, N);
    FClientGot := FClientGot + S;
    N := Socket.ReceiveBuf(Buf, 256);
  end;
end;

procedure TTestTrace.Pump(Ms: Integer; var Flag: Boolean);
var
  T0: Int64;
begin
  T0 := MonotonicMs;
  repeat
    FLoop.RunOnce(5);
  until Flag or (MonotonicMs - T0 > Ms);
  AssertTrue('event happened', Flag);
end;

procedure TTestTrace.PumpUntilGot(const Part: string; Server: Boolean);
var
  T0: Int64;
begin
  T0 := MonotonicMs;
  repeat
    FLoop.RunOnce(5);
  until (Server and (Length(FServerGot) >= Length(Part))) or (not Server and (Length(FClientGot) >= Length(Part))) or
    (MonotonicMs - T0 > 3000);
end;

procedure TTestTrace.Loopback;
begin
  // the proxy's side of the game connection is the TClientSocket (role 'server' in the trace); the
  // TServerSocket stands for the game server
  FServer := TServerSocket.Create(nil);
  FServer.OnClientConnect := SrvConnect;
  FServer.OnClientRead := SrvRead;
  FServer.Port := FPort;
  FServer.Active := TRUE;
  FClient := TClientSocket.Create(nil);
  FClient.OnConnect := CliConnect;
  FClient.OnRead := CliRead;
  FClient.Host := '127.0.0.1';
  FClient.Port := FPort;
  FClient.Open;
  Pump(3000, FConnected);
  Pump(3000, FSrvConnected);
end;

procedure TTestTrace.OpenTrace(Redact: Boolean);
var
  Err: string;
begin
  AssertTrue('trace opens: ' + Err, TraceOpen('trace.jsonl', FDir, Redact, Err));
  AssertTrue(TraceOn);
  AssertTrue(Trace <> nil);
end;

function TTestTrace.Records: TStringList;
begin
  Result := TStringList.Create;
  Result.Text := ReadFileBytes(FFile);
end;

function TTestTrace.CountFiles: Integer;
var
  R: TSearchRec;
begin
  Result := 0;
  if (FindFirst(FDir + PathDelim + '*', faAnyFile, R) = 0) then
  begin
    repeat
      if (R.Name <> '.') and (R.Name <> '..') and (R.Name <> 'data') then
        Inc(Result);
    until (FindNext(R) <> 0);
    FindClose(R);
  end;
end;

function TTestTrace.FirstFile: string;
var
  R: TSearchRec;
begin
  Result := '';
  if (FindFirst(FDir + PathDelim + '*', faAnyFile, R) = 0) then
  begin
    repeat
      if (R.Name <> '.') and (R.Name <> '..') and (R.Name <> 'data') then
        Result := Result + R.Name + ' ';
    until (FindNext(R) <> 0);
    FindClose(R);
  end;
end;

function TTestTrace.Field(const Line, Key: string): string;
var
  M: TStringList;
begin
  M := TStringList.Create;
  try
    AssertTrue('valid JSON: ' + Line, ParseJsonObject(Line, M));
    Result := M.Values[Key];
  finally
    M.Free;
  end;
end;

procedure TTestTrace.TestOffWritesNothing;
var
  Sent: string;
begin
  AssertFalse('off by default', TraceOn);
  AssertTrue('no writer by default', Trace = nil);
  Loopback;
  Sent := #0#255#27#13#10'hello';
  AssertEquals(Length(Sent), FServer.Socket.Connections[0].SendText(Sent));
  PumpUntilGot(Sent, FALSE);
  AssertEquals(Sent, FClientGot);
  AssertFalse('no trace file was created', FileExists(FFile));
  AssertEquals('nothing was written next to it either: ' + FirstFile, 0, CountFiles);
end;

procedure TTestTrace.TestOnRecordsServerBytesExactly;
var
  Sent, Got, Hex, Shown: string;
  L: TStringList;
  I, N: Integer;
begin
  OpenTrace(FALSE);
  Loopback;
  // every byte value, with NUL, 0xFF, ESC and CR/LF among them
  Sent := '';
  for I := 0 to 255 do
    Sent := Sent + Chr(I);
  Sent := Sent + #13#10 + #27'[1;31mred'#13#10 + #255#253#246 + #0#0;
  AssertEquals(Length(Sent), FServer.Socket.Connections[0].SendText(Sent));
  PumpUntilGot(Sent, FALSE);
  AssertEquals('the program received the bytes', Sent, FClientGot);

  L := Records;
  try
    Got := '';
    Shown := '';
    N := 0;
    for I := 0 to L.Count - 1 do
      if (Field(L[I], 'ev') = 'net.recv') and (Field(L[I], 'role') = 'server') then
      begin
        Inc(N);
        Hex := Field(L[I], 'hex');
        AssertEquals('len matches hex', StrToInt(Field(L[I], 'len')), Length(Hex) div 2);
        Got := Got + HexToBytes(Hex);
        Shown := Shown + Field(L[I], 'text');
      end;
    AssertTrue('read in chunks of at most 256 bytes: ' + IntToStr(N), N >= 2);
    AssertEquals('the bytes in the trace are the bytes sent', Sent, Got);
    // the printable rendering escapes CR LF and ESC
    AssertTrue('ESC shown as \x1b: ' + Shown, Pos('\x1b[1;31mred\r\n', Shown) > 0);
    AssertTrue('NUL shown as \x00', Pos('\x00\x01\x02', Shown) > 0);
  finally
    L.Free;
  end;
end;

procedure TTestTrace.TestEveryLineIsJsonAndSeqIncreases;
var
  L: TStringList;
  M: TStringList;
  I: Integer;
  Last, Cur: Int64;
begin
  OpenTrace(FALSE);
  TraceStart('twxtests', 'test build', 'a "quoted" arg', FDir);
  Loopback;
  FClient.Socket.SendText('Hi'#13);
  PumpUntilGot('Hi'#13, TRUE);
  FServer.Socket.Connections[0].SendText('x');
  PumpUntilGot('x', FALSE);
  L := Records;
  M := TStringList.Create;
  try
    AssertTrue('several records', L.Count > 6);
    Last := 0;
    for I := 0 to L.Count - 1 do
    begin
      AssertTrue('line ' + IntToStr(I + 1) + ' is a JSON object: ' + L[I], ParseJsonObject(L[I], M));
      Cur := StrToInt64(M.Values['seq']);
      AssertTrue('seq strictly increases at line ' + IntToStr(I + 1), Cur > Last);
      Last := Cur;
      AssertTrue('ts with milliseconds: ' + M.Values['ts'],
        (Length(M.Values['ts']) = 24) and (M.Values['ts'][11] = 'T') and (M.Values['ts'][20] = '.') and
        (M.Values['ts'][24] = 'Z'));
      AssertTrue('mono', StrToInt64(M.Values['mono']) >= 0);
      AssertTrue('ev', M.Values['ev'] <> '');
    end;
    AssertEquals('first record is the start record', 'start', Field(L[0], 'ev'));
    AssertEquals('seq starts at 1', '1', Field(L[0], 'seq'));
  finally
    M.Free;
    L.Free;
  end;
end;

procedure TTestTrace.TestJsonStringEscapes;
var
  M: TStringList;
  S: string;
begin
  M := TStringList.Create;
  try
    // quote, backslash, control characters, valid UTF-8 (kept), an invalid byte (\u00HH)
    S := TraceJsonString('a"b\c'#1#10#13#9 + #$C3#$A9 + #$FF + #$E2#$82);
    AssertTrue(S, ParseJsonObject('{"k":' + S + '}', M));
    AssertEquals('a"b\c'#1#10#13#9 + #$C3#$A9 + #$FF + #$E2#$82, M.Values['k']);
    AssertEquals('"\u0001"', TraceJsonString(#1));
    // the printable rendering of every byte stays a valid JSON string
    AssertEquals('"a\\r\\n\\x00\\xff\\\\"', TraceRenderText(PChar('a'#13#10#0#255'\')^, 6));
  finally
    M.Free;
  end;
end;

procedure TTestTrace.TestAppendedRunsAndStartRecord;
var
  L: TStringList;
  Err: string;
begin
  OpenTrace(FALSE);
  TraceStart('twxpd', 'v1', 'x', FDir);
  Trace.Rec('mark', ['n', 1]);
  TraceClose;
  AssertTrue(TraceOpen('trace.jsonl', FDir, FALSE, Err));
  TraceStart('twxpd', 'v1', 'y', FDir);
  TraceClose;
  L := Records;
  try
    AssertEquals('the file is appended to', 3, L.Count);
    AssertEquals('start', Field(L[2], 'ev'));
    AssertEquals('seq restarts at 1 in a new run', '1', Field(L[2], 'seq'));
    AssertEquals('twxpd', Field(L[2], 'program'));
    AssertEquals('y', Field(L[2], 'cmdline'));
    AssertTrue('os', Field(L[2], 'os') <> '');
    AssertEquals(FDir, Field(L[2], 'dir'));
  finally
    L.Free;
  end;
end;

procedure TTestTrace.TestScrubArgs;
var
  A: TStringList;
  S: string;
begin
  A := TStringList.Create;
  try
    A.Add('--db'); A.Add('game'); A.Add('--password'); A.Add('hunter2'); A.Add('--login-name'); A.Add('bob');
    A.Add('--password=pw2'); A.Add('--trace'); A.Add('t.jsonl');
    S := TraceScrubArgs(A);
    AssertEquals('--db game --password <redacted> --login-name <redacted> --password=<redacted> --trace t.jsonl', S);
    AssertTrue(Pos('hunter2', S) = 0);
    AssertTrue(Pos('bob', S) = 0);
  finally
    A.Free;
  end;
end;

procedure TTestTrace.TestSettingsRedact;
var
  Head: PDataHeader;
  Text: string;
  L: TStringList;
  I: Integer;
  Found: Boolean;
begin
  CreateModules(FDir);
  ForceDirectories(FDir + PathDelim + 'data');
  try
    Head := GetBlankHeader;
    try
      Head^.Sectors := 1000;
      Head^.Address := 'game.example.org';
      Head^.ServerPort := 2002;
      Head^.UseLogin := TRUE;
      Head^.LoginName := 'captain-kirk';
      Head^.Password := 'hunter2';
      TWXDatabase.CreateDatabase('data\s.xdb', Head^);
    finally
      FreeMem(Head);
    end;
    OpenTrace(FALSE);
    TWXDatabase.OpenDataBase('data\s.xdb', 0);
    TraceSettings('test');
    TWXDatabase.CloseDataBase;
    TraceClose;
  finally
    FreeModules;
  end;
  Text := ReadFileBytes(FFile);
  AssertTrue('the stored password is not in the file', Pos('hunter2', Text) = 0);
  AssertTrue('the stored login name is not in the file', Pos('captain-kirk', Text) = 0);
  AssertTrue('hex of the password is not in the file either', Pos(TraceHex(PChar('hunter2')^, 7), Text) = 0);
  L := Records;
  try
    Found := FALSE;
    for I := 0 to L.Count - 1 do
      if (Field(L[I], 'ev') = 'settings') and (Field(L[I], 'reason') = 'test') then
      begin
        Found := TRUE;
        AssertEquals('<redacted>', Field(L[I], 'password'));
        AssertEquals('<redacted>', Field(L[I], 'login_name'));
        AssertEquals('game.example.org', Field(L[I], 'server_host'));
        AssertEquals('2002', Field(L[I], 'server_port'));
        AssertEquals('1000', Field(L[I], 'sectors'));
      end;
    AssertTrue('a settings record was written', Found);
  finally
    L.Free;
  end;
end;

procedure TTestTrace.TestRedactModeReplacesStoredPassword;
var
  L: TStringList;
  I: Integer;
  Hit: Boolean;
  Marked: Boolean;
begin
  OpenTrace(TRUE);
  TraceSetSecret('hunter2');
  Loopback;
  // to the game server (what a login script or a terminal sends in answer to the password prompt)
  FClient.Socket.SendText('hunter2'#13);
  PumpUntilGot('hunter2'#13, TRUE);
  AssertEquals('the program really sent the password', 'hunter2'#13, FServerGot);
  // a record with text for a script's getInput answer
  AssertEquals('<redacted>!', TraceMaskSecret('hunter2!', Hit));
  AssertTrue(Hit);
  TraceClose;
  AssertTrue('no password in the file', Pos('hunter2', ReadFileBytes(FFile)) = 0);
  AssertTrue('no password hex in the file', Pos(TraceHex(PChar('hunter2')^, 7), ReadFileBytes(FFile)) = 0);
  L := Records;
  try
    Marked := FALSE;
    for I := 0 to L.Count - 1 do
      if (Field(L[I], 'ev') = 'net.send') and (Field(L[I], 'role') = 'server') then
      begin
        Marked := TRUE;
        AssertEquals('true', Field(L[I], 'redacted'));
        AssertEquals('<redacted>'#13, HexToBytes(Field(L[I], 'hex')));
      end;
    AssertTrue('a redacted send record', Marked);
  finally
    L.Free;
  end;
end;

procedure TTestTrace.TestNoRedactModeIsFaithful;
var
  L: TStringList;
  I: Integer;
  Seen: Boolean;
begin
  OpenTrace(FALSE);
  TraceSetSecret('hunter2');
  Loopback;
  FClient.Socket.SendText('hunter2'#13);
  PumpUntilGot('hunter2'#13, TRUE);
  TraceClose;
  L := Records;
  try
    Seen := FALSE;
    for I := 0 to L.Count - 1 do
      if (Field(L[I], 'ev') = 'net.send') and (Field(L[I], 'role') = 'server') then
      begin
        Seen := TRUE;
        AssertEquals('hunter2'#13, HexToBytes(Field(L[I], 'hex')));
        AssertEquals('', Field(L[I], 'redacted'));
      end;
    AssertTrue(Seen);
  finally
    L.Free;
  end;
end;

procedure TTestTrace.TestPendingIOErrorSurvivesTracing;
var
  F: File;
  Code: Word;
begin
  // a failed Erase leaves an unread error pending (ScriptCmd.CmdDelete); tracing must not clear it
  OpenTrace(FALSE);
  AssignFile(F, FDir + PathDelim + 'nothere.bin');
  {$I-}
  Erase(F);
  {$I+}
  Code := InOutRes;
  AssertTrue('an error is pending', Code <> 0);
  Trace.Rec('mark', ['a', 1]);
  Trace.DataStr('mark', ['b', 2], #0#255, FALSE);
  TraceDelphiIO('Reset', nil, 0, 0, TRUE);
  AssertEquals('still pending', Code, InOutRes);
  IOResult;
end;

procedure TTestTrace.TestBadTraceFileLeavesTraceOff;
var
  Err: string;
begin
  AssertFalse(TraceOpen('no-such-dir' + PathDelim + 'x.jsonl', FDir, FALSE, Err));
  AssertFalse(TraceOn);
  AssertTrue(Trace = nil);
  AssertTrue(Err <> '');
end;

procedure TTestTrace.TestNoteKeyForwardedWhenTracingOff;
var
  E: TTraceNoteEntry;
  Echo: string;
begin
  E := TTraceNoteEntry.Create(NoteSave);
  try
    AssertFalse(TraceOn);
    AssertEquals('Ctrl-T passes unchanged', 'a'#20'b'#13, E.Filter(Self, 'a'#20'b'#13, Echo));
    AssertEquals('', Echo);
    AssertFalse(E.Active);
    AssertEquals(0, FSaved.Count);
  finally
    E.Free;
  end;
end;

procedure TTestTrace.TestNoteKeyInterceptedWhenTracing;
var
  E: TTraceNoteEntry;
  Echo: string;
begin
  OpenTrace(FALSE);
  E := TTraceNoteEntry.Create(NoteSave);
  try
    AssertEquals('the key and what follows are not forwarded', 'a', E.Filter(Self, 'a'#20'bc', Echo));
    AssertTrue('prompt shown: ' + Echo, Pos('Trace note> ', Echo) > 0);
    AssertTrue('typed characters echoed', Pos('bc', Echo) > 0);
    AssertTrue(E.Active);
    AssertEquals('bc', E.Text);
    AssertEquals('nothing saved yet', 0, FSaved.Count);
  finally
    E.Free;
  end;
end;

procedure TTestTrace.TestNoteTypingBackspaceAndSave;
var
  E: TTraceNoteEntry;
  Echo: string;
begin
  OpenTrace(FALSE);
  E := TTraceNoteEntry.Create(NoteSave);
  try
    AssertEquals('', E.Filter(Self, #20'hellp', Echo));
    AssertEquals('', E.Filter(Self, #8'o ' + #127 + 'w', Echo));
    AssertTrue('backspace erases on screen', Pos(#8' '#8, Echo) > 0);
    AssertEquals('', E.Filter(Self, #10, Echo));
    AssertEquals('', E.Filter(Self, #13, Echo));
    AssertEquals(1, FSaved.Count);
    AssertEquals('hellow', FSaved[0]);
    AssertTrue('confirmation with the seq: ' + Echo, Pos('Note saved (seq 101)', Echo) > 0);
    AssertFalse(E.Active);
    // backspace on an empty note does nothing
    AssertEquals('', E.Filter(Self, #20#8#8'x'#13, Echo));
    AssertEquals('x', FSaved[1]);
    // a second note works too, and an empty note is saved as empty
    AssertEquals('', E.Filter(Self, #20#13, Echo));
    AssertEquals('', FSaved[2]);
  finally
    E.Free;
  end;
end;

procedure TTestTrace.TestNoteEscCancels;
var
  E: TTraceNoteEntry;
  Echo: string;
begin
  OpenTrace(FALSE);
  E := TTraceNoteEntry.Create(NoteSave);
  try
    AssertEquals('', E.Filter(Self, #20'oops'#27, Echo));
    AssertTrue(Echo, Pos('Note cancelled', Echo) > 0);
    AssertEquals('nothing saved', 0, FSaved.Count);
    AssertFalse(E.Active);
    AssertEquals('typing now is ordinary input again', 'x'#13, E.Filter(Self, 'x'#13, Echo));
  finally
    E.Free;
  end;
end;

procedure TTestTrace.TestNoteBytesAfterCrAreForwarded;
var
  E: TTraceNoteEntry;
  Echo: string;
begin
  OpenTrace(FALSE);
  E := TTraceNoteEntry.Create(NoteSave);
  try
    AssertEquals('before' + 'after', E.Filter(Self, 'before'#20'note'#13'after', Echo));
    AssertEquals('note', FSaved[0]);
  finally
    E.Free;
  end;
end;

procedure TTestTrace.TestNoteOtherTerminalKeepsFlowing;
var
  E: TTraceNoteEntry;
  Echo: string;
  Other: TObject;
begin
  OpenTrace(FALSE);
  Other := TObject.Create;
  E := TTraceNoteEntry.Create(NoteSave);
  try
    AssertEquals('', E.Filter(Self, #20'abc', Echo));
    // another terminal's input is not a part of the note, and its own Ctrl-T is not taken while one note is open
    AssertEquals('hi'#13#20, E.Filter(Other, 'hi'#13#20, Echo));
    AssertEquals('', Echo);
    AssertEquals('abc', E.Text);
    // the first terminal goes away: the entry is dropped
    E.Drop(Self);
    AssertFalse(E.Active);
    AssertEquals('xyz', E.Filter(Self, 'xyz', Echo));
  finally
    E.Free;
    Other.Free;
  end;
end;

procedure TTestTrace.TestNoteKeyConfigurable;
var
  E: TTraceNoteEntry;
  Echo: string;
begin
  OpenTrace(FALSE);
  TraceNoteKey := 2;
  E := TTraceNoteEntry.Create(NoteSave);
  try
    AssertEquals('Ctrl-T is ordinary now', #20, E.Filter(Self, #20, Echo));
    AssertEquals('', E.Filter(Self, #2'n'#13, Echo));
    AssertEquals('n', FSaved[0]);
  finally
    E.Free;
  end;
end;

procedure TTestTrace.TestNoteKeyDisabled;
var
  E: TTraceNoteEntry;
  Echo: string;
begin
  OpenTrace(FALSE);
  TraceNoteKey := 0;
  E := TTraceNoteEntry.Create(NoteSave);
  try
    AssertEquals('every byte passes', #0#2#20#13, E.Filter(Self, #0#2#20#13, Echo));
    AssertEquals('', Echo);
  finally
    E.Free;
  end;
end;

procedure TTestTrace.TestNoteKeyParse;
var
  K: Integer;
begin
  AssertTrue(TraceParseNoteKey('20', K));
  AssertEquals(20, K);
  AssertTrue(TraceParseNoteKey('0', K));
  AssertEquals(0, K);
  AssertTrue(TraceParseNoteKey('31', K));
  AssertFalse(TraceParseNoteKey('32', K));
  AssertFalse(TraceParseNoteKey('-1', K));
  AssertFalse(TraceParseNoteKey('x', K));
  AssertFalse(TraceParseNoteKey('', K));
end;

procedure TTestTrace.TestNoteRecordContent;
var
  L: TStringList;
  I, N: Integer;
  Seq: Int64;
  Text: string;
begin
  CreateModules(FDir);
  try
    OpenTrace(TRUE);
    TraceSetSecret('hunter2');
    TraceLastServerSeq := 77;
    TraceLastLine := 'Command [TL=00:00:00]:[1] (?=Help)? :';
    Seq := TraceNote('terminal', 5, 'the port said "no" to hunter2');
    TraceNote('cmdline', 0, 'testing ports');
    TraceNote('gui', 0, 'x');
    AssertTrue('seq of the record is returned', Seq > 0);
    TraceClose;
  finally
    FreeModules;
  end;
  Text := ReadFileBytes(FFile);
  AssertTrue('stored password not in the file in redact mode', Pos('hunter2', Text) = 0);
  L := Records;
  try
    N := 0;
    for I := 0 to L.Count - 1 do
      if (Field(L[I], 'ev') = 'note') then
      begin
        Inc(N);
        if (N = 1) then
        begin
          AssertEquals('terminal', Field(L[I], 'source'));
          AssertEquals('5', Field(L[I], 'conn'));
          AssertEquals('the port said "no" to <redacted>', Field(L[I], 'text'));
          AssertEquals('true', Field(L[I], 'redacted'));
          AssertEquals('77', Field(L[I], 'last_server_seq'));
          AssertEquals('Command [TL=00:00:00]:[1] (?=Help)? :', Field(L[I], 'last_line'));
          AssertEquals('false', Field(L[I], 'connected'));
          AssertEquals(IntToStr(Length('the port said "no" to hunter2')), Field(L[I], 'len'));
          AssertEquals('seq returned = seq written', IntToStr(Seq), Field(L[I], 'seq'));
        end
        else if (N = 2) then
        begin
          AssertEquals('cmdline', Field(L[I], 'source'));
          AssertEquals('null', Field(L[I], 'conn'));
          AssertEquals('testing ports', Field(L[I], 'text'));
        end
        else
          AssertEquals('gui', Field(L[I], 'source'));
      end;
    AssertEquals('three notes', 3, N);
  finally
    L.Free;
  end;
end;

initialization
  RegisterTest(TTestTrace);

end.
