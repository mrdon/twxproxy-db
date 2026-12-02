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
UILook: the original's look where the widgetset differs (Phase 4, port only).

Every form of the original is designed in 'MS Sans Serif' 8 pt (Font.Height = -11 at 96 PPI). On
Windows that is the system's bitmap font, and the win32 widgetset keeps it unchanged. Linux has no
font of that name: fontconfig substitutes the default sans face (usually DejaVu Sans, about 15%
wider), and captions get clipped by controls whose geometry is the original's. Geometry is not
changed. Fonts: when a form is created (LclGUI: the five forms of TWXP.dpr), every font still
naming the design face is pointed at the best face installed, in the order of UIFontChain:

  1. 'MS Sans Serif' itself, when fontconfig has a family of that exact name;
  2. Wine's metric clone of it, ms_sans_serif.ttf, when a Wine font directory has it (Debian and
     Ubuntu package fonts-wine, or a Wine install) -- registered as an application font (Qt);
     it has no bold and Qt does not embolden it, so bold design fonts use Wine's Tahoma Bold
     from the same directory;
  3. free faces, fewest clipped captions at 11 px first (measured by tests/gui/check_clipping.py,
     which also prints the table per face);
  4. none installed: the design name stays, and fontconfig's substitute is used (as before).

Nothing is required: a missing face is skipped. The pick is made once per run.

Check boxes and radio buttons: Windows draws a 13 px box and starts the caption 4 px after it;
Qt's Fusion style uses a 14 px box and a wider gap (caption at 25 px instead of 17 px), which
alone clips captions that fit in the original. On Qt the application style sheet sets the
Windows metrics (box 13 px, gap 4 px); the style still draws the box.

Menus, message boxes and hints are not the program's forms: Windows draws them in its UI font
(MS Sans Serif on classic Windows, Tahoma 8 pt in the Wine reference shots) and its buttons carry
no glyphs. InitUILook turns the LCL's button glyphs off, and on Qt sets the application font to
the face picked for the forms at 11 px. (Wine's regular tahoma.ttf is not used: registered next
to tahomabd.ttf, Qt 6.4 draws bold requests with the regular file.)

Default menu items (TMenuItem.Default: the tray menu's Connect or Load Script) are bold on Windows;
the Qt widgetset ignores Default, so ShowMenuDefault makes the item its menu's Qt default action
(QMenu::setDefaultAction), which the Qt styles draw bold.

File dialogs (ApplyUIDialogs; Qt only, the other widgetsets are left alone). The original's Open
dialogs come up with the given name in the file name box whether such a file exists or not (Load
Script: 'script.ts'); the Qt widgetset selects the name of an Open dialog only when that file
exists in the current directory, so the box stayed empty. And a filter's text, 'TW script (*.ts,
*.cts)', showed boxes for its parentheses: Qt reads '(...)' in a filter as the pattern list and
always appends the patterns itself, so the LCL (TQtWSFileDialog.GetQtFilterString) replaces the
parentheses of the text by U+FF08 and U+FF09, full-width forms the UI fonts have no glyph for. The
dialog's OnShow, which runs when its Qt dialog exists and before the LCL hands over the
properties, cuts the '(...)' off each filter text (Qt then shows 'TW script (*.ts *.cts)') and
puts the name in the box (QFileDialog::selectFile).
}
unit UILook;

interface

uses
  Classes,
  Menus;

const
  // the face every form of the original is designed in
  DesignFontName = 'MS Sans Serif';

var
  // Test builds only (gui/LayoutCheck.pas): use this face instead of the chain ('' = the chain).
  UIFontForce: string = '';

// the face that replaces DesignFontName ('' = keep it: the widgetset has it, or nothing better)
function UIFontFace: string;
// point every font of Root (a form) and of the components it owns that names the design face
// at UIFontFace
procedure ApplyUIFont(Root: TComponent);
// for reports: where the face came from ('system', 'wine-file:<path>', 'chain', 'none', 'forced')
function UIFontSource: string;
// show Item.Default as Windows does (bold), where the widgetset does not (Qt)
procedure ShowMenuDefault(Item: TMenuItem);
// the file dialogs Root (a form) owns come up as the original's do, where the widgetset differs (Qt)
procedure ApplyUIDialogs(Root: TComponent);
// a file dialog filter without the '(...)' at the end of each text: 'TW script (*.ts, *.cts)|*.ts;*.cts'
// is 'TW script|*.ts;*.cts' (what the Qt widgetset needs; a text that is all parentheses stays)
function PlainFilter(const Filter: string): string;
// once, right after Application.Initialize (before the first dialog): picks the face, and off
// Windows sets what the original got from Windows for everything that is not a form of its own
// (menus, message boxes, hints): no glyphs on dialog buttons, and on Qt the application font
procedure InitUILook;

implementation

uses
  SysUtils,
  Controls,
  Graphics,
  Forms,
  Dialogs
{$IFDEF LCLqt6}
  , qt6
  , qtwidgets
{$ENDIF}
  ;

const
  // step 3 of the chain, fewest clipped captions first (tests/gui/check_clipping.py, 11 px, with
  // the check box metrics below): FreeSans 0, Liberation Sans/Arimo/Nimbus Sans 3 (by 2-6 px),
  // DejaVu Sans Condensed 5; fontconfig's usual substitutes, DejaVu Sans 14 and Noto Sans 9
{$IFDEF DARWIN}
  // macOS: faces that ship with the system, fewest clipped captions at 11 px first (measured on
  // macOS 26 arm64 with the layout-check build, tests/gui/check_clipping.py --scenarios, ci/gui-mac
  // on branch ci/gui-macos): Arial Narrow 0, Tahoma 6, Helvetica/Arial/Trebuchet MS 8, Helvetica
  // Neue 9, Geneva and Lucida Grande 13, Verdana 17, fontconfig-less default ('none') 12
  UIFontChain: array[0..4] of string = ('Arial Narrow', 'Tahoma', 'Helvetica', 'Arial', 'Geneva');
{$ELSE}
  UIFontChain: array[0..4] of string = ('FreeSans', 'Liberation Sans', 'Arimo', 'Nimbus Sans',
    'DejaVu Sans Condensed');
{$ENDIF}
{$IFDEF LCLqt6}
  // step 2: where Wine's ms_sans_serif.ttf is found (distribution package, Wine builds)
  WineFontDirs: array[0..4] of string = ('/usr/share/wine/fonts/', '/usr/lib/wine/fonts/',
    '/opt/wine-stable/share/wine/fonts/', '/opt/wine-devel/share/wine/fonts/',
    '/opt/wine-staging/share/wine/fonts/');
{$ENDIF}

type
  TControlAccess = class(TControl);

var
  Picked: Boolean;
  PickedFace: string;
  PickedSource: string;
  // face for bold design fonts ('' = the same as the others)
  PickedBoldFace: string;

function Installed(const Face: string): Boolean;
var
  I: Integer;
begin
  Result := FALSE;
  for I := 0 to Screen.Fonts.Count - 1 do
    if SameText(Screen.Fonts[I], Face) then
      Exit(TRUE);
end;

{$IFDEF LCLqt6}
function AddWineFont(out Path: string): Boolean;
var
  I: Integer;
  W: WideString;
begin
  Result := FALSE;
  for I := Low(WineFontDirs) to High(WineFontDirs) do
  begin
    Path := WineFontDirs[I] + 'ms_sans_serif.ttf';
    if FileExists(Path) then
    begin
      W := WideString(Path);
      if (QFontDatabase_addApplicationFont(@W) >= 0) then
      begin
        // the clone has no bold and Qt does not embolden it: bold design fonts use Wine's
        // Tahoma Bold from the same directory (Tahoma was drawn as MS Sans Serif's successor)
        W := WideString(WineFontDirs[I] + 'tahomabd.ttf');
        if FileExists(WineFontDirs[I] + 'tahomabd.ttf') and (QFontDatabase_addApplicationFont(@W) >= 0) then
          PickedBoldFace := 'Tahoma';
        Exit(TRUE);
      end;
    end;
  end;
  Path := '';
end;
{$ENDIF}

{$IFDEF LCLqt6}
procedure SetQtCheckMetrics;
var
  W: WideString;
begin
  W := 'QCheckBox, QRadioButton { spacing: 4px; } ' +
       'QCheckBox::indicator, QRadioButton::indicator { width: 13px; height: 13px; }';
  QApplication_setStyleSheet(QApplicationH(QCoreApplication_instance()), @W);
end;
{$ENDIF}

procedure Pick;
var
  I: Integer;
{$IFDEF LCLqt6}
  Path: string;
{$ENDIF}
begin
  Picked := TRUE;
{$IFDEF LCLqt6}
  SetQtCheckMetrics;
{$ENDIF}
  PickedFace := '';
  PickedSource := 'none';
  if (UIFontForce <> '') then
  begin
    PickedSource := 'forced';
    if (UIFontForce = 'wine') then
    begin
{$IFDEF LCLqt6}
      if AddWineFont(Path) then
      begin
        PickedFace := DesignFontName;
        PickedSource := 'forced wine-file:' + Path;
      end;
{$ENDIF}
    end
    else if (UIFontForce <> 'none') then
      PickedFace := UIFontForce;
    Exit;
  end;
{$IFDEF LCLwin32}
  // Windows has the design face (a bitmap font): leave every form as designed
  PickedSource := 'system';
  Exit;
{$ENDIF}
  if Installed(DesignFontName) then
  begin
    PickedSource := 'system';
    Exit;
  end;
{$IFDEF LCLqt6}
  if AddWineFont(Path) then
  begin
    PickedFace := DesignFontName;
    PickedSource := 'wine-file:' + Path;
    Exit;
  end;
{$ENDIF}
  for I := Low(UIFontChain) to High(UIFontChain) do
    if Installed(UIFontChain[I]) then
    begin
      PickedFace := UIFontChain[I];
      PickedSource := 'chain';
      Exit;
    end;
end;

function UIFontFace: string;
begin
  if not Picked then
    Pick;
  Result := PickedFace;
end;

function UIFontSource: string;
begin
  if not Picked then
    Pick;
  Result := PickedSource;
end;

procedure FixFont(F: TFont; const Face: string);
begin
  if not SameText(F.Name, DesignFontName) then
    Exit;
  if (fsBold in F.Style) and (PickedBoldFace <> '') then
    F.Name := PickedBoldFace
  else
    F.Name := Face;
end;

procedure ApplyUIFont(Root: TComponent);
var
  Face: string;
  I: Integer;
  C: TComponent;
begin
  Face := UIFontFace;
  // '' or the design face itself (installed, or Wine's file registered) and no separate bold
  // face: nothing to rename
  if (Face = '') or SameText(Face, DesignFontName) and (PickedBoldFace = '') then
    Exit;
  if (Root is TControl) then
    FixFont(TControlAccess(Root).Font, Face);
  for I := 0 to Root.ComponentCount - 1 do
  begin
    C := Root.Components[I];
    // controls that follow their parent's font change with the form's
    if (C is TControl) and not TControlAccess(C).ParentFont then
      FixFont(TControlAccess(C).Font, Face);
  end;
end;

function PlainFilter(const Filter: string): string;
var
  Parts: TStringList;
  I, P: Integer;
  S: string;
begin
  Parts := TStringList.Create;
  try
    Parts.StrictDelimiter := TRUE;
    Parts.Delimiter := '|';
    Parts.DelimitedText := Filter;
    I := 0;
    while (I < Parts.Count) do
    begin
      S := TrimRight(Parts[I]);
      P := LastDelimiter('(', S);
      if (P > 1) and (S[Length(S)] = ')') and (Trim(Copy(S, 1, P - 1)) <> '') then
        Parts[I] := TrimRight(Copy(S, 1, P - 1));
      Inc(I, 2); // text, pattern, text, pattern...
    end;
    Result := '';
    for I := 0 to Parts.Count - 1 do
    begin
      if (I > 0) then
        Result := Result + '|';
      Result := Result + Parts[I];
    end;
  finally
    Parts.Free;
  end;
end;

{$IFDEF LCLqt6}
type
  TFileDialogLook = class
    procedure DialogShow(Sender: TObject);
  end;

var
  FileDialogLook: TFileDialogLook;

procedure TFileDialogLook.DialogShow(Sender: TObject);
var
  D: TFileDialog;
  W: WideString;
begin
  D := Sender as TFileDialog;
  D.Filter := PlainFilter(D.Filter);
  // a Save dialog gets its name from the LCL
  if (D is TSaveDialog) or (D.FileName = '') or not D.HandleAllocated then
    Exit;
  if (D.InitialDir <> '') then
    W := UTF8Decode(IncludeTrailingPathDelimiter(D.InitialDir) + ExtractFileName(D.FileName))
  else
    W := UTF8Decode(D.FileName);
  QFileDialog_selectFile(QFileDialogH(TQtFileDialog(D.Handle).Widget), @W);
end;
{$ENDIF}

procedure ApplyUIDialogs(Root: TComponent);
{$IFDEF LCLqt6}
var
  I: Integer;
begin
  if (FileDialogLook = nil) then
    FileDialogLook := TFileDialogLook.Create;
  for I := 0 to Root.ComponentCount - 1 do
    if (Root.Components[I] is TFileDialog) then
      TFileDialog(Root.Components[I]).OnShow := FileDialogLook.DialogShow;
end;
{$ELSE}
begin
end;
{$ENDIF}

procedure ShowMenuDefault(Item: TMenuItem);
{$IFDEF LCLqt6}
var
  Menu: QMenuH;
  Action: QActionH;
  F: QFontH;
  W: WideString;
begin
  // Qt's own notion of it: the menu's default action, which the styles draw bold
  if (Item.Parent = nil) then
    Exit;
  Item.HandleNeeded;
  if not Item.HandleAllocated or not Item.Parent.HandleAllocated then
    Exit;
  Menu := QMenuH(TQtMenu(Item.Parent.Handle).Widget);
  Action := TQtMenu(Item.Handle).actionHandle;
  if Item.Default then
    QMenu_setDefaultAction(Menu, Action)
  else if (QMenu_defaultAction(Menu) = Action) then
    QMenu_setDefaultAction(Menu, nil);
  // the style emboldens the application font, which may have no bold (Wine's MS Sans Serif
  // clone): name the bold face on the action itself
  if (PickedBoldFace <> '') then
  begin
    F := QFont_Create();
    try
      QAction_font(Action, F);
      if Item.Default then
      begin
        W := WideString(PickedBoldFace);
        QFont_setFamily(F, @W);
      end
      else
      begin
        W := WideString(PickedFace);
        QFont_setFamily(F, @W);
      end;
      QFont_setBold(F, Item.Default);
      QAction_setFont(Action, F);
    finally
      QFont_Destroy(F);
    end;
  end;
end;
{$ELSE}
begin
  // win32 draws Default items bold itself
end;
{$ENDIF}

procedure InitUILook;
{$IFDEF LCLqt6}
var
  F: QFontH;
  W: WideString;
{$ENDIF}
begin
  UIFontFace;
  // the original's message boxes have no glyphs on their buttons (also on Windows, where the LCL
  // would draw its own)
  Application.ShowButtonGlyphs := sbgNever;
{$IFDEF LCLqt6}
  if (PickedFace <> '') then
    W := WideString(PickedFace)
  else
    Exit;
  F := QFont_Create();
  try
    QFont_setFamily(F, @W);
    QFont_setPixelSize(F, 11);
    QApplication_setFont(F);
  finally
    QFont_Destroy(F);
  end;
{$ENDIF}
end;

end.
