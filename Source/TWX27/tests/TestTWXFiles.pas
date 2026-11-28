{ Tests for core/TWXFiles: ResolvePath, ResolveCreatePath, FileExists, Delphi-2007 text loading. }
unit TestTWXFiles;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestTWXFiles = class(TTestCase)
  private
    FRoot: string; // real scratch dir, no trailing '/'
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
    procedure TestSetStringsTextDelphi;
    procedure TestLoadTextFileRawBytes;
    procedure TestLoadTextFileMissing;
  end;

implementation

uses
  TWXFiles;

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
  AssertEquals(FRoot + '/Scripts/Include/PlayerInfo.ts', ResolvePath(FRoot + '\scripts\include\playerInfo.ts'));
  AssertEquals(FRoot + '/Scripts/Include/PlayerInfo.ts', ResolvePath(FRoot + '/SCRIPTS/INCLUDE/PLAYERINFO.TS'));
end;

procedure TTestTWXFiles.TestLeadingBackslashIsRoot;
begin
  // twxc turns an absolute /x/y.ts argument into \x\y.ts
  AssertEquals(FRoot + '/Scripts/Pack2.ts', ResolvePath(Win(FRoot) + '\SCRIPTS\pack2.TS'));
end;

procedure TTestTWXFiles.TestRelativeToCwd;
var
  Old: string;
begin
  Old := GetCurrentDir;
  SetCurrentDir(FRoot);
  try
    AssertEquals('Scripts/Include/PlayerInfo.ts', ResolvePath('scripts\include\playerinfo.ts'));
    AssertEquals('Scripts', ResolvePath('SCRIPTS'));
  finally
    SetCurrentDir(Old);
  end;
end;

procedure TTestTWXFiles.TestExactMatchWins;
begin
  MakeFile('Scripts/abc.ts', '1');
  MakeFile('Scripts/ABC.ts', '2');
  MakeFile('Scripts/Abc.ts', '3');
  AssertEquals(FRoot + '/Scripts/Abc.ts', ResolvePath(FRoot + '\scripts\Abc.ts'));
  AssertEquals(FRoot + '/Scripts/abc.ts', ResolvePath(FRoot + '\scripts\abc.ts'));
  // no exact match: the byte-wise smallest case-insensitive match
  AssertEquals(FRoot + '/Scripts/ABC.ts', ResolvePath(FRoot + '\scripts\aBc.ts'));
end;

procedure TTestTWXFiles.TestMissingSegmentKeptAsGiven;
begin
  AssertEquals(FRoot + '/Scripts/NoSuch/Dir/File.TS', ResolvePath(FRoot + '\scripts\NoSuch\Dir\File.TS'));
  AssertEquals(FRoot + '/Scripts/Include/Missing.ts', ResolvePath(FRoot + '\SCRIPTS\include\Missing.ts'));
end;

procedure TTestTWXFiles.TestDotSegmentsAndSeparators;
begin
  AssertEquals(FRoot + '/Scripts/./Include/../Pack2.ts', ResolvePath(FRoot + '\scripts\.\include\..\pack2.ts'));
  AssertEquals(FRoot + '/Scripts/Include/PlayerInfo.ts', ResolvePath(FRoot + '\\scripts//include\playerinfo.ts'));
  AssertEquals(FRoot + '/Scripts/', ResolvePath(FRoot + '\scripts\'));
  AssertEquals('', ResolvePath(''));
  AssertEquals('/', ResolvePath('\'));
end;

procedure TTestTWXFiles.TestCreatePathKeepsFinalComponent;
begin
  AssertEquals(FRoot + '/Scripts/Include/NEW.cts', ResolveCreatePath(FRoot + '\scripts\include\NEW.cts'));
  // final component kept as given even when a case variant exists
  AssertEquals(FRoot + '/Scripts/PACK2.ts', ResolveCreatePath(FRoot + '\scripts\PACK2.ts'));
  AssertEquals('plain.cts', ResolveCreatePath('plain.cts'));
end;

procedure TTestTWXFiles.TestFileExists;
begin
  AssertTrue(TWXFiles.FileExists(FRoot + '\scripts\include\PLAYERINFO.ts'));
  AssertFalse('directory is not a file', TWXFiles.FileExists(FRoot + '\scripts\include'));
  AssertFalse(TWXFiles.FileExists(FRoot + '\scripts\include\nope.ts'));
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
    AssertEquals(1, Pos('Cannot open file "' + FRoot + '/Scripts/missing.ts". ', Msg));
    AssertTrue('OS error text follows', Length(Msg) > Length(FRoot) + 40);
  finally
    L.Free;
  end;
end;

initialization
  Randomize;
  RegisterTest(TTestTWXFiles);
end.
