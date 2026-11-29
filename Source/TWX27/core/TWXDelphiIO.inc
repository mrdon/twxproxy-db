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
  types (BlockRead's Count is Int64, BlockWrite's Longint, as in System). *)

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

procedure Reset(var F: File; L: Longint); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.Reset(F, L); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Reset', PAnsiChar(@FileRec(F).Name[0]), Pending, InOutRes, TRUE);
  DelphiIOEnd(Pending);
end;

procedure Rewrite(var F: File; L: Longint); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.Rewrite(F, L); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Rewrite', PAnsiChar(@FileRec(F).Name[0]), Pending, InOutRes, TRUE);
  DelphiIOEnd(Pending);
end;

procedure Rewrite(var T: Text); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.Rewrite(T); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Rewrite', PAnsiChar(@TextRec(T).Name[0]), Pending, InOutRes, TRUE);
  DelphiIOEnd(Pending);
end;

procedure Append(var T: Text); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.Append(T); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Append', PAnsiChar(@TextRec(T).Name[0]), Pending, InOutRes, TRUE);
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
    TraceDelphiIO('Close', PAnsiChar(@FileRec(F).Name[0]), Pending, InOutRes, FALSE);
  DelphiIOEnd(Pending);
end;

procedure CloseFile(var T: Text); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.Close(T);
  if TraceOn then
    TraceDelphiIO('Close', PAnsiChar(@TextRec(T).Name[0]), Pending, InOutRes, FALSE);
  DelphiIOEnd(Pending);
end;

procedure Erase(var F: File); overload; iocheck;
var
  Pending: Word;
begin
  Pending := DelphiIOBegin;
  System.Erase(F); // lint:file-ok wrapper: the caller resolved the file name in AssignFile
  if TraceOn then
    TraceDelphiIO('Erase', PAnsiChar(@FileRec(F).Name[0]), Pending, InOutRes, TRUE);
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
