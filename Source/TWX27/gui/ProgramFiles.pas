{
ProgramFiles: where the GUI finds the read-only files that come with the program (twxp.dll for the
icons, script.html and pack2.html for the Help menu). The original has them in its program
directory, which is the executable's. With --user-data (apps/twxproxy/twxproxy.lpr) the program
directory is the per-user data directory, and the install (a package under /usr, a signed .app)
keeps them beside the executable:

  ProgramFilePath(FileName)   the native path for the logical name FileName: the file in the
                              program directory (ResolvePath); when it is not there and the name
                              has no directory part, the file of that name beside the executable
                              (macOS: or in the bundle's Contents/Resources) if there is one.

Without --user-data the two directories are the same and this is ResolvePath (macOS: the program
directory is the folder holding the .app, so a file inside the bundle is found as well).
}
unit ProgramFiles;

interface

function ProgramFilePath(const FileName: string): string;

implementation

uses
  SysUtils,
  TWXFiles,
  TWXProcPlat;

function ProgramFilePath(const FileName: string): string;
var
  ExeDir: string;
begin
  Result := ResolvePath(FileName);
  if SysUtils.FileExists(Result) or (Pos('\', FileName) > 0) or (Pos('/', FileName) > 0) or
     (Pos(':', FileName) > 0) then
    Exit;
  ExeDir := ExtractFilePath(ProcSelfExe);
  if SysUtils.FileExists(ExeDir + FileName) then
    Result := ExeDir + FileName
{$IFDEF DARWIN}
  else if SysUtils.FileExists(ExeDir + '../Resources/' + FileName) then
    Result := ExeDir + '../Resources/' + FileName
{$ENDIF}
  ;
end;

end.
