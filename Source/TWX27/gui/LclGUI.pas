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
LclGUI: the LCL backend of the core's GUI interface (TWXGUIIntf.ITWXGUI), for the GUI program.

The original GUI.TModGUI created the forms itself (GUIFormFactory: lazily, owned by the module)
and called them directly. In the port TModGUI stays in core (it is a persisted class) and
forwards every GUI action here; this unit does what the original TModGUI and the forms did:

  ShowForm             create the form lazily, owned by TWXGUI (so TWXGUI.Free frees them, as in
                       the original; the port points the design font at an installed face,
                       gui/UILook.pas), then Show
  FormEnabled          the form's Enabled
  SetTrayHint          frmMain.TrayHint := Hint; frmMain.Caption := DatabaseName
  LoadTrayIcon         frmMain.LoadTrayIcon
  SetRecording         frmMain.miRecording.Checked (TModGUI keeps the state)
  SetConnected         frmMain.RefreshMenuState (Connect / Disconnect, the default item)
  AddToHistory         frmHistory.AddToHistory (creates the History form, as the original did)
  Add/RemoveScriptMenu frmMain.AddScriptMenu / RemoveScriptMenu
  MessageDlg           Dialogs.MessageDlg (same type, buttons and result values)
  BringToFront         SetForegroundWindow(Application.Handle) -> Application.BringToFront
  Terminate            Application.Terminate (and the core loop's flag)
  CreateScriptWindow   a FormScript.TScriptWindow (the script `window` form), behind an adapter
  PlaySound            NotPorted for now (per-OS sound backends are a later Phase 4 step)
}
unit LclGUI;

interface

uses
  Classes,
  Forms,
  Core,
  TWXGUIIntf;

type
  TLclGUI = class(TInterfacedObject, ITWXGUI)
  private
    FForms: array[TGUIFormType] of TForm;
  public
    function GUIForm(FormType: TGUIFormType): TForm;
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
    // a form was freed (its owner TWXGUI is being destroyed)
    procedure FormFreed(AForm: TForm);
  end;

function LclGUIBackend: TLclGUI;

implementation

uses
  SysUtils,
  Controls,
  Dialogs,
  Global,
  Script,
  TWXEvents,
  TWXPlat,
  FormMain,
  FormSetup,
  FormAbout,
  FormLicense,
  FormHistory,
  FormScript,
  UILook;

type
  TGUIFormClass = class of TForm;

  // notices when a form owned by TWXGUI is destroyed, so no stale pointer is kept
  TFormWatcher = class(TComponent)
  protected
    procedure Notification(AComponent: TComponent; Operation: TOperation); override;
  end;

  // IScriptWindow on top of FormScript.TScriptWindow (the form of the original)
  TScriptWindowAdapter = class(TInterfacedObject, IScriptWindow)
  private
    FForm: FormScript.TScriptWindow;
    FWatcher: TComponent;
  public
    constructor Create(AForm: FormScript.TScriptWindow);
    destructor Destroy; override;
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

  TAdapterWatcher = class(TComponent)
  public
    Adapter: TScriptWindowAdapter;
  protected
    procedure Notification(AComponent: TComponent; Operation: TOperation); override;
  end;

const
  // GUI.pas TGUIForms
  TGUIForms: array[TGUIFormType] of TGUIFormClass = (TfrmMain, TfrmSetup, TfrmAbout, TfrmLicense, TfrmHistory);

var
  TheBackend: TLclGUI;
  Watcher: TFormWatcher;

function LclGUIBackend: TLclGUI;
begin
  if (TheBackend = nil) then
    TheBackend := TLclGUI.Create;
  Result := TheBackend;
end;

// ---------------------------------------------------------------------------- TFormWatcher

procedure TFormWatcher.Notification(AComponent: TComponent; Operation: TOperation);
begin
  inherited;
  if (Operation = opRemove) and (AComponent is TForm) and (TheBackend <> nil) then
    TheBackend.FormFreed(TForm(AComponent));
end;

// --------------------------------------------------------------------------------- TLclGUI

function TLclGUI.GUIForm(FormType: TGUIFormType): TForm;
begin
  // GUI.pas GUIFormFactory: created on first use, owned by the GUI module
  if not Assigned(FForms[FormType]) then
  begin
    FForms[FormType] := TGUIForms[FormType].Create(TWXGUI);
    // Port: the design font (MS Sans Serif) where the widgetset lacks it (gui/UILook.pas)
    ApplyUIFont(FForms[FormType]);
    ApplyUIDialogs(FForms[FormType]);
    if (Watcher = nil) then
      Watcher := TFormWatcher.Create(nil);
    FForms[FormType].FreeNotification(Watcher);
  end;
  Result := FForms[FormType];
end;

procedure TLclGUI.FormFreed(AForm: TForm);
var
  F: TGUIFormType;
begin
  for F := Low(TGUIFormType) to High(TGUIFormType) do
    if (FForms[F] = AForm) then
      FForms[F] := nil;
end;

procedure TLclGUI.ShowForm(FormType: TGUIFormType);
begin
  GUIForm(FormType).Show;
end;

procedure TLclGUI.SetFormEnabled(FormType: TGUIFormType; Enabled: Boolean);
begin
  GUIForm(FormType).Enabled := Enabled;
end;

function TLclGUI.GetFormEnabled(FormType: TGUIFormType): Boolean;
begin
  Result := GUIForm(FormType).Enabled;
end;

procedure TLclGUI.SetTrayHint(const Hint, Caption: string);
begin
  TfrmMain(GUIForm(gfMain)).TrayHint := Hint;
  // Port: the test clock marker (tests only; TfrmMain.SetTrayHint does the same for the hint)
  if (TestClockNotice <> '') then
    TfrmMain(GUIForm(gfMain)).Caption := Caption + ' [' + TestClockNotice + ']'
  else
    TfrmMain(GUIForm(gfMain)).Caption := Caption;
end;

procedure TLclGUI.LoadTrayIcon(const IconFile: string);
begin
  TfrmMain(GUIForm(gfMain)).LoadTrayIcon(IconFile);
end;

procedure TLclGUI.SetRecording(Value: Boolean);
begin
  TfrmMain(GUIForm(gfMain)).miRecording.Checked := Value;
end;

procedure TLclGUI.SetConnected(Value: Boolean);
begin
{$IFNDEF WINDOWS}
  // Windows sets the menu when it pops up, as the original (TfrmMain.popupShown); a main form
  // made later sets its menu itself (TfrmMain.Create)
  if Assigned(FForms[gfMain]) then
    TfrmMain(FForms[gfMain]).RefreshMenuState;
{$ENDIF}
end;

procedure TLclGUI.AddToHistory(HistoryType: THistoryType; const Value: string);
begin
  TfrmHistory(GUIForm(gfHistory)).AddToHistory(HistoryType, Value);
end;

procedure TLclGUI.AddScriptMenu(Script: TObject);
begin
  TfrmMain(GUIForm(gfMain)).AddScriptMenu(Script as TScript);
end;

procedure TLclGUI.RemoveScriptMenu(Script: TObject);
begin
  TfrmMain(GUIForm(gfMain)).RemoveScriptMenu(Script as TScript);
end;

function TLclGUI.MessageDlg(const Msg: string; DlgType: TWXGUIIntf.TMsgDlgType; Buttons: TWXGUIIntf.TMsgDlgButtons; HelpCtx: Longint): Integer;
const
  // TWXGUIIntf keeps the VCL ordinal values; map by name
  Types: array[TWXGUIIntf.TMsgDlgType] of Dialogs.TMsgDlgType =
    (Dialogs.mtWarning, Dialogs.mtError, Dialogs.mtInformation, Dialogs.mtConfirmation, Dialogs.mtCustom);
  Btns: array[TWXGUIIntf.TMsgDlgBtn] of Dialogs.TMsgDlgBtn =
    (Dialogs.mbYes, Dialogs.mbNo, Dialogs.mbOK, Dialogs.mbCancel, Dialogs.mbAbort, Dialogs.mbRetry,
     Dialogs.mbIgnore, Dialogs.mbAll, Dialogs.mbNoToAll, Dialogs.mbYesToAll, Dialogs.mbHelp);
var
  B: TWXGUIIntf.TMsgDlgBtn;
  LB: Dialogs.TMsgDlgButtons;
begin
  LB := [];
  for B := Low(B) to High(B) do
    if (B in Buttons) then
      Include(LB, Btns[B]);
  // the Controls.mrXXX values are the VCL's (mrOk = 1 ... mrYesToAll = 10)
  Result := Dialogs.MessageDlg(Msg, Types[DlgType], LB, HelpCtx);
end;

procedure TLclGUI.BringToFront;
begin
  // SetForegroundWindow(Application.Handle)
  Application.BringToFront;
end;

procedure TLclGUI.Terminate;
begin
  EventLoop.Terminate;
  Application.Terminate;
end;

function TLclGUI.CreateScriptWindow(const WindowName, Title: string; SizeX, SizeY: Integer; OnTop, Scale: Boolean): IScriptWindow;
begin
  // the original created the form in TScriptWindow.Create (FormScript.pas), which also shows it
  Result := TScriptWindowAdapter.Create(FormScript.TScriptWindow.Create(WindowName, Title, SizeX, SizeY, OnTop, Scale));
end;

procedure TLclGUI.PlaySound(const FileName: string);
begin
  NotPorted('script sound (PlaySound): no sound backend in the GUI build yet');
end;

// ----------------------------------------------------------------------- TScriptWindowAdapter

procedure TAdapterWatcher.Notification(AComponent: TComponent; Operation: TOperation);
begin
  inherited;
  if (Operation = opRemove) and (Adapter <> nil) and (AComponent = Adapter.FForm) then
    Adapter.FForm := nil;
end;

constructor TScriptWindowAdapter.Create(AForm: FormScript.TScriptWindow);
begin
  inherited Create;
  FForm := AForm;
  FWatcher := TAdapterWatcher.Create(nil);
  TAdapterWatcher(FWatcher).Adapter := Self;
  FForm.FreeNotification(FWatcher);
end;

destructor TScriptWindowAdapter.Destroy;
begin
  Close;
  FWatcher.Free;
  inherited;
end;

procedure TScriptWindowAdapter.Show;
begin
  if (FForm <> nil) then
    FForm.Show;
end;

procedure TScriptWindowAdapter.SetCaption(const Value: string);
begin
  if (FForm <> nil) then
    FForm.Caption := Value;
end;

procedure TScriptWindowAdapter.SetSize(Width, Height: Integer);
begin
  if (FForm <> nil) then
  begin
    // the script's size is the outer size, as in the original (FormScript.SetOuterSize)
    FForm.SetOuterSize(Width, Height);
  end;
end;

procedure TScriptWindowAdapter.Position(const Alignment, Margin: string);
begin
  if (FForm <> nil) then
    FForm.Position(Alignment, Margin);
end;

procedure TScriptWindowAdapter.Style(const ForeGround, Background: string);
begin
  if (FForm <> nil) then
    FForm.Style(ForeGround, Background);
end;

procedure TScriptWindowAdapter.Font(const FontName, FontStyle: string; FontSize: Integer);
begin
  if (FForm <> nil) then
    FForm.Font(FontName, FontStyle, FontSize);
end;

procedure TScriptWindowAdapter.Image(const ImageName: string; TileImage, StretchImage: Boolean);
begin
  if (FForm <> nil) then
    FForm.Image(ImageName, TileImage, StretchImage);
end;

procedure TScriptWindowAdapter.Draw(const Shape: string; const Params: array of Integer);
begin
  if (FForm <> nil) then
    FForm.Draw(Shape, Params);
end;

procedure TScriptWindowAdapter.Append(const Text: string);
begin
  if (FForm <> nil) then
    FForm.Append(Text);
end;

procedure TScriptWindowAdapter.Clear;
begin
  if (FForm <> nil) then
    FForm.Clear;
end;

procedure TScriptWindowAdapter.SetTextContent(const Value: string);
begin
  if (FForm <> nil) then
    FForm.TextContent := Value;
end;

procedure TScriptWindowAdapter.Close;
begin
  // the core's TScriptWindow.Destroy (the original freed the form there)
  if (FForm <> nil) then
  begin
    FForm.RemoveFreeNotification(FWatcher);
    FForm.Free;
    FForm := nil;
  end;
end;

finalization
  Watcher.Free;

end.
