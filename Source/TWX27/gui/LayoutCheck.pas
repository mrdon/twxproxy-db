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
LayoutCheck: TEST BUILDS ONLY (compiled in with -dTWXP_LAYOUTCHECK, build-gui.mk target
`layoutcheck`; the product binaries do not contain it).

Creates every form of the GUI program the way the program does (LclGUI: owned by TWXGUI, with the
run-time font of gui/UILook.pas applied), measures each caption with the widgetset's own font
engine, writes one JSON object per control and exits. tests/gui/check_clipping.py compares the
widths with the ORIGINAL geometry (the .dfm) and fails on a clipped caption.

  TWXP_LAYOUT_OUT   output file (required: without it the program runs normally)
  TWXP_LAYOUT_FONT  a face to force instead of the run-time chain ('wine' = Wine's
                    ms_sans_serif.ttf, 'none' = keep the design name), for the per-font table

Per control: form, name, class, the caption (or each line of a memo), the resolved font, the
caption's width and height in pixels (Canvas.TextWidth/TextHeight, accelerator '&' removed), and
for check boxes and radio buttons the widgetset's preferred width (indicator + gap + caption; on
Qt6 this equals the painted extent, checked once by painting scratch copies into bitmaps).
}
unit LayoutCheck;

interface

// true when the layout check ran (the program then exits)
function RunLayoutCheck: Boolean;

implementation

uses
  Classes,
  SysUtils,
  Controls,
  Graphics,
  Forms,
  StdCtrls,
  ExtCtrls,
  ComCtrls,
  TWXGUIIntf,
  LclGUI,
  UILook;

type
  TControlAccess = class(TControl);

function JS(const S: string): string;
var
  I: Integer;
begin
  Result := '"';
  for I := 1 to Length(S) do
    case S[I] of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #0..#31: Result := Result + Format('\u%.4x', [Ord(S[I])]);
    else
      Result := Result + S[I];
    end;
  Result := Result + '"';
end;

function StripAccel(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  I := 1;
  while (I <= Length(S)) do
  begin
    if (S[I] = '&') and (I < Length(S)) then
      Inc(I);
    Result := Result + S[I];
    Inc(I);
  end;
end;

function RunLayoutCheck: Boolean;
const
  FormNames: array[TGUIFormType] of string = ('FormMain', 'FormSetup', 'FormAbout', 'FormLicense', 'FormHistory');
var
  OutName, Line, Txt: string;
  Out: TStringList;
  Bmp: TBitmap;
  FT: TGUIFormType;
  F: TForm;
  I, J, PW, PH: Integer;
  C: TComponent;
  Ctl: TControl;
  Fnt: TFont;
begin
  OutName := GetEnvironmentVariable('TWXP_LAYOUT_OUT');
  Result := (OutName <> '');
  if not Result then
    Exit;
  Out := TStringList.Create;
  Bmp := TBitmap.Create;
  try
    Bmp.SetSize(16, 16);
    Out.Add(Format('{"meta": true, "face": %s, "source": %s, "forced": %s, "ppi": %d}',
      [JS(UIFontFace), JS(UIFontSource), JS(UIFontForce), Screen.PixelsPerInch]));
    for FT := Low(TGUIFormType) to High(TGUIFormType) do
    begin
      F := LclGUIBackend.GUIForm(FT);
      F.HandleNeeded;
      for I := -1 to F.ComponentCount - 1 do
      begin
        if (I < 0) then
          C := F
        else
          C := F.Components[I];
        if not (C is TControl) then
          Continue;
        Ctl := TControl(C);
        Fnt := TControlAccess(Ctl).Font;
        Bmp.Canvas.Font.Assign(Fnt);
        Line := Format('{"form": %s, "name": %s, "class": %s, "font": %s, "font_height": %d, "bold": %s',
          [JS(FormNames[FT]), JS(Ctl.Name), JS(Ctl.ClassName), JS(Fnt.Name), Fnt.Height,
           BoolToStr(fsBold in Fnt.Style, 'true', 'false')]);
        if (Ctl is TCustomMemo) then
        begin
          Line := Line + ', "lines": [';
          for J := 0 to TCustomMemo(Ctl).Lines.Count - 1 do
          begin
            Txt := TCustomMemo(Ctl).Lines[J];
            if (J > 0) then
              Line := Line + ', ';
            Line := Line + Format('{"text": %s, "w": %d}', [JS(Txt), Bmp.Canvas.TextWidth(Txt)]);
          end;
          Line := Line + ']';
        end
        else if (Ctl is TCustomEdit) or (Ctl is TCustomComboBox) then
          // the user's text, not a caption
          Line := Line
        else
        begin
          Txt := StripAccel(Ctl.Caption);
          Line := Line + Format(', "text": %s, "text_w": %d, "text_h": %d',
            [JS(Txt), Bmp.Canvas.TextWidth(Txt), Bmp.Canvas.TextHeight('Wg')]);
          if (Ctl is TCustomCheckBox) or (Ctl is TRadioButton) then
          begin
            TWinControl(Ctl).HandleNeeded;
            PW := 0;
            PH := 0;
            Ctl.GetPreferredSize(PW, PH, TRUE, FALSE);
            Line := Line + Format(', "pref_w": %d, "pref_h": %d', [PW, PH]);
          end;
        end;
        Out.Add(Line + '}');
      end;
    end;
    Out.SaveToFile(OutName);
  finally
    Bmp.Free;
    Out.Free;
  end;
end;

initialization
  // before the program creates its first form (the face is picked once, on first use)
  if (GetEnvironmentVariable('TWXP_LAYOUT_OUT') <> '') then
    UIFontForce := GetEnvironmentVariable('TWXP_LAYOUT_FONT');

end.
