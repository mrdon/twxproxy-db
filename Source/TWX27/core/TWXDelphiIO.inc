(* TWXDelphiIO.inc: Delphi's pending-I/O-error semantics for the Pascal file routines a unit calls.

  {$I TWXDelphiIO.inc} goes in the implementation section of every core unit that does Pascal-style
  file I/O (AssignFile/Reset/BlockWrite/...), right after its uses clause. The routines below shadow
  System's (and objpas' CloseFile) in that unit only; every other overload stays System's.

  The program is built with $I-, so a failed file operation leaves its error in InOutRes until
  IOResult reads it. Delphi's file routines run whatever is pending and only overwrite it with a new
  error; FPC's do nothing while InOutRes <> 0. In the port one unread error (a script's failed
  `delete`, a missing .cts or .inc) therefore switched off every later Erase, database write,
  twxp.cfg save, log write... until something read IOResult. Each routine here runs FPC's with the
  error cleared and puts the pending one back unless the routine failed itself, which is what
  Delphi's do. They are `iocheck`: in $I+ code the compiler still tests InOutRes after the call and
  raises EInOutError on the pending error, after the routine ran, in Delphi's order.

  Oracle: tests/traps/probes/h_ioerr.ts (delete runs while an error is pending; only IOResult readers
  clear it: write, the $I+ raise of getScriptVersion), h_ioerrdb.ts (database writes reach the file;
  openDatabase while an error is pending reports "This database does not exist"). Text Write/WriteLn
  are compiler intrinsics and cannot be wrapped: their callers read IOResult before them, as the
  original's do.

  Each parameter list is exactly System's, so a call that would reach System's routine reaches this
  one instead (same signature, nearer scope); any other would lose to System's for some argument
  types (BlockRead's Count is Int64, BlockWrite's Longint, as in System).

  Long names. A file variable holds 255 characters of its name and System's Assign cuts a longer one
  off without a word: a script's `write` to a deep path made a file with a cut name. AssignFile here
  keeps a longer name in TWXFiles (LongNameHold) and assigns a stand-in that cannot be opened; Reset,
  Rewrite, Append and Erase open or delete the real name themselves and put the handle into the file
  variable, after which the RTL's reads, writes and Close work on it as on any file. The unit that
  includes this file must use TWXFiles. *)

{$PUSH}{$I-}

function DelphiIOBegin: Word;
begin
  Result := IOResult; // the pending error, cleared so that FPC's routine runs
end;

procedure DelphiIOEnd(Pending: Word);
begin
  if (InOutRes = 0) then
    InOutRes := Pending; // the routine's own error replaces the pending one
end;

procedure AssignFile(out F: File; const Name: RawByteString); overload;
begin
  if (Length(Name) > 255) then
    System.Assign(F, TWXFiles.LongNameHold(Name)) // lint:file-ok wrapper: the caller resolved the file name
  else
    System.Assign(F, Name); // lint:file-ok wrapper: the caller resolved the file name
end;

procedure AssignFile(out T: Text; const Name: RawByteString); overload;
begin
  if (Length(Name) > 255) then
    System.Assign(T, TWXFiles.LongNameHold(Name)) // lint:file-ok wrapper: the caller resolved the file name
  else
    System.Assign(T, Name); // lint:file-ok wrapper: the caller resolved the file name
end;

// Reset/Rewrite of an untyped file with a long name (see the header): FALSE when F has an ordinary
// name. Like System's, it closes an open file first and leaves the error in InOutRes.
function OpenLongFile(var F: File; L: Longint; How: Integer): Boolean;
const
  Modes: array[0..5] of Longint = (fmInput, fmOutput, fmInOut, fmInOut, fmOutput, fmInOut);
var
  Name: string;
  H: THandle;
begin
  Name := TWXFiles.LongNameOf(@FileRec(F).Name);
  Result := (Name <> '');
  if not Result then
    Exit;
  if (FileRec(F).Mode = fmInput) or (FileRec(F).Mode = fmOutput) or (FileRec(F).Mode = fmInOut) then
    System.Close(F);
  H := TWXFiles.LongNameOpen(Name, How);
  if (H = THandle(-1)) then
    Exit;
  FileRec(F).Handle := H;
  FileRec(F).Mode := Modes[How];
  FileRec(F).RecSize := L;
end;

// the same for a text file: System opens it on an empty name (standard input or output, which cannot
// fail and sets the text driver up), then the handle of the real file takes that one's place
function OpenLongText(var T: Text; How: Integer): Boolean;
var
  Name: string;
  H: THandle;
  First: TFileTextRecChar;
begin
  Name := TWXFiles.LongNameOf(@TextRec(T).Name);
  Result := (Name <> '');
  if not Result then
    Exit;
  if (TextRec(T).Mode = fmInput) or (TextRec(T).Mode = fmOutput) or (TextRec(T).Mode = fmInOut) then
    System.Close(T);
  H := TWXFiles.LongNameOpen(Name, How);
  if (H = THandle(-1)) then
    Exit;
  First := TextRec(T).Name[0];
  TextRec(T).Name[0] := #0;
  case How of
    lnRead: System.Reset(T); // lint:file-ok standard input, replaced by the opened file below
    lnAppend: System.Append(T); // lint:file-ok standard output, replaced by the opened file below
  else
    System.Rewrite(T); // lint:file-ok standard output, replaced by the opened file below
  end;
  TextRec(T).Name[0] := First;
  TextRec(T).Handle := H;
  TextRec(T).FlushFunc := nil; // a file is not flushed after every write (standard output may be)
end;

procedure Reset(var F: File; L: Longint); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  if not OpenLongFile(F, L, System.FileMode and 3) then
    System.Reset(F, L); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Reset', @FileRec(F).Name, Pending, InOutRes, TRUE);
  DelphiIOEnd(Pending);
end;

procedure Rewrite(var F: File; L: Longint); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  if not OpenLongFile(F, L, lnCreate) then
    System.Rewrite(F, L); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Rewrite', @FileRec(F).Name, Pending, InOutRes, TRUE);
  DelphiIOEnd(Pending);
end;

procedure Reset(var T: Text); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  if not OpenLongText(T, lnRead) then
    System.Reset(T); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Reset', @TextRec(T).Name, Pending, InOutRes, TRUE);
  DelphiIOEnd(Pending);
end;

procedure Rewrite(var T: Text); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  if not OpenLongText(T, lnCreateWrite) then
    System.Rewrite(T); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Rewrite', @TextRec(T).Name, Pending, InOutRes, TRUE);
  DelphiIOEnd(Pending);
end;

procedure Append(var T: Text); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  if not OpenLongText(T, lnAppend) then
    System.Append(T); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Append', @TextRec(T).Name, Pending, InOutRes, TRUE);
  DelphiIOEnd(Pending);
end;

procedure BlockRead(var F: File; var Buf; Count: Int64); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.BlockRead(F, Buf, Count);
  DelphiIOEnd(Pending);
end;

procedure BlockWrite(var F: File; const Buf; Count: Longint); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.BlockWrite(F, Buf, Count);
  DelphiIOEnd(Pending);
end;

procedure BlockWrite(var F: File; const Buf; Count: Longint; var Written: Longint); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.BlockWrite(F, Buf, Count, Written);
  DelphiIOEnd(Pending);
end;

procedure Seek(var F: File; Pos: Int64); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.Seek(F, Pos);
  DelphiIOEnd(Pending);
end;

function FilePos(var F: File): Int64; overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  Result := System.FilePos(F);
  DelphiIOEnd(Pending);
end;

function FileSize(var F: File): Int64; overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  Result := System.FileSize(F);
  DelphiIOEnd(Pending);
end;

function Eof(var F: File): Boolean; overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  Result := System.Eof(F);
  DelphiIOEnd(Pending);
end;

procedure CloseFile(var F: File); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.Close(F);
  if TraceOn then
    TraceDelphiIO('Close', @FileRec(F).Name, Pending, InOutRes, FALSE);
  DelphiIOEnd(Pending);
end;

procedure CloseFile(var T: Text); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.Close(T);
  if TraceOn then
    TraceDelphiIO('Close', @TextRec(T).Name, Pending, InOutRes, FALSE);
  DelphiIOEnd(Pending);
end;

procedure Erase(var F: File); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  if (TWXFiles.LongNameOf(@FileRec(F).Name) <> '') then
    TWXFiles.LongNameErase(TWXFiles.LongNameOf(@FileRec(F).Name))
  else
    System.Erase(F); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Erase', @FileRec(F).Name, Pending, InOutRes, TRUE);
  DelphiIOEnd(Pending);
end;

procedure MkDir(const S: RawByteString); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.MkDir(S); // lint:file-ok wrapper: the caller passes a resolved path
  DelphiIOEnd(Pending);
end;

{$POP}
