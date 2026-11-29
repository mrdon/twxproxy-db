unit Raw;
interface
implementation
uses SysUtils, Classes, BaseUnix, TWXFiles;

procedure Run;
var F: file; S: TStringList; M: TMemoryStream; D: string; St: Stat;
begin
  FileAge('a');                                   // 1 flagged: FileAge
  FileGetAttr('a');                               // 2 flagged: FileGetAttr
  FileSetAttr('a', 1);                            // 3 flagged: FileSetAttr
  FileSetDate('a', 1);                            // 4 flagged: FileSetDate
  FileIsReadOnly('a');                            // 5 flagged: FileIsReadOnly
  FileSearch('a', 'b');                           // 6 flagged: FileSearch
  fpOpen('a', 0);                                 // 7 flagged
  fpStat('a', St);                                // 8
  fpAccess('a', 0);                               // 9
  fpUnlink('a');                                  // 10
  fpRename('a', 'b');                             // 11
  fpMkdir('a', 0);                                // 12
  fpRmdir('a');                                   // 13
  GetDir(0, D);                                   // 14 no path argument
  M.LoadFromFile('a');                            // 15 TMemoryStream receiver
  M.SaveToFile('a');                              // 16
  S.SaveToFile('a');                              // 17 TStringList receiver
  Erase(G);                                       // 18 never assigned
  Rename(F, 'new');                               // 19 second argument raw
  DiskFree(0);                                    // 20 no path argument
  // accepted forms
  FileAge(ResolvePath('a'));
  FileAge(PChar(ResolvePath('a')));
  fpOpen(PChar(ResolvePath('a')), 0);
  fpRename(PChar(ResolvePath('a')), PChar(ResolveCreatePath('b')));
  RenameFile(ResolvePath('a'), ResolveCreatePath('b'));
  AssignFile(F, ResolvePath('a'));
  Erase(F);
  Rename(F, ResolveCreatePath('c'));
  GetDir(0, D);                                   // lint:file-ok fixture: the process directory
  M.LoadFromFile(TWXFiles.ResolvePath('a'));
  // wrapper in the statement but NOT on the path argument: all flagged
  if ResolvePath('x') <> '' then FileAge('b');                          // 21
  AssignFile(F, 'p' + ResolvePath('c'));                                // 22 concatenation
  RenameFile(ResolvePath('a'), 'b');                                    // 23 second argument raw
  FileAge(Foo(ResolvePath('a')));                                       // 24 wrapper nested in another call
  D := ResolvePath('v');
  FileExists(D);                                                        // 25 variable, not a wrapper call
end;
end.
