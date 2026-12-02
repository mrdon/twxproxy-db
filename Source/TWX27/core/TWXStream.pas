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
EReadError as Delphi's TReader does, unless the caller gives a SkippedProperties list: then a
property that cannot be applied is stepped over when its value can be followed (any TPF0 value type
but a collection), named in the list, and reading goes on with the next one (docs/decisions.md
2026-11-29: the original's own garbage `StartupScripts.Strings` no longer stops the start).
}
unit TWXStream;

interface

uses
  Classes;

procedure WriteModuleState(Stream: TStream; Instance: TComponent);
procedure ReadModuleState(Stream: TStream; Instance: TComponent);

var
  // nil: a property that cannot be applied raises EReadError. A list: such a property is skipped
  // and '<Class>.<property path>: <why>' is added (Persistence sets it while it loads the file)
  SkippedProperties: TStrings = nil;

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
  // only stepped over (SkipValue)
  vaExtended = 5;
  vaBinary = 10;
  vaSet = 11;
  vaNil = 13;
  vaSingle = 15;
  vaCurrency = 16;
  vaDate = 17;
  vaWString = 18;
  vaInt64 = 19;
  vaUTF8String = 20;
  vaDouble = 21;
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
      raise EReadError.Create('Invalid property path'); // Delphi's text for a nil nested object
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

// Steps over one value of any type TWriter stores, without applying it. A collection, an unknown
// type byte or a length that runs past the stream raises EReadError.
procedure SkipValue(Stream: TStream);
var
  VType: Byte;
  L: Longint;

  procedure Step(Count: Int64);
  begin
    if (Count < 0) or (Stream.Position + Count > Stream.Size) then
      raise EReadError.Create('Invalid property value');
    Stream.Seek(Count, soCurrent);
  end;

begin
  VType := ReadByte(Stream);
  case VType of
    vaNull, vaFalse, vaTrue, vaNil:
      ;
    vaList:
      begin
        while (ReadByte(Stream) <> vaNull) do
        begin
          Stream.Seek(-1, soCurrent);
          SkipValue(Stream);
        end;
      end;
    vaInt8:
      Step(1);
    vaInt16:
      Step(2);
    vaInt32, vaSingle:
      Step(4);
    vaInt64, vaDouble, vaCurrency, vaDate:
      Step(8);
    vaExtended:
      Step(10);
    vaString, vaIdent:
      Step(ReadByte(Stream));
    vaSet:
      begin
        // identifiers up to an empty one
        L := ReadByte(Stream);
        while (L <> 0) do
        begin
          Step(L);
          L := ReadByte(Stream);
        end;
      end;
    vaLString, vaUTF8String, vaBinary:
      begin
        Stream.ReadBuffer(L, 4);
        Step(L);
      end;
    vaWString:
      begin
        Stream.ReadBuffer(L, 4);
        Step(Int64(L) * 2);
      end;
  else
    raise EReadError.Create('Invalid property value');
  end;
end;

procedure ReadModuleState(Stream: TStream; Instance: TComponent);
var
  Sig: array[0..3] of Char;
  ClassTag, CompName, PropPath, Why: string;
  B: Byte;
  ValuePos: Int64;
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
    PropPath := ReadShortStr(Stream);
    ValuePos := Stream.Position;
    try
      ReadProperty(Stream, Instance, PropPath);
    except
      on E: EReadError do
      begin
        if (SkippedProperties = nil) then
          raise;
        Why := E.Message;
        Stream.Position := ValuePos;
        SkipValue(Stream); // a value that cannot be followed ends the reading (EReadError)
        SkippedProperties.Add(Instance.ClassName + '.' + PropPath + ': ' + Why);
      end;
    end;
    B := ReadByte(Stream);
  end;

  // children: modules have none
  if (ReadByte(Stream) <> vaNull) then
    raise EReadError.Create('TWXStream: child components are not supported');
end;

end.
