unit
  Tricky;

{ uses Forms; this comment mentions uses Windows; }
(* uses Dialogs; *)
// uses Graphics;

interface

uses
  Classes,   // Controls is only in this comment
  {$IFDEF MSWINDOWS}
  Messages,
  {$ELSE}
  BaseUnix,
  {$ENDIF}
  Utility in 'Utility.pas',
  twxfiles;

const
  S = 'uses Forms; AssignFile(F, X);';

implementation

uses
  SysUtils, formmain,
  ExtCtrls;

procedure TFoo.LoadFromFile(const N: string);   // declaration: not a call
begin
end;

procedure Run;
var F: TextFile; L: TStringList; Cfg: TIniFile;
begin
  Msg := 'AssignFile(F, ''x'')';          // string literal: not a call
  { AssignFile(F, 'commented'); }
  AssignFile(F, ResolvePath('a.txt'));   // wrapped
  Reset(F);                               // covered by its AssignFile
  Rewrite(G);                             // G never assigned
  AssignFile(H,
     'b.txt');                            // raw, multi-line
  if FileExists(ResolvePath(N)) then
    L.LoadFromFile(ResolvePath('c'));    // wrapped
  L.LoadFromFile('d');                    // raw
  L.LoadFromFile('e');  // lint:file-ok test fixture
  L.Assign(Other);                        // TPersistent.Assign: ignored
  Cfg := TIniFile.Create(N);              // raw
  Result := TWXFiles.FileExists(N);       // dotted helper: ignored
  Foo.Reset;                              // method: ignored
  S.Append(X);                            // method: ignored
  DirectoryExists(X);                     // raw
end;
end.
