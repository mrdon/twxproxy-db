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
PEIcons: ExtractIconEx for every OS. The original took the tray icons from icon resources of a
Windows PE file (by default twxp.dll next to the program, or the "file:index" the database header
names) with ExtractIconEx, which returns the Index-th RT_GROUP_ICON in resource order. This unit
reads the same resources from the same file on any OS, so the port shows the original's icons:

  LoadPEIcon(FileName, Index, Icon)   rebuilds the Index-th group icon as an .ico stream (all its
                                      sizes) and loads it into Icon. FALSE when the file is not a
                                      PE file, has no such icon, or cannot be read (ExtractIconEx
                                      returned 0: the caller then keeps its current icon).

Only reading, bounds-checked; 32-bit and 64-bit PE images.
}
unit PEIcons;

interface

uses
  Classes,
  Graphics;

function LoadPEIcon(const FileName: string; Index: Integer; Icon: TIcon): Boolean;

implementation

uses
  SysUtils;

type
  TBytes = array of Byte;

function U16(const D: TBytes; Off: Int64): Cardinal;
begin
  if (Off < 0) or (Off + 2 > Length(D)) then
    raise Exception.Create('PE: out of range');
  Result := D[Off] or (D[Off + 1] shl 8);
end;

function U32(const D: TBytes; Off: Int64): Cardinal;
begin
  if (Off < 0) or (Off + 4 > Length(D)) then
    raise Exception.Create('PE: out of range');
  Result := Cardinal(D[Off]) or (Cardinal(D[Off + 1]) shl 8) or (Cardinal(D[Off + 2]) shl 16) or (Cardinal(D[Off + 3]) shl 24);
end;

procedure PutU16(S: TStream; V: Cardinal);
var
  W: Word;
begin
  W := NtoLE(Word(V));
  S.WriteBuffer(W, 2);
end;

procedure PutU32(S: TStream; V: Cardinal);
var
  L: Cardinal;
begin
  L := NtoLE(V);
  S.WriteBuffer(L, 4);
end;

function LoadPEIcon(const FileName: string; Index: Integer; Icon: TIcon): Boolean;
var
  D: TBytes;
  F: TFileStream;
  PE, Opt, Sec, RsrcRVA, RsrcBase: Int64;
  NSec, OptSize, Magic, I, J: Integer;
  SecVA, SecVSize, SecRaw, SecRawSize: array of Int64;

  function RvaToOff(Rva: Int64): Int64;
  var
    K: Integer;
    Sz: Int64;
  begin
    for K := 0 to NSec - 1 do
    begin
      Sz := SecVSize[K];
      if (SecRawSize[K] > Sz) then
        Sz := SecRawSize[K];
      if (Rva >= SecVA[K]) and (Rva < SecVA[K] + Sz) then
      begin
        Result := Rva - SecVA[K] + SecRaw[K];
        Exit;
      end;
    end;
    raise Exception.Create('PE: bad RVA');
  end;

  // resource directory at Off (relative to the resource section): number of entries, and the
  // entry list (ID entries follow the named ones)
  function EntryCount(Off: Int64): Integer;
  begin
    Result := U16(D, RsrcBase + Off + 12) + U16(D, RsrcBase + Off + 14);
  end;

  function EntryName(Off: Int64; K: Integer): Cardinal;
  begin
    Result := U32(D, RsrcBase + Off + 16 + 8 * K);
  end;

  function EntryValue(Off: Int64; K: Integer): Cardinal;
  begin
    Result := U32(D, RsrcBase + Off + 16 + 8 * K + 4);
  end;

  // the first language's data entry under a name entry -> file offset and size
  function LeafData(Value: Cardinal; out DataOff, DataSize: Int64): Boolean;
  var
    Off: Int64;
  begin
    Result := FALSE;
    Off := Value and $7FFFFFFF;
    while (Value and $80000000) <> 0 do
    begin
      if (EntryCount(Off) = 0) then
        Exit;
      Value := EntryValue(Off, 0);
      Off := Value and $7FFFFFFF;
    end;
    DataOff := RvaToOff(U32(D, RsrcBase + Off));
    DataSize := U32(D, RsrcBase + Off + 4);
    Result := (DataOff >= 0) and (DataOff + DataSize <= Length(D));
  end;

  // the type directory (3 = RT_ICON, 14 = RT_GROUP_ICON) or -1
  function TypeDir(TypeID: Cardinal): Int64;
  var
    K: Integer;
  begin
    Result := -1;
    for K := 0 to EntryCount(0) - 1 do
      if (EntryName(0, K) = TypeID) and ((EntryValue(0, K) and $80000000) <> 0) then
        Result := EntryValue(0, K) and $7FFFFFFF;
  end;

var
  GroupDir, IconDir, GOff, GSize, IOff, ISize, DataPos: Int64;
  Count, Id: Cardinal;
  Ico: TMemoryStream;
  Images: array of record
    Off, Size: Int64;
    Entry: Int64; // offset of the GRPICONDIRENTRY
  end;
begin
  Result := FALSE;
  try
    F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
    try
      SetLength(D, F.Size);
      if (Length(D) > 0) then
        F.ReadBuffer(D[0], Length(D));
    finally
      F.Free;
    end;

    if (U16(D, 0) <> $5A4D) then // 'MZ'
      Exit;
    PE := U32(D, $3C);
    if (U32(D, PE) <> $00004550) then // 'PE'#0#0
      Exit;
    NSec := U16(D, PE + 6);
    OptSize := U16(D, PE + 20);
    Opt := PE + 24;
    Magic := U16(D, Opt);
    if (Magic = $10B) then
      I := 96
    else if (Magic = $20B) then
      I := 112
    else
      Exit;
    RsrcRVA := U32(D, Opt + I + 8 * 2); // data directory 2: resources
    if (RsrcRVA = 0) then
      Exit;
    SetLength(SecVA, NSec);
    SetLength(SecVSize, NSec);
    SetLength(SecRaw, NSec);
    SetLength(SecRawSize, NSec);
    Sec := Opt + OptSize;
    for J := 0 to NSec - 1 do
    begin
      SecVSize[J] := U32(D, Sec + 40 * J + 8);
      SecVA[J] := U32(D, Sec + 40 * J + 12);
      SecRawSize[J] := U32(D, Sec + 40 * J + 16);
      SecRaw[J] := U32(D, Sec + 40 * J + 20);
    end;
    RsrcBase := RvaToOff(RsrcRVA);

    GroupDir := TypeDir(14);
    IconDir := TypeDir(3);
    if (GroupDir < 0) or (IconDir < 0) or (Index < 0) or (Index >= EntryCount(GroupDir)) then
      Exit;
    // ExtractIconEx: the Index-th group in resource order
    if not LeafData(EntryValue(GroupDir, Index), GOff, GSize) then
      Exit;
    Count := U16(D, GOff + 4);
    SetLength(Images, Count);
    for J := 0 to Integer(Count) - 1 do
    begin
      Images[J].Entry := GOff + 6 + 14 * J;
      Id := U16(D, Images[J].Entry + 12);
      Images[J].Size := 0;
      for I := 0 to EntryCount(IconDir) - 1 do
        if (EntryName(IconDir, I) = Id) and LeafData(EntryValue(IconDir, I), IOff, ISize) then
        begin
          Images[J].Off := IOff;
          Images[J].Size := ISize;
        end;
      if (Images[J].Size = 0) then
        Exit;
    end;

    // .ico: ICONDIR, ICONDIRENTRY[] (the group entry with a file offset instead of the ID), data
    Ico := TMemoryStream.Create;
    try
      PutU16(Ico, 0);
      PutU16(Ico, 1);
      PutU16(Ico, Count);
      DataPos := 6 + 16 * Count;
      for J := 0 to Integer(Count) - 1 do
      begin
        Ico.WriteBuffer(D[Images[J].Entry], 8);  // width, height, colours, reserved, planes, bpp
        PutU32(Ico, Images[J].Size);
        PutU32(Ico, DataPos);
        Inc(DataPos, Images[J].Size);
      end;
      for J := 0 to Integer(Count) - 1 do
        Ico.WriteBuffer(D[Images[J].Off], Images[J].Size);
      Ico.Position := 0;
      Icon.LoadFromStream(Ico);
      Result := TRUE;
    finally
      Ico.Free;
    end;
  except
    Result := FALSE;
  end;
end;

end.
