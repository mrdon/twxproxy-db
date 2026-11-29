{
lfmprops: checks that every (class, property) pair used by the converted .lfm files is a
published property of the LCL class (what the LCL form reader needs; an unknown one pops the
"Error reading ...: Unknown property" box at run time).

  lfmprops PAIRS.TXT        lines "TClass Property"; prints MISSING lines, exit 1 if any

Left/Top of non-visual components and the binary Bitmap of TImageList are streamed through
DefineProperties, not published properties; they are accepted here.
Built by tests/gui/check_forms.py (or by hand) with the LCL units, nogui widgetset not needed.
}
program lfmprops;

{$mode delphi}

uses
  Interfaces, Classes, SysUtils, TypInfo, Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Menus,
  Dialogs, ImgList, Graphics;

function FindCls(const N: string): TPersistentClass;
const
  Classes_: array[0..23] of TPersistentClass = (TForm, TButton, TCheckBox, TColorDialog,
    TComboBox, TEdit, TFontDialog, TImage, TImageList, TLabel, TListBox, TMainMenu, TMemo,
    TMenuItem, TOpenDialog, TPageControl, TPanel, TPopupMenu, TRadioButton, TSaveDialog, TShape,
    TTabSheet, TTimer, TTrayIcon);
var
  I: Integer;
begin
  for I := Low(Classes_) to High(Classes_) do
    if SameText(Classes_[I].ClassName, N) then
      Exit(Classes_[I]);
  Result := nil;
end;

var
  L: TStringList;
  I, Bad: Integer;
  Cls, Prop: string;
  C: TPersistentClass;
begin
  L := TStringList.Create;
  L.LoadFromFile(ParamStr(1));
  Bad := 0;
  for I := 0 to L.Count - 1 do
  begin
    if Trim(L[I]) = '' then
      Continue;
    Cls := Copy(L[I], 1, Pos(' ', L[I]) - 1);
    Prop := Trim(Copy(L[I], Pos(' ', L[I]) + 1, MaxInt));
    C := FindCls(Cls);
    if (C = nil) then
    begin
      WriteLn('MISSING class ', Cls);
      Inc(Bad);
      Continue;
    end;
    if (GetPropInfo(C, Prop) = nil) then
    begin
      if (SameText(Prop, 'Left') or SameText(Prop, 'Top')) and not C.InheritsFrom(TControl) then
        Continue;
      if (C = TImageList) and SameText(Prop, 'Bitmap') then
        Continue;
      WriteLn('MISSING ', Cls, '.', Prop);
      Inc(Bad);
    end;
  end;
  if (Bad = 0) then
    WriteLn('lfmprops: all ', L.Count, ' pairs are published LCL properties');
  L.Free;
  if (Bad > 0) then
    Halt(1);
end.
