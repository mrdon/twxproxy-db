unit TWXFiles;
interface
function ResolvePath(const S: string): string;
implementation
function ResolvePath(const S: string): string;
begin
  if FileExists(S) then Result := S;   // allowed: the designated file unit
end;
end.
