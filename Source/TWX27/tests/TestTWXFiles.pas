{ Tests for core/TWXFiles: ResolvePath, ResolveCreatePath, FileExists, Delphi-2007 text loading. }
unit TestTWXFiles;

interface

uses
{$IFDEF UNIX}
  BaseUnix,
{$ENDIF}
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestTWXFiles = class(TTestCase)
  private
    FRoot: string; // real scratch dir, no trailing '/'
    FCaseInsensitive: Boolean; // the scratch dir is on a case-insensitive file system (macOS default, Windows)
    // ResolvePath keeps a segment that already exists under the case it was given (PathExists), so on
    // a case-insensitive file system it cannot return the on-disk case: there the test compares
    // without case (the file the path names is the same one either way). Case-sensitive: exact.
    procedure AssertPath(const Expected, Actual: string);
    // ResolvePath/ResolveCreatePath are the identity on Windows (the file system is case-insensitive
    // and takes both separators), so the Unix resolution tests do not apply there
    procedure SkipOnWindows;
    procedure MakeFile(const RelPath, Content: string);
    function Win(const P: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestBackslashAndCase;
    procedure TestLeadingBackslashIsRoot;
    procedure TestRelativeToCwd;
    procedure TestExactMatchWins;
    procedure TestMissingSegmentKeptAsGiven;
    procedure TestDotSegmentsAndSeparators;
    procedure TestCreatePathKeepsFinalComponent;
    procedure TestFileExists;
    procedure TestRenameLikeMoveFile;
    procedure TestSetStringsTextDelphi;
    procedure TestLoadTextFileRawBytes;
    procedure TestLoadTextFileMissing;
    procedure TestErrorTextsAsWindows;
    procedure TestFindOrderAsNtfs;
    procedure TestHighBitNamesLikeWindowsAnsi;
    procedure TestHighBitListing;
    procedure TestResolvePathIsIdentityOnWindows;
    procedure TestIniReadsAsProfileApi;
    procedure TestIniNulEndsNamesAndValues;
    procedure TestIniSectionNamesTrimmed;
    procedure TestIniLoneCREndsLine;
    procedure TestRefusedNames;
    procedure TestDosPathNormalization;
    procedure TestMasksAsFindFirstFile;
    procedure TestDeviceNames;
    procedure TestLogicalPath;
    procedure TestLogicalPathRoundTrip;
    procedure TestLogicalPathIsIdentityOnWindows;
  end;

implementation

uses
  StrUtils,
  Utility,
  TWXFiles;


// the message the RTL gives an EInOutError of this InOutRes code
function EInOutErrorText(Code: Integer): string;
var
  F: File;
begin
  Result := '';
  AssignFile(F, '');
  try
    InOutRes := Code;
    {$I+}
    Reset(F, 1); // raises the pending error before doing anything
  except
    on E: EInOutError do
      Result := E.Message;
  end;
  InOutRes := 0;
end;

procedure DeleteTree(const Dir: string);
var
  SR: TSearchRec;
begin
  if FindFirst(Dir + '/*', faAnyFile or faDirectory, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then
        Continue;
      if (SR.Attr and faDirectory) <> 0 then
        DeleteTree(Dir + '/' + SR.Name)
      else
        SysUtils.DeleteFile(Dir + '/' + SR.Name);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  RemoveDir(Dir);
end;

procedure TTestTWXFiles.SetUp;
begin
  FRoot := ExcludeTrailingPathDelimiter(GetTempDir(FALSE)) + '/twxfiles-' + IntToStr(GetProcessID) + '-' + IntToStr(Random(1000000));
  ForceDirectories(FRoot + '/Scripts/Include');
  MakeFile('Scripts/Include/PlayerInfo.ts', 'x');
  MakeFile('Scripts/Pack2.ts', 'y');
  FCaseInsensitive := SysUtils.FileExists(FRoot + '/SCRIPTS/PACK2.TS');
  if FCaseInsensitive then
    WriteLn('  (TWXFiles tests: this file system is case-insensitive: path results compared without case; ',
      'TestExactMatchWins cannot be constructed here and is reported as SKIPPED)');
end;

procedure TTestTWXFiles.SkipOnWindows;
begin
{$IFDEF MSWINDOWS}
  WriteLn('  SKIPPED: TWXFiles test on Windows: ResolvePath is the identity there, Unix path resolution does not apply');
  Ignore('ResolvePath is the identity on Windows: Unix path resolution does not apply');
{$ENDIF}
end;

procedure TTestTWXFiles.TestResolvePathIsIdentityOnWindows;
begin
{$IFDEF MSWINDOWS}
  AssertEquals(FRoot + '\scripts\include\PLAYERINFO.ts', ResolvePath(FRoot + '\scripts\include\PLAYERINFO.ts'));
  AssertEquals('a/B\c', ResolvePath('a/B\c'));
  AssertEquals(FRoot + '\scripts\new.cts', ResolveCreatePath(FRoot + '\scripts\new.cts'));
  AssertTrue(TWXFiles.FileExists(FRoot + '\SCRIPTS\Pack2.TS')); // the OS finds it
{$ELSE}
  WriteLn('  SKIPPED: TWXFiles TestResolvePathIsIdentityOnWindows: Windows only');
  Ignore('Windows only');
{$ENDIF}
end;

// the same file or directory on disk (Unix)
function SameEntry(const A, B: string): Boolean;
{$IFDEF UNIX}
var
  SA, SB: Stat;
begin
  Result := (fpStat(A, SA) = 0) and (fpStat(B, SB) = 0) and (SA.st_dev = SB.st_dev) and (SA.st_ino = SB.st_ino);
end;
{$ELSE}
begin
  Result := FALSE;
end;
{$ENDIF}

procedure TTestTWXFiles.AssertPath(const Expected, Actual: string);
begin
  if FCaseInsensitive then
  begin
    // LowerCase folds ASCII only: a UTF-8 'E-acute' typed in capitals stays one, so a path that
    // differs from the expected one only in the case of a non-ASCII letter names the same entry
    if (LowerCase(Expected) <> LowerCase(Actual)) then
      AssertTrue('same entry: ' + Expected + ' / ' + Actual, SameEntry(Expected, Actual));
  end
  else
    AssertEquals(Expected, Actual);
end;

procedure TTestTWXFiles.TearDown;
begin
  DeleteTree(FRoot);
end;

procedure TTestTWXFiles.MakeFile(const RelPath, Content: string);
var
  F: TFileStream;
begin
  ForceDirectories(ExtractFileDir(FRoot + '/' + RelPath));
  F := TFileStream.Create(FRoot + '/' + RelPath, fmCreate);
  try
    if Content <> '' then
      F.WriteBuffer(Content[1], Length(Content));
  finally
    F.Free;
  end;
end;

function TTestTWXFiles.Win(const P: string): string;
begin
  Result := StringReplace(P, '/', '\', [rfReplaceAll]);
end;

procedure TTestTWXFiles.TestBackslashAndCase;
begin
  SkipOnWindows;
  AssertPath(FRoot + '/Scripts/Include/PlayerInfo.ts', ResolvePath(FRoot + '\scripts\include\playerInfo.ts'));
  AssertPath(FRoot + '/Scripts/Include/PlayerInfo.ts', ResolvePath(FRoot + '/SCRIPTS/INCLUDE/PLAYERINFO.TS'));
end;

procedure TTestTWXFiles.TestLeadingBackslashIsRoot;
begin
  SkipOnWindows;
  // twxc turns an absolute /x/y.ts argument into \x\y.ts
  AssertPath(FRoot + '/Scripts/Pack2.ts', ResolvePath(Win(FRoot) + '\SCRIPTS\pack2.TS'));
end;

procedure TTestTWXFiles.TestRelativeToCwd;
var
  Old: string;
begin
  SkipOnWindows;
  Old := GetCurrentDir;
  SetCurrentDir(FRoot);
  try
    AssertPath('Scripts/Include/PlayerInfo.ts', ResolvePath('scripts\include\playerinfo.ts'));
    AssertPath('Scripts', ResolvePath('SCRIPTS'));
  finally
    SetCurrentDir(Old);
  end;
end;

procedure TTestTWXFiles.TestExactMatchWins;
begin
  SkipOnWindows;
  if FCaseInsensitive then
  begin
    WriteLn('  SKIPPED: TWXFiles TestExactMatchWins: abc.ts, ABC.ts and Abc.ts are one file on a case-insensitive file system');
    Ignore('abc.ts, ABC.ts and Abc.ts are one file on a case-insensitive file system');
  end;
  MakeFile('Scripts/abc.ts', '1');
  MakeFile('Scripts/ABC.ts', '2');
  MakeFile('Scripts/Abc.ts', '3');
  AssertPath(FRoot + '/Scripts/Abc.ts', ResolvePath(FRoot + '\scripts\Abc.ts'));
  AssertPath(FRoot + '/Scripts/abc.ts', ResolvePath(FRoot + '\scripts\abc.ts'));
  // no exact match: the byte-wise smallest case-insensitive match
  AssertPath(FRoot + '/Scripts/ABC.ts', ResolvePath(FRoot + '\scripts\aBc.ts'));
end;

procedure TTestTWXFiles.TestMissingSegmentKeptAsGiven;
begin
  SkipOnWindows;
  AssertPath(FRoot + '/Scripts/NoSuch/Dir/File.TS', ResolvePath(FRoot + '\scripts\NoSuch\Dir\File.TS'));
  AssertPath(FRoot + '/Scripts/Include/Missing.ts', ResolvePath(FRoot + '\SCRIPTS\include\Missing.ts'));
end;

procedure TTestTWXFiles.TestDotSegmentsAndSeparators;
begin
  SkipOnWindows;
  // '.' and '..' are collapsed lexically, as Windows does (oracle probes out/probes dots, 2026-11-29)
  AssertPath(FRoot + '/Scripts/Pack2.ts', ResolvePath(FRoot + '\scripts\.\include\..\pack2.ts'));
  AssertPath(FRoot + '/Scripts/Include/PlayerInfo.ts', ResolvePath(FRoot + '\\scripts//include\playerinfo.ts'));
  AssertPath(FRoot + '/Scripts/', ResolvePath(FRoot + '\scripts\'));
  AssertPath('', ResolvePath(''));
  AssertPath('/', ResolvePath('\'));
end;

procedure TTestTWXFiles.TestCreatePathKeepsFinalComponent;
begin
  SkipOnWindows;
  AssertPath(FRoot + '/Scripts/Include/NEW.cts', ResolveCreatePath(FRoot + '\scripts\include\NEW.cts'));
  // final component kept as given even when a case variant exists
  AssertPath(FRoot + '/Scripts/PACK2.ts', ResolveCreatePath(FRoot + '\scripts\PACK2.ts'));
  AssertPath('plain.cts', ResolveCreatePath('plain.cts'));
end;

procedure TTestTWXFiles.TestFileExists;
begin
  AssertTrue(TWXFiles.FileExists(FRoot + '\scripts\include\PLAYERINFO.ts'));
  AssertFalse('directory is not a file', TWXFiles.FileExists(FRoot + '\scripts\include'));
  AssertFalse(TWXFiles.FileExists(FRoot + '\scripts\include\nope.ts'));
end;

function ReadFileText(const RealPath: string): string;
var
  F: TFileStream;
begin
  F := TFileStream.Create(RealPath, fmOpenRead);
  try
    SetLength(Result, F.Size);
    if (F.Size > 0) then
      F.ReadBuffer(Result[1], F.Size);
  finally
    F.Free;
  end;
end;

procedure TTestTWXFiles.TestRenameLikeMoveFile;
begin
  // Delphi RenameFile is MoveFile: an existing destination makes it fail (rename(2) would replace it)
  MakeFile('ren/a.txt', 'A');
  MakeFile('ren/b.txt', 'B');
  AssertFalse('onto an existing file', TWXFiles.RenameFile(FRoot + '\ren\a.txt', FRoot + '\ren\B.TXT'));
  AssertEquals('destination kept', 'B', ReadFileText(FRoot + '/ren/b.txt'));
  AssertTrue('source kept', SysUtils.FileExists(FRoot + '/ren/a.txt'));
  AssertTrue('to a new name', TWXFiles.RenameFile(FRoot + '\ren\A.TXT', FRoot + '\ren\c.txt'));
  AssertEquals('renamed', 'A', ReadFileText(FRoot + '/ren/c.txt'));
  AssertFalse('missing source', TWXFiles.RenameFile(FRoot + '\ren\nope.txt', FRoot + '\ren\d.txt'));
{$IFNDEF MSWINDOWS}
  if not FCaseInsensitive then
  begin
    // the same file under another case: renamed to the new case, as MoveFile does
    AssertTrue('case change', TWXFiles.RenameFile(FRoot + '\ren\c.txt', FRoot + '\ren\C.txt'));
    AssertTrue('new case on disk', SysUtils.FileExists(FRoot + '/ren/C.txt'));
    AssertFalse('old case gone', SysUtils.FileExists(FRoot + '/ren/c.txt'));
  end;
{$ENDIF}
end;

procedure TTestTWXFiles.TestSetStringsTextDelphi;
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    SetStringsText(L, 'a'#13'b'#10'c'#13#10'd');
    AssertEquals(4, L.Count);
    AssertEquals('a', L[0]); AssertEquals('b', L[1]); AssertEquals('c', L[2]); AssertEquals('d', L[3]);

    SetStringsText(L, 'one'#13#10'two'#13#10);
    AssertEquals('trailing CRLF adds no line', 2, L.Count);

    SetStringsText(L, #13#13'x');
    AssertEquals(3, L.Count);
    AssertEquals('', L[0]); AssertEquals('', L[1]); AssertEquals('x', L[2]);

    SetStringsText(L, 'before'#0'after'#13#10'more');
    AssertEquals('a NUL ends the text', 1, L.Count);
    AssertEquals('before', L[0]);

    SetStringsText(L, '');
    AssertEquals(0, L.Count);
  finally
    L.Free;
  end;
end;

procedure TTestTWXFiles.TestLoadTextFileRawBytes;
var
  L: TStringList;
  Raw: string;
  I: Integer;
begin
  // UTF-8 BOM, CP437 box/line bytes, every byte 0x80..0xFF: all kept as raw bytes
  Raw := #$EF#$BB#$BF'echo "'#$B3#$C4#$DA'"'#13#10;
  for I := $80 to $FF do
    Raw := Raw + Char(I);
  Raw := Raw + #13#10;
  MakeFile('Scripts/HighBit.ts', Raw);

  L := TStringList.Create;
  try
    LoadTextFile(L, FRoot + '\scripts\HIGHBIT.TS');
    AssertEquals(2, L.Count);
    AssertEquals(#$EF#$BB#$BF'echo "'#$B3#$C4#$DA'"', L[0]);
    AssertEquals(128, Length(L[1]));
    for I := $80 to $FF do
      AssertEquals(I, Ord(L[1][I - $7F]));
  finally
    L.Free;
  end;
end;

function OpenMsg(const FileName: string): string;
var
  L: TStringList;
begin
  Result := '';
  L := TStringList.Create;
  try
    try
      LoadTextFile(L, FileName);
    except
      on E: Exception do
        Result := E.ClassName + ': ' + E.Message;
    end;
  finally
    L.Free;
  end;
end;

procedure TTestTWXFiles.TestErrorTextsAsWindows;
var
  L: TStringList;
  Msg, P: string;
  F: File;
begin
  // the oracle: `Script compilation error: Cannot open file "C:\TWX27\NoSuchScript_xyz". File not found`
  P := ResolvePath(FRoot + '\NoSuchScript_xyz');
  AssertEquals('EFOpenError: Cannot open file "' + ExpandFileName(P) + '". File not found', OpenMsg(P));
  P := ResolvePath(FRoot + '\nodir\x.ts');
  AssertEquals('EFOpenError: Cannot open file "' + ExpandFileName(P) + '". Path not found', OpenMsg(P));
  // a directory: CreateFile fails with ERROR_ACCESS_DENIED
  P := ResolvePath(FRoot + '\scripts');
  AssertEquals('EFOpenError: Cannot open file "' + ExpandFileName(P) + '". Access denied', OpenMsg(P));
  // TStrings.SaveToFile into a missing directory
  L := TStringList.Create;
  try
    L.Add('x');
    Msg := '';
    P := ResolvePath(FRoot + '\nodir\out.txt');
    try
      SaveTextFile(L, P);
    except
      on E: EFCreateError do
        Msg := E.Message;
    end;
    AssertEquals('Cannot create file "' + P + '". Path not found', Msg);
  finally
    L.Free;
  end;
  // EInOutError ({$I+} Reset of a missing file): Delphi's InOutError text
  Msg := '';
  AssignFile(F, ResolvePath(FRoot + '\missing.bin'));
  try
    {$I+}
    Reset(F, 1);
    CloseFile(F);
  except
    on E: EInOutError do
      Msg := E.Message;
  end;
  AssertEquals('File not found', Msg);
  AssertEquals('Delphi''s SAccessDenied', 'File access denied', EInOutErrorText(5));
  AssertEquals('Delphi''s SEndOfFile', 'Read beyond end of file', EInOutErrorText(100));
  AssertEquals('File not found', WinErrorMessage(2));
  AssertEquals('Path not found', WinErrorMessage(3));
  AssertEquals('Too many open files', WinErrorMessage(4));
  AssertEquals('Access denied', WinErrorMessage(5));
  AssertEquals('Sharing violation', WinErrorMessage(32));
  AssertEquals('Disk full', WinErrorMessage(112));
end;

procedure TTestTWXFiles.TestFindOrderAsNtfs;
var
  SR: TSearchRec;
  Got, Want: string;
  Names: array of string;
  I: Integer;
begin
  SkipOnWindows;
  ForceDirectories(FRoot + '/order/Include');
  // the names of a probe the oracle listed (`$ s d`, out/split/probe in the Phase 2 follow-up)
  Names := ['b.ts', 'A.ts', '_x.ts', '-y', '1z', 'ck_a', '.hid', 'zz', #$C3#$A9, 'f', 'Zed.cts', 'a~',
    '!e', '#h', 'a-b', 'a.b', 'aB', 'ab', 'a_b', '[k', '^c', '`g', '{b', '~t', 'Z0', 'z1', 'Probe Dir', #$C3#$84];
  for I := 0 to High(Names) do
    if FCaseInsensitive and (Names[I] = 'ab') then
      Continue // the same file as 'aB' on a case-insensitive file system (macOS)
    else
      MakeFile('order/' + Names[I], 'x');
  Got := '';
  if (TWXFiles.FindFirst(FRoot + '\order\*.*', faAnyFile, SR) = 0) then
    repeat
      Got := Got + SR.Name + '|';
    until (TWXFiles.FindNext(SR) <> 0);
  TWXFiles.FindClose(SR);
  // the oracle's order (Wine; NTFS's upcase-table order): punctuation, digits, letters without
  // case, then [ ^ _ ` { ~ and Latin-1 letters by their upper case; the UTF-8 names come back as the
  // ANSI API shows them (cp1252)
  Want := '.|..|!e|#h|-y|.hid|1z|a-b|a.b|A.ts|aB|ab|a_b|a~|b.ts|ck_a|f|Include|Probe Dir|Z0|z1|Zed.cts|zz|'
    + '[k|^c|_x.ts|`g|{b|~t|' + #$C4 + '|' + #$E9 + '|';
  if FCaseInsensitive then
    Want := StringReplace(Want, 'aB|ab|', 'aB|', []); // one file there, see above
  AssertEquals(Want, Got);
  // no directories asked for: no dot entries; the mask still applies
  Got := '';
  if (TWXFiles.FindFirst(FRoot + '\order\*.ts', faAnyFile and not faDirectory, SR) = 0) then
    repeat
      Got := Got + SR.Name + '|';
    until (TWXFiles.FindNext(SR) <> 0);
  TWXFiles.FindClose(SR);
  AssertEquals('A.ts|b.ts|_x.ts|', Got);
  AssertEquals(-1, TWXFiles.FindFirst(FRoot + '\order\*.none', faAnyFile, SR));
end;

// try to create a file whose name is not valid UTF-8; FALSE when the file system refuses (macOS)
function CreateRaw(const Path: string): Boolean;
var
  H: THandle;
begin
  H := FileCreate(Path);
  Result := (H <> THandle(-1));
  if Result then
    FileClose(H);
end;

// is a directory entry named exactly Name (raw bytes) in Dir
function RawNameListed(const Dir, Name: string): Boolean;
var
  SR: TSearchRec;
begin
  Result := FALSE;
  if (SysUtils.FindFirst(Dir + '/*', faAnyFile, SR) = 0) then
  begin
    repeat
      if (SR.Name = Name) then
        Result := TRUE;
    until (SysUtils.FindNext(SR) <> 0);
    SysUtils.FindClose(SR);
  end;
end;

// the names TWXFiles.FindFirst lists for a logical mask, each followed by '|'
function ListNames(const Mask: string; Attr: Integer): string;
var
  SR: TSearchRec;
begin
  Result := '';
  if (TWXFiles.FindFirst(Mask, Attr, SR) = 0) then
  begin
    repeat
      Result := Result + SR.Name + '|';
    until (TWXFiles.FindNext(SR) <> 0);
    TWXFiles.FindClose(SR);
  end;
end;

// the oracle's behaviour under Wine (tests/traps/README.md "File names"): cp1252 logical names find the
// UTF-8 names on disk, case-insensitively; new names are created in UTF-8
procedure TTestTWXFiles.TestHighBitNamesLikeWindowsAnsi;
var
  D: string;
begin
  SkipOnWindows;
  D := FRoot + '/hb';
  MakeFile('hb/caf' + #$C3#$A9 + '.txt', 'e');            // cafe-acute.txt
  MakeFile('hb/CAF' + #$C3#$89 + '2.txt', 'E');           // CAFE-ACUTE2.txt
  MakeFile('hb/' + #$C3#$BF + 'es.txt', 'y');             // y-diaeresis
  MakeFile('hb/' + #$E2#$82#$AC + 'uro.txt', 'euro');     // euro sign (cp1252 0x80)
  MakeFile('hb/x' + #$C2#$81 + '.txt', 'hole');           // U+0081 (cp1252 0x81, a hole)
  MakeFile('hb/' + #$C5#$A1 + '.txt', 's');               // s-caron (cp1252 0x9A)
{$IFNDEF DARWIN}
  MakeFile('hb/raw' + #$E9 + '.txt', 'raw');              // a raw cp1252 name (not UTF-8)
{$ELSE}
  // APFS refuses a name that is not valid UTF-8 (EILSEQ, "Illegal byte sequence"): none exists there
  AssertTrue('APFS refuses a raw cp1252 name', not CreateRaw(D + '/raw' + #$E9 + '.txt'));
{$ENDIF}
  MakeFile('hb/' + #$D0#$B6 + 'uk.txt', 'zhe');           // Cyrillic zhe: not in cp1252
  MakeFile('hb/nfde' + #$CC#$81 + '.txt', 'nfd');         // decomposed e-acute (macOS style)
  AssertPath(D + '/caf' + #$C3#$A9 + '.txt', ResolvePath(FRoot + '\hb\caf' + #$E9 + '.txt'));
  AssertPath(D + '/caf' + #$C3#$A9 + '.txt', ResolvePath(FRoot + '\HB\CAF' + #$C9 + '.TXT'));
  AssertPath(D + '/CAF' + #$C3#$89 + '2.txt', ResolvePath(FRoot + '\hb\caf' + #$E9 + '2.txt'));
  AssertPath(D + '/' + #$C3#$BF + 'es.txt', ResolvePath(FRoot + '\hb\' + #$9F + 'ES.txt')); // 0x9F: upper of 0xFF
  AssertPath(D + '/' + #$E2#$82#$AC + 'uro.txt', ResolvePath(FRoot + '\hb\' + #$80 + 'uro.txt'));
  AssertPath(D + '/x' + #$C2#$81 + '.txt', ResolvePath(FRoot + '\hb\x' + #$81 + '.txt'));
  AssertPath(D + '/' + #$C5#$A1 + '.txt', ResolvePath(FRoot + '\hb\' + #$8A + '.txt'));    // S-caron finds s-caron
  AssertTrue(TWXFiles.FileExists(FRoot + '\hb\caf' + #$E9 + '.txt'));
{$IFNDEF DARWIN}
  // exact bytes first: the raw cp1252 name is found by its own bytes (the oracle cannot see it)
  AssertPath(D + '/raw' + #$E9 + '.txt', ResolvePath(FRoot + '\hb\raw' + #$E9 + '.txt'));
{$ELSE}
  // macOS (README, "macOS"): no raw cp1252 name can exist, and the port never creates one: the name
  // for a new file is the UTF-8 transcoding, and nothing of that name is found as a raw byte
  AssertEquals(D + '/raw' + #$C3#$A9 + '.txt', ResolveCreatePath(FRoot + '\hb\raw' + #$E9 + '.txt'));
  AssertFalse(TWXFiles.FileExists(FRoot + '\hb\raw' + #$E9 + '.txt'));
  AssertFalse('no raw name was created', RawNameListed(D, 'raw' + #$E9 + '.txt'));
{$ENDIF}
  // a character outside cp1252 is '?' to the ANSI API, and '?' finds nothing (oracle: fileExists 0)
  AssertFalse(TWXFiles.FileExists(FRoot + '\hb\?uk.txt'));
  // decomposed accents: composed only where FileNameNFD (macOS); Linux keeps the oracle's "not found"
  FileNameNFD := FALSE;
  try
{$IFNDEF DARWIN}
    AssertFalse('NFD off', TWXFiles.FileExists(FRoot + '\hb\nfd' + #$E9 + '.txt'));
{$ELSE}
    // APFS looks names up normalisation-insensitively: the OS finds the decomposed file by the
    // composed name the port builds, whatever the flag says
    AssertTrue('NFD off, found by the OS', TWXFiles.FileExists(FRoot + '\hb\nfd' + #$E9 + '.txt'));
{$ENDIF}
    FileNameNFD := TRUE;
    AssertTrue('NFD on', TWXFiles.FileExists(FRoot + '\hb\nfd' + #$E9 + '.txt'));
    // the decomposed name lists as the one cp1252 byte (README: macOS, a file made in Finder)
    AssertEquals('listed composed', 'nfd' + #$E9 + '.txt|', ListNames(FRoot + '\hb\nfd*', faAnyFile));
  finally
    FileNameNFD := {$IFDEF DARWIN}TRUE{$ELSE}FALSE{$ENDIF};
  end;
  // new names: UTF-8 on disk (oracle: write "new\xE9.txt" creates the UTF-8 name, \x81 gives U+0081)
  AssertEquals(D + '/new' + #$C3#$A9 + '.txt', ResolvePath(FRoot + '\hb\new' + #$E9 + '.txt'));
  AssertEquals(D + '/d' + #$C3#$A9 + '/x' + #$E2#$82#$AC + '.txt', ResolvePath(FRoot + '\hb\d' + #$E9 + '\x' + #$80 + '.txt'));
  AssertEquals(D + '/n' + #$C2#$81 + #$C5#$A1, ResolvePath(FRoot + '\hb\n' + #$81 + #$9A));
  AssertEquals(D + '/new' + #$C3#$A9 + '.cts', ResolveCreatePath(FRoot + '\hb\new' + #$E9 + '.cts'));
  AssertEquals('new' + #$C3#$A9 + '.cts', ResolveCreatePath('new' + #$E9 + '.cts'));
  // a segment that is valid UTF-8 already (a native name, e.g. from the command line) is kept
  AssertEquals(D + '/new' + #$C3#$A9 + 'x', ResolvePath(FRoot + '\hb\new' + #$C3#$A9 + 'x'));
  AssertEquals('names', 'caf' + #$C3#$A9, NativeFileName('caf' + #$E9));
  // a file the port creates for "write caf\xE9.txt" has the UTF-8 name on disk: the OS finds it by
  // that name (macOS: composed or decomposed), and the logical cp1252 name finds it again
  MakeFile('hb/made' + #$C3#$A9 + '.txt', 'm'); // as the port's write would, at ResolveCreatePath's name
  AssertEquals(D + '/made' + #$C3#$A9 + '.txt', ResolveCreatePath(FRoot + '\hb\made' + #$E9 + '.txt'));
  AssertTrue('the OS finds the UTF-8 name', SysUtils.FileExists(D + '/made' + #$C3#$A9 + '.txt'));
  AssertTrue(TWXFiles.FileExists(FRoot + '\hb\MADE' + #$C9 + '.TXT'));
{$IFDEF DARWIN}
  AssertTrue('the OS finds the decomposed spelling', SysUtils.FileExists(D + '/made' + 'e' + #$CC#$81 + '.txt'));
{$ENDIF}
end;

procedure TTestTWXFiles.TestHighBitListing;
var
  SR: TSearchRec;
  Got: string;
  Rep: Boolean;
begin
  SkipOnWindows;
  ForceDirectories(FRoot + '/hl/d' + #$C3#$A9 + '/sub');
  ForceDirectories(FRoot + '/hl/d' + #$E2#$82#$AC);
  ForceDirectories(FRoot + '/hl/d' + #$D0#$B6);
  ForceDirectories(FRoot + '/hl/d' + #$C3#$BF);
  ForceDirectories(FRoot + '/hl/d' + #$C2#$81);
{$IFNDEF DARWIN}
  ForceDirectories(FRoot + '/hl/draw' + #$E9);
{$ENDIF}
  Got := '';
  if (TWXFiles.FindFirst(FRoot + '\hl\*', faDirectory, SR) = 0) then
    repeat
      Got := Got + SR.Name + '|';
    until (TWXFiles.FindNext(SR) <> 0);
  TWXFiles.FindClose(SR);
  // in the NTFS order of the Unicode names, as cp1252 bytes, '?' for zhe; draw\xE9 (not UTF-8) keeps
  // its bytes here (the oracle shows it as '?' and cannot open it: README)
  // (the oracle's getDirList order: draw?, d\x81, d\xE9, d\xFF, d?, d\x80)
{$IFNDEF DARWIN}
  AssertEquals('.|..|draw' + #$E9 + '|d' + #$81 + '|d' + #$E9 + '|d' + #$FF + '|d?|d' + #$80 + '|', Got);
{$ELSE}
  // no draw\xE9 on macOS: APFS cannot hold a name that is not UTF-8
  AssertEquals('.|..|d' + #$81 + '|d' + #$E9 + '|d' + #$FF + '|d?|d' + #$80 + '|', Got);
{$ENDIF}
  // masks with high-bit bytes, case-insensitive (oracle: "d\xE9*" and "D\xC9*" both list d\xE9)
  AssertEquals(0, TWXFiles.FindFirst(FRoot + '\hl\D' + #$C9 + '*', faDirectory, SR));
  AssertEquals('d' + #$E9, SR.Name);
  TWXFiles.FindClose(SR);
  // a listed name opens again (getDirList then fileExists in the oracle), except the '?' one
  AssertTrue(DirectoryExists(ResolvePath(FRoot + '\hl\d' + #$E9 + '\sub')));
  AssertFalse(DirectoryExists(ResolvePath(FRoot + '\hl\d?')));
  AssertEquals('d?', AnsiFileName('d' + #$D0#$B6, Rep));
  AssertFalse(Rep);
  AssertEquals('d' + #$E9, AnsiFileName('d' + #$C3#$A9, Rep));
  AssertTrue(Rep);
end;

procedure TTestTWXFiles.TestLoadTextFileMissing;
var
  L: TStringList;
  Msg: string;
begin
  L := TStringList.Create;
  try
    Msg := '';
    try
      LoadTextFile(L, FRoot + '\scripts\missing.ts');
    except
      on E: EFOpenError do
        Msg := E.Message;
    end;
    // Delphi 2007 EFOpenError text: 'Cannot open file "<expanded path>". <OS error text>'
{$IFDEF MSWINDOWS}
    // ExpandFileName turns '/' into '\' and the path keeps the case given
    AssertEquals(1, Pos(LowerCase('Cannot open file "' + ExpandFileName(FRoot + '\scripts\missing.ts') + '". '), LowerCase(Msg)));
{$ELSE}
    if FCaseInsensitive then
      AssertEquals(1, Pos(LowerCase('Cannot open file "' + FRoot + '/Scripts/missing.ts". '), LowerCase(Msg)))
    else
      AssertEquals(1, Pos('Cannot open file "' + FRoot + '/Scripts/missing.ts". ', Msg));
{$ENDIF}
    AssertTrue('OS error text follows', Length(Msg) > Length(FRoot) + 40);
  finally
    L.Free;
  end;
end;

// Reads as GetPrivateProfileString under the oracle (Wine) returns them (oracle probes ini_bytes and
// ini_special, 2026-11-29): only blanks, #9..#13 and ^Z are trimmed; one pair of matching quotes goes;
// Delphi's 2048-byte buffer cuts a value to 2047 bytes; the first duplicate key and section win.
procedure TTestTWXFiles.TestIniReadsAsProfileApi;
var
  Ini: TIniFile;
  L: TStringList;
  X: string;
begin
  X := StringOfChar('x', 3000);
  MakeFile('t.cfg', 'top=1'#13#10 +
    '[Variables]'#13#10 +
    '$A='#27'[0m'#27'[34m'#13#10 +
    '$B='#1'ctrl'#2#13#10 +
    '$C='#28'fs'#31#13#10 +
    '$D=  '#9'x '#26#11#12#13#10 +
    '$Q1=''abc'''#13#10 + '$Q2="abc"'#13#10 + '$Q3=''abc"'#13#10 + '$Q4='''#13#10 + '$Q5='''''#13#10 +
    '$Q6=''a''b'''#13#10 + '$Q8="''abc''"'#13#10 +
    '$L1=' + X + #13#10 +
    '$L2=''' + Copy(X, 1, 2047) + ''''#13#10 +
    '$L3=''' + Copy(X, 1, 2048) + ''''#13#10 +
    '$L4=''' + Copy(X, 1, 2046) + ''''#13#10 +
    '  $W1   =   spaced value   '#13#10 +
    ';$C1=comment'#13#10 +
    '$N1'#13#10 +
    '$D1=first'#13#10 + '$D1=second'#13#10 +
    '[Other]'#13#10 + 'k=v'#13#10 +
    '[Variables]'#13#10 + '$S2=dupsec'#13#10);
  Ini := TIniFile.Create(FRoot + '/t.cfg');
  L := TStringList.Create;
  try
    AssertEquals(#27'[0m'#27'[34m', Ini.ReadString('Variables', '$A', '0'));
    AssertEquals(#1'ctrl'#2, Ini.ReadString('Variables', '$B', '0'));
    AssertEquals(#28'fs'#31, Ini.ReadString('Variables', '$C', '0'));
    AssertEquals('x', Ini.ReadString('Variables', '$D', '0'));
    AssertEquals('abc', Ini.ReadString('Variables', '$Q1', '0'));
    AssertEquals('abc', Ini.ReadString('Variables', '$Q2', '0'));
    AssertEquals('''abc"', Ini.ReadString('Variables', '$Q3', '0'));
    AssertEquals('''', Ini.ReadString('Variables', '$Q4', '0'));
    AssertEquals('', Ini.ReadString('Variables', '$Q5', '0'));
    AssertEquals('a''b', Ini.ReadString('Variables', '$Q6', '0'));
    AssertEquals('''abc''', Ini.ReadString('Variables', '$Q8', '0'));
    AssertEquals(2047, Length(Ini.ReadString('Variables', '$L1', '0')));
    AssertEquals(2046, Length(Ini.ReadString('Variables', '$L2', '0'))); // the cut drops the closing quote's slot
    AssertEquals(2047, Length(Ini.ReadString('Variables', '$L3', '0')));
    AssertEquals(Copy(X, 1, 2046), Ini.ReadString('Variables', '$L4', '0'));
    AssertEquals('spaced value', Ini.ReadString(' Variables ', ' $W1 ', '0'));
    AssertEquals('0', Ini.ReadString('Variables', '$C1', '0'));
    AssertEquals('0', Ini.ReadString('Variables', '$N1', '0'));
    AssertEquals('first', Ini.ReadString('variables', '$d1', '0'));
    AssertEquals('0', Ini.ReadString('Variables', '$S2', '0'));
    AssertEquals('dflt', Ini.ReadString('Variables', '$missing', 'dflt  '));
    Ini.ReadSections(L);
    AssertEquals('Variables|Other|Variables|', StringReplace(L.Text, LineEnding, '|', [rfReplaceAll]));
    Ini.ReadSection('Other', L);
    AssertEquals('k|', StringReplace(L.Text, LineEnding, '|', [rfReplaceAll]));
    Ini.ReadSection('Variables', L);
    AssertEquals(18, L.Count); // no ';' comment, no line without '=', duplicates kept
    AssertEquals('$W1', L[15]);
    AssertEquals('$D1', L[17]);
  finally
    L.Free;
    Ini.Free;
  end;
end;

function FileBytes(const Path: string): string;
var
  F: TFileStream;
begin
  F := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Result, F.Size);
    if (F.Size > 0) then
      F.ReadBuffer(Result[1], F.Size);
  finally
    F.Free;
  end;
end;

// The profile API works on C strings (oracle probe ini_special, 2026-11-29): saveVar of 'a'#0'b' writes
// 'a', a #0 in a value or key name in the file ends it, and the next write leaves the file that way.
procedure TTestTWXFiles.TestIniNulEndsNamesAndValues;
var
  Ini: TIniFile;
begin
  MakeFile('n.cfg', '[Variables]'#13#10'$NUL3=a'#0'b'#13#10'$N'#0'UL4=c'#13#10);
  Ini := TIniFile.Create(FRoot + '/n.cfg');
  try
    AssertEquals('a', Ini.ReadString('Variables', '$NUL3', '0'));
    AssertEquals('c', Ini.ReadString('Variables', '$N', '0'));
    AssertEquals('0', Ini.ReadString('Variables', '$NUL4', '0'));
    Ini.WriteString('Variables', '$W', 'a'#0'b');
    Ini.WriteString('Variables', '$W2', #0'b');
    AssertEquals('[Variables]'#13#10'$NUL3=a'#13#10'$N=c'#13#10'$W=a'#13#10'$W2='#13#10, FileBytes(FRoot + '/n.cfg'));
    AssertEquals('a', Ini.ReadString('Variables', '$W', '0'));
    AssertEquals('', Ini.ReadString('Variables', '$W2', '0'));
  finally
    Ini.Free;
  end;
end;

// Blanks inside the brackets are not part of a section name (oracle probe ini_special, 2026-11-29: a
// later write saved '[ Variables ]' as '[Variables]', and its keys were then the second such section's)
procedure TTestTWXFiles.TestIniSectionNamesTrimmed;
var
  Ini: TIniFile;
  L: TStringList;
begin
  MakeFile('s.cfg', '[ Bots ]'#13#10'$A=1'#13#10'[Variables]'#13#10'$X=1'#13#10'[ Variables ]'#13#10'$S3=x'#13#10);
  Ini := TIniFile.Create(FRoot + '/s.cfg');
  L := TStringList.Create;
  try
    AssertEquals('1', Ini.ReadString('Bots', '$A', '0'));
    AssertEquals('0', Ini.ReadString('Variables', '$S3', '0'));
    Ini.ReadSections(L);
    AssertEquals('Bots|Variables|Variables|', StringReplace(L.Text, LineEnding, '|', [rfReplaceAll]));
    Ini.WriteString('Bots', '$B', '2');
    AssertEquals('[Bots]'#13#10'$A=1'#13#10'$B=2'#13#10'[Variables]'#13#10'$X=1'#13#10'[Variables]'#13#10'$S3=x'#13#10,
      FileBytes(FRoot + '/s.cfg'));
  finally
    L.Free;
    Ini.Free;
  end;
end;

// A CR on its own ends a line, also in a file that has LFs (oracle probe ini_special, 2026-11-29: saveVar
// of 'a'#13'$KVX_CRY=ww' and then loadVar of $KVX_CRY gave 'ww', and the first key 'a')
procedure TTestTWXFiles.TestIniLoneCREndsLine;
var
  Ini: TIniFile;
begin
  MakeFile('c.cfg', '[Variables]'#13#10'$CR=a'#13'$CRY=ww'#13#10'$LF=b'#10'$LFX=yy'#13#10);
  Ini := TIniFile.Create(FRoot + '/c.cfg');
  try
    AssertEquals('a', Ini.ReadString('Variables', '$CR', '0'));
    AssertEquals('ww', Ini.ReadString('Variables', '$CRY', '0'));
    AssertEquals('b', Ini.ReadString('Variables', '$LF', '0'));
    AssertEquals('yy', Ini.ReadString('Variables', '$LFX', '0'));
    Ini.WriteString('Variables', '$Z', 'z');
    AssertEquals('[Variables]'#13#10'$CR=a'#13#10'$CRY=ww'#13#10'$LF=b'#13#10'$LFX=yy'#13#10'$Z=z'#13#10,
      FileBytes(FRoot + '/c.cfg'));
  finally
    Ini.Free;
  end;
end;

// Names with a control byte or one of < > " | ? * are refused as the oracle (Wine) refuses them (oracle
// probes out/probes/names, 2026-11-29): nothing is created, renamed or found; ':' is allowed. Windows
// refuses them itself (ResolvePath is the identity there), so this runs on every OS.
procedure TTestTWXFiles.TestRefusedNames;
const
  Bad: array[0..9] of string = ('a?b.txt', 'a*b.txt', 'a<b', 'a>b', 'a"b', 'a|b', 'a'#1'b', 'a'#9'b', 'a'#13'b', 'a'#31'b');
var
  I: Integer;
  P, Msg: string;
  F: TextFile;
  SR: TSearchRec;
  L: TStringList;
begin
  MakeFile('w/src.txt', 's');
  for I := Low(Bad) to High(Bad) do
  begin
    P := Win(FRoot) + '\w\' + Bad[I];
    AssignFile(F, ResolveCreatePath(P));
    {$I-}
    Rewrite(F);
    AssertTrue('create ' + IntToStr(I), IOResult <> 0);
    AssignFile(F, ResolvePath(P));
    Append(F);
    AssertTrue('append ' + IntToStr(I), IOResult <> 0);
    {$I+}
    AssertFalse('mkdir ' + IntToStr(I), CreateDir(ResolvePath(P)));
    AssertFalse('mkdir in ' + IntToStr(I), ForceDirectories(ResolvePath(P + '\x')));
    AssertFalse('rename ' + IntToStr(I), TWXFiles.RenameFile(Win(FRoot) + '\w\src.txt', P));
    AssertFalse('exists ' + IntToStr(I), TWXFiles.FileExists(P));
    AssertFalse('dir ' + IntToStr(I), DirectoryExists(ResolvePath(P)));
  end;
  // the directory holds only what it held
  AssertEquals(0, TWXFiles.FindFirst(Win(FRoot) + '\w\*', faAnyFile and not faDirectory, SR));
  AssertEquals('src.txt', SR.Name);
  AssertTrue(TWXFiles.FindNext(SR) <> 0);
  TWXFiles.FindClose(SR);
  // wildcards are still wildcards in a mask
  AssertEquals(0, TWXFiles.FindFirst(Win(FRoot) + '\w\s?c.*', faAnyFile, SR));
  TWXFiles.FindClose(SR);
  // the error text names the path as given and says why, as the oracle's Wine does
  L := TStringList.Create;
  try
    Msg := '';
    try
      LoadTextFile(L, Win(FRoot) + '\w\a?b.ts');
    except
      on E: EFOpenError do
        Msg := E.Message;
    end;
    AssertTrue(Msg, Pos('w' + PathDelim + 'a?b.ts". Invalid name', Msg) > 0);
  finally
    L.Free;
  end;
  // ':' is not refused (Wine creates 'a:b.txt')
{$IFDEF UNIX}
  AssertTrue(TWXFiles.RenameFile(Win(FRoot) + '\w\src.txt', Win(FRoot) + '\w\a:b.txt'));
  AssertTrue(TWXFiles.FileExists(Win(FRoot) + '\w\a:b.txt'));
{$ENDIF}
end;

// Windows' full-path rules as the oracle shows them (out/probes dots, 2026-11-29; fuzz finding
// write_dotdot_dir): '..' is lexical even through a missing directory, a directory segment loses one
// trailing dot, the last segment every trailing dot and space. Windows applies them itself.
procedure TTestTWXFiles.TestDosPathNormalization;
var
  Old: string;
begin
  MakeFile('w/sub/in3.txt', 'x');
  Old := GetCurrentDir;
  SetCurrentDir(FRoot + '/w/sub');
  try
    // the finding: with the current directory in w\sub, "w\..\w" is the directory w\sub\w
    AssertTrue(CreateDir(ResolvePath('w\..\w')));
    AssertTrue(DirectoryExists(FRoot + '/w/sub/w'));
    AssertTrue(TWXFiles.FileExists('x\..\in3.txt'));
    AssertTrue(TWXFiles.FileExists('..\..\w\sub\in3.txt'));
  finally
    // Windows keeps a current directory per drive: leave the temp one first (TestModules.RestoreCurrentDir)
    SetCurrentDir(GetTempDir(FALSE));
    SetCurrentDir(Old);
  end;
  AssertTrue(TWXFiles.FileExists(Win(FRoot) + '\w\nox\..\sub\in3.txt'));
  AssertTrue(TWXFiles.FileExists(Win(FRoot) + '\w\nox\nox2\..\..\sub\in3.txt'));
  AssertTrue(TWXFiles.FileExists(Win(FRoot) + '\w\a.\..\sub\in3.txt'));
  AssertTrue(TWXFiles.FileExists(Win(FRoot) + '\w\sub\.\in3.txt'));
  AssertTrue(DirectoryExists(ResolvePath(Win(FRoot) + '\w\sub.')));
  AssertTrue(DirectoryExists(ResolvePath(Win(FRoot) + '\w\sub ')));
  AssertTrue(DirectoryExists(ResolvePath(Win(FRoot) + '\w\sub. .')));
  AssertTrue(TWXFiles.FileExists(Win(FRoot) + '\w\sub.\in3.txt'));
  AssertFalse(TWXFiles.FileExists(Win(FRoot) + '\w\sub..\in3.txt'));
  AssertFalse(TWXFiles.FileExists(Win(FRoot) + '\w\sub \in3.txt'));
  AssertTrue(TWXFiles.FileExists(Win(FRoot) + '\w\sub\in3.txt...'));
  AssertTrue(TWXFiles.FileExists(Win(FRoot) + '\w\sub\in3.txt . '));
  // a new file or directory takes the name without them
  AssertTrue(CreateDir(ResolvePath(Win(FRoot) + '\w\nox\..\mk.')));
  AssertTrue(DirectoryExists(FRoot + '/w/mk'));
{$IFDEF UNIX} // Windows: ResolveCreatePath is the identity, the OS drops them
  AssertTrue(EndsStr('/w/t1', ResolveCreatePath(Win(FRoot) + '\w\t1. . ')));
  AssertTrue(EndsStr('/w/dd/f.txt', ResolveCreatePath(Win(FRoot) + '\w\dd.\f.txt')));
{$ENDIF}
  // "w\..." is the directory w itself
  AssertTrue(DirectoryExists(ResolvePath(Win(FRoot) + '\w\...')));
  AssertFalse(TWXFiles.FileExists(Win(FRoot) + '\w\...'));
end;

// getFileList masks against 'in3.txt' as the oracle matched them (out/probes dots d05, 2026-11-29)
procedure TTestTWXFiles.TestMasksAsFindFirstFile;
const
  Masks: array[0..14] of string = ('in3.txt.', '*.', 'in3.txt ', 'in<', 'in3>txt', 'in3"txt', 'in3.<', '<.txt',
    'i>3.txt', 'in3.t>', 'in3.txt>', '<', '*.*', 'in3.???', 'in3.t??x');
  Oracle: array[0..14] of Boolean = (TRUE, FALSE, TRUE, FALSE, FALSE, TRUE, TRUE, TRUE,
    TRUE, FALSE, TRUE, FALSE, TRUE, TRUE, FALSE);
var
  I: Integer;
begin
  for I := Low(Masks) to High(Masks) do
    AssertEquals(Masks[I], Oracle[I], MatchesMask('in3.txt', Masks[I]));
  // names without a dot
  AssertTrue(MatchesMask('abc', '*.'));
  AssertTrue(MatchesMask('abc', '*.*'));
  AssertTrue(MatchesMask('abc', '<'));
  AssertTrue(MatchesMask('abc', 'abc.'));
  AssertTrue(MatchesMask('ab', 'ab?'));
  AssertFalse(MatchesMask('ab', 'a?b'));
  AssertTrue(MatchesMask('a.b.txt', '*.txt'));
  // out/probes masks2: names noext, ab, a.b.txt
  AssertFalse(MatchesMask('a.b.txt', '*.'));
  AssertFalse(MatchesMask('a.b.txt', 'a*.'));
  AssertTrue(MatchesMask('ab', 'a*.'));
  AssertTrue(MatchesMask('a.b.txt', '*.?'));
  AssertTrue(MatchesMask('noext', '*.?'));
  AssertTrue(MatchesMask('ab', '???'));
  AssertTrue(MatchesMask('ab', 'ab.?'));
  AssertTrue(MatchesMask('ab', 'ab .'));
  AssertTrue(MatchesMask('ab', 'ab. '));
  AssertTrue(MatchesMask('a.b.txt', '*. '));
  AssertTrue(MatchesMask('a.b.txt', '*.b.*'));
  AssertFalse(MatchesMask('ab', 'a.*'));
end;

// DOS device names as the oracle (Wine) treats them (out/probes names, 2026-11-29): they exist but cannot
// be opened or created. Windows has the real devices (ResolvePath is the identity there).
procedure TTestTWXFiles.TestDeviceNames;
const
  Dev: array[0..8] of string = ('CON', 'aux', 'PRN', 'COM1', 'LPT9', 'Con.log', 'COM1.txt', 'CONIN$', 'conout$');
  Plain: array[0..4] of string = ('COM0', 'LPT0', 'CLOCK$', 'conx', 'xnul');
var
  I: Integer;
  P: string;
  F: TextFile;
begin
  SkipOnWindows;
  MakeFile('w/src.txt', 's');
  for I := Low(Dev) to High(Dev) do
  begin
    P := Win(FRoot) + '\w\' + Dev[I];
    AssertTrue('exists ' + Dev[I], TWXFiles.FileExists(P));
    AssignFile(F, ResolveCreatePath(P));
    {$I-}
    Rewrite(F);
    AssertTrue('create ' + Dev[I], IOResult <> 0);
    {$I+}
    AssertFalse('mkdir ' + Dev[I], CreateDir(ResolvePath(P)));
    AssertFalse('rename ' + Dev[I], TWXFiles.RenameFile(Win(FRoot) + '\w\src.txt', P));
  end;
  for I := Low(Plain) to High(Plain) do
  begin
    P := Win(FRoot) + '\w\' + Plain[I];
    AssertFalse('exists ' + Plain[I], TWXFiles.FileExists(P));
    AssertTrue('mkdir ' + Plain[I], CreateDir(ResolvePath(P)));
  end;
  // a device name as a directory is an ordinary (missing) directory
  AssertFalse(TWXFiles.FileExists(Win(FRoot) + '\w\con\f.txt'));
end;

// A native path as the logical name core works with (GUI file dialogs, the program directory)
procedure TTestTWXFiles.TestLogicalPath;
var
  L: string;
begin
  SkipOnWindows;
  L := LogicalPath('/tmp/prog/scripts/mybot.ts');
  AssertEquals('\tmp\prog\scripts\mybot.ts', L);
  // what core does with a script's name: the short name, and the bot loader's test
  AssertEquals('mybot.ts', ShortFilename(L));
  AssertTrue(Pos('scripts\', LowerCase(L)) > 0);
  AssertEquals('', LogicalPath(''));
  AssertEquals('\', LogicalPath('/'));
  AssertEquals('scripts\x.ts', LogicalPath('scripts/x.ts'));
  AssertEquals('\a\b\', LogicalPath('/a/b/'));
  AssertEquals('\a\\b', LogicalPath('/a//b'));
  AssertEquals('\a\My Scripts\x y.ts', LogicalPath('/a/My Scripts/x y.ts'));
  // a UTF-8 name is the cp1252 name the Windows ANSI API shows
  AssertEquals('\a\caf' + #$E9 + '\x' + #$80 + '.ts', LogicalPath('/a/caf' + #$C3#$A9 + '/x' + #$E2#$82#$AC + '.ts'));
  // a segment cp1252 cannot show stays as it is (it still resolves by its own bytes), the others are converted
  AssertEquals('\a\' + #$E4#$B8#$AD + '\caf' + #$E9 + '.ts', LogicalPath('/a/' + #$E4#$B8#$AD + '/caf' + #$C3#$A9 + '.ts'));
  // bytes that are not UTF-8 (a raw cp1252 name on disk) stay
  AssertEquals('\a\caf' + #$E9, LogicalPath('/a/caf' + #$E9));
end;

procedure TTestTWXFiles.TestLogicalPathRoundTrip;
const
  Names: array[0..3] of string = ('Scripts/Sub Dir/MyBot.ts', 'Scripts/caf' + #$C3#$A9 + '/x' + #$E2#$82#$AC + '.ts',
    'Scripts/' + #$E4#$B8#$AD + '/caf' + #$C3#$A9 + '.ts', 'Scripts/plain.ts');
var
  I: Integer;
  L: string;
begin
  SkipOnWindows;
  for I := Low(Names) to High(Names) do
  begin
    MakeFile(Names[I], 'x');
    L := LogicalPath(FRoot + '/' + Names[I]);
    AssertEquals('no native separator in ' + L, 0, Pos('/', L));
    AssertPath(FRoot + '/' + Names[I], ResolvePath(L));
    AssertTrue('exists ' + L, TWXFiles.FileExists(L));
    AssertEquals(L, LogicalPath(FRoot) + '\' + LogicalPath(Names[I]));
  end;
  // a file that is not there yet is created under the name that was given
  AssertPath(FRoot + '/Scripts/new' + #$C3#$A9 + '.txt', ResolveCreatePath(LogicalPath(FRoot + '/Scripts/new' + #$C3#$A9 + '.txt')));
end;

procedure TTestTWXFiles.TestLogicalPathIsIdentityOnWindows;
begin
{$IFDEF MSWINDOWS}
  AssertEquals('C:\TWX27\Scripts\x.ts', LogicalPath('C:\TWX27\Scripts\x.ts'));
  AssertEquals('C:/TWX27/Scripts\x.ts', LogicalPath('C:/TWX27/Scripts\x.ts'));
  AssertEquals('\\server\share\caf' + #$E9 + '.ts', LogicalPath('\\server\share\caf' + #$E9 + '.ts'));
{$ELSE}
  WriteLn('  SKIPPED: TWXFiles TestLogicalPathIsIdentityOnWindows: Windows only');
  Ignore('Windows only');
{$ENDIF}
end;

initialization
  Randomize;
  RegisterTest(TTestTWXFiles);
end.
