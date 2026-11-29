program twxpd;
{ lint fixture: a headless program is linted like core }
uses
  SysUtils, Forms, TWXFiles;
begin
  if FileExists('data\x.xdb') then
    WriteLn('x');
  if TWXFiles.FileExists('data\x.xdb') then
    WriteLn('y');
  SetCurrentDir('..'); // lint:file-ok fixture marker in an app
end.
