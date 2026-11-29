{
twxdump: T2 tool. Reads a .xdb through the port's real Database unit (TModDatabase, with the
module set created as twxpd does) and prints the canonical JSON dump defined in
tests/t2/README.md; tests/t2/xdbdump.py prints the same JSON from an independent stdlib-Python
reader, and tests/t2 requires the two to be identical.

  twxdump dump <file.xdb>                       canonical JSON on stdout
  twxdump create <out.xdb> <sectors> [k=v ...]  create a fresh database through
                                                TModDatabase.CreateDatabase with a GetBlankHeader
                                                header, fields assigned in FormSetup's order
     keys: address serverport listenport uselogin userlogin loginname password loginscript
           iconfile game
}
program twxdump;

{$APPTYPE CONSOLE}

uses
  SysUtils,
  Classes,
  Core,
  TWXGUIIntf,
  Persistence,
  Global,
  GUI,
  Database,
  Bubble,
  TWXProcess,
  Menu,
  TCP,
  Script,
  Log,
  TWXBrand;

type
  TModuleClass = class of TTWXModule;
  TModuleType = (mtDatabase, mtBubble, mtExtractor, mtMenu, mtServer, mtInterpreter, mtClient, mtLog, mtGUI);

const
  ModuleClasses: array[TModuleType] of TModuleClass = (TModDatabase, TModBubble, TModExtractor, TModMenu, TModServer, TModInterpreter, TModClient, TModLog, TModGUI);

var
  WorkDir, OldDir: string;
  Out: string;

procedure InitModules;
var
  M: TModuleType;
  Module: TTWXModule;
  Globals: ITWXGlobals;
begin
  // a scratch program directory, so opening the database cannot create logs next to the input
  OldDir := GetCurrentDir;
  WorkDir := IncludeTrailingPathDelimiter(GetTempDir(FALSE)) + 'twxdump-' + IntToStr(GetProcessID);
  ForceDirectories(WorkDir); // lint:file-ok real temp path
  SetCurrentDir(WorkDir); // lint:file-ok real temp path
  SetTWXGUIBackend(TNullGUI.Create);
  TWXGlobalVars := TList.Create;
  TWXTimers := TList.Create;
  PersistenceManager := TPersistenceManager.Create(nil);
  for M := Low(TModuleType) to High(TModuleType) do
  begin
    Module := ModuleClasses[M].Create(nil, PersistenceManager);
    if Module.GetInterface(ITWXGlobals, Globals) then
      Globals.ProgramDir := WorkDir;
    Globals := nil;
    case M of
      mtMenu: TWXMenu := Module as TModMenu;
      mtDatabase: TWXDatabase := Module as TModDatabase;
      mtLog: TWXLog := Module as TModLog;
      mtExtractor: TWXExtractor := Module as TModExtractor;
      mtInterpreter: TWXInterpreter := Module as TModInterpreter;
      mtServer: TWXServer := Module as TModServer;
      mtClient: TWXClient := Module as TModClient;
      mtBubble: TWXBubble := Module as TModBubble;
      mtGUI: TWXGUI := Module as TModGUI;
    end;
  end;
end;

procedure DeleteTree(const Dir: string);
var
  SR: TSearchRec;
begin
  if SysUtils.FindFirst(Dir + PathDelim + '*', faAnyFile or faDirectory, SR) = 0 then
  begin
    repeat
      if (SR.Name <> '.') and (SR.Name <> '..') then
        if (SR.Attr and faDirectory) <> 0 then
          DeleteTree(Dir + PathDelim + SR.Name)
        else
          SysUtils.DeleteFile(Dir + PathDelim + SR.Name); // lint:file-ok real temp path
    until SysUtils.FindNext(SR) <> 0;
    SysUtils.FindClose(SR);
  end;
  RemoveDir(Dir); // lint:file-ok real temp path
end;

procedure FinaliseModules;
begin
  TWXInterpreter.Free;
  TWXGUI.Free;
  TWXClient.Free;
  TWXServer.Free;
  TWXLog.Free;
  TWXMenu.Free;
  TWXDatabase.Free;
  TWXBubble.Free;
  TWXExtractor.Free;
  PersistenceManager.Free;
  TWXGlobalVars.Free;
  TWXTimers.Free;
  SetCurrentDir(OldDir); // lint:file-ok real path
  DeleteTree(WorkDir);
end;

// ------------------------------------------------------------------- canonical JSON writer
// Must equal Python json.dumps(obj, ensure_ascii=True, separators=(',', ':')) over the same
// values, strings being the bytes decoded as latin-1.

procedure Emit(const S: string);
begin
  Out := Out + S;
end;

function JStr(const S: string): string;
const
  HexDigits = '0123456789abcdef';
var
  I: Integer;
  C: Byte;
begin
  Result := '"';
  for I := 1 to Length(S) do
  begin
    C := Ord(S[I]);
    case C of
      Ord('"'): Result := Result + '\"';
      Ord('\'): Result := Result + '\\';
      8: Result := Result + '\b';
      9: Result := Result + '\t';
      10: Result := Result + '\n';
      12: Result := Result + '\f';
      13: Result := Result + '\r';
    else
      if (C < $20) or (C >= $80) then
        Result := Result + '\u00' + HexDigits[(C shr 4) + 1] + HexDigits[(C and 15) + 1]
      else
        Result := Result + Chr(C);
    end;
  end;
  Result := Result + '"';
end;

function JInt(I: Int64): string;
begin
  Result := IntToStr(I);
end;

function JDate(const D: TDateTime): string;
var
  Bits: QWord;
begin
  // TDateTime as the raw IEEE-754 bits (no float formatting in the canonical form)
  Move(D, Bits, 8);
  Result := '"' + LowerCase(IntToHex(Bits, 16)) + '"';
end;

procedure EmitSpace(const Name: string; const O: TSpaceObject);
begin
  Emit(JStr(Name) + ':{"quantity":' + JInt(O.Quantity) + ',"owner":' + JStr(O.Owner) +
    ',"type":' + JInt(Byte(O.FigType)) + '}');
end;

procedure DumpDatabase(const FileName: string);
var
  H: TDataHeader;
  S: TSector;
  I, J: Integer;
  P: TProductType;
  List: TList;
  Names: TStringList;
  First: Boolean;
begin
  TWXDatabase.OpenDataBase(FileName, 0);
  if not TWXDatabase.DataBaseOpen then
  begin
    WriteLn(StdErr, 'twxdump: cannot open ' + FileName);
    Halt(1);
  end;

  H := TWXDatabase.DBHeader;
  Emit('{"header":{');
  Emit('"program":' + JStr(H.ProgramName) + ',"version":' + JInt(H.Version) +
    ',"sectors":' + JInt(H.Sectors) + ',"stardock":' + JInt(H.StarDock) +
    ',"alpha_centauri":' + JInt(H.AlphaCentauri) + ',"rylos":' + JInt(H.Rylos) +
    ',"address":' + JStr(H.Address) + ',"description":' + JStr(H.Description) +
    ',"server_port":' + JInt(H.ServerPort) + ',"listen_port":' + JInt(H.ListenPort) +
    ',"login_script":' + JStr(H.LoginScript) + ',"password":' + JStr(H.Password) +
    ',"login_name":' + JStr(H.LoginName) + ',"game":' + JStr(H.Game) +
    ',"icon_file":' + JStr(H.IconFile) + ',"use_rlogin":' + JInt(Byte(H.UseRLogin)) +
    ',"use_login":' + JInt(Byte(H.UseLogin)) + ',"rob_factor":' + JInt(H.RobFactor) +
    ',"steal_factor":' + JInt(H.StealFactor) + ',"last_port_cim":' + JDate(H.LastPortCIM));
  Emit('},"sectors":[');

  for I := 1 to H.Sectors do
  begin
    S := TWXDatabase.LoadSector(I);
    if (I > 1) then
      Emit(',');
    Emit('{"index":' + JInt(I) + ',"warp":[');
    for J := 1 to 6 do
    begin
      if (J > 1) then
        Emit(',');
      Emit(JInt(S.Warp[J]));
    end;
    Emit('],"warps":' + JInt(S.Warps));
    Emit(',"port":{"name":' + JStr(S.SPort.Name) + ',"dead":' + JInt(Byte(S.SPort.Dead)) +
      ',"build_time":' + JInt(S.SPort.BuildTime) + ',"class_index":' + JInt(S.SPort.ClassIndex));
    Emit(',"buy_product":[');
    for P := Low(TProductType) to High(TProductType) do
    begin
      if (P > Low(TProductType)) then
        Emit(',');
      Emit(JInt(Byte(S.SPort.BuyProduct[P])));
    end;
    Emit('],"product_percent":[');
    for P := Low(TProductType) to High(TProductType) do
    begin
      if (P > Low(TProductType)) then
        Emit(',');
      Emit(JInt(S.SPort.ProductPercent[P]));
    end;
    Emit('],"product_amount":[');
    for P := Low(TProductType) to High(TProductType) do
    begin
      if (P > Low(TProductType)) then
        Emit(',');
      Emit(JInt(S.SPort.ProductAmount[P]));
    end;
    Emit('],"update":' + JDate(S.SPort.UpDate) + '}');
    Emit(',"navhaz":' + JInt(S.NavHaz) + ',');
    EmitSpace('figs', S.Figs);
    Emit(',');
    EmitSpace('mines_armid', S.Mines_Armid);
    Emit(',');
    EmitSpace('mines_limpet', S.Mines_Limpet);
    Emit(',"constellation":' + JStr(S.Constellation) + ',"beacon":' + JStr(S.Beacon) +
      ',"update":' + JDate(S.UpDate) + ',"anomaly":' + JInt(Byte(S.Anomaly)) +
      ',"density":' + JInt(S.Density) + ',"explored":' + JInt(Byte(S.Explored)) +
      ',"ships_ofs":' + JInt(S.Ships) + ',"traders_ofs":' + JInt(S.Traders) +
      ',"planets_ofs":' + JInt(S.Planets) + ',"vars_ofs":' + JInt(S.Vars));

    List := TWXDatabase.GetSectorItems(itPlanet, S);
    Emit(',"planets":[');
    for J := 0 to List.Count - 1 do
    begin
      if (J > 0) then
        Emit(',');
      Emit('{"name":' + JStr(PPlanet(List[J])^.Name) + '}');
      FreeMem(List[J]);
    end;
    List.Free;

    List := TWXDatabase.GetSectorItems(itTrader, S);
    Emit('],"traders":[');
    for J := 0 to List.Count - 1 do
    begin
      if (J > 0) then
        Emit(',');
      with PTrader(List[J])^ do
        Emit('{"name":' + JStr(Name) + ',"ship_type":' + JStr(ShipType) + ',"ship_name":' +
          JStr(ShipName) + ',"figs":' + JInt(Figs) + '}');
      FreeMem(List[J]);
    end;
    List.Free;

    List := TWXDatabase.GetSectorItems(itShip, S);
    Emit('],"ships":[');
    for J := 0 to List.Count - 1 do
    begin
      if (J > 0) then
        Emit(',');
      with PShip(List[J])^ do
        Emit('{"name":' + JStr(Name) + ',"owner":' + JStr(Owner) + ',"ship_type":' +
          JStr(ShipType) + ',"figs":' + JInt(Figs) + '}');
      FreeMem(List[J]);
    end;
    List.Free;

    Names := TWXDatabase.ListSectorVars(I);
    Emit('],"vars":[');
    for J := 0 to Names.Count - 1 do
    begin
      if (J > 0) then
        Emit(',');
      Emit('{"name":' + JStr(Names[J]) + ',"value":' + JStr(TWXDatabase.GetSectorVar(I, Names[J])) + '}');
    end;
    Names.Free;

    List := TWXDatabase.GetWarpsIn(I);
    Emit('],"warps_in":[');
    First := TRUE;
    for J := 0 to List.Count - 1 do
    begin
      if not First then
        Emit(',');
      First := FALSE;
      Emit(JInt(PWarpIn(List[J])^.Origin));
    end;
    List.Free; // entries belong to the warp-in cache
    Emit(']}');
  end;
  Emit(']}');
  TWXDatabase.CloseDataBase;
end;

function ToBool(const V: string): Boolean;
begin
  Result := (V = '1') or SameText(V, 'true');
end;

procedure CreateDb(const FileName: string; Sectors: Integer; Args: TStrings);
var
  Head: PDataHeader;

  function Arg(const Key, Default: string): string;
  begin
    if (Args.IndexOfName(Key) >= 0) then
      Result := Args.Values[Key]
    else
      Result := Default;
  end;

begin
  // FormSetup.pas:686-711 (new database): GetBlankHeader, then every field from the form
  Head := GetBlankHeader;
  try
    Head^.Address := Arg('address', '');
    Head^.Sectors := Sectors;
    Head^.ServerPort := StrToInt(Arg('serverport', '2002'));
    Head^.ListenPort := StrToInt(Arg('listenport', '2300'));
    Head^.UseLogin := ToBool(Arg('uselogin', '0'));
    Head^.UseRLogin := ToBool(Arg('userlogin', '0'));
    Head^.LoginName := Arg('loginname', '');
    Head^.Password := Arg('password', '');
    Head^.LoginScript := Arg('loginscript', '');
    Head^.IconFile := Arg('iconfile', '');
    if (Length(Arg('game', '')) > 0) then
      Head^.Game := Arg('game', '')[1]
    else
      Head^.Game := ' ';
    TWXDatabase.CreateDatabase(FileName, Head^);
  finally
    FreeMem(Head);
  end;
end;

var
  Args: TStringList;
  I: Integer;
  F: Text;
  Target: string;
begin
  // absolute before InitModules changes the cwd to the scratch program directory
  Target := ExpandFileName(ParamStr(2));
  if (ParamCount = 1) and (ParamStr(1) = '--version') then
    WriteLn('twxdump: ' + ProductIdentity)
  else if (ParamCount >= 2) and (ParamStr(1) = 'dump') then
  begin
    InitModules;
    try
      DumpDatabase(Target);
    finally
      FinaliseModules;
    end;
    // raw bytes, one line
    IOResult; // an I/O error left pending ($I-) would make FPC's Rewrite/Write skip the output
    Assign(F, ''); // lint:file-ok standard output, not a file
    Rewrite(F);
    SetTextCodePage(F, DefaultSystemCodePage);
    Write(F, Out);
    WriteLn(F);
    Close(F);
  end
  else if (ParamCount >= 3) and (ParamStr(1) = 'create') then
  begin
    Args := TStringList.Create;
    for I := 4 to ParamCount do
      Args.Add(ParamStr(I));
    InitModules;
    try
      CreateDb(Target, StrToInt(ParamStr(3)), Args);
    finally
      FinaliseModules;
      Args.Free;
    end;
  end
  else
  begin
    WriteLn(StdErr, 'twxdump: ' + ProductIdentity);
    WriteLn(StdErr, 'usage: twxdump dump <file.xdb> | twxdump create <out.xdb> <sectors> [key=value ...] | twxdump --version');
    Halt(2);
  end;
end.
