unit Blind;
{ lint fixture: calls a verifier injected that the lint once missed }
interface
implementation
uses
  Dos, SysUtils, TWXFiles;
procedure P;
var
  S: string;
begin
  S := Dos.FSearch('x.ts', 'scripts');
  S := FSearch('y.ts', 'scripts');
  CopyFile(PChar('a'), PChar('b'), FALSE);
  Windows.MoveFile(PChar('a'), PChar('b'));
  TWXFiles.CopyFile('a', 'b', FALSE);
  CopyFile(PChar(ResolvePath('a')), PChar(ResolvePath('b')), FALSE);
end;
end.
