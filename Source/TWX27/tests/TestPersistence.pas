{ T4 (settings file): Persistence + TWXStream against the original's TWX2401.dat bytes.

  Program start is emulated as apps/twxproxy/twxproxy.lpr InitProgram does it: create the
  modules, PersistenceManager.LoadStateValues, then TWXGUI.DatabaseName := '' and
  TWXGUI.ListenPort := 0. (The original then creates TWXGUI.StartupScripts and frees it again
  without nil-ing it, TWXP.dpr:198/559, so a save either crashes or streams nothing for it; the
  port leaves it nil, which streams the same bytes as the original's successful saves.)

  Oracle files: settings files written by the unmodified original under Wine
  (fixtures/golden/t4/wine, override with TWX_T4_ORACLE) and on native Windows (fixtures/golden/t4/windows,
  override with TWX_T4_WINDOWS); see the README in each. They are optional input: tests that need them say so
  and are reported as SKIPPED. With the default (committed) directories nothing is optional. }
unit TestPersistence;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTpfItem = record
    Module, Prop: string;
    VType: Byte;       // TValueType byte as stored: 2/3/4 ints, 6/$0C strings, 8/9 Boolean
    IntVal: Int64;
    StrVal: string;
  end;
  TTpfItems = array of TTpfItem;

  TTestPersistence = class(TTestCase)
  private
    FDir: string;
    procedure StartProgram;
    function SaveAndRead: string;
    function ModuleObject(const ClassTag: string): TObject;
    procedure AssertLoaded(const Item: TTpfItem; const Context: string);
    procedure ExerciseCurrent(const Orig, Rel: string);
    procedure Exercise2621(const Orig, Rel: string);
    procedure CollectFiles(Rels: TStringList);
    function FileWithGUIProperty(const Prop: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestDefaultFileMatchesOriginalNoDb;
    procedure TestRoundTripPortOnly;
    procedure TestEverySettingsFileInTheManifest;
    procedure TestChecksumZeroPadsTail;
    procedure TestWriteDistinctiveFileForOriginal;
    procedure TestAutoRunTextIsCRLF;
    procedure TestGarbageStartupScriptsIsSkipped;
    procedure TestOriginalsGarbageFileLoads;
    procedure TestUnfollowableValueEndsTheReading;
    procedure TestMissingAutoRunScriptIsSkipped;
  end;

var
  T4OracleDir: string; // set in initialization from TWX_T4_ORACLE or fixtures/golden/t4/wine
  T4WindowsDir: string; // TWX_T4_WINDOWS or fixtures/golden/t4/windows
  T4Root: string;      // fixtures/golden/t4 (holds MANIFEST.tsv)
  T4Overridden: Boolean; // TWX_T4_ORACLE or TWX_T4_WINDOWS given: scan those directories instead of the manifest
  T4OutDir: string;    // where the port's default file is dumped for inspection (out/t4)
  GarbageFile: string; // tests/traps/settings-garbage/TWX2401-garbage.dat (written by the original)

implementation

uses
  Math,
  TypInfo,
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
  // an I/O error a test leaves pending (TestRoundTripPortOnly's autorun of missing .cts files)
  // stays pending, as in the original: the next test's LoadStateValues would see it as its own
  IOResult;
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
    AssertTrue('committed fixture ' + Name + ' exists', T4Overridden);
    WriteLn('  SKIPPED: T4 ', Name, ' absent: default file not compared with the original');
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

function TTestPersistence.ModuleObject(const ClassTag: string): TObject;
begin
  Result := nil;
  if (ClassTag = 'TModDatabase') then Result := TWXDatabase
  else if (ClassTag = 'TModBubble') then Result := TWXBubble
  else if (ClassTag = 'TModExtractor') then Result := TWXExtractor
  else if (ClassTag = 'TModServer') then Result := TWXServer
  else if (ClassTag = 'TModInterpreter') then Result := TWXInterpreter
  else if (ClassTag = 'TModClient') then Result := TWXClient
  else if (ClassTag = 'TModLog') then Result := TWXLog
  else if (ClassTag = 'TModGUI') then Result := TWXGUI;
end;

function ParseSettings(const Data: string): TTpfItems;
var
  P: Integer;
  N: Integer;

  procedure Need(Count: Integer);
  begin
    if (P + Count - 1 > Length(Data)) then
      raise Exception.Create('settings file truncated at offset ' + IntToStr(P - 1));
  end;

  function U8: Integer;
  begin
    Need(1);
    Result := Ord(Data[P]);
    Inc(P);
  end;

  function I32: Integer;
  begin
    Need(4);
    Move(Data[P], Result, 4);
    Inc(P, 4);
  end;

  function Raw(Len: Integer): string;
  begin
    Need(Len);
    Result := Copy(Data, P, Len);
    Inc(P, Len);
  end;

  function ShortStr: string;
  begin
    Result := Raw(U8);
  end;

var
  Size, Sum, Len, VT, Pos0, Lo, Hi: Integer;
  Tag, Cls, Name, PropName: string;
  Item: TTpfItem;
  W: Integer;
  Stored: Integer;
begin
  Result := nil;
  N := 0;
  P := 1;
  Size := I32;
  Sum := I32;
  if (Size <> Length(Data)) then
    raise Exception.Create('size field ' + IntToStr(Size) + ' <> file size ' + IntToStr(Length(Data)));
  // checksum: XOR of little-endian words, the last partial word zero-padded
  W := 0;
  Pos0 := 9;
  while (Pos0 <= Length(Data)) do
  begin
    Stored := 0;
    Move(Data[Pos0], Stored, Min(4, Length(Data) - Pos0 + 1));
    W := W xor Stored;
    Inc(Pos0, 4);
  end;
  if (W <> Sum) then
    raise Exception.Create('checksum field does not match the payload');
  while (P <= Length(Data)) do
  begin
    Len := I32;
    Tag := Raw(Len);
    if (Raw(4) <> 'TPF0') then
      raise Exception.Create('no TPF0 signature for module ' + Tag);
    Cls := ShortStr;
    Name := ShortStr;
    if (Cls <> Tag) or (Name <> '') then
      raise Exception.Create('module tag ' + Tag + ' / component ' + Cls + ' / name "' + Name + '"');
    while (U8 <> 0) do
    begin
      Dec(P);
      PropName := ShortStr;
      Item.Module := Tag;
      Item.Prop := PropName;
      Item.IntVal := 0;
      Item.StrVal := '';
      VT := U8;
      Item.VType := VT;
      case VT of
        2: Item.IntVal := ShortInt(U8);
        3:
          begin
            Lo := U8;
            Hi := U8;
            Item.IntVal := SmallInt(Lo or (Hi shl 8));
          end;
        4: Item.IntVal := I32;
        6, 7: Item.StrVal := Raw(U8);
        $0C: Item.StrVal := Raw(I32);
        8: Item.IntVal := 0;
        9: Item.IntVal := 1;
      else
        raise Exception.Create('unsupported TPF0 value type ' + IntToStr(VT) + ' for ' + Tag + '.' + PropName);
      end;
      SetLength(Result, N + 1);
      Result[N] := Item;
      Inc(N);
    end;
    if (U8 <> 0) then
      raise Exception.Create('module ' + Tag + ' has child components');
  end;
end;

function ItemKey(const Item: TTpfItem): string;
begin
  Result := Item.Module + '.' + Item.Prop + ':' + IntToStr(Item.VType) + ':' + IntToStr(Item.IntVal) + ':' + Hex(Item.StrVal);
end;

procedure TTestPersistence.AssertLoaded(const Item: TTpfItem; const Context: string);
var
  Obj: TObject;
  PI: PPropInfo;
  Got: Int64;
begin
  Obj := ModuleObject(Item.Module);
  AssertTrue(Context + ': module ' + Item.Module + ' exists in the port', Obj <> nil);
  PI := GetPropInfo(Obj, Item.Prop);
  AssertTrue(Context + ': ' + Item.Module + ' has published property ' + Item.Prop, PI <> nil);
  case PI^.PropType^.Kind of
    tkBool, tkInteger, tkChar, tkEnumeration:
      begin
        Got := GetOrdProp(Obj, PI);
        if (Item.VType in [6, 7]) then
        begin
          AssertEquals(Context + ': ' + Item.Module + '.' + Item.Prop + ' is a one-char string', 1, Length(Item.StrVal));
          AssertEquals(Context + ': ' + Item.Module + '.' + Item.Prop, Ord(Item.StrVal[1]), Got);
        end
        else
          AssertEquals(Context + ': ' + Item.Module + '.' + Item.Prop, Item.IntVal, Got);
      end;
    tkInt64, tkQWord:
      AssertEquals(Context + ': ' + Item.Module + '.' + Item.Prop, Item.IntVal, GetInt64Prop(Obj, PI));
    tkAString, tkString, tkLString:
      AssertEquals(Context + ': ' + Item.Module + '.' + Item.Prop, Hex(Item.StrVal), Hex(GetStrProp(Obj, PI)));
  else
    Fail(Context + ': ' + Item.Module + '.' + Item.Prop + ' has a property kind the T4 reader does not know');
  end;
end;

procedure TTestPersistence.ExerciseCurrent(const Orig: string; const Rel: string);
var
  Port: string;
begin
  WriteFileBytes(FDir + PathDelim + SetupFile, Orig);
  StartProgram;
  Port := SaveAndRead;
  FreeModules;
  AssertEquals('T4 ' + Rel + ': load + save byte-identical', Hex(Orig), Hex(Port));
end;

procedure TTestPersistence.Exercise2621(const Orig, Rel: string);
{ Contract for a TWX27.dat written by 2.6.21a, given to this 2.7 program as its settings file.
  2.6.21a streams the 2.7 property set minus TModGUI.ListenPort (2.7 added it; TModGUI has only FirstLoad).
  1. every property present in the file is loaded into the module of the same class with the same value
     (checked through RTTI on the live module, for ALL properties of ALL modules, none hand-picked);
  2. a property the file lacks keeps what the 2.7 program sets at start (TModGUI.ListenPort := 0, as
     InitProgram does after LoadStateValues), and nothing else changes;
  3. saving writes a valid 2.7 file: the same properties, values and encodings, in the same order, plus
     exactly TModGUI.ListenPort = 0 (stored as Int8 0);
  4. that file is a fixed point: load -> save gives the same bytes. }
var
  Old, Saved: TTpfItems;
  OldKeys, SavedKeys: TStringList;
  Port, Port2: string;
  I: Integer;
begin
  Old := ParseSettings(Orig); // also checks the wrapper: size field, checksum, TPF0 framing
  AssertTrue('T4 ' + Rel + ': file has properties', Length(Old) > 0);
  WriteFileBytes(FDir + PathDelim + SetupFile, Orig);
  CreateModules(FDir);
  PersistenceManager.LoadStateValues;
  for I := 0 to High(Old) do
    AssertLoaded(Old[I], 'T4 ' + Rel);
  TWXGUI.DatabaseName := '';
  TWXGUI.ListenPort := 0;
  Port := SaveAndRead;
  FreeModules;
  if (T4OutDir <> '') and (Rel = 'wine/2.6.21a-dbopen-setup-ok/TWX27.dat') then
  begin
    // what the port saves for a 2.6.21a file: compared by tests/t4/original_reads_port.sh with what the original saves
    ForceDirectories(T4OutDir);
    WriteFileBytes(T4OutDir + PathDelim + 'port-from-2621-' + SetupFile, Port);
  end;
  Saved := ParseSettings(Port);
  OldKeys := TStringList.Create;
  SavedKeys := TStringList.Create;
  try
    for I := 0 to High(Old) do
      OldKeys.Add(ItemKey(Old[I]));
    for I := 0 to High(Saved) do
      SavedKeys.Add(ItemKey(Saved[I]));
    AssertTrue('T4 ' + Rel + ': saved file carries the 2.7 property TModGUI.ListenPort = 0 (Int8)',
      SavedKeys.IndexOf('TModGUI.ListenPort:2:0:') >= 0);
    SavedKeys.Delete(SavedKeys.IndexOf('TModGUI.ListenPort:2:0:'));
    AssertEquals('T4 ' + Rel + ': saved file = loaded properties (+ ListenPort), same order and encodings',
      OldKeys.Text, SavedKeys.Text);
  finally
    OldKeys.Free;
    SavedKeys.Free;
  end;
  // the saved file loads back to the same values and is a fixed point of load -> save
  WriteFileBytes(FDir + PathDelim + SetupFile, Port);
  StartProgram;
  for I := 0 to High(Saved) do
    AssertLoaded(Saved[I], 'T4 ' + Rel + ' (saved file)');
  Port2 := SaveAndRead;
  FreeModules;
  AssertEquals('T4 ' + Rel + ': saved 2.7 file round-trips byte-identically', Hex(Port), Hex(Port2));
end;

procedure ScanDat(const Dir, Prefix: string; Rels: TStringList);
var
  SR: TSearchRec;
begin
  if SysUtils.FindFirst(Dir + PathDelim + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then
        Continue;
      if (SR.Attr and faDirectory) <> 0 then
        ScanDat(Dir + PathDelim + SR.Name, Prefix + '/' + SR.Name, Rels)
      else if LowerCase(ExtractFileExt(SR.Name)) = '.dat' then
        Rels.Add(Prefix + '/' + SR.Name);
    until SysUtils.FindNext(SR) <> 0;
  finally
    SysUtils.FindClose(SR);
  end;
end;

function T4Path(const Rel: string): string;
begin
  if (Pos('wine/', Rel) = 1) then
    Result := T4OracleDir + PathDelim + StringReplace(Copy(Rel, 6, MaxInt), '/', PathDelim, [rfReplaceAll])
  else
    Result := T4WindowsDir + PathDelim + StringReplace(Copy(Rel, 9, MaxInt), '/', PathDelim, [rfReplaceAll]);
end;

procedure TTestPersistence.CollectFiles(Rels: TStringList);
{ Rels gets paths relative to the T4 fixture root ('wine/...', 'windows/...'), '/' separated.
  Default fixture directories: the committed fixtures/golden/t4/MANIFEST.tsv is the list. Every listed file must
  exist with the listed size, and a .dat under wine/ or windows/ that the manifest does not list is a failure
  (nothing is skipped: the files are committed).
  Directories given with TWX_T4_ORACLE / TWX_T4_WINDOWS: every .dat found there; a missing one is reported. }
var
  Manifest, OnDisk: TStringList;
  I, Tab, Size: Integer;
  Rel, Line, Rest: string;
begin
  Rels.Clear;
  if T4Overridden then
  begin
    if DirectoryExists(T4OracleDir) then
      ScanDat(T4OracleDir, 'wine', Rels)
    else
      WriteLn('  SKIPPED: T4 ', T4OracleDir, ' is not a directory (TWX_T4_ORACLE)');
    if DirectoryExists(T4WindowsDir) then
      ScanDat(T4WindowsDir, 'windows', Rels)
    else
      WriteLn('  SKIPPED: T4 ', T4WindowsDir, ' is not a directory (windows settings files)');
    Rels.Sort;
    Exit;
  end;
  Manifest := TStringList.Create;
  OnDisk := TStringList.Create;
  try
    AssertTrue('T4 manifest ' + T4Root + '/MANIFEST.tsv exists (committed fixture)',
      FileExists(T4Root + PathDelim + 'MANIFEST.tsv'));
    Manifest.Text := ReadFileBytes(T4Root + PathDelim + 'MANIFEST.tsv');
    for I := 1 to Manifest.Count - 1 do // row 0 is the header
    begin
      Line := Manifest[I];
      if (Trim(Line) = '') then
        Continue;
      Tab := Pos(#9, Line);
      Rel := Copy(Line, 1, Tab - 1);
      Rest := Copy(Line, Tab + 1, MaxInt);
      Size := StrToInt(Copy(Rest, 1, Pos(#9, Rest) - 1));
      AssertTrue('T4 manifest file exists: ' + Rel, FileExists(T4Path(Rel)));
      AssertEquals('T4 manifest size of ' + Rel, Size, Length(ReadFileBytes(T4Path(Rel))));
      Rels.Add(Rel);
    end;
    AssertTrue('T4 manifest lists files', Rels.Count > 0);
    ScanDat(T4Root + PathDelim + 'wine', 'wine', OnDisk);
    ScanDat(T4Root + PathDelim + 'windows', 'windows', OnDisk);
    for I := 0 to OnDisk.Count - 1 do
      if (Rels.IndexOf(OnDisk[I]) < 0) then
        Fail('T4: ' + OnDisk[I] + ' is on disk but MANIFEST.tsv does not list it');
  finally
    Manifest.Free;
    OnDisk.Free;
  end;
end;

procedure TTestPersistence.TestEverySettingsFileInTheManifest;
var
  Rels: TStringList;
  I, RoundTripped, Loaded: Integer;
  Rel, Base, Data: string;
begin
  Rels := TStringList.Create;
  try
    CollectFiles(Rels);
    RoundTripped := 0;
    Loaded := 0;
    for I := 0 to Rels.Count - 1 do
    begin
      Rel := Rels[I];
      Base := T4Path(Rel);
      AssertTrue('T4 file exists: ' + Base, FileExists(Base));
      Data := ReadFileBytes(Base);
      if (Pos('TWX2401.dat', Rel) = Length(Rel) - 10) then
      begin
        ExerciseCurrent(Data, Rel);
        Inc(RoundTripped);
      end
      else if (Pos('TWX27.dat', Rel) = Length(Rel) - 8) then
      begin
        Exercise2621(Data, Rel);
        Inc(Loaded);
      end
      else
        Fail('T4 ' + Rel + ': neither a 2.7.00a TWX2401.dat nor a 2.6.21a TWX27.dat');
    end;
    AssertEquals('every listed file was exercised', Rels.Count, RoundTripped + Loaded);
    // whole line at once: stdout is block-buffered when redirected, and the NotPorted lines other
    // code writes to stderr must not land inside it (ci/report.py reads this line)
    Flush(Output);
    if T4Overridden then
      WriteLn('  T4: ', Rels.Count, ' files exercised: ', RoundTripped, ' round-tripped, ', Loaded, ' loaded (override directories)')
    else
      WriteLn('  T4: ', Rels.Count, ' files exercised: ', RoundTripped, ' round-tripped, ', Loaded, ' loaded');
    Flush(Output);
  finally
    Rels.Free;
  end;
end;

procedure TTestPersistence.TestWriteDistinctiveFileForOriginal;
{ Input for tests/t4/original_reads_port.sh (needs Docker and the oracle image, so it is not part of this suite):
  a settings file written by the PORT's Persistence code with a value in every module that differs from the
  defaults, all of them acceptable to the original. Written to out/t4/port-distinctive-TWX2401.dat. Here it only
  has to survive a port load -> save round trip. }
var
  First, Second: string;
begin
  StartProgram;
  TWXDatabase.Recording := FALSE;
  TWXDatabase.ServerPort := 4242;
  TWXDatabase.ListenPort := 2323;
  TWXBubble.MaxBubbleSize := 40;
  TWXExtractor.MenuKey := '#';
  TWXServer.ListenPort := 2323;
  TWXServer.AllowLerkers := TRUE;
  TWXServer.LerkerAddress := '10.9.*';
  TWXServer.AcceptExternal := TRUE;
  TWXServer.ExternalAddress := '10.1.2.3 192.168.7.*';
  TWXServer.BroadCastMsgs := FALSE;
  TWXServer.LocalEcho := TRUE;
  TWXClient.Reconnect := TRUE;
  TWXClient.ReconnectDelay := 7;
  TWXClient.BlockExtended := TRUE;
  TWXLog.BinaryLogs := TRUE;
  TWXLog.LogANSI := TRUE;
  TWXLog.LogData := FALSE;
  TWXLog.MaxPlayDelay := 5000;
  TWXLog.NotifyPlayCuts := FALSE;
  TWXGUI.FirstLoad := FALSE;
  First := SaveAndRead;
  FreeModules;
  WriteFileBytes(FDir + PathDelim + SetupFile, First);
  StartProgram;
  Second := SaveAndRead;
  AssertEquals('distinctive file: port load -> save byte-identical', Hex(First), Hex(Second));
  AssertTrue('the values are not the defaults', Length(First) > 589);
  if (T4OutDir <> '') then
  begin
    ForceDirectories(T4OutDir);
    WriteFileBytes(T4OutDir + PathDelim + 'port-distinctive-' + SetupFile, First);
  end;
end;

procedure TTestPersistence.TestAutoRunTextIsCRLF;
var
  Saved, Want: string;
begin
  // The original (2.7.00a under Wine) given AutoRunText 'C:\TWX27\Scripts\gone.cts'#13#10 saves it back
  // with the CRLF (Delphi's TStrings.Text, sLineBreak = CRLF): 1B C:\TWX27\Scripts\gone.cts 0D 0A.
  // Lines read with a bare LF or CR are saved with CRLF too.
  StartProgram;
  TWXInterpreter.AutoRunText := 'one.cts' + #10 + 'two.cts' + #13 + 'three.cts';
  AssertEquals('AutoRunText', 'one.cts'#13#10'two.cts'#13#10'three.cts'#13#10, TWXInterpreter.AutoRunText);
  Saved := SaveAndRead;
  Want := #11'AutoRunText'#6#29'one.cts'#13#10'two.cts'#13#10'three.cts'#13#10;
  AssertTrue('settings file holds AutoRunText with CRLF', Pos(Want, Saved) > 0);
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

// A settings file from its payload: size field, XOR checksum (last partial word zero-padded).
function WithHeader(const Payload: string): string;
var
  Padded: string;
  Size, Sum, W, I: Integer;
begin
  Padded := Payload;
  while (Length(Padded) mod 4) <> 0 do
    Padded := Padded + #0;
  Sum := 0;
  I := 1;
  while (I <= Length(Padded)) do
  begin
    Move(Padded[I], W, 4);
    Sum := Sum xor W;
    Inc(I, 4);
  end;
  Size := Length(Payload) + 8;
  SetLength(Result, 8);
  Move(Size, Result[1], 4);
  Move(Sum, Result[5], 4);
  Result := Result + Payload;
end;

// The port's own file with distinctive values, and Prop (a stored property: name and value) put
// into TModGUI before its CmdLine.
function TTestPersistence.FileWithGUIProperty(const Prop: string): string;
var
  Saved: string;
  At: Integer;
begin
  StartProgram;
  TWXExtractor.MenuKey := '#';
  TWXLog.MaxPlayDelay := 70000;
  TWXGUI.CmdLine := 'after the garbage';
  Saved := SaveAndRead;
  FreeModules;
  At := Pos(#7'CmdLine', Saved);
  AssertTrue('CmdLine stored', At > 0);
  Result := WithHeader(Copy(Saved, 9, At - 9) + Prop + Copy(Saved, At, MaxInt));
end;

const
  // as the original writes it from freed memory (tests/traps/settings-garbage): a list of
  // type-20 (UTF-8) strings
  GarbageList = #22'StartupScripts.Strings'#1 + #20#6#0#0#0'  '#$C2#$B1#$C2#$B1 + #20#2#0#0#0#$C2#$B1 + #0;

// docs/decisions.md 2026-11-29 (owner): a garbage startup-scripts property is skipped and said so;
// the settings before and after it are used. The original (and the port until then) stopped with
// an EReadError and did not start.
procedure TTestPersistence.TestGarbageStartupScriptsIsSkipped;
var
  Data: string;
begin
  Data := FileWithGUIProperty(GarbageList);
  CreateModules(FDir);
  WriteFileBytes(FDir + PathDelim + SetupFile, Data);
  AssertTrue('file found', PersistenceManager.LoadStateValues);
  AssertEquals('one thing skipped: ' + PersistenceManager.LoadWarnings.Text, 1, PersistenceManager.LoadWarnings.Count);
  AssertEquals('TModGUI.StartupScripts.Strings: Invalid property path', PersistenceManager.LoadWarnings[0]);
  AssertEquals('a module before it', '#', TWXExtractor.MenuKey);
  AssertEquals('a module before it', 70000, TWXLog.MaxPlayDelay);
  AssertEquals('the property after it', 'after the garbage', TWXGUI.CmdLine);
  AssertTrue('no start-up script taken from the file', TWXGUI.StartupScripts = nil);
  AssertEquals('the file is not rewritten by loading', Hex(Data), Hex(ReadFileBytes(FDir + PathDelim + SetupFile)));
  // a load that skips nothing forgets the earlier warning
  SysUtils.DeleteFile(FDir + PathDelim + SetupFile);
  PersistenceManager.LoadStateValues;
  AssertEquals(0, PersistenceManager.LoadWarnings.Count);
end;

// the file the original wrote itself and then refused at every start
procedure TTestPersistence.TestOriginalsGarbageFileLoads;
var
  Garbage: string;
begin
  Garbage := GarbageFile;
  AssertTrue(Garbage, FileExists(Garbage));
  CreateModules(FDir);
  WriteFileBytes(FDir + PathDelim + SetupFile, ReadFileBytes(Garbage));
  AssertTrue('file found', PersistenceManager.LoadStateValues);
  AssertEquals(PersistenceManager.LoadWarnings.Text, 1, PersistenceManager.LoadWarnings.Count);
  AssertEquals('TModGUI.StartupScripts.Strings: Invalid property path', PersistenceManager.LoadWarnings[0]);
  AssertEquals('TModServer.ExternalAddress', '172.* 10.* 192.168.*', TWXServer.ExternalAddress);
end;

// A value the reader cannot step over (a collection, type 14): what was read up to there is used,
// the rest of the file is not, and the start goes on.
procedure TTestPersistence.TestUnfollowableValueEndsTheReading;
var
  Data: string;
begin
  Data := FileWithGUIProperty(#22'StartupScripts.Strings'#14#1#0#0);
  CreateModules(FDir);
  WriteFileBytes(FDir + PathDelim + SetupFile, Data);
  AssertTrue('file found', PersistenceManager.LoadStateValues);
  AssertEquals(PersistenceManager.LoadWarnings.Text, 1, PersistenceManager.LoadWarnings.Count);
  AssertEquals('TModGUI from there to the end of the file: Invalid property value', PersistenceManager.LoadWarnings[0]);
  AssertEquals('a module before it', 70000, TWXLog.MaxPlayDelay);
  AssertEquals('the property after it is not read', '', TWXGUI.CmdLine);
end;

// docs/decisions.md 2026-11-29 (owner): an auto-run script that is not there is skipped and said so.
// Loading it left an I/O error pending, and the database then did not open (no listener), as in
// the original.
procedure TTestPersistence.TestMissingAutoRunScriptIsSkipped;
var
  Saved: string;
  Head: PDataHeader;
begin
  StartProgram;
  TWXInterpreter.AutoRunText := 'scripts\gone.cts' + #13#10 + 'gone.ts';
  Saved := SaveAndRead;
  FreeModules;

  CreateModules(FDir);
  Head := GetBlankHeader;
  try
    Head^.Sectors := 20;
    TWXDatabase.CreateDatabase('data\t.xdb', Head^);
  finally
    FreeMem(Head);
  end;
  WriteFileBytes(FDir + PathDelim + SetupFile, Saved);
  AssertTrue('file found', PersistenceManager.LoadStateValues);
  AssertEquals(PersistenceManager.LoadWarnings.Text, 2, PersistenceManager.LoadWarnings.Count);
  AssertEquals('auto-run script scripts\gone.cts: file not found', PersistenceManager.LoadWarnings[0]);
  AssertEquals('auto-run script gone.ts: file not found', PersistenceManager.LoadWarnings[1]);
  AssertEquals('no script started', 0, TWXInterpreter.Count);
  AssertEquals('the list is kept', 'scripts\gone.cts'#13#10'gone.ts'#13#10, TWXInterpreter.AutoRunText);
  TWXDatabase.OpenDataBase('data\t.xdb', 0);
  AssertTrue('the database opens', TWXDatabase.DataBaseOpen);
  TWXDatabase.CloseDataBase;
  AssertEquals('the file is not rewritten by loading', Hex(Saved), Hex(ReadFileBytes(FDir + PathDelim + SetupFile)));
end;

initialization
  GarbageFile := ExpandFileName('tests/traps/settings-garbage/TWX2401-garbage.dat');
  T4Root := ExpandFileName('fixtures/golden/t4');
  T4OracleDir := GetEnvironmentVariable('TWX_T4_ORACLE');
  T4WindowsDir := GetEnvironmentVariable('TWX_T4_WINDOWS');
  T4Overridden := (T4OracleDir <> '') or (T4WindowsDir <> '');
  if (T4OracleDir = '') then
    T4OracleDir := T4Root + PathDelim + 'wine';
  if (T4WindowsDir = '') then
    T4WindowsDir := T4Root + PathDelim + 'windows';
  if DirectoryExists('out') then
    T4OutDir := ExpandFileName('out/t4');
  RegisterTest(TTestPersistence);

end.
