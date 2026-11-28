{ T4 (settings file): Persistence + TWXStream against the original's TWX2401.dat bytes.

  Program start is emulated as apps/twxproxy/twxproxy.lpr InitProgram does it: create the
  modules, PersistenceManager.LoadStateValues, then TWXGUI.DatabaseName := '' and
  TWXGUI.ListenPort := 0. (The original then creates TWXGUI.StartupScripts and frees it again
  without nil-ing it, TWXP.dpr:198/559, so a save either crashes or streams nothing for it; the
  port leaves it nil, which streams the same bytes as the original's successful saves.)

  Oracle files: settings files written by the unmodified original under Wine
  (fixtures/golden/t4/wine, override with TWX_T4_ORACLE) and on native Windows (fixtures/golden/t4/windows,
  override with TWX_T4_WINDOWS); see the README in each. They are optional input: tests that need them say so
  and pass vacuously when the directory is absent. }
unit TestPersistence;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestPersistence = class(TTestCase)
  private
    FDir: string;
    procedure StartProgram;
    function SaveAndRead: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestDefaultFileMatchesOriginalNoDb;
    procedure TestRoundTripPortOnly;
    procedure TestOriginalFilesRoundTripByteIdentical;
    procedure TestWindowsFilesRoundTripByteIdentical;
    procedure TestOriginal2621FileLoads;
    procedure TestChecksumZeroPadsTail;
  end;

var
  T4OracleDir: string; // set in initialization from TWX_T4_ORACLE or fixtures/golden/t4/wine
  T4WindowsDir: string; // TWX_T4_WINDOWS or fixtures/golden/t4/windows
  T4OutDir: string;    // where the port's default file is dumped for inspection (out/t4)

implementation

uses
  Core,
  Global,
  GUI,
  Database,
  TCP,
  TestModules;

procedure TTestPersistence.SetUp;
begin
  FDir := MakeTempDir('twxt4');
end;

procedure TTestPersistence.TearDown;
begin
  if (TWXGUI <> nil) then
    FreeModules;
  DeleteTree(FDir);
end;

procedure TTestPersistence.StartProgram;
begin
  CreateModules(FDir);
  PersistenceManager.LoadStateValues;
  TWXGUI.DatabaseName := '';
  TWXGUI.ListenPort := 0;
end;

function TTestPersistence.SaveAndRead: string;
begin
  SysUtils.DeleteFile(FDir + PathDelim + SetupFile);
  PersistenceManager.SaveStateValues;
  AssertTrue('settings file written', FileExists(FDir + PathDelim + SetupFile));
  Result := ReadFileBytes(FDir + PathDelim + SetupFile);
end;

function Hex(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    Result := Result + IntToHex(Ord(S[I]), 2);
end;

procedure TTestPersistence.TestDefaultFileMatchesOriginalNoDb;
var
  Port, Orig, Name: string;
begin
  // fresh start, no settings file, no database: the original writes this on tray Exit
  StartProgram;
  Port := SaveAndRead;
  if (T4OutDir <> '') then
  begin
    ForceDirectories(T4OutDir);
    WriteFileBytes(T4OutDir + PathDelim + 'port-default-' + SetupFile, Port);
  end;
  Name := T4OracleDir + PathDelim + '2.7.00a-nodb-defaults' + PathDelim + SetupFile;
  if not FileExists(Name) then
  begin
    WriteLn('  (T4: ', Name, ' absent: default file not compared with the original)');
    Exit;
  end;
  Orig := ReadFileBytes(Name);
  AssertEquals('port default settings file = original nodb-defaults file', Hex(Orig), Hex(Port));
end;

procedure TTestPersistence.TestRoundTripPortOnly;
var
  First, Second: string;
begin
  StartProgram;
  // non-default values of every type the modules stream
  TWXDatabase.Recording := FALSE;
  TWXDatabase.ListenPort := 40000; // Word above 32767: streamed as Int32
  TWXServer.ExternalAddress := 'x' + StringOfChar('y', 300); // long string (0C)
  TWXServer.LerkerAddress := '10.*';
  TWXServer.AllowLerkers := TRUE;
  TWXLog.MaxPlayDelay := 70000;
  TWXExtractor.MenuKey := '#';
  TWXGUI.CmdLine := 'a b ' + #200 + #13#10; // raw high-bit and control bytes
  TWXInterpreter.AutoRunText := 'one.cts' + #13#10 + 'two.cts';
  First := SaveAndRead;
  FreeModules;

  CreateModules(FDir);
  WriteFileBytes(FDir + PathDelim + SetupFile, First);
  PersistenceManager.LoadStateValues;
  AssertEquals('Recording', FALSE, TWXDatabase.Recording);
  AssertEquals('ListenPort', 40000, TWXDatabase.ListenPort);
  AssertEquals('MenuKey', '#', TWXExtractor.MenuKey);
  AssertEquals('CmdLine', 'a b ' + #200 + #13#10, TWXGUI.CmdLine);
  AssertEquals('MaxPlayDelay', 70000, TWXLog.MaxPlayDelay);
  Second := SaveAndRead;
  AssertEquals('port-only round trip byte-identical', Hex(First), Hex(Second));
end;

procedure TTestPersistence.TestOriginalFilesRoundTripByteIdentical;
const
  Scenarios: array[0..3] of string = ('2.7.00a-nodb-defaults', '2.7.00a-nodb-recording-off',
    '2.7.00a-dbopen-setup-ok', '2.7.00a-rich');
var
  I, Done: Integer;
  Name, Orig, Port: string;
begin
  Done := 0;
  for I := Low(Scenarios) to High(Scenarios) do
  begin
    Name := T4OracleDir + PathDelim + Scenarios[I] + PathDelim + SetupFile;
    if not FileExists(Name) then
      Continue;
    Orig := ReadFileBytes(Name);
    WriteFileBytes(FDir + PathDelim + SetupFile, Orig);
    StartProgram;
    Port := SaveAndRead;
    FreeModules;
    AssertEquals('T4 ' + Scenarios[I] + ': load + save byte-identical', Hex(Orig), Hex(Port));
    Inc(Done);
  end;
  if (Done = 0) then
    WriteLn('  (T4: no original settings files under ', T4OracleDir, ': skipped)')
  else
    WriteLn('  (T4: ', Done, ' original 2.7.00a settings files round-tripped byte-identically)');
end;

procedure TTestPersistence.TestWindowsFilesRoundTripByteIdentical;
var
  SR: TSearchRec;
  Dirs: TStringList;
  I, J, Done: Integer;
  Name, Orig, Port: string;
begin
  Done := 0;
  Dirs := TStringList.Create;
  try
    if SysUtils.FindFirst(T4WindowsDir + PathDelim + '2.7.00a-*', faDirectory, SR) = 0 then
    begin
      repeat
        Dirs.Add(SR.Name);
      until SysUtils.FindNext(SR) <> 0;
      SysUtils.FindClose(SR);
    end;
    Dirs.Sort;
    for I := 0 to Dirs.Count - 1 do
      for J := 1 to 2 do
      begin
        Name := T4WindowsDir + PathDelim + Dirs[I] + PathDelim + 'gen' + IntToStr(J) + '-' + SetupFile;
        if not FileExists(Name) then
          Continue;
        Orig := ReadFileBytes(Name);
        WriteFileBytes(FDir + PathDelim + SetupFile, Orig);
        StartProgram;
        Port := SaveAndRead;
        FreeModules;
        AssertEquals('T4 windows ' + Dirs[I] + ' gen' + IntToStr(J) + ': load + save byte-identical', Hex(Orig), Hex(Port));
        Inc(Done);
      end;
  finally
    Dirs.Free;
  end;
  if (Done = 0) then
    WriteLn('  (T4: no native-Windows settings files under ', T4WindowsDir, ': skipped)')
  else
    WriteLn('  (T4: ', Done, ' native-Windows 2.7.00a settings files round-tripped byte-identically)');
end;

procedure TTestPersistence.TestOriginal2621FileLoads;
var
  Name: string;
begin
  // TWX27.dat (2.6.21a) has the older property set (TModGUI: FirstLoad only). 2.7 never reads
  // that file name itself; check its streams load into the 2.7 modules.
  Name := T4OracleDir + PathDelim + '2.6.21a-dbopen-setup-ok' + PathDelim + 'TWX27.dat';
  if not FileExists(Name) then
  begin
    WriteLn('  (T4: ', Name, ' absent: skipped)');
    Exit;
  end;
  WriteFileBytes(FDir + PathDelim + SetupFile, ReadFileBytes(Name));
  CreateModules(FDir);
  PersistenceManager.LoadStateValues;
  AssertEquals('2.6.21a ServerPort', 23, TWXDatabase.ServerPort);
  AssertEquals('2.6.21a ListenPort', 2300, TWXServer.ListenPort);
  AssertEquals('2.6.21a AcceptExternal', TRUE, TWXServer.AcceptExternal);
  AssertEquals('2.6.21a MaxPlayDelay', 10000, TWXLog.MaxPlayDelay);
end;

procedure TTestPersistence.TestChecksumZeroPadsTail;
var
  Data, Payload: string;
  Size, Sum, W, I: Integer;
begin
  // the payload length of a default file is not a multiple of 4; the checksum must be the XOR
  // of LE words with the last partial word zero-padded (docs/file-formats.md §4.2)
  StartProgram;
  Data := SaveAndRead;
  Move(Data[1], Size, 4);
  Move(Data[5], Sum, 4);
  AssertEquals('size field', Length(Data), Size);
  Payload := Copy(Data, 9, MaxInt);
  while (Length(Payload) mod 4) <> 0 do
    Payload := Payload + #0;
  W := 0;
  I := 1;
  while (I <= Length(Payload)) do
  begin
    W := W xor (Ord(Payload[I]) or (Ord(Payload[I + 1]) shl 8) or (Ord(Payload[I + 2]) shl 16) or (Ord(Payload[I + 3]) shl 24));
    Inc(I, 4);
  end;
  AssertEquals('checksum', W, Sum);
end;

initialization
  T4OracleDir := GetEnvironmentVariable('TWX_T4_ORACLE');
  if (T4OracleDir = '') then
    T4OracleDir := ExpandFileName('fixtures/golden/t4/wine');
  T4WindowsDir := GetEnvironmentVariable('TWX_T4_WINDOWS');
  if (T4WindowsDir = '') then
    T4WindowsDir := ExpandFileName('fixtures/golden/t4/windows');
  if DirectoryExists('out') then
    T4OutDir := ExpandFileName('out/t4');
  RegisterTest(TTestPersistence);

end.
