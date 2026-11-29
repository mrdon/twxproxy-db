procedure FromPart2;
begin
  FileSetAttr('x', 0);   // lint:file-ok fixture marker inside an include
  {$I Part3.inc}
  {$I Part.inc}
end;
