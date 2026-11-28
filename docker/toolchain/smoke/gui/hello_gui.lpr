program hello_gui;
{$mode delphi}{$H+}
uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, StdCtrls;
var
  F: TForm;
  L: TLabel;
begin
  Application.Initialize;
  Application.CreateForm(TForm, F);
  F.Caption := 'hello_gui';
  L := TLabel.Create(F);
  L.Parent := F;
  L.Caption := 'hello';
  if ParamStr(1) = '--run' then
  begin
    F.Show;
    Application.ProcessMessages;
    WriteLn('gui ok');
  end
  else
    Application.Run;
end.
