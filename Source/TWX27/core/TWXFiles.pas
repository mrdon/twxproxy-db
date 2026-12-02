{
Copyright (C) 2026  Don Brown

Part of twxproxy-db, a port of TWX Proxy (Copyright (C) 2005 Remco Mulder
and later contributors).

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; see the LICENSE file in the root of the source.
}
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
  LogicalPath(P)        the other way, for a real path that comes from outside the program (the
                        current directory, a file dialog): '/' becomes '\', so '/home/u/twx' is
                        '\home\u\twx' (there is no drive letter; a leading '\' is the root for
                        ResolvePath), and a segment is given as the ANSI API shows it (AnsiFileName)
                        when cp1252 has all of it, else left as it is (ResolvePath finds a segment
                        by its own bytes first). ResolvePath(LogicalPath(P)) names the file P names.
                        A '\' inside a real name cannot be told from a separator.

High-bit bytes (Unix only; tests/traps/README.md "File names" has the oracle evidence). Logical names
are the original's ANSI names, code page 1252 bytes; on Windows the ANSI API maps them to Unicode, and
the Unix file system holds UTF-8 names. A segment matches an entry when, case-insensitively with Windows'
cp1252 upper-casing (TWXCollate.AnsiUpperCase), it equals (a) the entry's bytes, or (b) the entry's
name as the ANSI API shows it (AnsiFileName: UTF-8 decoded, cp1252-encoded; on macOS, FileNameNFD, also
after composing decomposed accents). An exact byte match wins, then the cp1252->UTF-8 transcoding of the
segment, then the byte-wise smallest case-insensitive match. A name with a character outside cp1252 is
shown as '?' (as the ANSI API does) and that '?' matches nothing (the oracle cannot open it either). A
segment that does not exist (a file or directory about to be created) is stored transcoded to UTF-8
when it is not valid UTF-8 already (cp1252 text with high-bit bytes practically never is; a valid UTF-8
segment, e.g. a native path given on the command line, is kept). On Windows both return P unchanged:
the OS already does all of this, through the ANSI API as the original.

Shadows (list TWXFiles after SysUtils/Classes in `uses`):
  FileExists            Windows semantics on the resolved path (false for directories).
  FindFirst/FindNext/   Windows FindFirstFile semantics for a logical mask such as
  FindClose             'data\*.xdb': the directory part is resolved like ResolvePath and the
                        name part ('*' and '?') matches case-insensitively (cp1252), against the
                        ANSI names (AnsiFileName), which is also what Rslt.Name holds. The entries
                        come in FindFirstFile's order on NTFS: '.' and '..' first (when Attr has
                        faDirectory), then case-insensitive upcase-table order ('_' after the
                        letters), not readdir order. Call them qualified (TWXFiles.FindFirst) so
                        the raw-API lint can tell them apart.

Text loading with Delphi 2007 semantics (the original is an ANSI build):
  LoadTextFile          TStrings.LoadFromFile: raw bytes, no BOM/encoding detection, no
                        transcoding; error text as Delphi's EFOpenError.
  SetStringsText        TStrings.SetTextStr: CR, LF and CRLF each end a line, a #0 ends the text.
  SaveTextFile          TStrings.SaveToFile on Windows: every line followed by CRLF, raw bytes,
                        fmCreate (an existing file of any case is overwritten).

Error texts as the Windows original shows them (a failed open/create/read reaches the user or a
script through E.Message):
  OSErrorToWin          an OS error code (errno on Unix) as the Windows error code the same
                        condition gives (ENOENT -> ERROR_FILE_NOT_FOUND, or ERROR_PATH_NOT_FOUND
                        when a directory of the path is missing; EACCES -> ERROR_ACCESS_DENIED...)
  WinErrorMessage       Delphi's SysErrorMessage of a Windows code as the oracle words it: the
                        oracle's message table (Wine's texts: "File not found", "Path not found",
                        "Access denied", ...) on every OS; on Windows a code the table lacks gets
                        FormatMessage's text (trailing dots and blanks cut)
  OSErrorMessage        WinErrorMessage(OSErrorToWin(..)): use it wherever the original showed
                        SysErrorMessage(GetLastError). LoadTextFile/SaveTextFile raise
                        EFOpenError/EFCreateError with Delphi's texts ('Cannot open file "%s". %s',
                        'Cannot create file "%s". %s'), and at start-up the RTL's EInOutError,
                        EFOpenError and EFCreateError texts are set to Delphi 2007's ('File access
                        denied', 'Read beyond end of file', 'Disk full', 'Invalid numeric input').

Text files written with WriteLn, as on Windows (the original always writes CRLF):
  UseCRLF               after Append/Rewrite of a TextFile: WriteLn ends lines with CRLF. Nothing
                        else changes (the original's Append adds no line break before an
                        unterminated last line and does not cut at a ^Z; a pending I/O error still
                        skips the operation): tests/traps p_text.
  TIniFile              IniFiles.TIniFile whose writes do what Delphi's TIniFile does through
                        WritePrivateProfileString (list TWXFiles after IniFiles in `uses`), and
                        whose ReadString/ReadSection/ReadSections read the file as Delphi's do
                        through GetPrivateProfileString (Wine's profile parser, the same as for
                        writes; out/probes ini_bytes/ini_special, decisions 2026-11-29): a value is
                        trimmed of blanks, #9..#13 and ^Z only (other control bytes stay), loses one
                        pair of matching quotes ('..' or ".."), and is cut to Delphi's 2048-byte
                        buffer (2047 bytes; with quotes the closing one is dropped only when it
                        fits); the first of duplicate keys and of duplicate sections wins; a missing
                        key gives Default without its trailing blanks. FPC's own reads (Trim of
                        every byte <= ' ', no length limit) are never used.
                        Each WriteString/DeleteKey/EraseSection reads the file, edits it
                        and writes it back as the oracle's profile functions (Wine) do
                        (tests/traps probe p_inilay): lines are trimmed and blank lines dropped,
                        comments and lines without '=' are kept, keys before the first section stay
                        at the top, a new key goes to the end of its section and a new section to
                        the end of the file, no blank line between sections, CRLF line ends.
                        Nothing is written when nothing changes (the same value again, a missing
                        key or section), so the file keeps its bytes; deleting the last key of a
                        section leaves the `[section]` line. Section and key names match ASCII
                        case-insensitively (as the native Windows p_coll_ini expectations show).
                        A write that fails raises EIniFileException 'Unable to write to <file>'.
}
unit TWXFiles;

interface

uses
  SysUtils,
  Classes,
  IniFiles;

function ResolvePath(const Path: string): string;
function ResolveCreatePath(const Path: string): string;
// The logical (Windows-style) name of a native path (see the header). Windows: the path itself.
function LogicalPath(const NativePath: string): string;

function FileExists(const FileName: string): Boolean;

function FindFirst(const Path: string; Attr: LongInt; out Rslt: TSearchRec): LongInt;
function FindNext(var Rslt: TSearchRec): LongInt;
procedure FindClose(var F: TSearchRec);

// Delphi RenameFile (Windows MoveFile) on logical names: fails when the new name exists, unless it is
// the same file under another case (then the file takes the new name's case)
function RenameFile(const OldName, NewName: string): Boolean;

// Windows CopyFile(Source, Dest, FailIfExists) on logical names (contents only)
function CopyFile(const Source, Dest: string; FailIfExists: Boolean): Boolean;

// Windows-style wildcard match ('*', '?'; '*.*' matches every name), case-insensitive as Windows for
// code page 1252 (TWXCollate.AnsiUpperCase)
function MatchesMask(const Name, Mask: string): Boolean;

// An on-disk (native) name as the Windows ANSI API shows it: UTF-8 decoded and cp1252-encoded, '?' for a
// character outside cp1252 (Representable is then FALSE). A name that is not valid UTF-8 is returned as
// it is (a raw cp1252 name). Windows: the name itself.
function AnsiFileName(const NativeName: string; out Representable: Boolean): string;
// A logical (cp1252) name segment as the file system stores it: UTF-8 (Windows: unchanged)
function NativeFileName(const AnsiName: string): string;

var
  // compose decomposed (NFD) accents before mapping a native name to cp1252 (macOS file systems hand
  // them out decomposed); TRUE on macOS. Linux keeps the oracle's behaviour (Wine does not compose).
  FileNameNFD: Boolean = {$IFDEF DARWIN}TRUE{$ELSE}FALSE{$ENDIF};

procedure SetStringsText(List: TStrings; const Value: string);
procedure LoadTextFile(List: TStrings; const FileName: string);
procedure SaveTextFile(List: TStrings; const FileName: string);

procedure UseCRLF(var F: Text);

// File names longer than the RTL's file variables hold (255 characters: Assign cuts the rest off without
// a word). TWXDelphiIO.inc's AssignFile gives such a name to LongNameHold and assigns the stand-in it
// returns, a name nothing can open; its Reset, Rewrite, Append and Erase get the name back with
// LongNameOf (RecName is the Name field of the file variable; '' when that is no stand-in) and open the
// file themselves with LongNameOpen, which opens as the RTL does (no locks) and sets InOutRes when it
// fails (the result is then THandle(-1)). LongNameErase is Erase for such a name.
const
  lnRead = 0;        // must exist
  lnWrite = 1;
  lnReadWrite = 2;
  lnCreate = 3;      // made, or emptied
  lnCreateWrite = 4;
  lnAppend = 5;      // must exist; positioned at the end
function LongNameHold(const Name: string): string;
function LongNameOf(RecName: Pointer): string;
function LongNameOpen(const Name: string; How: Integer): THandle;
procedure LongNameErase(const Name: string);

function OSErrorToWin(OSError: Integer; const RealPath: string = ''): Integer;
function WinErrorMessage(WinCode: Integer): string;
function OSErrorMessage(OSError: Integer; const RealPath: string = ''): string;

type
  EIniFileException = class(Exception);

  TIniFile = class(IniFiles.TIniFile)
  private
    procedure ProfileWrite(const Section, Ident, Value: string; Op: Integer);
  public
    function ReadString(const Section, Ident, Default: string): string; override;
    procedure ReadSection(const Section: string; Strings: TStrings); override;
    procedure ReadSections(Strings: TStrings); override;
    procedure WriteString(const Section, Ident, Value: String); override;
    procedure DeleteKey(const Section, Ident: String); override;
    procedure EraseSection(const Section: string); override;
    procedure UpdateFile; override;
  end;

implementation

uses
{$IFDEF UNIX}
  BaseUnix,
{$ENDIF}
  TWXTrace,
  TWXCollate;

{$I TWXFileNameTables.inc}

function IsValidUtf8(const S: string): Boolean;
var
  I, K, J: Integer;
  C: Byte;
begin
  Result := FALSE;
  I := 1;
  while (I <= Length(S)) do
  begin
    C := Ord(S[I]);
    if (C < $80) then K := 0
    else if (C >= $C2) and (C <= $DF) then K := 1
    else if (C >= $E0) and (C <= $EF) then K := 2
    else if (C >= $F0) and (C <= $F4) then K := 3
    else Exit;
    if (I + K > Length(S)) then
      Exit;
    for J := 1 to K do
      if ((Ord(S[I + J]) and $C0) <> $80) then
        Exit;
    Inc(I, K + 1);
  end;
  Result := TRUE;
end;

function HasHighBit(const S: string): Boolean;
var
  I: Integer;
begin
  Result := TRUE;
  for I := 1 to Length(S) do
    if (Ord(S[I]) >= $80) then
      Exit;
  Result := FALSE;
end;

function NativeFileName(const AnsiName: string): string;
{$IFDEF UNIX}
var
  I: Integer;
  C: Cardinal;
begin
  if not HasHighBit(AnsiName) then
    Exit(AnsiName);
  Result := '';
  for I := 1 to Length(AnsiName) do
  begin
    C := Ord(AnsiName[I]);
    if (C >= $80) and (C <= $9F) then
      C := Cp1252ToUni[C];
    if (C < $80) then
      Result := Result + Chr(C)
    else if (C < $800) then
      Result := Result + Chr($C0 or (C shr 6)) + Chr($80 or (C and $3F))
    else
      Result := Result + Chr($E0 or (C shr 12)) + Chr($80 or ((C shr 6) and $3F)) + Chr($80 or (C and $3F));
  end;
end;
{$ELSE}
begin
  Result := AnsiName;
end;
{$ENDIF}

function AnsiFileName(const NativeName: string; out Representable: Boolean): string;
{$IFDEF UNIX}
var
  CPs: array of Cardinal;
  I, N, K, J: Integer;
  C: Cardinal;
begin
  Representable := TRUE;
  if not HasHighBit(NativeName) or not IsValidUtf8(NativeName) then
    Exit(NativeName);
  // decode
  SetLength(CPs, Length(NativeName));
  N := 0;
  I := 1;
  while (I <= Length(NativeName)) do
  begin
    C := Ord(NativeName[I]);
    if (C < $80) then K := 0
    else if (C < $E0) then begin K := 1; C := C and $1F; end
    else if (C < $F0) then begin K := 2; C := C and $0F; end
    else begin K := 3; C := C and $07; end;
    for J := 1 to K do
      C := (C shl 6) or (Ord(NativeName[I + J]) and $3F);
    Inc(I, K + 1);
    // compose a decomposed accent with its base (macOS)
    if FileNameNFD and (N > 0) and (C >= $300) and (C <= $36F) then
      for J := 0 to NfdPairCount - 1 do
        if (NfdPairs[J, 0] = CPs[N - 1]) and (NfdPairs[J, 1] = C) then
        begin
          CPs[N - 1] := NfdPairs[J, 2];
          C := 0;
          Break;
        end;
    if (C <> 0) or (K = 0) then
    begin
      CPs[N] := C;
      Inc(N);
    end;
  end;
  // encode as cp1252, '?' for what it cannot show
  SetLength(Result, N);
  for I := 0 to N - 1 do
  begin
    C := CPs[I];
    if (C >= $80) and ((C <= $9F) or (C > $FF)) then
    begin
      K := -1;
      for J := $80 to $9F do
        if (Cp1252ToUni[J] = C) then
          K := J;
      if (K < 0) then
      begin
        C := Ord('?');
        Representable := FALSE;
      end
      else
        C := K;
    end;
    Result[I + 1] := Chr(C);
  end;
end;
{$ELSE}
begin
  Representable := TRUE;
  Result := NativeName;
end;
{$ENDIF}

{$IFDEF UNIX}
// A name the oracle's file system layer (Wine) refuses: a control byte or one of < > " | ? *
// (out/probes names: write and writeEx fail with their error, rename, makeDir and every query do
// nothing). ':' is allowed (Wine creates 'a:b.txt').
function InvalidSeg(const Seg: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to Length(Seg) do
    if (Seg[I] < ' ') or (Pos(Seg[I], '<>"|?*') > 0) then
      Exit(TRUE);
  Result := FALSE;
end;

// The last segment of a path names a DOS device the oracle (Wine) cannot open: CON, PRN, AUX, COM1-9,
// LPT1-9, with or without an extension or blanks ('Con.log', 'COM1.txt'), and CONIN$, CONOUT$ (out/probes
// names: fileExists gives 1, write and writeEx fail, makeDir and a rename onto it do nothing, readToArray
// stops the script). COM0, LPT0, CLOCK$, 'conx' are ordinary names. NUL is not handled: the oracle
// writes to it and keeps no file (docs/decisions.md 2026-11-29).
function DeviceSeg(const Seg: string): Boolean;
var
  B: string;
  I: Integer;
begin
  B := UpperCase(Seg);
  if (B = 'CONIN$') or (B = 'CONOUT$') then
    Exit(TRUE);
  I := 1;
  while (I <= Length(B)) and (B[I] <> '.') and (B[I] <> ':') do
    Inc(I);
  B := Copy(B, 1, I - 1);
  while (B <> '') and (B[Length(B)] = ' ') do
    SetLength(B, Length(B) - 1);
  Result := (B = 'CON') or (B = 'PRN') or (B = 'AUX')
    or ((Length(B) = 4) and ((Copy(B, 1, 3) = 'COM') or (Copy(B, 1, 3) = 'LPT')) and (B[4] >= '1') and (B[4] <= '9'));
end;

// the last segment of a path, '' when it ends with a separator
function LastSeg(const Path: string): string;
var
  I: Integer;
begin
  I := Length(Path);
  while (I > 0) and (Path[I] <> '\') and (Path[I] <> '/') do
    Dec(I);
  Result := Copy(Path, I + 1, MaxInt);
end;

const
  // put in front of a refused path: everything under /dev/null fails (ENOTDIR) on every Unix, for root
  // too, and the prefix survives the RTL's cut of long text-file names at 255 bytes, so nothing is
  // created, renamed or found; ShownPath takes it out of messages
  INVALID_PREFIX = '/dev/null/:refused:/';
  // the same for a name that is too long (TooLong)
  TOOLONG_PREFIX = '/dev/null/:too-long:/';

function ShownPath(const Real: string): string;
begin
  if (Copy(Real, 1, Length(INVALID_PREFIX)) = INVALID_PREFIX) then
    Result := Copy(Real, Length(INVALID_PREFIX) + 1, MaxInt)
  else if (Copy(Real, 1, Length(TOOLONG_PREFIX)) = TOOLONG_PREFIX) then
    Result := Copy(Real, Length(TOOLONG_PREFIX) + 1, MaxInt)
  else
    Result := Real;
end;

// A name longer than the oracle's file functions take. The original hands every name to the ANSI
// Windows API, and the oracle's (Wine's) takes at most 260 characters there: with 261 `write` and
// `writeEx` fail with their error, `fileExists` and `dirExists` give 0, `read` gives EOF, `readToArray`
// an empty array, `getFileList` nothing, and `makeDir`, `removeDir`, `delete` and a `rename` of such a
// file do nothing (oracle probes 2026-11-29, docs/decisions.md). The length is that of the name as it
// was given, before `.` and `..` are taken out, whatever the length of the real path it stands for.
// Only a relative name, the kind the original has too, is measured: a rooted name is a native path
// here (the program directory in front of an internal name, a path from the command line), with no
// counterpart in the original, and may be as long as the system allows.
function TooLong(const Path: string): Boolean;
begin
  Result := (Length(Path) > 260) and not ((Path[1] = '\') or (Path[1] = '/'));
end;
{$ELSE}
function ShownPath(const Real: string): string;
begin
  Result := Real;
end;
{$ENDIF}

function OracleErrorText(WinCode: Integer): string;
begin
  // FormatMessage texts of the oracle (Wine 10), as Delphi's SysErrorMessage returns them
  case WinCode of
    0: Result := 'Success';
    1: Result := 'Invalid function';
    2: Result := 'File not found';
    3: Result := 'Path not found';
    4: Result := 'Too many open files';
    5: Result := 'Access denied';
    8: Result := 'Not enough memory';
    15: Result := 'Invalid drive';
    19: Result := 'Write protected';
    21: Result := 'Not ready';
    32: Result := 'Sharing violation';
    33: Result := 'Lock violation';
    39: Result := 'Disk full';
    80: Result := 'File exists';
    82: Result := 'Cannot create';
    87: Result := 'Invalid parameter';
    112: Result := 'Disk full';
    123: Result := 'Invalid name';
    145: Result := 'Directory is not empty';
    183: Result := 'File already exists';
    206: Result := 'File name is too long';
    267: Result := 'Directory name invalid';
    1117: Result := 'I/O device error';
  else
    Result := '';
  end;
end;

{$IFDEF UNIX}
function OSErrorToWin(OSError: Integer; const RealPath: string): Integer;
var
  Dir: string;
begin
  if (Copy(RealPath, 1, Length(INVALID_PREFIX)) = INVALID_PREFIX) and (OSError <> 0) then
    Exit(123); // a refused name: ERROR_INVALID_NAME
  if (Copy(RealPath, 1, Length(TOOLONG_PREFIX)) = TOOLONG_PREFIX) and (OSError <> 0) then
    Exit(206); // ERROR_FILENAME_EXCED_RANGE
  case OSError of
    0: Result := 0;
    ESysENOENT:
      begin
        // Windows: a missing directory in the path is ERROR_PATH_NOT_FOUND
        Result := 2;
        if (RealPath <> '') then
        begin
          Dir := ExtractFileDir(ExcludeTrailingPathDelimiter(RealPath));
          if (Dir <> '') and not DirectoryExists(Dir) then
            Result := 3;
        end;
      end;
    ESysENOTDIR: Result := 3;                         // ERROR_PATH_NOT_FOUND
    ESysEMFILE, ESysENFILE: Result := 4;              // ERROR_TOO_MANY_OPEN_FILES
    ESysEACCES, ESysEPERM, ESysEISDIR: Result := 5;   // ERROR_ACCESS_DENIED
    ESysENOMEM: Result := 8;                          // ERROR_NOT_ENOUGH_MEMORY
    ESysEROFS: Result := 19;                          // ERROR_WRITE_PROTECT
    ESysEBUSY, ESysETXTBSY: Result := 32;             // ERROR_SHARING_VIOLATION
    ESysEEXIST: Result := 80;                         // ERROR_FILE_EXISTS
    ESysENOSPC, ESysEDQUOT: Result := 112;            // ERROR_DISK_FULL
    ESysENAMETOOLONG: Result := 206;                  // ERROR_FILENAME_EXCED_RANGE
    ESysENOTEMPTY: Result := 145;                     // ERROR_DIR_NOT_EMPTY
    ESysEINVAL: Result := 87;                         // ERROR_INVALID_PARAMETER
  else
    Result := 1117;                                   // ERROR_IO_DEVICE
  end;
end;

{$ELSE}
function OSErrorToWin(OSError: Integer; const RealPath: string): Integer;
begin
  Result := OSError;
end;

{$ENDIF}

function WinErrorMessage(WinCode: Integer): string;
{$IFDEF MSWINDOWS}
var
  Len: Integer;
{$ENDIF}
begin
  // the oracle's wording on every OS (docs/decisions.md 2026-11-29); real Windows words several
  // of these differently ("The system cannot find the file specified")
  Result := OracleErrorText(WinCode);
{$IFDEF MSWINDOWS}
  if (Result = '') then
  begin
    // a code the oracle table does not list: Delphi 2007 SysErrorMessage, FormatMessage with
    // the trailing #0..#32 and '.' cut
    Result := SysUtils.SysErrorMessage(WinCode);
    Len := Length(Result);
    while (Len > 0) and ((Result[Len] <= #32) or (Result[Len] = '.')) do
      Dec(Len);
    SetLength(Result, Len);
  end;
{$ENDIF}
end;

function OSErrorMessage(OSError: Integer; const RealPath: string): string;
begin
  Result := WinErrorMessage(OSErrorToWin(OSError, RealPath));
end;

// Delphi 2007's texts for the RTL exceptions core lets reach the user (SysConst, RTLConsts)
function DelphiResourceString(Name, Value: AnsiString; Hash: Longint; Arg: Pointer): AnsiString;
var
  N: string;
begin
  N := LowerCase(Name);
  if (Pos('.', N) > 0) then
    N := Copy(N, LastDelimiter('.', N) + 1, Length(N));
  if (N = 'saccessdenied') then Result := 'File access denied'
  else if (N = 'sendoffile') then Result := 'Read beyond end of file'
  else if (N = 'sdiskfull') then Result := 'Disk full'
  else if (N = 'sinvalidinput') then Result := 'Invalid numeric input'
  else if (N = 'sfopenerrorex') then Result := 'Cannot open file "%s". %s'
  else if (N = 'sfcreateerrorex') then Result := 'Cannot create file "%s". %s'
  else Result := '';
end;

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

// Case-insensitive (cp1252) lookup of the logical segment Name in Dir, against each entry's bytes and
// its ANSI name (see the unit header). Returns '' when nothing matches.
function FindEntry(const Dir, Name: string): string;
var
  D: pDir;
  E: pDirent;
  Entry, UpName, View: string;
  Rep: Boolean;
begin
  Result := '';
  if (Dir = '') then
    D := fpOpenDir(PChar('.'))
  else
    D := fpOpenDir(PChar(Dir));
  if (D = nil) then
    Exit;
  UpName := TWXCollate.AnsiUpperCase(Name);
  try
    repeat
      E := fpReadDir(D^);
      if (E <> nil) then
      begin
        Entry := StrPas(PChar(@E^.d_name[0]));
        if (Entry = '.') or (Entry = '..') then
          Continue;
        View := AnsiFileName(Entry, Rep);
        if (TWXCollate.AnsiUpperCase(Entry) = UpName) or (Rep and (TWXCollate.AnsiUpperCase(View) = UpName)) then
          if (Result = '') or (Entry < Result) then
            Result := Entry;
      end;
    until (E = nil);
  finally
    fpCloseDir(D^);
  end;
end;

// the name a segment that does not exist is created under: UTF-8 for cp1252 high-bit bytes, unless the
// segment is valid UTF-8 already (a native name)
function CreateName(const Seg: string): string;
begin
  if HasHighBit(Seg) and not IsValidUtf8(Seg) then
    Result := NativeFileName(Seg)
  else
    Result := Seg;
end;

// The path as Windows' full-path rules (Wine's collapse_path, the oracle) leave it, still relative when
// it was: '.' segments go; '..' takes away the segment before it lexically, whether that exists or
// not ('..' at the start of a relative path is kept, for the current directory); a directory segment
// loses one trailing dot; the last segment loses every trailing dot and space ('w\...' is 'w\').
// Separators come out as '\' (runs collapsed, a trailing one kept). Oracle probes out/probes dots.
function DosNormalize(const Path: string): string;
var
  Segs: array of string;
  N, I, Start: Integer;
  Seg: string;
  Rooted, TrailSep, Last: Boolean;
begin
  Rooted := (Path <> '') and IsSep(Path[1]);
  TrailSep := (Path <> '') and IsSep(Path[Length(Path)]);
  Segs := nil;
  N := 0;
  I := 1;
  while (I <= Length(Path)) do
  begin
    while (I <= Length(Path)) and IsSep(Path[I]) do
      Inc(I);
    if (I > Length(Path)) then
      Break;
    Start := I;
    while (I <= Length(Path)) and not IsSep(Path[I]) do
      Inc(I);
    Seg := Copy(Path, Start, I - Start);
    Last := (I > Length(Path));
    if (Seg = '.') then
    begin
      if Last then
        TrailSep := FALSE;
      Continue;
    end;
    if (Seg = '..') then
    begin
      if (N > 0) and (Segs[N - 1] <> '..') then
        Dec(N)
      else if not Rooted then
      begin
        if (N >= Length(Segs)) then
          SetLength(Segs, N + 8);
        Segs[N] := '..';
        Inc(N);
      end;
      if Last then
        TrailSep := FALSE;
      Continue;
    end;
    if not (Last and not TrailSep) and (Seg[Length(Seg)] = '.') then
      SetLength(Seg, Length(Seg) - 1); // a directory segment: one dot only
    if (N >= Length(Segs)) then
      SetLength(Segs, N + 8);
    Segs[N] := Seg;
    Inc(N);
  end;
  if not TrailSep and (N > 0) and (Segs[N - 1] <> '..') then
  begin
    Seg := Segs[N - 1];
    while (Seg <> '') and ((Seg[Length(Seg)] = '.') or (Seg[Length(Seg)] = ' ')) do
      SetLength(Seg, Length(Seg) - 1);
    if (Seg = '') then
    begin
      Dec(N);
      TrailSep := TRUE;
    end
    else
      Segs[N - 1] := Seg;
  end;
  Result := '';
  if Rooted then
    Result := '\';
  for I := 0 to N - 1 do
  begin
    if (I > 0) then
      Result := Result + '\';
    Result := Result + Segs[I];
  end;
  if (N > 0) and TrailSep then
    Result := Result + '\';
  if (Result = '') and (Path <> '') then
    Result := '.';
end;

{$ENDIF}

{$IFDEF UNIX}
// ResolvePath on a path DosNormalize already made
function ResolveRaw(const Path: string): string;
var
  I, Start: Integer;
  Seg, Found: string;
  Missing, Invalid: Boolean;
begin
  Result := '';
  if (Path = '') then
    Exit;
  Invalid := FALSE;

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

    Invalid := Invalid or InvalidSeg(Seg);
    if (Seg = '.') or (Seg = '..') or (not Missing and PathExists(JoinPath(Result, Seg))) then
      Result := JoinPath(Result, Seg)
    else if Missing then
      Result := JoinPath(Result, CreateName(Seg))
    else if HasHighBit(Seg) and PathExists(JoinPath(Result, NativeFileName(Seg))) then
      Result := JoinPath(Result, NativeFileName(Seg))
    else
    begin
      Found := FindEntry(Result, Seg);
      if (Found = '') then
      begin
        Missing := TRUE; // this and every later segment as given (high-bit ones as UTF-8)
        Result := JoinPath(Result, CreateName(Seg));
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
  if Invalid or DeviceSeg(LastSeg(Path)) then
    Result := INVALID_PREFIX + Result;
end;
{$ENDIF}

function ResolvePath(const Path: string): string;
{$IFDEF UNIX}
begin
  Result := ResolveRaw(DosNormalize(Path));
  if TooLong(Path) then
    Result := TOOLONG_PREFIX + ShownPath(Result);
end;
{$ELSE}
begin
  Result := Path;
end;
{$ENDIF}

{$IFDEF UNIX}
// ResolveCreatePath without the length limit
function ResolveCreateAny(const Path: string): string; forward;

function ResolveCreatePath(const Path: string): string;
begin
  Result := ResolveCreateAny(Path);
  if TooLong(Path) then
    Result := TOOLONG_PREFIX + ShownPath(Result);
end;

function ResolveCreateAny(const Path: string): string;
var
  I: Integer;
  P: string;
begin
  if (Path = '') then
    Exit('');
  P := DosNormalize(Path);
  I := Length(P);
  while (I > 0) and not IsSep(P[I]) do
    Dec(I);

  if (I = 0) then
    Result := CreateName(P) // no directory part
  else
  begin
    Result := ResolveRaw(Copy(P, 1, I));
    Result := Result + CreateName(Copy(P, I + 1, Length(P)));
  end;
  if (InvalidSeg(Copy(P, I + 1, Length(P))) or DeviceSeg(Copy(P, I + 1, Length(P))))
    and (Copy(Result, 1, Length(INVALID_PREFIX)) <> INVALID_PREFIX) then
    Result := INVALID_PREFIX + Result;
end;
{$ELSE}
function ResolveCreatePath(const Path: string): string;
begin
  Result := Path;
end;
{$ENDIF}

function LogicalPath(const NativePath: string): string;
{$IFDEF UNIX}
var
  I, Start: Integer;
  Seg, Ansi: string;
  Rep: Boolean;
begin
  Result := '';
  I := 1;
  while (I <= Length(NativePath)) do
  begin
    if (NativePath[I] = '/') then
    begin
      Result := Result + '\';
      Inc(I);
      Continue;
    end;
    Start := I;
    while (I <= Length(NativePath)) and (NativePath[I] <> '/') do
      Inc(I);
    Seg := Copy(NativePath, Start, I - Start);
    Ansi := AnsiFileName(Seg, Rep);
    if Rep then
      Result := Result + Ansi
    else
      Result := Result + Seg;
  end;
end;
{$ELSE}
begin
  Result := NativePath;
end;
{$ENDIF}

function FileExists(const FileName: string): Boolean;
begin
  // SysUtils.FileExists is false for directories on every target, as on Windows
{$IFDEF UNIX}
  // a DOS device exists (it cannot be opened: DeviceSeg); Windows says so itself
  if (FileName <> '') and not TooLong(FileName) and DeviceSeg(LastSeg(DosNormalize(FileName))) then
    Exit(TRUE);
{$ENDIF}
  Result := SysUtils.FileExists(ResolvePath(FileName));
end;

// FindFirstFile's mask rules as the oracle (Wine) applies them (out/probes dots d05 and masks2, 36 masks,
// 2026-11-29): trailing dots and blanks go, except a final '.' after anything but a blank or a dot; the
// mask is translated to the DOS wildcards ('?' -> '>', a '*' just before that final '.' -> '<', '.'
// before '?', '*' or the end -> '"') and matched as FsRtlIsNameInExpression does: '*' any run; '>' one
// character, or none at a '.' or the end of the name; '"' a '.', or none at the end; '<' any run that
// does not reach the name's last '.'. A script may write '<', '>' and '"' itself. So 'a.' matches 'a',
// '*.' and 'a*.' only names without a dot, '*.*' and '*.?' every name.
function MatchesMask(const Name, Mask: string): Boolean;
var
  UName, UMask: string;
  LastDot, I: Integer;

  function Match(N, M: Integer): Boolean;
  var
    P, Lim: Integer;
  begin
    while (M <= Length(UMask)) do
    begin
      case UMask[M] of
        '*', '<':
          begin
            if (UMask[M] = '*') then
              Lim := Length(UName) + 1
            else if (LastDot >= N) then
              Lim := LastDot
            else
              Lim := Length(UName) + 1;
            for P := N to Lim do
              if Match(P, M + 1) then
                Exit(TRUE);
            Exit(FALSE);
          end;
        '>':
          begin
            if (N > Length(UName)) or (UName[N] = '.') then
              Inc(M) // matches nothing here
            else
            begin
              Inc(M);
              Inc(N);
            end;
          end;
        '"':
          begin
            if (N > Length(UName)) then
              Inc(M)
            else if (UName[N] = '.') then
            begin
              Inc(M);
              Inc(N);
            end
            else
              Exit(FALSE);
          end;
      else
        if (N <= Length(UName)) and (UMask[M] = UName[N]) then
        begin
          Inc(M);
          Inc(N);
        end
        else
          Exit(FALSE);
      end;
    end;
    Result := (N > Length(UName));
  end;

begin
  UName := TWXCollate.AnsiUpperCase(Name);
  UMask := TWXCollate.AnsiUpperCase(Mask);
  // a final '.' after anything but a blank or a dot stays ('*.', 'a*.', 'abc.'); else trailing dots and
  // blanks go ('ab .', 'ab. ', '*. ' is '*')
  I := Length(UMask);
  if not ((I > 1) and (UMask[I] = '.') and (UMask[I - 1] <> ' ') and (UMask[I - 1] <> '.')) then
    while (UMask <> '') and ((UMask[Length(UMask)] = ' ') or (UMask[Length(UMask)] = '.')) do
      SetLength(UMask, Length(UMask) - 1);
  for I := 1 to Length(UMask) do
    if (UMask[I] = '?') then
      UMask[I] := '>'
    else if (UMask[I] = '*') and (I + 1 = Length(UMask)) and (UMask[I + 1] = '.') then
      UMask[I] := '<'
    else if (UMask[I] = '.') and ((I = Length(UMask)) or (UMask[I + 1] = '?') or (UMask[I + 1] = '*')) then
      UMask[I] := '"';
  LastDot := 0;
  for I := Length(UName) downto 1 do
    if (UName[I] = '.') then
    begin
      LastDot := I;
      Break;
    end;
  Result := Match(1, 1);
end;

{$IFDEF UNIX}
// The order FindFirstFile returns a directory in, on NTFS (and on the oracle's Wine): '.' and '..'
// first, then the names in the volume's B-tree order: UTF-16 code units compared after mapping
// through the upcase table ($UpCase), so case-insensitive and '_' after the letters. Names are
// decoded from UTF-8 (a byte that is not valid UTF-8 counts as its Latin-1 character); the upcase
// mapping covers ASCII and Latin-1 (others compare as they are).
function UpcaseKey(const Name: string): UnicodeString;
var
  I, N, K: Integer;
  C, B: Cardinal;
begin
  SetLength(Result, Length(Name));
  N := 0;
  I := 1;
  while (I <= Length(Name)) do
  begin
    C := Ord(Name[I]);
    K := 0;
    if (C >= $C2) and (C <= $DF) then K := 1
    else if (C >= $E0) and (C <= $EF) then K := 2;
    if (K > 0) and (I + K <= Length(Name)) then
    begin
      C := C and ($3F shr K);
      B := 1;
      while (Integer(B) <= K) and ((Ord(Name[I + Integer(B)]) and $C0) = $80) do
      begin
        C := (C shl 6) or (Ord(Name[I + Integer(B)]) and $3F);
        Inc(B);
      end;
      if (Integer(B) > K) then
        Inc(I, K)
      else
        C := Ord(Name[I]);
    end;
    Inc(I);
    // $UpCase for ASCII and Latin-1
    if ((C >= Ord('a')) and (C <= Ord('z'))) or ((C >= $E0) and (C <= $FE) and (C <> $F7)) then
      Dec(C, $20)
    else if (C = $FF) then
      C := $178
    else if (C = $B5) then
      C := $39C;
    Inc(N);
    Result[N] := WideChar(C);
  end;
  SetLength(Result, N);
end;

function CompareNtfs(const A, B: string): Integer;
var
  KA, KB: UnicodeString;
  I, N: Integer;
begin
  KA := UpcaseKey(A);
  KB := UpcaseKey(B);
  N := Length(KA);
  if (Length(KB) < N) then
    N := Length(KB);
  for I := 1 to N do
    if (KA[I] <> KB[I]) then
      Exit(Ord(KA[I]) - Ord(KB[I]));
  Result := Length(KA) - Length(KB);
  if (Result = 0) then
    Result := CompareStr(A, B); // names equal but for case (not possible on NTFS): byte order
end;

type
  // one open search: every matching entry, in Windows order; FindNext hands them out
  TFindState = class
    Recs: array of TSearchRec;
    Next: Integer;
  end;

var
  FindStates: TList; // open searches (TSearchRec.FindHandle is the TFindState)

function FindStateIndex(const Rslt: TSearchRec): Integer;
begin
  if (FindStates <> nil) then
    Result := FindStates.IndexOf(Rslt.FindHandle)
  else
    Result := -1;
end;

{$ENDIF}

function FindFirst(const Path: string; Attr: LongInt; out Rslt: TSearchRec): LongInt;
{$IFDEF UNIX}
var
  I, J, N: Integer;
  Dir, Mask: string;
  State: TFindState;
  R, T: TSearchRec;
  Info: TSearchRec;
  Rep: Boolean;
begin
  I := Length(Path);
  while (I > 0) and not IsSep(Path[I]) do
    Dec(I);
  if (I = 0) then
    Dir := ''
  else
    Dir := ResolvePath(Copy(Path, 1, I));
  if (Path <> '') and TooLong(Path) then
    Dir := TOOLONG_PREFIX; // the whole mask counts, not only its directory part: nothing is found
  if (Dir <> '') and (Dir[Length(Dir)] <> '/') then
    Dir := Dir + '/';
  Mask := Copy(Path, I + 1, Length(Path));

  State := TFindState.Create;
  N := 0;
  // '.' and '..' first (FindFirstFile on any directory but a volume root)
  if ((Attr and faDirectory) <> 0) and (ExpandFileName(Dir + '.') <> '/') then
  begin
    FillChar(Info, SizeOf(Info), 0);
    if (SysUtils.FindFirst(Dir + '.', faAnyFile or faDirectory, Info) = 0) then
    begin
      for J := 0 to 1 do
      begin
        R := Info;
        R.FindHandle := nil;
        if (J = 0) then R.Name := '.' else R.Name := '..';
        R.Attr := faDirectory;
        if MatchesMask(R.Name, Mask) then
        begin
          SetLength(State.Recs, N + 1);
          State.Recs[N] := R;
          Inc(N);
        end;
      end;
    end;
    SysUtils.FindClose(Info);
  end;
  J := N;
  // every entry, filtered here as FindFirstFile + Delphi's ExcludeAttr do: FPC marks a name that
  // starts with '.' hidden, Windows does not (nor does the oracle's Wine: it lists `.hid` for
  // getDirList's faDirectory search)
  if (SysUtils.FindFirst(Dir + '*', faAnyFile or faDirectory, R) = 0) then
    repeat
      if (Copy(R.Name, 1, 1) = '.') then
        R.Attr := R.Attr and not faHidden;
      if (R.Name <> '.') and (R.Name <> '..') and MatchesMask(AnsiFileName(R.Name, Rep), Mask)
        and ((R.Attr and not Attr and (faHidden or faSysFile or faVolumeID or faDirectory)) = 0) then
      begin
        SetLength(State.Recs, N + 1);
        State.Recs[N] := R;
        State.Recs[N].FindHandle := nil;
        Inc(N);
      end;
    until (SysUtils.FindNext(R) <> 0);
  SysUtils.FindClose(R);
  // insertion sort of the names after the dot entries (directories are small)
  for I := J + 1 to N - 1 do
  begin
    T := State.Recs[I];
    J := I - 1;
    while (J >= 0) and (State.Recs[J].Name <> '.') and (State.Recs[J].Name <> '..')
      and (CompareNtfs(State.Recs[J].Name, T.Name) > 0) do
    begin
      State.Recs[J + 1] := State.Recs[J];
      Dec(J);
    end;
    State.Recs[J + 1] := T;
  end;
  // sorted by the native names (NTFS order of the Unicode names); handed out as the ANSI API shows them
  for I := 0 to N - 1 do
    State.Recs[I].Name := AnsiFileName(State.Recs[I].Name, Rep);

  if (N = 0) then
  begin
    State.Free;
    FillChar(Rslt, SizeOf(Rslt), 0);
    Result := -1; // Windows: a failed FindFirst leaves nothing to close
    Exit;
  end;
  if (FindStates = nil) then
    FindStates := TList.Create;
  FindStates.Add(State);
  Rslt := State.Recs[0];
  Rslt.FindHandle := State;
  State.Next := 1;
  Result := 0;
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
  State: TFindState;
begin
  I := FindStateIndex(Rslt);
  if (I < 0) then
    Exit(-1);
  State := TFindState(FindStates[I]);
  if (State.Next >= Length(State.Recs)) then
    Exit(-1);
  Rslt := State.Recs[State.Next];
  Rslt.FindHandle := State;
  Inc(State.Next);
  Result := 0;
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
  F.FindHandle := nil;
end;
{$ELSE}
begin
  SysUtils.FindClose(F);
end;
{$ENDIF}

function RenameFileCore(const OldName, NewName: string): Boolean;
{$IFDEF UNIX}
var
  Src, Dst: string;
  A, B: Stat;
begin
  // rename(2) silently replaces an existing destination; MoveFile does not (tests/traps t_file2 C7)
  Src := ResolvePath(OldName);
  // the new name may be longer than 260 characters: the oracle's MoveFile takes it (the only file
  // function that does; the file can then be listed, but not read, renamed or deleted, by that name)
  Dst := ResolveRaw(DosNormalize(NewName));
  if (fpLStat(PChar(Dst), B) = 0) then
  begin
    if (fpLStat(PChar(Src), A) <> 0) or (A.st_dev <> B.st_dev) or (A.st_ino <> B.st_ino) then
      Exit(FALSE);
    Dst := ResolveCreateAny(NewName); // the same file: a change of case
  end;
  Result := SysUtils.RenameFile(Src, Dst);
end;
{$ELSE}
begin
  Result := SysUtils.RenameFile(OldName, NewName);
end;
{$ENDIF}

function RenameFile(const OldName, NewName: string): Boolean;
begin
  Result := RenameFileCore(OldName, NewName);
  if TraceOn then
    Trace.Rec('file.rename', ['from', OldName, 'to', NewName, 'from_resolved', ResolvePath(OldName),
      'to_resolved', ResolvePath(NewName), 'ok', Result]);
end;

function CopyFileCore(const Source, Dest: string; FailIfExists: Boolean): Boolean;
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

function CopyFile(const Source, Dest: string; FailIfExists: Boolean): Boolean;
begin
  Result := CopyFileCore(Source, Dest, FailIfExists);
  if TraceOn then
    Trace.Rec('file.copy', ['from', Source, 'to', Dest, 'from_resolved', ResolvePath(Source),
      'to_resolved', ResolvePath(Dest), 'fail_if_exists', FailIfExists, 'ok', Result]);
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
    if DirectoryExists(Real) then
      Err := {$IFDEF UNIX}ESysEISDIR{$ELSE}5{$ENDIF}; // Windows: ERROR_ACCESS_DENIED
    if TraceOn then
      Trace.Rec('file.read', ['file', FileName, 'resolved', Real, 'ok', FALSE, 'oserror', Err,
        'text', OSErrorMessage(Err, Real)]);
    raise EFOpenError.CreateFmt('Cannot open file "%s". %s', [ExpandFileName(ShownPath(Real)), OSErrorMessage(Err, Real)]);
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

  if TraceOn then
    Trace.Rec('file.read', ['file', FileName, 'resolved', Real, 'ok', TRUE, 'bytes', Length(S)]);
  SetStringsText(List, S);
end;

procedure SaveTextFile(List: TStrings; const FileName: string);
var
  Real: string;
  H: THandle;
  Err: Integer;
  S: string;
  I: Integer;
  Stream: THandleStream;
begin
  // Delphi 2007 TStrings.GetTextStr with sLineBreak = CRLF (the Windows original)
  S := '';
  for I := 0 to List.Count - 1 do
    S := S + List[I] + #13#10;
  // TFileStream.Create(fmCreate): EFCreateError with Delphi's text
  Real := ResolvePath(FileName);
  H := FileCreate(Real);
  if (H = THandle(-1)) then
  begin
    Err := GetLastOSError;
    if TraceOn then
      Trace.Rec('file.write', ['file', FileName, 'resolved', Real, 'ok', FALSE, 'oserror', Err,
        'text', OSErrorMessage(Err, Real)]);
    raise EFCreateError.CreateFmt('Cannot create file "%s". %s', [ShownPath(Real), OSErrorMessage(Err, Real)]);
  end;
  if TraceOn then
    Trace.Rec('file.write', ['file', FileName, 'resolved', Real, 'ok', TRUE, 'bytes', Length(S)]);
  Stream := THandleStream.Create(H);
  try
    if (Length(S) > 0) then
      Stream.WriteBuffer(Pointer(S)^, Length(S));
  finally
    Stream.Free;
    FileClose(H);
  end;
end;

const
  // a name that cannot be opened on any system, for the file variable of a long name
  LONG_STANDIN = {$IFDEF UNIX}'/dev/null/:long-name:/'{$ELSE}'<long-name>\'{$ENDIF};

var
  // the last long names handed out, by their number modulo the length: a file variable is opened
  // right after it is assigned, so a slot that was taken again only makes a stale variable fail
  LongNames: array[0..63] of record
    Id: Integer;
    Name: string;
  end;
  LongNameCount: Integer = 0;

function LongNameHold(const Name: string): string;
begin
  Inc(LongNameCount);
  LongNames[LongNameCount mod Length(LongNames)].Id := LongNameCount;
  LongNames[LongNameCount mod Length(LongNames)].Name := Name;
  Result := LONG_STANDIN + IntToStr(LongNameCount);
end;

function LongNameOf(RecName: Pointer): string;
var
  Shown: string;
  Id: Integer;
begin
  Result := '';
  // TFileTextRecChar is a Char or a UnicodeChar, as the RTL was built
  if (SizeOf(TFileTextRecChar) = 1) then
    Shown := StrPas(PAnsiChar(RecName))
  else
    Shown := UTF8Encode(UnicodeString(PUnicodeChar(RecName)));
  if (Copy(Shown, 1, Length(LONG_STANDIN)) <> LONG_STANDIN) then
    Exit;
  Id := StrToIntDef(Copy(Shown, Length(LONG_STANDIN) + 1, MaxInt), 0);
  if (Id > 0) and (LongNames[Id mod Length(LongNames)].Id = Id) then
    Result := LongNames[Id mod Length(LongNames)].Name;
end;

{$IFDEF UNIX}
procedure LongNameError;
begin
  case fpGetErrno of
    ESysENOENT: InOutRes := 2;
    ESysENOTDIR, ESysENAMETOOLONG: InOutRes := 3;
    ESysEMFILE, ESysENFILE: InOutRes := 4;
  else
    InOutRes := 5;
  end;
end;

function LongNameOpen(const Name: string; How: Integer): THandle;
const
  Flags: array[lnRead..lnAppend] of cint = (O_RDONLY, O_WRONLY, O_RDWR, O_RDWR or O_CREAT or O_TRUNC,
    O_WRONLY or O_CREAT or O_TRUNC, O_RDWR);
var
  Fd: cint;
  Info: Stat;
begin
  repeat
    Fd := fpOpen(PChar(Name), Flags[How], 438); // lint:file-ok the resolved name of AssignFile, opened as the RTL's Reset/Rewrite do
  until (Fd <> -1) or (fpGetErrno <> ESysEINTR);
  if (Fd = -1) then
  begin
    LongNameError;
    Exit(THandle(-1));
  end;
  if (fpFStat(Fd, Info) = 0) and fpS_ISDIR(Info.st_mode) then
  begin
    fpClose(Fd);
    InOutRes := 5;
    Exit(THandle(-1));
  end;
  fpFcntl(Fd, F_SETFD, 1); // FD_CLOEXEC: not handed on to a program that is started
  if (How = lnAppend) then
    fpLSeek(Fd, 0, SEEK_END);
  Result := THandle(Fd);
end;

procedure LongNameErase(const Name: string);
begin
  if (fpUnlink(PChar(Name)) <> 0) then // lint:file-ok the resolved name of AssignFile, as the RTL's Erase
    LongNameError;
end;
{$ELSE}
function LongNameOpen(const Name: string; How: Integer): THandle;
const
  Modes: array[lnRead..lnAppend] of Integer = (fmOpenRead, fmOpenWrite, fmOpenReadWrite, 0, 0, fmOpenReadWrite);
begin
  if (How = lnCreate) or (How = lnCreateWrite) then
    Result := FileCreate(Name, fmShareDenyNone, 0) // lint:file-ok the resolved name of AssignFile
  else
    Result := FileOpen(Name, Modes[How] or fmShareDenyNone); // lint:file-ok the resolved name of AssignFile
  if (Result = feInvalidHandle) then
  begin
    InOutRes := GetLastOSError;
    if (InOutRes = 0) then
      InOutRes := 5;
    Exit(THandle(-1));
  end;
  if (How = lnAppend) then
    FileSeek(Result, 0, fsFromEnd);
end;

procedure LongNameErase(const Name: string);
begin
  if not SysUtils.DeleteFile(Name) then // lint:file-ok the resolved name of AssignFile, as the RTL's Erase
  begin
    InOutRes := GetLastOSError;
    if (InOutRes = 0) then
      InOutRes := 5;
  end;
end;
{$ENDIF}

procedure UseCRLF(var F: Text);
begin
  SetTextLineEnding(F, #13#10);
end;

// ---------------------------------------------------------------- TIniFile (the profile API)

type
  TProfKey = record
    Name, Value: string;
    HasValue: Boolean;
  end;
  TProfSection = record
    Name: string;
    Keys: array of TProfKey;
  end;
  TProfile = array of TProfSection;

const
  PROF_WRITE = 0;
  PROF_DELETE_KEY = 1;
  PROF_ERASE_SECTION = 2;

// Wine's PROFILE_isspaceW: C isspace or ^Z
function ProfSpace(C: Char): Boolean; inline;
begin
  Result := (C = ' ') or ((C >= #9) and (C <= #13)) or (C = #26);
end;

function ProfTrim(const S: string): string;
var
  A, B: Integer;
begin
  A := 1;
  B := Length(S);
  while (A <= B) and ProfSpace(S[A]) do
    Inc(A);
  while (B >= A) and ProfSpace(S[B]) do
    Dec(B);
  Result := Copy(S, A, B - A + 1);
end;

// S as a C string sees it (the profile API takes PChars and keeps names and values as C strings): cut
// at the first #0
function ProfCStr(const S: string): string;
var
  Z: Integer;
begin
  Z := Pos(#0, S);
  if (Z > 0) then
    Result := Copy(S, 1, Z - 1)
  else
    Result := S;
end;

// Wine's PROFILE_Load: section 0 is the nameless one (keys before the first section)
function ProfParse(const Data: string): TProfile;
var
  P, E, N, J, Eq: Integer;
  Line, Name: string;
  Key: TProfKey;
begin
  SetLength(Result, 1);
  Result[0].Name := '';
  N := 0;
  P := 1;
  while (P <= Length(Data)) do
  begin
    // a CR or an LF ends a line (oracle probe ini_special: 'a'#13'$K=v' saves as two keys)
    E := P;
    while (E <= Length(Data)) and (Data[E] <> #10) and (Data[E] <> #13) do
      Inc(E);
    Line := ProfTrim(Copy(Data, P, E - P));
    P := E + 1;
    if (Line = '') then
      Continue;
    if (Line[1] = '[') then
    begin
      J := Length(Line);
      while (J > 1) and (Line[J] <> ']') do
        Dec(J);
      if (J > 1) then
      begin
        Inc(N);
        SetLength(Result, N + 1);
        Result[N].Name := ProfTrim(ProfCStr(Copy(Line, 2, J - 2)));
        Continue;
      end;
      // no ']': a key line, as in Wine
    end;
    Eq := 0;
    if (Line[1] <> ';') then
      Eq := Pos('=', Line);
    Key.HasValue := (Eq > 0);
    if Key.HasValue then
    begin
      Name := Copy(Line, 1, Eq - 1);
      while (Name <> '') and ProfSpace(Name[Length(Name)]) do
        SetLength(Name, Length(Name) - 1);
      Key.Value := ProfCStr(ProfTrim(Copy(Line, Eq + 1, MaxInt)));
    end
    else
    begin
      Name := Line;
      Key.Value := '';
    end;
    if (Name = '') then
      Continue;
    Key.Name := ProfCStr(Name);
    SetLength(Result[N].Keys, Length(Result[N].Keys) + 1);
    Result[N].Keys[High(Result[N].Keys)] := Key;
  end;
end;

// Wine's PROFILE_Save
function ProfText(const Prof: TProfile): string;
var
  I, J: Integer;
begin
  Result := '';
  for I := 0 to High(Prof) do
  begin
    if (Prof[I].Name <> '') then
      Result := Result + '[' + Prof[I].Name + ']' + #13#10;
    for J := 0 to High(Prof[I].Keys) do
      if Prof[I].Keys[J].HasValue then
        Result := Result + Prof[I].Keys[J].Name + '=' + Prof[I].Keys[J].Value + #13#10
      else
        Result := Result + Prof[I].Keys[J].Name + #13#10;
  end;
end;

// the file's bytes; FALSE (and '') when it does not exist
function ProfRead(const FileName: string; out Data: string): Boolean;
var
  H: THandle;
  Size: Int64;
begin
  Data := '';
  Result := (FileName <> '') and SysUtils.FileExists(FileName);
  if not Result then
    Exit;
  H := FileOpen(FileName, fmOpenRead or fmShareDenyNone);
  if (H <> THandle(-1)) then
  try
    Size := FileSeek(H, Int64(0), fsFromEnd);
    FileSeek(H, 0, fsFromBeginning);
    SetLength(Data, Size);
    if (Size > 0) and (FileRead(H, Data[1], Size) <> Size) then
      SetLength(Data, 0);
  finally
    FileClose(H);
  end;
end;

// Wine's PROFILE_Find: the first section named Section (blanks around it ignored), -1 if none
function ProfFindSection(const Prof: TProfile; const Section: string): Integer;
var
  I: Integer;
  Sec: string;
begin
  Sec := ProfTrim(ProfCStr(Section));
  for I := 1 to High(Prof) do
    if (Prof[I].Name <> '') and (CompareText(Prof[I].Name, Sec) = 0) then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

// the first key named Ident in section S, -1 if none
function ProfFindKey(const Prof: TProfile; S: Integer; const Ident: string): Integer;
var
  I: Integer;
  Id: string;
begin
  Result := -1;
  if (S < 0) then
    Exit;
  Id := ProfTrim(ProfCStr(Ident));
  for I := 0 to High(Prof[S].Keys) do
    if (CompareText(Prof[S].Keys[I].Name, Id) = 0) then
    begin
      Result := I;
      Exit;
    end;
end;

const
  // Delphi's TIniFile.ReadString buffer (array[0..2047] of Char), so at most 2047 bytes come back
  PROF_READ_BUFFER = 2048;

// Wine's PROFILE_CopyEntry with strip_quote, into a buffer of PROF_READ_BUFFER characters
function ProfCopyEntry(const Value: string): string;
var
  V: string;
  Quote: Boolean;
begin
  V := ProfCStr(Value);
  Quote := (Length(V) > 1) and ((V[1] = '''') or (V[1] = '"')) and (V[Length(V)] = V[1]);
  if Quote then
    Delete(V, 1, 1);
  Result := Copy(V, 1, PROF_READ_BUFFER - 1);
  if Quote and (PROF_READ_BUFFER >= Length(V)) then
    SetLength(Result, Length(Result) - 1);
end;

function TIniFile.ReadString(const Section, Ident, Default: string): string;
var
  Data, Def: string;
  Prof: TProfile;
  S, K: Integer;
begin
  // GetPrivateProfileString(Section, Ident, Default, Buffer, 2048, FileName); the default loses its
  // trailing blanks (Wine's GetPrivateProfileStringW)
  Def := ProfCStr(Default);
  while (Length(Def) > 0) and (Def[Length(Def)] = ' ') do
    SetLength(Def, Length(Def) - 1);
  ProfRead(FileName, Data);
  Prof := ProfParse(Data);
  S := ProfFindSection(Prof, Section);
  K := ProfFindKey(Prof, S, Ident);
  if (K >= 0) and Prof[S].Keys[K].HasValue then
    Result := ProfCopyEntry(Prof[S].Keys[K].Value)
  else
    Result := ProfCopyEntry(Def);
end;

procedure TIniFile.ReadSection(const Section: string; Strings: TStrings);
var
  Data: string;
  Prof: TProfile;
  S, I: Integer;
begin
  // GetPrivateProfileString(Section, nil, nil, ...): the key names of the first such section, without
  // comments (';') and lines without '=' (Wine's PROFILE_GetSection)
  Strings.BeginUpdate;
  try
    Strings.Clear;
    ProfRead(FileName, Data);
    Prof := ProfParse(Data);
    S := ProfFindSection(Prof, Section);
    if (S >= 0) then
      for I := 0 to High(Prof[S].Keys) do
        if Prof[S].Keys[I].HasValue and (Prof[S].Keys[I].Name[1] <> ';') then
          Strings.Add(Prof[S].Keys[I].Name);
  finally
    Strings.EndUpdate;
  end;
end;

procedure TIniFile.ReadSections(Strings: TStrings);
var
  Data: string;
  Prof: TProfile;
  I: Integer;
begin
  // GetPrivateProfileString(nil, nil, nil, ...): every named section in file order, duplicates too
  Strings.BeginUpdate;
  try
    Strings.Clear;
    ProfRead(FileName, Data);
    Prof := ProfParse(Data);
    for I := 1 to High(Prof) do
      if (Prof[I].Name <> '') then
        Strings.Add(Prof[I].Name);
  finally
    Strings.EndUpdate;
  end;
end;

procedure TIniFile.ProfileWrite(const Section, Ident, Value: string; Op: Integer);
var
  H: THandle;
  Data, Sec, Id, V: string;
  Prof: TProfile;
  S, K: Integer;
  I: Integer;
begin
  // WritePrivateProfileString(Section, Ident or nil, Value or nil, FileName)
  if not ProfRead(FileName, Data) and (Op <> PROF_WRITE) then
    Exit; // nothing to delete: no file is created
  Prof := ProfParse(Data);
  Sec := ProfTrim(ProfCStr(Section));
  Id := ProfTrim(ProfCStr(Ident));
  S := ProfFindSection(Prof, Section);
  K := ProfFindKey(Prof, S, Ident);
  case Op of
    PROF_ERASE_SECTION:
      begin
        if (S < 0) then
          Exit;
        for I := S to High(Prof) - 1 do
          Prof[I] := Prof[I + 1];
        SetLength(Prof, Length(Prof) - 1);
      end;
    PROF_DELETE_KEY:
      begin
        if (K < 0) then
          Exit;
        for I := K to High(Prof[S].Keys) - 1 do
          Prof[S].Keys[I] := Prof[S].Keys[I + 1];
        SetLength(Prof[S].Keys, Length(Prof[S].Keys) - 1);
      end;
  else
    begin
      V := ProfCStr(Value);
      I := 1;
      while (I <= Length(V)) and ProfSpace(V[I]) do
        Inc(I);
      Delete(V, 1, I - 1);
      if (S < 0) then
      begin
        SetLength(Prof, Length(Prof) + 1);
        S := High(Prof);
        Prof[S].Name := Sec;
        Prof[S].Keys := nil;
      end;
      if (K < 0) then
      begin
        SetLength(Prof[S].Keys, Length(Prof[S].Keys) + 1);
        K := High(Prof[S].Keys);
        Prof[S].Keys[K].Name := Id;
        Prof[S].Keys[K].HasValue := FALSE;
      end
      else if Prof[S].Keys[K].HasValue and (Prof[S].Keys[K].Value = V) then
        Exit; // no change needed: the file is not written
      Prof[S].Keys[K].Value := V;
      Prof[S].Keys[K].HasValue := TRUE;
    end;
  end;
  Data := ProfText(Prof);
  H := FileCreate(FileName);
  if (H = THandle(-1)) then
    raise EIniFileException.CreateFmt('Unable to write to %s', [FileName]);
  try
    if (Length(Data) > 0) and (FileWrite(H, Data[1], Length(Data)) <> Length(Data)) then
      raise EIniFileException.CreateFmt('Unable to write to %s', [FileName]);
  finally
    FileClose(H);
  end;
  ReadIniValues; // later reads through this object see the file as written
end;

procedure TIniFile.WriteString(const Section, Ident, Value: String);
begin
  ProfileWrite(Section, Ident, Value, PROF_WRITE);
end;

procedure TIniFile.DeleteKey(const Section, Ident: String);
begin
  ProfileWrite(Section, Ident, '', PROF_DELETE_KEY);
end;

procedure TIniFile.EraseSection(const Section: string);
begin
  ProfileWrite(Section, '', '', PROF_ERASE_SECTION);
end;

procedure TIniFile.UpdateFile;
begin
  // Delphi's UpdateFile flushes the system's profile cache; every write above is already on disk
end;

initialization
  SetUnitResourceStrings('sysconst', @DelphiResourceString, nil);
  SetUnitResourceStrings('rtlconsts', @DelphiResourceString, nil);

end.
