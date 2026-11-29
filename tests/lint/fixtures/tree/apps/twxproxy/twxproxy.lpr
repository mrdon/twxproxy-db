program twxproxy;
{ lint fixture: the GUI program is NOT linted }
uses
  Forms, Windows, SysUtils;
begin
  if FileExists('x') then
    Application.Run;
end.
