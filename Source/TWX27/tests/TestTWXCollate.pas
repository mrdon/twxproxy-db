{ TWXCollate against the Windows data in tests/traps/collation/windows/api (what CompareStringA,
  LCMapStringA and CharUpperBuffA/CharLowerBuffA returned for the original's locale on a real
  Windows run; see tests/traps/collation/README.md). Every recorded value is compared. }
unit TestTWXCollate;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestTWXCollate = class(TTestCase)
  published
    procedure TestSingleByteMatrices;
    procedure TestSortKeys;
    procedure TestSortKeysExhaustive;
    procedure TestPairs;
    procedure TestSorts;
    procedure TestCaseMaps;
    procedure TestStringReplaceAndAnsiPos;
    procedure TestStringListFindAndDuplicates;
    procedure TestSortPerformance;
  end;

implementation

uses
  gzio,
  Utility,
  TWXCollate;

var
  DataDir: string;

function Unhex(const H: string): AnsiString;
var
  I: Integer;
begin
  if (H = '_') then
  begin
    Result := '';
    Exit;
  end;
  SetLength(Result, Length(H) div 2);
  for I := 1 to Length(Result) do
    Result[I] := AnsiChar(StrToInt('$' + Copy(H, 2 * I - 1, 2)));
end;

function Hex(const S: AnsiString): string;
var
  I: Integer;
begin
  if (S = '') then
  begin
    Result := '_';
    Exit;
  end;
  Result := '';
  for I := 1 to Length(S) do
    Result := Result + LowerCase(IntToHex(Ord(S[I]), 2));
end;

function LoadLines(const Name: string): TStringList;
begin
  Result := TStringList.Create;
  Result.LoadFromFile(DataDir + '/' + Name);
end;

// fields of a line split at tabs or spaces
procedure Fields(const Line: string; Into: TStrings);
var
  I, Start: Integer;
begin
  Into.Clear;
  Start := 1;
  for I := 1 to Length(Line) + 1 do
    if (I > Length(Line)) or (Line[I] = #9) or (Line[I] = ' ') then
    begin
      Into.Add(Copy(Line, Start, I - Start));
      Start := I + 1;
    end;
end;

function CmpChar(R: Integer): Char;
begin
  if (R < 0) then
    Result := '<'
  else if (R > 0) then
    Result := '>'
  else
    Result := '=';
end;

procedure TTestTWXCollate.TestSingleByteMatrices;
var
  L: TStringList;
  IC: Boolean;
  A, B, Bad, N: Integer;
  Name, Msg: string;
begin
  // CompareStringA of every pair of one-byte strings, flags 0 and NORM_IGNORECASE
  Msg := '';
  N := 0;
  Bad := 0;
  for IC := FALSE to TRUE do
  begin
    if IC then Name := 'cmp1-ic.txt' else Name := 'cmp1-0.txt';
    L := LoadLines(Name);
    try
      AssertEquals(Name + ' rows', 256, L.Count);
      for A := 0 to 255 do
        for B := 0 to 255 do
        begin
          Inc(N);
          if (CmpChar(CompareCollate(AnsiChar(A), AnsiChar(B), IC)) <> L[A][B + 1]) then
          begin
            Inc(Bad);
            if (Bad <= 5) then
              Msg := Msg + Format(' %s[%d,%d]=%s port %s', [Name, A, B, L[A][B + 1],
                CmpChar(CompareCollate(AnsiChar(A), AnsiChar(B), IC))]);
          end;
        end;
    finally
      L.Free;
    end;
  end;
  AssertEquals('single-byte CompareStringA results that differ:' + Msg, 0, Bad);
  WriteLn('  (collation: ', N, ' single-byte CompareStringA results identical to Windows)');
end;

// checks hex <TAB> key0 <TAB> keyIC lines; also that ordering the strings by the Windows keys
// and by CompareCollate agree for neighbours in Windows order (the keys' implied order)
procedure CheckKeyLines(Lines: TStrings; const Name: string; out N, Bad: Integer; var Msg: string);
var
  F: TStringList;
  I: Integer;
  S: AnsiString;
begin
  N := 0;
  Bad := 0;
  F := TStringList.Create;
  try
    for I := 0 to Lines.Count - 1 do
    begin
      if (Lines[I] = '') then
        Continue;
      Fields(Lines[I], F);
      S := Unhex(F[0]);
      if (F[1] <> '!') then
      begin
        Inc(N);
        if (Hex(SortKey(S, FALSE)) <> F[1]) then
        begin
          Inc(Bad);
          if (Bad <= 5) then
            Msg := Msg + LineEnding + '    ' + Name + ' ' + F[0] + ' windows ' + F[1] + ' port ' + Hex(SortKey(S, FALSE));
        end;
      end;
      if (F[2] <> '!') then
      begin
        Inc(N);
        if (Hex(SortKey(S, TRUE)) <> F[2]) then
        begin
          Inc(Bad);
          if (Bad <= 5) then
            Msg := Msg + LineEnding + '    ' + Name + ' ' + F[0] + ' IC windows ' + F[2] + ' port ' + Hex(SortKey(S, TRUE));
        end;
      end;
    end;
  finally
    F.Free;
  end;
end;

function KeyOrder(List: TStringList; Index1, Index2: Integer): Integer;
begin
  // the Windows keys (hex of equal length per byte) compare like the bytes they encode, except
  // that a shorter key that is a prefix sorts first: compare as byte strings
  Result := CompareStr(Unhex(List.Names[Index1]), Unhex(List.Names[Index2]));
end;

procedure TTestTWXCollate.TestSortKeys;
var
  L, F, Order: TStringList;
  N, Bad, I, Pairs, BadOrder: Integer;
  Msg: string;
  IC: Boolean;
  R: Integer;
begin
  L := LoadLines('keys.tsv');
  F := TStringList.Create;
  Order := TStringList.Create;
  try
    Msg := '';
    CheckKeyLines(L, 'keys.tsv', N, Bad, Msg);
    AssertEquals('sort keys that differ from LCMapStringA:' + Msg, 0, Bad);
    // implied order: neighbours in Windows key order compare the same way in the port
    Pairs := 0;
    BadOrder := 0;
    for IC := FALSE to TRUE do
    begin
      Order.Clear;
      for I := 0 to L.Count - 1 do
      begin
        Fields(L[I], F);
        if (F[1] <> '!') then
          if IC then
            Order.Add(F[2] + '=' + F[0])
          else
            Order.Add(F[1] + '=' + F[0]);
      end;
      Order.CustomSort(@KeyOrder);
      for I := 0 to Order.Count - 2 do
      begin
        Inc(Pairs);
        R := CompareStr(Unhex(Order.Names[I]), Unhex(Order.Names[I + 1]));
        if (CmpChar(R) <> CmpChar(CompareCollate(Unhex(Order.ValueFromIndex[I]),
          Unhex(Order.ValueFromIndex[I + 1]), IC))) then
          Inc(BadOrder);
      end;
    end;
    AssertEquals('neighbours in Windows key order that compare differently', 0, BadOrder);
    WriteLn('  (collation: ', N, ' corpus sort keys identical to Windows; ', Pairs,
      ' neighbour comparisons in Windows key order agree)');
  finally
    L.Free;
    F.Free;
    Order.Free;
  end;
end;

function ReadGz(const Path: string): TStringList;
var
  G: gzFile;
  Buf: array[0..65535] of AnsiChar;
  N: Integer;
  S: AnsiString;
begin
  Result := TStringList.Create;
  G := gzopen(Path, 'rb');
  if (G = nil) then
    raise Exception.Create('cannot open ' + Path);
  S := '';
  try
    repeat
      N := gzread(G, @Buf[0], SizeOf(Buf));
      if (N > 0) then
      begin
        SetLength(S, Length(S) + N);
        Move(Buf[0], S[Length(S) - N + 1], N);
      end;
    until (N <= 0);
  finally
    gzclose(G);
  end;
  Result.Text := S;
end;

procedure TTestTWXCollate.TestSortKeysExhaustive;
const
  Names: array[0..1] of string = ('keys2.tsv.gz', 'keys3.tsv.gz');
var
  L: TStringList;
  N, Bad, Total, K: Integer;
  Msg, Name: string;
begin
  // every 2-byte string, and every 3-byte string over a 27-byte alphabet of special cases
  Msg := '';
  Total := 0;
  for K := 0 to 1 do
  begin
    Name := Names[K];
    L := ReadGz(DataDir + '/' + Name);
    try
      CheckKeyLines(L, Name, N, Bad, Msg);
      AssertEquals('sort keys that differ from LCMapStringA:' + Msg, 0, Bad);
      Inc(Total, N);
    finally
      L.Free;
    end;
  end;
  WriteLn('  (collation: ', Total, ' exhaustive 2- and 3-byte sort keys identical to Windows)');
end;

procedure TTestTWXCollate.TestPairs;
var
  L, F: TStringList;
  I, N, Bad: Integer;
  A, B: AnsiString;
  Msg: string;
begin
  L := LoadLines('pairs.tsv');
  F := TStringList.Create;
  try
    N := 0;
    Bad := 0;
    Msg := '';
    for I := 0 to L.Count - 1 do
    begin
      Fields(L[I], F);
      A := Unhex(F[0]);
      B := Unhex(F[1]);
      Inc(N, 4);
      if (CmpChar(AnsiCompareStr(A, B)) <> F[2]) or (CmpChar(AnsiCompareText(A, B)) <> F[3]) or
         (AnsiSameStr(A, B) <> (F[2] = '=')) or (AnsiSameText(A, B) <> (F[3] = '=')) then
      begin
        Inc(Bad);
        if (Bad <= 5) then
          Msg := Msg + LineEnding + '    ' + L[I] + ' port ' + CmpChar(AnsiCompareStr(A, B)) + ' ' +
            CmpChar(AnsiCompareText(A, B));
      end;
    end;
    AssertEquals('pairs that compare differently from CompareStringA:' + Msg, 0, Bad);
    WriteLn('  (collation: ', L.Count, ' pairs, ', N, ' AnsiCompareStr/Text and AnsiSameStr/Text results identical to Windows)');
  finally
    L.Free;
    F.Free;
  end;
end;

procedure TTestTWXCollate.TestSorts;
var
  Src, Exp, F, Got: TStringList;
  Plain: TStringList;
  I, J, Bad, N: Integer;
  S: string;
begin
  // lists sorted on Windows by Delphi 2007's TStringList.QuickSort with CompareStringA
  // (NORM_IGNORECASE); here by TTWXStringList.Sort and by Utility.SortStringsDelphi (sortArray)
  Src := TStringList.Create;
  Src.LoadFromFile(ExpandFileName(DataDir + '/../../input/lists.txt'));
  Exp := LoadLines('sorts.txt');
  F := TStringList.Create;
  Got := TTWXStringList.Create;
  Plain := TStringList.Create;
  try
    AssertEquals('lists', Src.Count, Exp.Count);
    Bad := 0;
    N := 0;
    for I := 0 to Src.Count - 1 do
    begin
      Fields(Src[I], F);
      Got.Clear;
      Plain.Clear;
      for J := 0 to F.Count - 1 do
      begin
        Got.Add(Unhex(F[J]));
        Plain.Add(Unhex(F[J]));
      end;
      Inc(N, Got.Count);
      Got.Sort;
      SortStringsDelphi(Plain);
      S := '';
      for J := 0 to Got.Count - 1 do
      begin
        if (J > 0) then
          S := S + ' ';
        S := S + Hex(Got[J]);
      end;
      if (S <> Exp[I]) then
        Inc(Bad);
      S := '';
      for J := 0 to Plain.Count - 1 do
      begin
        if (J > 0) then
          S := S + ' ';
        S := S + Hex(Plain[J]);
      end;
      if (S <> Exp[I]) then
        Inc(Bad);
    end;
    AssertEquals('sorted lists that differ from Windows (TTWXStringList and SortStringsDelphi)', 0, Bad);
    WriteLn('  (collation: ', Src.Count, ' lists of ', N, ' strings sorted exactly as on Windows, twice)');
  finally
    Src.Free;
    Exp.Free;
    F.Free;
    Got.Free;
    Plain.Free;
  end;
end;

procedure TTestTWXCollate.TestCaseMaps;
var
  L, F: TStringList;
  I, C: Integer;
begin
  L := LoadLines('bytes.tsv');
  F := TStringList.Create;
  try
    C := 0;
    for I := 0 to L.Count - 1 do
    begin
      if (Copy(L[I], 1, 1) = '#') then
        Continue;
      Fields(L[I], F);
      AssertEquals('AnsiUpperCase of ' + F[0], F[2], Hex(AnsiUpperCase(Unhex(F[0]))));
      AssertEquals('AnsiLowerCase of ' + F[0], F[3], Hex(AnsiLowerCase(Unhex(F[0]))));
      Inc(C);
    end;
    AssertEquals('bytes', 256, C);
    WriteLn('  (collation: AnsiUpperCase/AnsiLowerCase of all 256 bytes identical to CharUpperBuffA/CharLowerBuffA)');
  finally
    L.Free;
    F.Free;
  end;
end;

procedure TTestTWXCollate.TestStringReplaceAndAnsiPos;
begin
  // Delphi 2007 semantics (what the original prints for replaceText: tests/traps p_coll_repl):
  // the search stops at the first NUL of either string
  AssertEquals('b'#0'a', StringReplace('a'#0'a', 'a', 'b', [rfReplaceAll]));
  AssertEquals('xQy', StringReplace('xa'#0'by', 'a'#0'c', 'Q', [rfReplaceAll]));
  AssertEquals('abcabc', StringReplace('abcabc', '', 'z', [rfReplaceAll]));
  AssertEquals('-aX', StringReplace('xaX', 'X', '-', [rfIgnoreCase]));
  AssertEquals('a-b-c', StringReplace('aXbxc', 'x', '-', [rfReplaceAll, rfIgnoreCase]));
  // AnsiUpperCase is CharUpperBuffA: high-bit letters are case-folded as well
  AssertEquals(#$E9'E'#$E9, StringReplace(#$E9#$C9#$E9, #$C9, 'E', [rfReplaceAll]));
  AssertEquals('EEE', StringReplace(#$E9#$C9#$E9, #$C9, 'E', [rfReplaceAll, rfIgnoreCase]));
  AssertEquals(0, AnsiPos('a', #0'a'));
  AssertEquals(2, AnsiPos('b'#0'x', 'ab'));
  AssertEquals(0, AnsiPos('', 'ab'));
  AssertTrue(ContainsText('x'#$E9'y', #$C9));
  AssertFalse(ContainsText('x'#0#179, #179));
  AssertFalse(ContainsText('abc', ''));
end;

procedure TTestTWXCollate.TestStringListFindAndDuplicates;
var
  L: TTWXStringList;
  I: Integer;
begin
  // Delphi 2007 TStringList with CompareStrings = AnsiCompareText (CompareString word sort):
  // 'co-op' and 'coop' differ (only at the special level), 'Coop' and 'coop' are equal
  L := TTWXStringList.Create;
  try
    L.Sorted := TRUE;
    L.Duplicates := dupIgnore;
    L.Add('coop');
    L.Add('co-op');
    L.Add('Coop');
    L.Add('a'#0); // NUL is ignored: equal to 'a'
    L.Add('a');
    AssertEquals('count', 3, L.Count);
    AssertEquals('a'#0, L[0]);
    AssertEquals('coop', L[1]);
    AssertEquals('co-op', L[2]);
    AssertEquals(1, L.IndexOf('COOP'));
    AssertEquals(2, L.IndexOf('co-op'));
    AssertEquals(-1, L.IndexOf('co op'));
    AssertTrue(L.Find('A', I));
    AssertEquals(0, I);
    L.Duplicates := dupError;
    try
      L.Add('COOP');
      Fail('dupError');
    except
      on EStringListError do ;
    end;
    L.Sorted := FALSE;
    L.CaseSensitive := TRUE;
    AssertEquals('case-sensitive linear IndexOf', -1, L.IndexOf('COOP'));
    AssertEquals(1, L.IndexOf('coop'));
  finally
    L.Free;
  end;
end;

procedure TTestTWXCollate.TestSortPerformance;
var
  L: TStringList;
  I, J: Integer;
  S: string;
  T0: QWord;
  Seed: Cardinal;
begin
  // 10,000 random words (letters, digits, punctuation, high-bit bytes): sortArray's sort
  L := TStringList.Create;
  try
    Seed := 12345;
    for I := 1 to 10000 do
    begin
      S := '';
      Seed := Seed * 1103515245 + 12345;
      for J := 1 to 3 + (Seed shr 16) mod 10 do
      begin
        Seed := Seed * 1103515245 + 12345;
        S := S + AnsiChar(32 + (Seed shr 16) mod 224);
      end;
      L.Add(S);
    end;
    T0 := GetTickCount64;
    SortStringsDelphi(L);
    WriteLn('  (collation: sorting 10,000 strings with SortStringsDelphi took ', GetTickCount64 - T0, ' ms)');
    for I := 0 to L.Count - 2 do
      AssertTrue('sorted', AnsiCompareText(L[I], L[I + 1]) <= 0);
  finally
    L.Free;
  end;
end;

initialization
  DataDir := GetEnvironmentVariable('TWX_TRAPS_DIR');
  if (DataDir = '') then
    DataDir := 'tests/traps';
  DataDir := ExpandFileName(DataDir + '/collation/windows/api');
  RegisterTest(TTestTWXCollate);

end.
