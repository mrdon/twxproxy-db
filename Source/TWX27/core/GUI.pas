{
Copyright (C) 2005  Remco Mulder

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; if not, write to the Free Software
Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA

For source notes please refer to Notes.txt
For license terms please refer to GPL.txt.

These files should be stored in the root of the compression you 
received this source in.
}
unit GUI;

// All references from backend modules to GUI forms must pass through this module

interface

// Port: TModGUI stays the persisted module (its class name and published properties are part of
// the settings file, docs/decisions.md). The forms are gone from core: every GUI action is
// forwarded to the ITWXGUI backend (TWXGUIIntf; TNullGUI headless, the LCL backend in Phase 4).
// TGUIFormType moved to TWXGUIIntf (the backend interface needs it).

uses
  Classes,
  Core,
  TWXGUIIntf,
  Script;

type
  TModGUI = class(TTWXModule, ITWXGlobals)
  private
    FProgramDir: string;
    FDatabaseName: string;
    FlistenPort: Integer;
    FStartupScripts: TStringList;
    FCmdLine: string;
    FConnected: Boolean;
    FFirstLoad: Boolean;
    FRecording: Boolean;

    function GetConnected: Boolean;
    procedure SetConnected(Value: Boolean);
    function GetFormEnabled(FormType: TGUIFormType): Boolean;
    procedure SetFormEnabled(FormType: TGUIFormType; Enabled: Boolean);
    procedure SetDatabaseName(const Value: string);
    function GetDatabaseName: String;
    procedure SetStartupScripts(const Value: TStringList);
    function GetStartupScripts: TStringList;
    procedure SetTrayHint(const Value: string);
    function GetRecording: Boolean;
    procedure SetRecording(Value: Boolean);
  protected
    { ITWXGlobals }
    function GetProgramDir: string;
    procedure SetProgramDir(const Value: string);
  public
    procedure LoadTrayIcon(const Value: string);
    procedure AfterConstruction; override;
    procedure ShowForm(FormType: TGUIFormType);
    procedure AddToHistory(HistoryType: THistoryType; const Value: string);
    procedure AddScriptMenu(Script: TScript);
    procedure RemoveScriptMenu(Script: TScript);
    procedure StateValuesLoaded; override;

    property Connected: Boolean read GetConnected write SetConnected;
    property FormEnabled[FormType: TGUIFormType]: Boolean read GetFormEnabled write SetFormEnabled;
    property ProgramDir: string read GetProgramDir write SetProgramDir;
    property Recording: Boolean read GetRecording write SetRecording;
  published
    property DatabaseName: string read GetDatabaseName write SetDatabaseName;
    property ListenPort: Integer read FListenPort write FListenPort;
    property StartupScripts: TStringList read GetStartupScripts write SetStartupScripts;
    property CmdLine: string read FCmdLine write FCmdLine;
    property TrayHint: string write SetTrayHint;
    property FirstLoad: Boolean read FFirstLoad write FFirstLoad;
  end;

implementation

function TModGUI.GetProgramDir: string;
begin
  Result := FProgramDir;
end;

procedure TModGUI.SetProgramDir(const Value: string);
begin
  FProgramDir := Value;
end;

procedure TModGUI.AfterConstruction;
begin
  inherited;

  // set defaults
  FirstLoad := True;
  FRecording := True; // gui/FormMain.dfm: miRecording.Checked = True
end;

procedure TModGUI.ShowForm(FormType: TGUIFormType);
begin
  TWXGUIBackend.ShowForm(FormType);
end;

procedure TModGUI.SetFormEnabled(FormType: TGUIFormType; Enabled: Boolean);
begin
  TWXGUIBackend.SetFormEnabled(FormType, Enabled);
end;

function TModGUI.GetFormEnabled(FormType: TGUIFormType): Boolean;
begin
  Result := TWXGUIBackend.GetFormEnabled(FormType);
end;

procedure TModGUI.SetDatabaseName(const Value : string);
begin
  FDatabaseName := Value;
  //TfrmMain(GUIForms[gfMain]).DatabaseName := Value;
end;

function TModGUI.GetDatabaseName: String;
begin
  Result := FDatabaseName;
end;

procedure TModGUI.SetStartupScripts(const Value : TStringList);
begin
  FStartupScripts := Value;
  //TfrmMain(GUIForms[gfMain]).DatabaseName := Value;
end;

function TModGUI.GetStartupScripts: TStringList;
begin
  Result := FStartupScripts;
end;

procedure TModGUI.SetTrayHint(const Value : string);
begin
  // was frmMain.TrayHint := Value; frmMain.Caption := DatabaseName
  TWXGUIBackend.SetTrayHint(Value, DatabaseName);
end;

procedure TModGUI.LoadTrayIcon(const Value : string);
begin
  TWXGUIBackend.LoadTrayIcon(Value);
end;


function TModGUI.GetRecording: Boolean;
begin
  // was frmMain.miRecording.Checked (the menu item held the state); the module holds it now
  Result := FRecording;
end;

procedure TModGUI.SetRecording(Value: Boolean);
begin
  FRecording := Value;
  TWXGUIBackend.SetRecording(Value);
end;


function TModGUI.GetConnected: Boolean;
begin
  Result := FConnected;
end;

procedure TModGUI.SetConnected(Value: Boolean);
begin
  if (Value <> FConnected) then
  begin
    FConnected := Value;
    // Port: the tray menu follows the state when it changes; the original set the item when the
    // menu popped up (FormMain.popupShown), an event the Qt tray never raises
    TWXGUIBackend.SetConnected(Value);
  end;
end;

procedure TModGUI.AddToHistory(HistoryType: THistoryType; const Value: string);
begin
  // add this stuff to the history form
  TWXGUIBackend.AddToHistory(HistoryType, Value);
end;

procedure TModGUI.AddScriptMenu(Script: TScript);
begin
  TWXGUIBackend.AddScriptMenu(Script);
end;

procedure TModGUI.RemoveScriptMenu(Script: TScript);
begin
  TWXGUIBackend.RemoveScriptMenu(Script);
end;

procedure TModGUI.StateValuesLoaded;
begin
  // show main form
  ShowForm(gfMain);

  if (FirstLoad) then
  begin
    // Give the user a welcome message

    // MB - License is displayed and accested in the setup progrsm, no need to display it here.
    //ShowForm(gfLicense);

    // Moving this to Initialize
    //ShowForm(gfSetup);
    FirstLoad := False;
  end;

end;

end.

