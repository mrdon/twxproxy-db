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
TWXGUIIntf: the only way core reaches a user interface (CLAUDE.md rule 5: no LCL in core).

The original core units called forms, Dialogs and Application directly (docs/research/phase1/
breakdown.md §4a). In the port they call this unit instead, which forwards to the installed
ITWXGUI backend:

  TNullGUI   headless and tests (this unit). User-visible GUI actions with no headless
             equivalent call NotPorted loudly; message boxes are written to stderr.
  TLclGUI    the Lazarus GUI (Phase 4, gui/).

What lives here:
  * ITWXGUI          the backend interface used by GUI.TModGUI (which stays the persisted
                     module class) and by the facade routines below.
  * SetTWXGUIBackend install a backend (before the modules are created); TWXGUIBackend returns
                     it (a TNullGUI when none was installed).
  * MessageDlg/ShowMessage and the Dialogs constants core uses (mtError, mbOK, mrOk, ...), with
                     the Dialogs signatures, so call sites only change their `uses` line.
  * TScriptWindow    the script `window` object (was the TForm in gui/FormScript.pas). It keeps
                     the same public members core uses and forwards to an IScriptWindow created
                     by the backend.
  * TLogScriptWindow the headless script window (port-plan Phase 3: script `window` routes to the
                     log): TNullGUI creates one per window. It writes the window's text to the log
                     (ScriptWindowLog, stderr in twxpd) when the window is shown and whenever its
                     text changes, one line per window line as the form shows it (`~X` colour
                     codes removed). Position, style, font, image and draw have no text: NotPorted.
}
unit TWXGUIIntf;

interface

uses
  Classes,
  Core;

type
  // Dialogs.TMsgDlgType / TMsgDlgBtn subset with the VCL ordinal values
  TMsgDlgType = (mtWarning, mtError, mtInformation, mtConfirmation, mtCustom);
  TMsgDlgBtn = (mbYes, mbNo, mbOK, mbCancel, mbAbort, mbRetry, mbIgnore, mbAll, mbNoToAll, mbYesToAll, mbHelp);
  TMsgDlgButtons = set of TMsgDlgBtn;

const
  // Controls.mrXXX
  mrNone = 0;
  mrOk = 1;
  mrCancel = 2;
  mrAbort = 3;
  mrRetry = 4;
  mrIgnore = 5;
  mrYes = 6;
  mrNo = 7;
  mrAll = 8;
  mrNoToAll = 9;
  mrYesToAll = 10;

type
  // The forms TModGUI can show (was GUI.TGUIFormType; same order).
  TGUIFormType = (gfMain, gfSetup, gfAbout, gfLicense, gfHistory);

  // A script window (gui/FormScript.pas TScriptWindow's public surface).
  IScriptWindow = interface
    ['{6B0F3C1E-2D44-4D8B-9C61-3A6C2A4E9F10}']
    procedure Show;
    procedure SetCaption(const Value: string);
    procedure SetSize(Width, Height: Integer);
    procedure Position(const Alignment, Margin: string);
    procedure Style(const ForeGround, Background: string);
    procedure Font(const FontName, FontStyle: string; FontSize: Integer);
    procedure Image(const ImageName: string; TileImage, StretchImage: Boolean);
    procedure Draw(const Shape: string; const Params: array of Integer);
    procedure Append(const Text: string);
    procedure Clear;
    procedure SetTextContent(const Value: string);
    procedure Close;
  end;

  // Backend of GUI.TModGUI and of the facade routines below. Script is a TScript (passed as
  // TObject so this unit does not depend on Script).
  ITWXGUI = interface
    ['{2F8E7A0C-5B3D-4E69-A1F2-7C9D4B6E8A31}']
    procedure ShowForm(FormType: TGUIFormType);
    procedure SetFormEnabled(FormType: TGUIFormType; Enabled: Boolean);
    function GetFormEnabled(FormType: TGUIFormType): Boolean;
    procedure SetTrayHint(const Hint, Caption: string);
    procedure LoadTrayIcon(const IconFile: string);
    procedure SetRecording(Value: Boolean);
    // Port: TModGUI.Connected changed (the connection to the game server opened or closed)
    procedure SetConnected(Value: Boolean);
    procedure AddToHistory(HistoryType: THistoryType; const Value: string);
    procedure AddScriptMenu(Script: TObject);
    procedure RemoveScriptMenu(Script: TObject);
    function MessageDlg(const Msg: string; DlgType: TMsgDlgType; Buttons: TMsgDlgButtons; HelpCtx: Longint): Integer;
    procedure BringToFront;
    procedure Terminate;
    function CreateScriptWindow(const WindowName, Title: string; SizeX, SizeY: Integer; OnTop, Scale: Boolean): IScriptWindow;
    procedure PlaySound(const FileName: string);
  end;

  // Headless script window: the text goes to the log (see the header).
  TLogScriptWindow = class(TInterfacedObject, IScriptWindow)
  private
    FName, FCaption, FText, FLogged: string;
    FWidth, FHeight: Integer;
    FShown: Boolean;
    procedure LogText;
  public
    constructor Create(const WindowName, Title: string; SizeX, SizeY: Integer);
    procedure Show;
    procedure SetCaption(const Value: string);
    procedure SetSize(Width, Height: Integer);
    procedure Position(const Alignment, Margin: string);
    procedure Style(const ForeGround, Background: string);
    procedure Font(const FontName, FontStyle: string; FontSize: Integer);
    procedure Image(const ImageName: string; TileImage, StretchImage: Boolean);
    procedure Draw(const Shape: string; const Params: array of Integer);
    procedure Append(const Text: string);
    procedure Clear;
    procedure SetTextContent(const Value: string);
    procedure Close;
  end;

  TLogLineProc = procedure(const Line: string);

  // Headless backend.
  TNullGUI = class(TInterfacedObject, ITWXGUI)
  private
    FFormEnabled: array[TGUIFormType] of Boolean;
  public
    constructor Create;
    procedure ShowForm(FormType: TGUIFormType);
    procedure SetFormEnabled(FormType: TGUIFormType; Enabled: Boolean);
    function GetFormEnabled(FormType: TGUIFormType): Boolean;
    procedure SetTrayHint(const Hint, Caption: string);
    procedure LoadTrayIcon(const IconFile: string);
    procedure SetRecording(Value: Boolean);
    procedure SetConnected(Value: Boolean);
    procedure AddToHistory(HistoryType: THistoryType; const Value: string);
    procedure AddScriptMenu(Script: TObject);
    procedure RemoveScriptMenu(Script: TObject);
    function MessageDlg(const Msg: string; DlgType: TMsgDlgType; Buttons: TMsgDlgButtons; HelpCtx: Longint): Integer;
    procedure BringToFront;
    procedure Terminate;
    function CreateScriptWindow(const WindowName, Title: string; SizeX, SizeY: Integer; OnTop, Scale: Boolean): IScriptWindow;
    procedure PlaySound(const FileName: string);
  end;

  // The script `window` object. Members as used by Script.pas/ScriptCmd.pas on the original
  // TScriptWindow form.
  TScriptWindow = class(TObject)
  private
    FWindow: IScriptWindow;
    FWindowName, FTextContent, FCaption: string;
    FWidth, FHeight: Integer;

    procedure SetTextContent(Value: string);
    procedure SetCaption(const Value: string);
    procedure SetWidth(Value: Integer);
    procedure SetHeight(Value: Integer);
  public
    constructor Create(AWindowName, Title: string; SizeX, SizeY: Integer; OnTop, Scale: Boolean);
    destructor Destroy; override;

    procedure Show;
    procedure Position(Alignment, Margin: string);
    procedure Style(ForeGround, Background: string);
    procedure Font(FontName, FontStyle: string; FontSize: Integer);
    procedure Image(ImageName: string; TileImage, StretchImaage: Boolean);
    procedure Draw(Shape: string; const Params: array of Integer);
    procedure Append(Text: string);
    procedure Clear();

    property WindowName: string read FWindowName write FWindowName;
    property TextContent: string read FTextContent write SetTextContent;
    property Caption: string read FCaption write SetCaption;
    property Width: Integer read FWidth write SetWidth;
    property Height: Integer read FHeight write SetHeight;
  end;

procedure SetTWXGUIBackend(const Backend: ITWXGUI);
function TWXGUIBackend: ITWXGUI;

// The lines of a script window's text as gui/FormScript.pas paints them: lines split at #13 (#10
// removed), `~X` colour codes dropped, trailing blanks trimmed.
function ScriptWindowLines(const Text: string): TStringList;

var
  // where TLogScriptWindow writes (WriteStdErr unless a test replaces it)
  ScriptWindowLog: TLogLineProc = nil;

// Dialogs facade (same signatures as Dialogs.MessageDlg / Dialogs.ShowMessage)
function MessageDlg(const Msg: string; DlgType: TMsgDlgType; Buttons: TMsgDlgButtons; HelpCtx: Longint): Integer;
procedure ShowMessage(const Msg: string);

implementation

uses
  SysUtils,
  TWXPlat,
  TWXEvents;

var
  Backend: ITWXGUI;

procedure SetTWXGUIBackend(const Backend: ITWXGUI);
begin
  TWXGUIIntf.Backend := Backend;
end;

function TWXGUIBackend: ITWXGUI;
begin
  if (Backend = nil) then
    Backend := TNullGUI.Create;
  Result := Backend;
end;

function MessageDlg(const Msg: string; DlgType: TMsgDlgType; Buttons: TMsgDlgButtons; HelpCtx: Longint): Integer;
begin
  Result := TWXGUIBackend.MessageDlg(Msg, DlgType, Buttons, HelpCtx);
end;

procedure ShowMessage(const Msg: string);
begin
  // Dialogs.ShowMessage is MessageDlg(Msg, mtCustom, [mbOK], 0)
  TWXGUIBackend.MessageDlg(Msg, mtCustom, [mbOK], 0);
end;

// ---------------------------------------------------------------------------------- TNullGUI

constructor TNullGUI.Create;
var
  F: TGUIFormType;
begin
  inherited Create;
  for F := Low(TGUIFormType) to High(TGUIFormType) do
    FFormEnabled[F] := TRUE; // a VCL form is created enabled
end;

procedure TNullGUI.ShowForm(FormType: TGUIFormType);
const
  Names: array[TGUIFormType] of string = ('main', 'setup', 'about', 'license', 'history');
begin
  NotPorted('GUI form (' + Names[FormType] + '): no forms in headless');
end;

procedure TNullGUI.SetFormEnabled(FormType: TGUIFormType; Enabled: Boolean);
begin
  FFormEnabled[FormType] := Enabled;
end;

function TNullGUI.GetFormEnabled(FormType: TGUIFormType): Boolean;
begin
  Result := FFormEnabled[FormType];
end;

procedure TNullGUI.SetTrayHint(const Hint, Caption: string);
begin
  NotPorted('GUI tray hint/main form caption: no tray in headless');
end;

procedure TNullGUI.LoadTrayIcon(const IconFile: string);
begin
  NotPorted('GUI tray icon: no tray in headless');
end;

procedure TNullGUI.SetRecording(Value: Boolean);
begin
  NotPorted('GUI recording menu check: no main menu in headless');
end;

procedure TNullGUI.AddToHistory(HistoryType: THistoryType; const Value: string);
begin
  NotPorted('GUI history window: no history form in headless');
end;

procedure TNullGUI.SetConnected(Value: Boolean);
begin
  // BY DESIGN (docs/not-ported.md "By design in headless"): only the tray menu's Connect /
  // Disconnect item follows it; TModGUI keeps the state
end;

procedure TNullGUI.AddScriptMenu(Script: TObject);
begin
  // BY DESIGN (docs/not-ported.md "By design in headless"): the main form's per-script menu
  // entry only mirrors the running scripts, which headless shows through the `$` menu
end;

procedure TNullGUI.RemoveScriptMenu(Script: TObject);
begin
  // BY DESIGN: see AddScriptMenu
end;

function TNullGUI.MessageDlg(const Msg: string; DlgType: TMsgDlgType; Buttons: TMsgDlgButtons; HelpCtx: Longint): Integer;
const
  Kinds: array[TMsgDlgType] of string = ('Warning', 'Error', 'Information', 'Confirmation', 'Message');
begin
  // Headless: the dialog text goes to stderr. Every MessageDlg in core offers only an OK button,
  // so the answer is the one the user had: OK. A question dialog would need a real decision.
  WriteStdErr('*** ' + Kinds[DlgType] + ': ' + Msg);
  if (Buttons = [mbOK]) then
    Result := mrOk
  else
  begin
    NotPorted('MessageDlg with buttons other than OK (headless cannot answer)');
    Result := mrCancel;
  end;
end;

procedure TNullGUI.BringToFront;
begin
  NotPorted('SetForegroundWindow: no window in headless');
end;

procedure TNullGUI.Terminate;
begin
  // Application.Terminate: the event loop returns after the current round
  EventLoop.Terminate;
end;

function TNullGUI.CreateScriptWindow(const WindowName, Title: string; SizeX, SizeY: Integer; OnTop, Scale: Boolean): IScriptWindow;
begin
  // port-plan Phase 3: script `window` routes to the log
  Result := TLogScriptWindow.Create(WindowName, Title, SizeX, SizeY);
end;

procedure TNullGUI.PlaySound(const FileName: string);
begin
  NotPorted('script sound (PlaySound): no sound backend in headless');
end;

// -------------------------------------------------------------------------- TLogScriptWindow

function ScriptWindowLines(const Text: string): TStringList;
var
  Lines, Runs: TStringList;
  S, Line: string;
  I, Run: Integer;
begin
  // FormScript.TScriptWindow.Paint: S := StringReplace(Text, #13, ' '#13); ExtractStrings([#13]);
  // per line '!' + line split at '~', each run drawn from its 2nd character (the 1st is the code)
  Result := TStringList.Create;
  Lines := TStringList.Create;
  Runs := TStringList.Create;
  try
    S := StringReplace(StringReplace(Text, #10, '', [rfReplaceAll]), #13, ' ' + #13, [rfReplaceAll]);
    ExtractStrings([#13], [], PChar(S), Lines);
    for I := 0 to Lines.Count - 1 do
    begin
      Runs.Clear;
      ExtractStrings(['~'], [], PChar('!' + Lines[I]), Runs);
      Line := '';
      for Run := 0 to Runs.Count - 1 do
        Line := Line + Copy(Runs[Run], 2, MaxInt);
      Result.Add(TrimRight(Line));
    end;
  finally
    Lines.Free;
    Runs.Free;
  end;
end;

procedure LogLine(const Line: string);
begin
  if Assigned(ScriptWindowLog) then
    ScriptWindowLog(Line)
  else
    WriteStdErr(Line);
end;

constructor TLogScriptWindow.Create(const WindowName, Title: string; SizeX, SizeY: Integer);
begin
  inherited Create;
  FName := WindowName;
  FCaption := Title;
  FWidth := SizeX;
  FHeight := SizeY;
end;

procedure TLogScriptWindow.LogText;
var
  Lines: TStringList;
  I: Integer;
begin
  // only what a viewer would see change: a shown window whose text differs from the last logged
  if not FShown or (FText = FLogged) then
    Exit;
  FLogged := FText;
  Lines := ScriptWindowLines(FText);
  try
    LogLine('twxpd: script window "' + FName + '" text (' + IntToStr(Lines.Count) + ' lines):');
    for I := 0 to Lines.Count - 1 do
      LogLine('twxpd:   | ' + Lines[I]);
  finally
    Lines.Free;
  end;
end;

procedure TLogScriptWindow.Show;
begin
  if not FShown then
    LogLine('twxpd: script window "' + FName + '" shown: "' + FCaption + '", ' +
      IntToStr(FWidth) + 'x' + IntToStr(FHeight));
  FShown := TRUE;
  LogText;
end;

procedure TLogScriptWindow.SetCaption(const Value: string);
begin
  if FShown and (Value <> FCaption) then
    LogLine('twxpd: script window "' + FName + '" caption: "' + Value + '"');
  FCaption := Value;
end;

procedure TLogScriptWindow.SetSize(Width, Height: Integer);
begin
  FWidth := Width;
  FHeight := Height;
end;

procedure TLogScriptWindow.Position(const Alignment, Margin: string);
begin
  NotPorted('script window position: headless logs the text only');
end;

procedure TLogScriptWindow.Style(const ForeGround, Background: string);
begin
  NotPorted('script window style: headless logs the text only');
end;

procedure TLogScriptWindow.Font(const FontName, FontStyle: string; FontSize: Integer);
begin
  NotPorted('script window font: headless logs the text only');
end;

procedure TLogScriptWindow.Image(const ImageName: string; TileImage, StretchImage: Boolean);
begin
  NotPorted('script window image: headless logs the text only');
end;

procedure TLogScriptWindow.Draw(const Shape: string; const Params: array of Integer);
begin
  NotPorted('script window draw: headless logs the text only');
end;

procedure TLogScriptWindow.Append(const Text: string);
begin
  FText := FText + Text; // TScriptWindow.Append has removed the #10s
  LogText;
end;

procedure TLogScriptWindow.Clear;
begin
  FText := '';
  LogText;
end;

procedure TLogScriptWindow.SetTextContent(const Value: string);
begin
  FText := Value;
  LogText;
end;

procedure TLogScriptWindow.Close;
begin
  if FShown then
    LogLine('twxpd: script window "' + FName + '" closed');
  FShown := FALSE;
end;

// ----------------------------------------------------------------------------- TScriptWindow

constructor TScriptWindow.Create(AWindowName, Title: string; SizeX, SizeY: Integer; OnTop, Scale: Boolean);
begin
  inherited Create;
  FWindowName := AWindowName;
  FCaption := Title;
  FWidth := SizeX;
  FHeight := SizeY;
  FWindow := TWXGUIBackend.CreateScriptWindow(AWindowName, Title, SizeX, SizeY, OnTop, Scale);
end;

destructor TScriptWindow.Destroy;
begin
  if (FWindow <> nil) then
    FWindow.Close;
  FWindow := nil;
  inherited;
end;

procedure TScriptWindow.SetTextContent(Value: string);
begin
  FTextContent := Value;
  if (FWindow <> nil) then
    FWindow.SetTextContent(Value);
end;

procedure TScriptWindow.SetCaption(const Value: string);
begin
  FCaption := Value;
  if (FWindow <> nil) then
    FWindow.SetCaption(Value);
end;

procedure TScriptWindow.SetWidth(Value: Integer);
begin
  FWidth := Value;
  if (FWindow <> nil) then
    FWindow.SetSize(FWidth, FHeight);
end;

procedure TScriptWindow.SetHeight(Value: Integer);
begin
  FHeight := Value;
  if (FWindow <> nil) then
    FWindow.SetSize(FWidth, FHeight);
end;

procedure TScriptWindow.Show;
begin
  if (FWindow <> nil) then
    FWindow.Show
  else
    NotPorted('script window (window/setWindowContents display): no script windows in headless');
end;

procedure TScriptWindow.Position(Alignment, Margin: string);
begin
  if (FWindow <> nil) then
    FWindow.Position(Alignment, Margin)
  else
    NotPorted('script window position: no script windows in headless');
end;

procedure TScriptWindow.Style(ForeGround, Background: string);
begin
  if (FWindow <> nil) then
    FWindow.Style(ForeGround, Background)
  else
    NotPorted('script window style: no script windows in headless');
end;

procedure TScriptWindow.Font(FontName, FontStyle: string; FontSize: Integer);
begin
  if (FWindow <> nil) then
    FWindow.Font(FontName, FontStyle, FontSize)
  else
    NotPorted('script window font: no script windows in headless');
end;

procedure TScriptWindow.Image(ImageName: string; TileImage, StretchImaage: Boolean);
begin
  if (FWindow <> nil) then
    FWindow.Image(ImageName, TileImage, StretchImaage)
  else
    NotPorted('script window image: no script windows in headless');
end;

procedure TScriptWindow.Draw(Shape: string; const Params: array of Integer);
begin
  if (FWindow <> nil) then
    FWindow.Draw(Shape, Params)
  else
    NotPorted('script window draw: no script windows in headless');
end;

procedure TScriptWindow.Append(Text: string);
begin
  // same state change as gui/FormScript.pas TScriptWindow.Append
  Text := StringReplace(Text, #10, '', [rfReplaceAll]);
  FTextContent := FTextContent + Text;
  if (FWindow <> nil) then
    FWindow.Append(Text)
  else
    NotPorted('script window append: no script windows in headless');
end;

procedure TScriptWindow.Clear();
begin
  FTextContent := '';
  if (FWindow <> nil) then
    FWindow.Clear
  else
    NotPorted('script window clear: no script windows in headless');
end;

end.
