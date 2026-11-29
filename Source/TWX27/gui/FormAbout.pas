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
unit FormAbout;

interface

uses
  LCLIntf, LCLType, LMessages, SysUtils, Classes, TWXGUIIntf, Graphics, Controls, Forms, Dialogs,
  ExtCtrls, StdCtrls;

type
  TfrmAbout = class(TForm)
    btnOK: TButton;
    btnLicense: TButton;
    lbVersion: TLabel;
    Label1: TLabel;
    Shape1: TShape;
    Image1: TImage;
    // Port: the port's build id and target (the original shows only its version); added in code
    lbBuild: TLabel;
    constructor Create(TheOwner: TComponent); override;
    procedure FormShow(Sender: TObject);
    procedure btnOKClick(Sender: TObject);
    procedure btnLicenseClick(Sender: TObject);
  end;

implementation

uses
  Core,
  GUI,
  TWXBrand;

// Port: the original's `Version` resolved to Windows.pas's constant version = 'version.dll'
// (the DLL name of the version API), so its About box reads "TWX Proxy vversion.dll" (seen in
// the 2.7.00a oracle, test-results/phase4/reference/about.png). Owner decision
// (docs/decisions.md): show the real version instead, built as the telnet banner builds it
// (TCP.pas: ProgramVersion + release letter), i.e. "TWX Proxy v2.7.00a". The port shows its own
// name (docs/decisions.md, TWXBrand): "TWX Proxy DB v2.7.00a" and a build line below the
// copyright line.

{$R *.lfm}

constructor TfrmAbout.Create(TheOwner: TComponent);
begin
  inherited Create(TheOwner);
  // the captions are set here, not in FormShow, so that tests/gui/check_clipping.py measures them
  lbVersion.AutoSize := True;
  lbVersion.Caption := ProductName + ' v' + CompatVersion;
  lbBuild := TLabel.Create(Self);
  lbBuild.Parent := Self;
  lbBuild.SetBounds(8, 44, 186, 39);  // the original's client area is 202 x 152
  lbBuild.AutoSize := False;
  lbBuild.WordWrap := True;
  lbBuild.Alignment := taCenter;
  lbBuild.Transparent := True;
  lbBuild.Font.Name := Label1.Font.Name;
  lbBuild.Font.Height := -11;
  lbBuild.Font.Color := clMaroon;
  lbBuild.Caption := 'Port build ' + PortBuildId + ', ' + PortTarget;
end;

procedure TfrmAbout.FormShow(Sender: TObject);
begin
  Left := (Screen.Width div 2) - (Width div 2);
  Top := (Screen.Height div 2) - (Height div 2);
  // the longer title stays centred where the original's shorter one was
  lbVersion.AdjustSize;
  lbVersion.Left := (ClientWidth - lbVersion.Width) div 2;
end;

procedure TfrmAbout.btnOKClick(Sender: TObject);
begin
  Close;
end;

procedure TfrmAbout.btnLicenseClick(Sender: TObject);
begin
  (Owner as TModGUI).ShowForm(gfLicense);
end;

end.
