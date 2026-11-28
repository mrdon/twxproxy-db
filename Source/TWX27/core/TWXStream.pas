{
TWXStream: explicit TPF0 (binary DFM) streaming of a module's published properties, with the
byte-level rules of Delphi 2007's TWriter/TReader for the property types the modules use.

The original modules are saved with TStream.WriteComponent(Self) and loaded with
ReadComponent(Self) (Core.pas). FPC's TWriter/TReader are close but not guaranteed identical
(docs/file-formats.md §8.6), and the settings file must round-trip with files written by the
original, so the port writes and reads the stream itself. Rules (confirmed against settings files
written by the original 2.7.00a, out/t4-oracle):

  stream     'TPF0', ShortString ClassName, ShortString Name (''), properties, 00, children 00
  property   ShortString name (dotted path for nested objects), then the value
  order      published properties in RTTI order (ancestors first, then declaration order)
  skipped    read-only or write-only properties; `stored False`; ordinals equal to their
             `default` (TComponent.Tag); empty strings; nil objects; empty TStrings
  Integer    smallest signed width: 02 Int8, 03 Int16, 04 Int32 (Cardinal/Word as Longint)
  Char       06 01 <ch>
  Boolean    08 False / 09 True; other enums 07 + identifier
  string     06 <len byte> bytes (<= 255), else 0C <i32 len> bytes
  TStrings   '<Prop>.Strings' 01 string... 00  (TStrings.DefineProperties, only when Count > 0)

Reading applies each property through its setter in stream order (setters have side effects in
the original: TModDatabase.DatabaseName opens the database). An unknown property raises
EReadError as Delphi's TReader does.
}
unit TWXStream;

interface

uses
  Classes;

procedure WriteModuleState(Stream: TStream; Instance: TComponent);
procedure ReadModuleState(Stream: TStream; Instance: TComponent);

implementation

uses
  SysUtils,
  TypInfo;

const
  vaNull = 0;
  vaList = 1;
  vaInt8 = 2;
  vaInt16 = 3;
  vaInt32 = 4;
  vaIdent = 7;
  vaFalse = 8;
  vaTrue = 9;
  vaString = 6;
  vaLString = 12;
  NoDefault = Longint($80000000);

// ------------------------------------------------------------------------------------ writing

procedure WriteByte(Stream: TStream; B: Byte);
begin
  Stream.WriteBuffer(B, 1);
end;

procedure WriteShortStr(Stream: TStream; const S: string);
begin
  WriteByte(Stream, Length(S));
  if (S <> '') then
    Stream.WriteBuffer(S[1], Length(S));
end;

procedure WriteInt(Stream: TStream; Value: Longint);
var
  I8: ShortInt;
  I16: SmallInt;
begin
  if (Value >= Low(ShortInt)) and (Value <= High(ShortInt)) then
  begin
    WriteByte(Stream, vaInt8);
    I8 := Value;
    Stream.WriteBuffer(I8, 1);
  end
  else if (Value >= Low(SmallInt)) and (Value <= High(SmallInt)) then
  begin
    WriteByte(Stream, vaInt16);
    I16 := Value;
    Stream.WriteBuffer(I16, 2);
  end
  else
  begin
    WriteByte(Stream, vaInt32);
    Stream.WriteBuffer(Value, 4);
  end;
end;

procedure WriteStr(Stream: TStream; const S: string);
var
  L: Longint;
begin
  L := Length(S);
  if (L <= 255) then
  begin
    WriteByte(Stream, vaString);
    WriteByte(Stream, L);
  end
  else
  begin
    WriteByte(Stream, vaLString);
    Stream.WriteBuffer(L, 4);
  end;
  if (L > 0) then
    Stream.WriteBuffer(S[1], L);
end;

procedure WriteProperties(Stream: TStream; Instance: TObject; const Path: string);
var
  Count, I, J: Integer;
  List: PPropList;
  P: PPropInfo;
  Ord: Longint;
  Big: Int64;
  S: string;
  Obj: TObject;
begin
  // RTTI order (ancestors first, then declaration order), not sorted by name
  Count := GetTypeData(Instance.ClassInfo)^.PropCount;
  if (Count = 0) then
    Exit;
  GetMem(List, Count * SizeOf(Pointer));
  try
    GetPropInfos(Instance.ClassInfo, List);
    for I := 0 to Count - 1 do
    begin
      P := List^[I];
      if (P^.GetProc = nil) or (P^.SetProc = nil) or not IsStoredProp(Instance, P) then
        Continue;

      case P^.PropType^.Kind of
        tkInteger, tkChar, tkEnumeration, tkBool:
          begin
            Ord := Longint(GetOrdProp(Instance, P));
            if (P^.Default <> NoDefault) and (Ord = P^.Default) then
              Continue;
            WriteShortStr(Stream, Path + P^.Name);
            case P^.PropType^.Kind of
              tkInteger:
                WriteInt(Stream, Ord);
              tkChar:
                WriteStr(Stream, Chr(Ord));
            else
              if (P^.PropType^.Kind = tkBool) or (P^.PropType = TypeInfo(Boolean)) then
              begin
                if (Ord <> 0) then
                  WriteByte(Stream, vaTrue)
                else
                  WriteByte(Stream, vaFalse);
              end
              else
              begin
                WriteByte(Stream, vaIdent);
                WriteShortStr(Stream, GetEnumName(P^.PropType, Ord));
              end;
            end;
          end;
        tkInt64, tkQWord:
          begin
            // only TComponent.Tag (PtrInt in FPC, Longint `default 0` in Delphi)
            Big := GetInt64Prop(Instance, P);
            if (P^.Default <> NoDefault) and (Big = P^.Default) then
              Continue;
            if (Big < Low(Longint)) or (Big > High(Longint)) then
              raise EWriteError.Create('TWXStream: value out of Delphi Integer range: ' + P^.Name);
            WriteShortStr(Stream, Path + P^.Name);
            WriteInt(Stream, Longint(Big));
          end;
        tkSString, tkLString, tkAString:
          begin
            S := GetStrProp(Instance, P);
            if (S = '') then
              Continue;
            WriteShortStr(Stream, Path + P^.Name);
            WriteStr(Stream, S);
          end;
        tkClass:
          begin
            Obj := GetObjectProp(Instance, P);
            if (Obj = nil) then
              Continue;
            if (Obj is TStrings) then
            begin
              // nested published properties (TStrings has none), then DefineProperties
              if (TStrings(Obj).Count > 0) then
              begin
                WriteShortStr(Stream, Path + P^.Name + '.Strings');
                WriteByte(Stream, vaList);
                for J := 0 to TStrings(Obj).Count - 1 do
                  WriteStr(Stream, TStrings(Obj)[J]);
                WriteByte(Stream, vaNull);
              end;
            end
            else if (Obj is TPersistent) and not (Obj is TComponent) then
              WriteProperties(Stream, Obj, Path + P^.Name + '.')
            else
              raise EWriteError.Create('TWXStream: cannot stream property ' + P^.Name);
          end;
      else
        raise EWriteError.Create('TWXStream: unsupported property type of ' + P^.Name);
      end;
    end;
  finally
    FreeMem(List);
  end;
end;

procedure WriteModuleState(Stream: TStream; Instance: TComponent);
const
  Sig: array[0..3] of Char = 'TPF0';
begin
  Stream.WriteBuffer(Sig, 4);
  WriteShortStr(Stream, Instance.ClassName);
  WriteShortStr(Stream, Instance.Name);
  WriteProperties(Stream, Instance, '');
  WriteByte(Stream, vaNull); // end of properties
  WriteByte(Stream, vaNull); // end of children (modules have none)
end;

// ------------------------------------------------------------------------------------ reading

function ReadByte(Stream: TStream): Byte;
begin
  Stream.ReadBuffer(Result, 1);
end;

function ReadShortStr(Stream: TStream): string;
var
  L: Byte;
begin
  L := ReadByte(Stream);
  SetLength(Result, L);
  if (L > 0) then
    Stream.ReadBuffer(Result[1], L);
end;

function ReadStrValue(Stream: TStream; VType: Byte): string;
var
  L: Longint;
begin
  if (VType = vaString) then
    L := ReadByte(Stream)
  else if (VType = vaLString) then
    Stream.ReadBuffer(L, 4)
  else
    raise EReadError.Create('Invalid property value');
  SetLength(Result, L);
  if (L > 0) then
    Stream.ReadBuffer(Result[1], L);
end;

function ReadIntValue(Stream: TStream; VType: Byte): Longint;
var
  I8: ShortInt;
  I16: SmallInt;
begin
  case VType of
    vaInt8:
      begin
        Stream.ReadBuffer(I8, 1);
        Result := I8;
      end;
    vaInt16:
      begin
        Stream.ReadBuffer(I16, 2);
        Result := I16;
      end;
    vaInt32:
      Stream.ReadBuffer(Result, 4);
  else
    raise EReadError.Create('Invalid property value');
  end;
end;

procedure ReadProperty(Stream: TStream; Instance: TObject; const PropPath: string);
var
  Name, Rest, Ident, S: string;
  Dot: Integer;
  P: PPropInfo;
  Obj: TObject;
  VType: Byte;
  OrdValue: Longint;
begin
  Dot := Pos('.', PropPath);
  if (Dot > 0) then
  begin
    Name := Copy(PropPath, 1, Dot - 1);
    Rest := Copy(PropPath, Dot + 1, Length(PropPath));
  end
  else
  begin
    Name := PropPath;
    Rest := '';
  end;

  // TStrings.DefineProperties: 'Strings'
  if (Instance is TStrings) and (Rest = '') and SameText(Name, 'Strings') then
  begin
    if (ReadByte(Stream) <> vaList) then
      raise EReadError.Create('Invalid property value');
    TStrings(Instance).BeginUpdate;
    try
      TStrings(Instance).Clear;
      VType := ReadByte(Stream);
      while (VType <> vaNull) do
      begin
        TStrings(Instance).Add(ReadStrValue(Stream, VType));
        VType := ReadByte(Stream);
      end;
    finally
      TStrings(Instance).EndUpdate;
    end;
    Exit;
  end;

  P := GetPropInfo(Instance, Name);
  if (P = nil) then
    raise EReadError.CreateFmt('Property %s does not exist', [Name]);

  if (Rest <> '') then
  begin
    if (P^.PropType^.Kind <> tkClass) then
      raise EReadError.CreateFmt('Property %s does not exist', [PropPath]);
    Obj := GetObjectProp(Instance, P);
    if (Obj = nil) then
      raise EReadError.CreateFmt('Property %s does not exist', [PropPath]);
    ReadProperty(Stream, Obj, Rest);
    Exit;
  end;

  if (P^.SetProc = nil) then
    raise EReadError.CreateFmt('Property %s is read-only', [Name]);

  VType := ReadByte(Stream);
  case P^.PropType^.Kind of
    tkInteger, tkInt64, tkQWord:
      SetOrdProp(Instance, P, ReadIntValue(Stream, VType));
    tkChar:
      begin
        S := ReadStrValue(Stream, VType);
        if (Length(S) <> 1) then
          raise EReadError.Create('Invalid property value');
        SetOrdProp(Instance, P, Ord(S[1]));
      end;
    tkEnumeration, tkBool:
      begin
        if (VType = vaFalse) then
          OrdValue := 0
        else if (VType = vaTrue) then
          OrdValue := 1
        else if (VType = vaIdent) then
        begin
          Ident := ReadShortStr(Stream);
          OrdValue := GetEnumValue(P^.PropType, Ident);
          if (OrdValue < 0) then
            raise EReadError.Create('Invalid property value');
        end
        else
          raise EReadError.Create('Invalid property value');
        SetOrdProp(Instance, P, OrdValue);
      end;
    tkSString, tkLString, tkAString:
      SetStrProp(Instance, P, ReadStrValue(Stream, VType));
  else
    raise EReadError.CreateFmt('Invalid property value (%s)', [Name]);
  end;
end;

procedure ReadModuleState(Stream: TStream; Instance: TComponent);
var
  Sig: array[0..3] of Char;
  ClassTag, CompName: string;
  B: Byte;
begin
  Stream.ReadBuffer(Sig, 4);
  if (Sig <> 'TPF0') then
    raise EReadError.Create('Invalid stream format');

  // optional filer flags prefix ($F0 nibble), as TReader.ReadPrefix
  B := ReadByte(Stream);
  if ((B and $F0) = $F0) then
  begin
    if ((B and $02) <> 0) then // ffChildPos: an Integer follows
      ReadIntValue(Stream, ReadByte(Stream));
  end
  else
    Stream.Seek(-1, soCurrent);

  ClassTag := ReadShortStr(Stream);
  CompName := ReadShortStr(Stream);
  if not SameText(ClassTag, Instance.ClassName) then
    raise EReadError.CreateFmt('Invalid class %s for %s', [ClassTag, Instance.ClassName]);
  if (CompName <> '') then
    Instance.Name := CompName;

  B := ReadByte(Stream);
  while (B <> vaNull) do
  begin
    Stream.Seek(-1, soCurrent);
    ReadProperty(Stream, Instance, ReadShortStr(Stream));
    B := ReadByte(Stream);
  end;

  // children: modules have none
  if (ReadByte(Stream) <> vaNull) then
    raise EReadError.Create('TWXStream: child components are not supported');
end;

end.
