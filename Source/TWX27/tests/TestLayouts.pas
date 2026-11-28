{ Persisted layouts. Record sizes and field offsets are asserted at compile time in the units that
  declare them (Database, Log, ScriptCmp, ScriptCmd, TWXExport: a drift fails the build). These
  tests cover what a compile-time assert cannot: the bytes the real Database unit writes. }
unit TestLayouts;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestLayouts = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestRecordSizes;
    procedure TestFreshDatabaseBytes;
    procedure TestDynamicRecordEnvelope;
    procedure TestWriteRichDatabaseForT2;
  end;

var
  T2OutDir: string;

implementation

uses
  Global,
  Database,
  Log,
  TestModules;

procedure TTestLayouts.SetUp;
begin
  FDir := MakeTempDir('twxlayout');
  CreateModules(FDir);
end;

procedure TTestLayouts.TearDown;
begin
  FreeModules;
  DeleteTree(FDir);
end;

procedure TTestLayouts.TestRecordSizes;
begin
  // the same numbers as the compile-time asserts, visible in the test log
  AssertEquals('TDataHeader', 720, SizeOf(TDataHeader));
  AssertEquals('TSector', 352, SizeOf(TSector));
  AssertEquals('TPort', 64, SizeOf(TPort));
  AssertEquals('TSpaceObject', 48, SizeOf(TSpaceObject));
  AssertEquals('TTrader', 132, SizeOf(TTrader));
  AssertEquals('TShip', 132, SizeOf(TShip));
  AssertEquals('TPlanet', 48, SizeOf(TPlanet));
  AssertEquals('TSectorVar', 56, SizeOf(TSectorVar));
  AssertEquals('TLogEntry', 7, SizeOf(TLogEntry));
  AssertEquals('TFighterType', 1, SizeOf(TFighterType));
  AssertEquals('TSectorExploredType', 1, SizeOf(TSectorExploredType));
end;

procedure TTestLayouts.TestFreshDatabaseBytes;
var
  Head: PDataHeader;
  B: string;
  I: Integer;
begin
  Head := GetBlankHeader;
  Head^.Sectors := 10;
  TWXDatabase.CreateDatabase('data\fresh.xdb', Head^);
  FreeMem(Head);
  B := ReadFileBytes(FDir + '/data/fresh.xdb');
  AssertEquals('size = 720 + (N+1)*352', 720 + 11 * 352, Length(B));
  AssertEquals('ProgramName length byte', 12, Ord(B[1]));
  AssertEquals('ProgramName', 'TWX DATABASE', Copy(B, 2, 12));
  AssertEquals('Version @13', 9, Ord(B[14]));
  AssertEquals('Sectors @14', 10, Ord(B[15]) + Ord(B[16]) shl 8);
  AssertEquals('Address @22', '<Server>', Copy(B, 24, Ord(B[23])));
  AssertEquals('ServerPort @104', 2002, Ord(B[105]) + Ord(B[106]) shl 8);
  AssertEquals('ListenPort @106', 2300, Ord(B[107]) + Ord(B[108]) shl 8);
  for I := 0 to 10 do
    AssertEquals('Density @324 of sector ' + IntToStr(I), #$FF#$FF#$FF#$FF, Copy(B, 720 + I * 352 + 325, 4));
end;

procedure TTestLayouts.TestDynamicRecordEnvelope;
var
  Head: PDataHeader;
  S: TSector;
  Planets: TList;
  P1, P2: PPlanet;
  B: string;
  Start, Rec1, Rec2: Integer;

  function I32(Ofs: Integer): Integer;
  begin
    Move(B[Ofs + 1], Result, 4);
  end;

begin
  Head := GetBlankHeader;
  Head^.Sectors := 10;
  TWXDatabase.CreateDatabase('data\dyn.xdb', Head^);
  FreeMem(Head);
  TWXDatabase.OpenDataBase('data\dyn.xdb', 0);
  AssertTrue('open', TWXDatabase.DataBaseOpen);

  TWXDatabase.NULLSector(S);
  S.Warp[1] := 2;
  New(P1);
  New(P2);
  TWXDatabase.NULLPlanet(P1^);
  TWXDatabase.NULLPlanet(P2^);
  P1^.Name := 'Alpha';
  P2^.Name := 'Beta';
  Planets := TList.Create;
  Planets.Add(P1);
  Planets.Add(P2);
  TWXDatabase.SaveSector(S, 5, nil, nil, Planets);
  Dispose(P1);
  Dispose(P2);
  Planets.Free;
  TWXDatabase.CloseDataBase;

  B := ReadFileBytes(FDir + '/data/dyn.xdb');
  Start := 720 + 11 * 352;
  // WriteRecordList writes the last list element first: Beta at Start, Alpha after it
  AssertEquals('two 7-byte envelopes + 48-byte TPlanet payloads', Start + 2 * (7 + 48), Length(B));
  Rec2 := Start;
  Rec1 := Start + 7 + 48;
  AssertEquals('sector 5 Planets @340 = envelope of the first planet', Rec1, I32(720 + 5 * 352 + 340));
  AssertEquals('envelope Size', 48, Ord(B[Rec1 + 1]) + Ord(B[Rec1 + 2]) shl 8);
  AssertEquals('envelope InUse', 1, Ord(B[Rec1 + 3]));
  AssertEquals('envelope Next', Rec2, I32(Rec1 + 3));
  AssertEquals('payload Name', 'Alpha', Copy(B, Rec1 + 7 + 2, Ord(B[Rec1 + 8])));
  AssertEquals('last envelope Next', 0, I32(Rec2 + 3));
  AssertEquals('Warp[1] @0', 2, Ord(B[720 + 5 * 352 + 1]));
  AssertEquals('Warps @328', 1, Ord(B[720 + 5 * 352 + 329]));
end;

procedure TTestLayouts.TestWriteRichDatabaseForT2;
var
  Head: PDataHeader;
  S: TSector;
  Ships, Traders, Planets: TList;
  I: Integer;
  Sh: PShip;
  Tr: PTrader;
  Pl: PPlanet;
begin
  // A database with every kind of linked record, written by the port's Database unit; T2
  // (tests/t2/run_t2.py) dumps it with twxdump and with the independent Python reader.
  Head := GetBlankHeader;
  Head^.Sectors := 20;
  Head^.Address := 'host'; // leaves '<Server>' slack, as the oracle's Setup form does
  Head^.LoginName := 'pilot' + #233;
  Head^.Game := 'A';
  TWXDatabase.CreateDatabase('data\rich.xdb', Head^);
  FreeMem(Head);
  TWXDatabase.OpenDataBase('data\rich.xdb', 0);
  for I := 1 to 20 do
  begin
    TWXDatabase.NULLSector(S);
    S.Warp[1] := (I mod 20) + 1;
    if (I mod 3 = 0) then
      S.Warp[2] := ((I + 6) mod 20) + 1;
    S.Constellation := 'The Federation' + #179;
    S.Explored := etHolo;
    S.Density := I * 10;
    S.UpDate := 46000.5 + I;
    if (I = 7) then
    begin
      S.SPort.Name := 'Port Seven';
      S.SPort.ClassIndex := 3;
      S.SPort.BuyProduct[ptOrganics] := TRUE;
      S.SPort.ProductAmount[ptFuelOre] := 2500;
      S.SPort.ProductPercent[ptEquipment] := 87;
      S.SPort.UpDate := 46010.25;
      S.Figs.Quantity := 1234;
      S.Figs.Owner := 'Corp 1';
      S.Figs.FigType := ftDefensive;
    end;
    Ships := nil;
    Traders := nil;
    Planets := nil;
    if (I mod 4 = 0) then
    begin
      Ships := TList.Create;
      New(Sh);
      TWXDatabase.NULLShip(Sh^);
      Sh^.Name := 'Hulk';
      Sh^.Owner := 'nobody';
      Sh^.ShipType := 'Scout';
      Sh^.Figs := 5;
      Ships.Add(Sh);
      Traders := TList.Create;
      New(Tr);
      TWXDatabase.NULLTrader(Tr^);
      Tr^.Name := 'Trader ' + IntToStr(I);
      Tr^.ShipType := 'Merchant';
      Tr^.ShipName := 'Bucket';
      Tr^.Figs := -1;
      Traders.Add(Tr);
      Planets := TList.Create;
      New(Pl);
      TWXDatabase.NULLPlanet(Pl^);
      Pl^.Name := 'Terra';
      Planets.Add(Pl);
      New(Pl);
      TWXDatabase.NULLPlanet(Pl^);
      Pl^.Name := 'Luna';
      Planets.Add(Pl);
    end;
    TWXDatabase.SaveSector(S, I, Ships, Traders, Planets);
    if (Ships <> nil) then
    begin
      Dispose(PShip(Ships[0]));
      Dispose(PTrader(Traders[0]));
      Dispose(PPlanet(Planets[0]));
      Dispose(PPlanet(Planets[1]));
      Ships.Free;
      Traders.Free;
      Planets.Free;
    end;
  end;
  // rewrite one ship list shorter (frees records), sector vars incl. the head-delete quirk
  TWXDatabase.SaveSector(TWXDatabase.LoadSector(8), 8, TList.Create, nil, nil);
  TWXDatabase.SetSectorVar(5, 'BUSTED', '1');
  TWXDatabase.SetSectorVar(5, 'NOTE', 'quiet');
  TWXDatabase.SetSectorVar(6, 'A', 'x');
  TWXDatabase.SetSectorVar(6, 'B', 'y');
  TWXDatabase.SetSectorVar(6, 'A', '');
  TWXDatabase.CloseDataBase;
  AssertTrue('rich database written', FileExists(FDir + '/data/rich.xdb'));
  if (T2OutDir <> '') and ForceDirectories(T2OutDir) then
    WriteFileBytes(T2OutDir + '/port-rich.xdb', ReadFileBytes(FDir + '/data/rich.xdb'));
end;

initialization
  T2OutDir := '';
  if DirectoryExists('out') then
    T2OutDir := ExpandFileName('out/t2/port');
  RegisterTest(TTestLayouts);

end.
