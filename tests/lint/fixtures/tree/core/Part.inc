// an include fragment: raw API here must be attributed to this file
procedure FromPart;
begin
  FileAge('part.txt');
  FileAge(ResolvePath('ok.txt'));
end;
