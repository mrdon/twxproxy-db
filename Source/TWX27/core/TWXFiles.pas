{
TWXFiles: the file-access edge of the port.

Inside the program, paths stay the Windows-style logical names the original used ('scripts\',
'data\x.xdb', include names as typed in scripts). They are turned into real paths only here:

  ResolvePath(P)        '\' and '/' are separators; a leading separator is the file-system root;
                        every segment is matched case-insensitively against the real directory
                        (exact match first, else the byte-wise smallest case-insensitive match).
                        A segment with no match, and everything after it, is kept as given.
  ResolveCreatePath(P)  for files about to be created: resolves the directory part like
                        ResolvePath and keeps the final component exactly as given.

Case folding is ASCII only (A-Z/a-z). On Windows both return P unchanged: the OS already does
all of this.

Shadows (list TWXFiles after SysUtils/Classes in `uses`):
  FileExists            Windows semantics on the resolved path (false for directories).
  FindFirst/FindNext/   Windows FindFirstFile semantics for a logical mask such as
  FindClose             'data\*.xdb': the directory part is resolved like ResolvePath and the
                        name part ('*' and '?') matches case-insensitively (ASCII). Call them
                        qualified (TWXFiles.FindFirst) so the raw-API lint can tell them apart.

Text loading with Delphi 2007 semantics (the original is an ANSI build):
  LoadTextFile          TStrings.LoadFromFile: raw bytes, no BOM/encoding detection, no
                        transcoding; error text as Delphi's EFOpenError.
  SetStringsText        TStrings.SetTextStr: CR, LF and CRLF each end a line, a #0 ends the text.
  SaveTextFile          TStrings.SaveToFile on Windows: every line followed by CRLF, raw bytes,
                        fmCreate (an existing file of any case is overwritten).

Text files written with WriteLn, as on Windows (the original always writes CRLF):
  UseCRLF               after Append/Rewrite of a TextFile: WriteLn ends lines with CRLF. Nothing
                        else changes (the original's Append adds no line break before an
                        unterminated last line and does not cut at a ^Z; a pending I/O error still
                        skips the operation): tests/traps p_text.
  TIniFile              IniFiles.TIniFile that writes its file with CRLF line ends (Windows'
                        profile functions do); list TWXFiles after IniFiles in `uses`.
}
unit TWXFiles;

interface

uses
  SysUtils,
  Classes,
  IniFiles;

function ResolvePath(const Path: string): string;
function ResolveCreatePath(const Path: string): string;

function FileExists(const FileName: string): Boolean;

function FindFirst(const Path: string; Attr: LongInt; out Rslt: TSearchRec): LongInt;
function FindNext(var Rslt: TSearchRec): LongInt;
procedure FindClose(var F: TSearchRec);

// Windows CopyFile(Source, Dest, FailIfExists) on logical names (contents only)
function CopyFile(const Source, Dest: string; FailIfExists: Boolean): Boolean;

// Windows-style wildcard match ('*', '?'; '*.*' matches every name), ASCII case-insensitive
function MatchesMask(const Name, Mask: string): Boolean;

procedure SetStringsText(List: TStrings; const Value: string);
procedure LoadTextFile(List: TStrings; const FileName: string);
procedure SaveTextFile(List: TStrings; const FileName: string);

procedure UseCRLF(var F: Text);

type
  TIniFile = class(IniFiles.TIniFile)
  public
    procedure UpdateFile; override;
  end;

implementation

{$IFDEF UNIX}
uses
  BaseUnix;
{$ENDIF}

function IsSep(C: Char): Boolean; inline;
begin
  Result := (C = '\') or (C = '/');
end;

{$IFDEF UNIX}
function JoinPath(const Dir, Name: string): string;
begin
  if (Dir = '') then
    Result := Name
  else if (Dir[Length(Dir)] = '/') then
    Result := Dir + Name
  else
    Result := Dir + '/' + Name;
end;

function PathExists(const P: string): Boolean;
var
  Info: Stat;
begin
  Result := (P <> '') and (fpLStat(PChar(P), Info) = 0);
end;

// Case-insensitive (ASCII) lookup of Name in Dir. Returns '' when nothing matches.
function FindEntry(const Dir, Name: string): string;
var
  D: pDir;
  E: pDirent;
  Entry, UpName: string;
begin
  Result := '';
  if (Dir = '') then
    D := fpOpenDir(PChar('.'))
  else
    D := fpOpenDir(PChar(Dir));
  if (D = nil) then
    Exit;
  UpName := UpperCase(Name);
  try
    repeat
      E := fpReadDir(D^);
      if (E <> nil) then
      begin
        Entry := StrPas(PChar(@E^.d_name[0]));
        if (Entry <> '.') and (Entry <> '..') and (UpperCase(Entry) = UpName) then
          if (Result = '') or (Entry < Result) then
            Result := Entry;
      end;
    until (E = nil);
  finally
    fpCloseDir(D^);
  end;
end;
{$ENDIF}

function ResolvePath(const Path: string): string;
{$IFDEF UNIX}
var
  I, Start: Integer;
  Seg, Found: string;
  Missing: Boolean;
begin
  Result := '';
  if (Path = '') then
    Exit;

  I := 1;
  if IsSep(Path[1]) then
  begin
    Result := '/';
    while (I <= Length(Path)) and IsSep(Path[I]) do
      Inc(I);
  end;

  Missing := FALSE;
  while (I <= Length(Path)) do
  begin
    Start := I;
    while (I <= Length(Path)) and not IsSep(Path[I]) do
      Inc(I);
    Seg := Copy(Path, Start, I - Start);

    if Missing or (Seg = '.') or (Seg = '..') or PathExists(JoinPath(Result, Seg)) then
      Result := JoinPath(Result, Seg)
    else
    begin
      Found := FindEntry(Result, Seg);
      if (Found = '') then
      begin
        Missing := TRUE; // keep this and every later segment as given
        Result := JoinPath(Result, Seg);
      end
      else
        Result := JoinPath(Result, Found);
    end;

    // separators: collapse runs, keep a trailing one
    if (I <= Length(Path)) then
    begin
      while (I <= Length(Path)) and IsSep(Path[I]) do
        Inc(I);
      if (I > Length(Path)) then
        Result := Result + '/';
    end;
  end;
end;
{$ELSE}
begin
  Result := Path;
end;
{$ENDIF}

function ResolveCreatePath(const Path: string): string;
{$IFDEF UNIX}
var
  I: Integer;
begin
  I := Length(Path);
  while (I > 0) and not IsSep(Path[I]) do
    Dec(I);

  if (I = 0) then
    Result := Path // no directory part
  else
  begin
    Result := ResolvePath(Copy(Path, 1, I));
    Result := Result + Copy(Path, I + 1, Length(Path));
  end;
end;
{$ELSE}
begin
  Result := Path;
end;
{$ENDIF}

function FileExists(const FileName: string): Boolean;
begin
  // SysUtils.FileExists is false for directories on every target, as on Windows
  Result := SysUtils.FileExists(ResolvePath(FileName));
end;

function MatchesMask(const Name, Mask: string): Boolean;

  function Match(N, M: Integer): Boolean;
  begin
    while (M <= Length(Mask)) do
    begin
      if (Mask[M] = '*') then
      begin
        while (M <= Length(Mask)) and (Mask[M] = '*') do
          Inc(M);
        if (M > Length(Mask)) then
        begin
          Result := TRUE;
          Exit;
        end;
        while (N <= Length(Name) + 1) do
        begin
          if Match(N, M) then
          begin
            Result := TRUE;
            Exit;
          end;
          Inc(N);
        end;
        Result := FALSE;
        Exit;
      end
      else if (N > Length(Name)) then
      begin
        // FindFirstFile: a trailing '.' or '?' run may match nothing ('*.*' matches 'abc')
        Result := (Mask[M] = '.') and (Copy(Mask, M, 2) = '.*') and (M + 1 = Length(Mask));
        if not Result then
          Result := (Mask[M] = '?') and (Match(N, M + 1));
        Exit;
      end
      else if (Mask[M] = '?') or (UpCase(Mask[M]) = UpCase(Name[N])) then
      begin
        Inc(M);
        Inc(N);
      end
      else
      begin
        Result := FALSE;
        Exit;
      end;
    end;
    Result := (N > Length(Name));
  end;

begin
  Result := Match(1, 1);
end;

{$IFDEF UNIX}
type
  TFindState = class
    Handle: PtrUInt; // TSearchRec.FindHandle of the search it belongs to
    Mask: string;
  end;

var
  FindStates: TList; // open searches

function FindStateIndex(const Rslt: TSearchRec): Integer;
begin
  if (FindStates <> nil) then
    for Result := 0 to FindStates.Count - 1 do
      if (TFindState(FindStates[Result]).Handle = PtrUInt(Rslt.FindHandle)) then
        Exit;
  Result := -1;
end;
{$ENDIF}

function FindFirst(const Path: string; Attr: LongInt; out Rslt: TSearchRec): LongInt;
{$IFDEF UNIX}
var
  I: Integer;
  Dir, Mask: string;
  State: TFindState;
begin
  I := Length(Path);
  while (I > 0) and not IsSep(Path[I]) do
    Dec(I);
  if (I = 0) then
    Dir := ''
  else
    Dir := ResolvePath(Copy(Path, 1, I));
  if (Dir <> '') and (Dir[Length(Dir)] <> '/') then
    Dir := Dir + '/';
  Mask := Copy(Path, I + 1, Length(Path));

  Result := SysUtils.FindFirst(Dir + '*', Attr, Rslt);
  while (Result = 0) and not MatchesMask(Rslt.Name, Mask) do
    Result := SysUtils.FindNext(Rslt);

  if (Result = 0) then
  begin
    State := TFindState.Create;
    State.Handle := PtrUInt(Rslt.FindHandle);
    State.Mask := Mask;
    if (FindStates = nil) then
      FindStates := TList.Create;
    FindStates.Add(State);
  end
  else
    SysUtils.FindClose(Rslt); // Windows: a failed FindFirst leaves nothing to close
end;
{$ELSE}
begin
  Result := SysUtils.FindFirst(Path, Attr, Rslt);
end;
{$ENDIF}

function FindNext(var Rslt: TSearchRec): LongInt;
{$IFDEF UNIX}
var
  I: Integer;
  Mask: string;
begin
  I := FindStateIndex(Rslt);
  if (I < 0) then
    Mask := '*'
  else
    Mask := TFindState(FindStates[I]).Mask;
  repeat
    Result := SysUtils.FindNext(Rslt);
  until (Result <> 0) or MatchesMask(Rslt.Name, Mask);
end;
{$ELSE}
begin
  Result := SysUtils.FindNext(Rslt);
end;
{$ENDIF}

procedure FindClose(var F: TSearchRec);
{$IFDEF UNIX}
var
  I: Integer;
begin
  I := FindStateIndex(F);
  if (I >= 0) then
  begin
    TFindState(FindStates[I]).Free;
    FindStates.Delete(I);
  end;
  SysUtils.FindClose(F);
end;
{$ELSE}
begin
  SysUtils.FindClose(F);
end;
{$ENDIF}

function CopyFile(const Source, Dest: string; FailIfExists: Boolean): Boolean;
var
  Src, Dst: TFileStream;
  RealDest: string;
begin
  Result := FALSE;
  RealDest := ResolvePath(Dest);
  if FailIfExists and SysUtils.FileExists(RealDest) then
    Exit;
  try
    Src := TFileStream.Create(ResolvePath(Source), fmOpenRead or fmShareDenyWrite);
    try
      Dst := TFileStream.Create(RealDest, fmCreate);
      try
        if (Src.Size > 0) then
          Dst.CopyFrom(Src, Src.Size);
        Result := TRUE;
      finally
        Dst.Free;
      end;
    finally
      Src.Free;
    end;
  except
    Result := FALSE; // CopyFile reports failure, it does not raise
  end;
end;

procedure SetStringsText(List: TStrings; const Value: string);
var
  P, Start: PChar;
  S: string;
begin
  // Delphi 2007 TStrings.SetTextStr, verbatim in behaviour
  List.BeginUpdate;
  try
    List.Clear;
    P := Pointer(Value);
    if (P <> nil) then
      while (P^ <> #0) do
      begin
        Start := P;
        while not (P^ in [#0, #10, #13]) do
          Inc(P);
        SetString(S, Start, P - Start);
        List.Add(S);
        if (P^ = #13) then
          Inc(P);
        if (P^ = #10) then
          Inc(P);
      end;
  finally
    List.EndUpdate;
  end;
end;

procedure LoadTextFile(List: TStrings; const FileName: string);
var
  Real, S: string;
  H: THandle;
  Size: Int64;
  Err: Integer;
begin
  // Delphi 2007 TStrings.LoadFromFile: TFileStream(fmOpenRead or fmShareDenyWrite), read every
  // byte, SetTextStr. No BOM handling, no codepage conversion.
  Real := ResolvePath(FileName);
  if DirectoryExists(Real) then
    H := THandle(-1) // CreateFile fails on a directory on Windows
  else
    H := FileOpen(Real, fmOpenRead or fmShareDenyWrite);
  if (H = THandle(-1)) then
  begin
    Err := GetLastOSError;
    raise EFOpenError.CreateFmt('Cannot open file "%s". %s', [ExpandFileName(Real), SysErrorMessage(Err)]);
  end;

  try
    Size := FileSeek(H, Int64(0), fsFromEnd);
    FileSeek(H, Int64(0), fsFromBeginning);
    SetLength(S, Size);
    if (Size > 0) and (FileRead(H, Pointer(S)^, Size) <> Size) then
      raise EReadError.Create('Stream read error');
  finally
    FileClose(H);
  end;

  SetStringsText(List, S);
end;

procedure SaveTextFile(List: TStrings; const FileName: string);
var
  S: string;
  I: Integer;
  Stream: TFileStream;
begin
  // Delphi 2007 TStrings.GetTextStr with sLineBreak = CRLF (the Windows original)
  S := '';
  for I := 0 to List.Count - 1 do
    S := S + List[I] + #13#10;
  Stream := TFileStream.Create(ResolvePath(FileName), fmCreate);
  try
    if (Length(S) > 0) then
      Stream.WriteBuffer(Pointer(S)^, Length(S));
  finally
    Stream.Free;
  end;
end;

procedure UseCRLF(var F: Text);
begin
  SetTextLineEnding(F, #13#10);
end;

procedure TIniFile.UpdateFile;
var
  H: THandle;
  Size, I: Int64;
  S, T: string;
begin
  // FPC writes the file with the platform's line break; make every line end CRLF
  inherited UpdateFile;
  if (FileName = '') or not SysUtils.FileExists(FileName) then
    Exit;
  H := FileOpen(FileName, fmOpenRead or fmShareDenyNone);
  if (H = THandle(-1)) then
    Exit;
  try
    Size := FileSeek(H, Int64(0), fsFromEnd);
    FileSeek(H, 0, fsFromBeginning);
    SetLength(S, Size);
    if (Size > 0) and (FileRead(H, S[1], Size) <> Size) then
      Exit;
  finally
    FileClose(H);
  end;
  T := '';
  for I := 1 to Length(S) do
    if (S[I] = #10) and ((I = 1) or (S[I - 1] <> #13)) then
      T := T + #13#10
    else
      T := T + S[I];
  if (T = S) then
    Exit;
  H := FileCreate(FileName);
  if (H = THandle(-1)) then
    Exit;
  try
    if (Length(T) > 0) then
      FileWrite(H, T[1], Length(T));
  finally
    FileClose(H);
  end;
end;

end.
