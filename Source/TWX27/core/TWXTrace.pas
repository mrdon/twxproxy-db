{
Copyright (C) 2026  Don Brown

Part of twxproxy-db, a port of TWX Proxy (Copyright (C) 2005 Remco Mulder
and later contributors).

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; see the LICENSE file in the root of the source.
}
{
TWXTrace: the debug/trace file (docs/trace.md).

Off by default: TraceOn is FALSE and Trace is nil, and every hook in the program is written
`if TraceOn then Trace.Rec(...)`, so a program that was not asked to trace does nothing but test one
Boolean. Nothing here changes what the program does: the file is the only thing written, a write that
fails turns the trace off (one line on stderr), and nothing here touches InOutRes (the pending I/O
error the Delphi compatibility layer, TWXDelphiIO.inc, carries), because the file is written through a
TFileStream.

The file is JSON Lines, UTF-8: one record per line, every record starting
  {"seq":N,"ts":"2026-11-29T12:00:00.123Z","mono":MS,"ev":"<kind>",...
seq counts from 1 in each run (a `start` record is the first line of a run; the file is appended to),
ts is the UTC wall clock with milliseconds, mono is the milliseconds since the trace was opened (a
monotonic clock). A record is flushed to the file as it is written (the stream is unbuffered).

Payloads (network bytes, text sent by scripts) are written as `len`, `hex` (every byte, lower case, so
that every byte value survives) and `text` (the same bytes for a reader: printable ASCII as it is,
CR LF TAB as \r \n \t, backslash as \\, every other byte as \xHH, then JSON-escaped). Other string
fields are the program's strings: valid UTF-8 as it is, any other byte as \u00HH.

This unit uses no LCL and no other unit of the program: it is below the network layer.
}
unit TWXTrace;

interface

uses
  SysUtils,
  Classes;

const
  TRACE_FORMAT = 1;
  TRACE_REDACTED = '<redacted>';

type
  TTraceWriter = class(TObject)
  private
    FStream: TFileStream;
    FSeq: Int64;
    FStartTick: QWord;
    FRedact: Boolean;
    FSecret: string;
    FFileName: string;
    FNextConn: Integer;
    FBroken: Boolean;
    function BeginRec(const Ev: string): string;
    procedure Emit(const Line: string);
    procedure AddPayload(var S: string; const Buf; Len: Integer; Redactable: Boolean);
  public
    constructor Create(const RealFile: string; Redact: Boolean);
    destructor Destroy; override;
    // A record with the given fields (key, value, key, value, ...: strings, integers, Booleans).
    procedure Rec(const Ev: string; const KV: array of const);
    // A record that carries bytes. Redactable: with --trace-redact the stored password in the bytes is
    // replaced by <redacted> and the record gets "redacted":true.
    procedure Data(const Ev: string; const KV: array of const; const Buf; Len: Integer; Redactable: Boolean);
    procedure DataStr(const Ev: string; const KV: array of const; const S: string; Redactable: Boolean);
    // the same with two field lists (a hook's common fields, then its own)
    procedure Rec2(const Ev: string; const A, B: array of const);
    procedure Data2(const Ev: string; const A, B: array of const; const Buf; Len: Integer; Redactable: Boolean);
    function NewConnId: Integer;
    property Redact: Boolean read FRedact;
    property Secret: string read FSecret write FSecret; // the database's stored login password
    property FileName: string read FFileName;
    property Seq: Int64 read FSeq;
  end;

  // The terminal side of "add a note to the trace" (docs/trace.md): a small state on the client
  // connection, not a modal read. Filter takes what a terminal sent and returns what is to go on to the
  // server and the scripts: the note key and the note typed after it are taken out. Echo is what to send
  // back to that terminal only (prompt, typed characters, the confirmation). It does nothing, and returns
  // Data as it is, while tracing is off or the note key is 0.
  TNoteSaveEvent = function(const Text: string): Int64 of object;

  TTraceNoteEntry = class(TObject)
  private
    FSave: TNoteSaveEvent;
    FOwner: Pointer;
    FText: string;
  public
    constructor Create(Save: TNoteSaveEvent);
    function Filter(Owner: Pointer; const Data: string; out Echo: string): string;
    // the terminal went away
    procedure Drop(Owner: Pointer);
    function Active: Boolean;
    property Text: string read FText;
  end;

var
  // the guard of every hook
  TraceOn: Boolean = FALSE;
  Trace: TTraceWriter = nil;
  // the byte that starts a note on a terminal (--trace-note-key, TWXP_TRACE_NOTE_KEY): 1..31, 0 = off
  TraceNoteKey: Integer = 20; // Ctrl-T
  // what the note record shows as context: the seq of the last net.recv from the game server, and
  // the last complete line of server text (set by TWXNet and TWXProcess, only while tracing)
  TraceLastServerSeq: Int64 = 0;
  TraceLastLine: string = '';

// Open the trace file. A relative FileName is relative to BaseDir. Returns FALSE (trace stays off, the
// reason in Error) when it cannot be opened. Opening again closes the previous file.
function TraceOpen(const FileName, BaseDir: string; Redact: Boolean; out Error: string): Boolean;
procedure TraceClose;

// the value of --trace-note-key / TWXP_TRACE_NOTE_KEY: 0..31
function TraceParseNoteKey(const S: string; out Key: Integer): Boolean;
// TWXP_TRACE_NOTE_KEY, -1 when not set or not valid
function TraceEnvNoteKey: Integer;

// TWXP_TRACE=FILE, TWXP_TRACE_REDACT=1
function TraceEnvFile: string;
function TraceEnvRedact: Boolean;

// the `start` record: what program, which build, on which OS, with which command line (use
// TraceScrubArgs for it), in which directory
procedure TraceStart(const ProgramName, Version, CommandLine, Dir: string);

// the command line as one string with the values of --password and --login-name replaced
function TraceScrubArgs(Args: TStrings): string;

// the stored login password (the database header's), replaced in redactable payloads
procedure TraceSetSecret(const Password: string);

// A payload with the stored password replaced (for a record that shows a text, not through Data);
// Hit tells whether anything was replaced. Without --trace-redact the text is returned as it is.
function TraceMaskSecret(const Text: string; out Hit: Boolean): string;

// the rendering of bytes used for `text`
function TraceRenderText(const Buf; Len: Integer): string;
function TraceHex(const Buf; Len: Integer): string;
function TraceJsonString(const S: string): string;

// a Pascal file routine of the Delphi compatibility layer (TWXDelphiIO.inc): Pending is the unread I/O
// error that was carried into the call, OwnErr the routine's own error (InOutRes after it ran)
procedure TraceDelphiIO(const Op: string; Name: Pointer; Pending, OwnErr: Word; Always: Boolean);

// a label for an exception at the hooks: 'EFOpenError: message'
function TraceExc(E: TObject): string;

implementation

uses
  DateUtils;

const
  HexDigits: array[0..15] of Char = '0123456789abcdef';

function ClockMs: QWord;
begin
  Result := GetTickCount64;
end;

// ------------------------------------------------------------------------------------ encoding

function TraceHex(const Buf; Len: Integer): string;
var
  P: PByte;
  I: Integer;
begin
  Result := '';
  if (Len <= 0) then
    Exit;
  SetLength(Result, Len * 2);
  P := @Buf;
  for I := 0 to Len - 1 do
  begin
    Result[I * 2 + 1] := HexDigits[P[I] shr 4];
    Result[I * 2 + 2] := HexDigits[P[I] and 15];
  end;
end;

// the raw (not yet JSON-escaped) rendering
function RenderRaw(const Buf; Len: Integer): string;
var
  P: PByte;
  I: Integer;
  B: Byte;
begin
  Result := '';
  P := @Buf;
  for I := 0 to Len - 1 do
  begin
    B := P[I];
    case B of
      13: Result := Result + '\r';
      10: Result := Result + '\n';
      9: Result := Result + '\t';
      92: Result := Result + '\\';
      32..91, 93..126: Result := Result + Chr(B);
    else
      Result := Result + '\x' + HexDigits[B shr 4] + HexDigits[B and 15];
    end;
  end;
end;

// every occurrence of Find in S replaced, byte by byte (no collation: the bytes are not text)
function ReplaceBytes(const S, Find, Repl: string): string;
var
  I, L: Integer;
begin
  Result := '';
  L := Length(Find);
  I := 1;
  while (I <= Length(S)) do
    if (L > 0) and (I + L - 1 <= Length(S)) and (CompareByte(S[I], Find[1], L) = 0) then
    begin
      Result := Result + Repl;
      Inc(I, L);
    end
    else
    begin
      Result := Result + S[I];
      Inc(I);
    end;
end;

function TraceJsonString(const S: string): string;
var
  I, N, L: Integer;
  B: Byte;
  Seq: Integer;
  Valid: Boolean;

  procedure Add(const T: string);
  begin
    Result := Result + T;
  end;

  function U(Code: Integer): string;
  begin
    Result := '\u' + HexDigits[(Code shr 12) and 15] + HexDigits[(Code shr 8) and 15] +
      HexDigits[(Code shr 4) and 15] + HexDigits[Code and 15];
  end;

begin
  Result := '"';
  L := Length(S);
  I := 1;
  while (I <= L) do
  begin
    B := Ord(S[I]);
    if (B = 34) then
      Add('\"')
    else if (B = 92) then
      Add('\\')
    else if (B = 10) then
      Add('\n')
    else if (B = 13) then
      Add('\r')
    else if (B = 9) then
      Add('\t')
    else if (B < 32) or (B = 127) then
      Add(U(B))
    else if (B < 128) then
      Add(Chr(B))
    else
    begin
      // a UTF-8 sequence is kept as it is when it is a valid one, any other byte is \u00HH
      if (B >= $C2) and (B <= $DF) then
        Seq := 2
      else if (B >= $E0) and (B <= $EF) then
        Seq := 3
      else if (B >= $F0) and (B <= $F4) then
        Seq := 4
      else
        Seq := 0;
      Valid := (Seq > 0) and (I + Seq - 1 <= L);
      if Valid then
        for N := 1 to Seq - 1 do
          if (Ord(S[I + N]) and $C0) <> $80 then
            Valid := FALSE;
      if Valid then
      begin
        Add(Copy(S, I, Seq));
        Inc(I, Seq - 1);
      end
      else
        Add(U(B));
    end;
    Inc(I);
  end;
  Add('"');
end;

function TraceRenderText(const Buf; Len: Integer): string;
begin
  Result := TraceJsonString(RenderRaw(Buf, Len));
end;

function TraceExc(E: TObject): string;
begin
  if (E = nil) then
    Result := ''
  else if (E is Exception) then
    Result := E.ClassName + ': ' + Exception(E).Message
  else
    Result := E.ClassName;
end;

function IsoNow: string;
var
  T: TDateTime;
begin
  T := LocalTimeToUniversal(SysUtils.Now);
  Result := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss"."zzz"Z"', T);
end;

procedure AddValue(var S: string; const V: TVarRec);
begin
  case V.VType of
    vtInteger: S := S + IntToStr(V.VInteger);
    vtInt64: S := S + IntToStr(V.VInt64^);
    vtQWord: S := S + IntToStr(V.VQWord^);
    vtBoolean: if V.VBoolean then S := S + 'true' else S := S + 'false';
    vtAnsiString: S := S + TraceJsonString(AnsiString(V.VAnsiString));
    vtString: S := S + TraceJsonString(V.VString^);
    vtChar: S := S + TraceJsonString(V.VChar);
    vtPChar: S := S + TraceJsonString(StrPas(V.VPChar));
    vtWideString: S := S + TraceJsonString(UTF8Encode(WideString(V.VWideString)));
    vtUnicodeString: S := S + TraceJsonString(UTF8Encode(UnicodeString(V.VUnicodeString)));
    vtExtended: S := S + FloatToStr(V.VExtended^);
    vtPointer: if (V.VPointer = nil) then S := S + 'null' else S := S + IntToStr(PtrUInt(V.VPointer));
  else
    S := S + 'null';
  end;
end;

procedure AddFields(var S: string; const KV: array of const);
var
  I: Integer;
  Key: string;
begin
  I := 0;
  while (I + 1 <= High(KV)) do
  begin
    case KV[I].VType of
      vtAnsiString: Key := AnsiString(KV[I].VAnsiString);
      vtString: Key := KV[I].VString^;
      vtPChar: Key := StrPas(KV[I].VPChar);
    else
      Key := '?';
    end;
    S := S + ',' + TraceJsonString(Key) + ':';
    AddValue(S, KV[I + 1]);
    Inc(I, 2);
  end;
end;

// ---------------------------------------------------------------------------------- TTraceWriter

constructor TTraceWriter.Create(const RealFile: string; Redact: Boolean);
begin
  inherited Create;
  FFileName := RealFile;
  FRedact := Redact;
  if FileExists(RealFile) then // lint:file-ok the trace file's real path (not a logical name)
  begin
    FStream := TFileStream.Create(RealFile, fmOpenReadWrite or fmShareDenyNone); // lint:file-ok trace file
    FStream.Seek(0, soEnd);
  end
  else
    FStream := TFileStream.Create(RealFile, fmCreate or fmShareDenyNone); // lint:file-ok trace file
  FStartTick := ClockMs;
  FNextConn := 0;
end;

destructor TTraceWriter.Destroy;
begin
  FStream.Free;
  inherited;
end;

function TTraceWriter.NewConnId: Integer;
begin
  Inc(FNextConn);
  Result := FNextConn;
end;

function TTraceWriter.BeginRec(const Ev: string): string;
begin
  Inc(FSeq);
  Result := '{"seq":' + IntToStr(FSeq) + ',"ts":"' + IsoNow + '","mono":' +
    IntToStr(Int64(ClockMs - FStartTick)) + ',"ev":' + TraceJsonString(Ev);
end;

procedure TTraceWriter.Emit(const Line: string);
var
  S: string;
  Pending: Word;
begin
  if FBroken then
    Exit;
  S := Line + '}' + #10;
  try
    FStream.WriteBuffer(Pointer(S)^, Length(S));
  except
    on E: Exception do
    begin
      FBroken := TRUE;
      TraceOn := FALSE;
      Pending := IOResult; // keep the pending I/O error (TWXDelphiIO.inc) as it was
      try
        WriteLn(StdErr, 'twx: trace file ' + FFileName + ' can no longer be written (' + E.Message +
          '): tracing stopped');
        Flush(StdErr);
      except
      end;
      IOResult;
      InOutRes := Pending;
    end;
  end;
end;

procedure TTraceWriter.Rec(const Ev: string; const KV: array of const);
begin
  Rec2(Ev, [], KV);
end;

procedure TTraceWriter.Rec2(const Ev: string; const A, B: array of const);
var
  S: string;
begin
  if not TraceOn then
    Exit;
  try
    S := BeginRec(Ev);
    AddFields(S, A);
    AddFields(S, B);
    Emit(S);
  except
    // a hook must never raise into the program
  end;
end;

procedure TTraceWriter.AddPayload(var S: string; const Buf; Len: Integer; Redactable: Boolean);
var
  Work: string;
  Hit: Boolean;
begin
  Hit := FALSE;
  if (Len > 0) then
  begin
    SetLength(Work, Len);
    Move(Buf, Pointer(Work)^, Len);
  end
  else
    Work := '';
  if Redactable and FRedact and (FSecret <> '') and (Pos(FSecret, Work) > 0) then
  begin
    Work := ReplaceBytes(Work, FSecret, TRACE_REDACTED);
    Hit := TRUE;
  end;
  S := S + ',"len":' + IntToStr(Length(Work)) + ',"hex":"' + TraceHex(Pointer(Work)^, Length(Work)) +
    '","text":' + TraceRenderText(Pointer(Work)^, Length(Work));
  if Hit then
    S := S + ',"redacted":true';
end;

procedure TTraceWriter.Data(const Ev: string; const KV: array of const; const Buf; Len: Integer; Redactable: Boolean);
begin
  Data2(Ev, [], KV, Buf, Len, Redactable);
end;

procedure TTraceWriter.Data2(const Ev: string; const A, B: array of const; const Buf; Len: Integer; Redactable: Boolean);
var
  S: string;
begin
  if not TraceOn then
    Exit;
  try
    S := BeginRec(Ev);
    AddFields(S, A);
    AddFields(S, B);
    AddPayload(S, Buf, Len, Redactable);
    Emit(S);
  except
  end;
end;

procedure TTraceWriter.DataStr(const Ev: string; const KV: array of const; const S: string; Redactable: Boolean);
var
  B: Byte;
begin
  B := 0;
  if (S = '') then
    Data(Ev, KV, B, 0, Redactable)
  else
    Data(Ev, KV, Pointer(S)^, Length(S), Redactable);
end;

// ------------------------------------------------------------------------------------ note entry

function TTraceNoteEntry.Active: Boolean;
begin
  Result := FOwner <> nil;
end;

constructor TTraceNoteEntry.Create(Save: TNoteSaveEvent);
begin
  inherited Create;
  FSave := Save;
end;

procedure TTraceNoteEntry.Drop(Owner: Pointer);
begin
  if (FOwner = Owner) then
  begin
    FOwner := nil;
    FText := '';
  end;
end;

function TTraceNoteEntry.Filter(Owner: Pointer; const Data: string; out Echo: string): string;
var
  I: Integer;
  C: Char;
  Seq: Int64;
begin
  Echo := '';
  if not TraceOn or ((TraceNoteKey = 0) and (FOwner = nil)) then
    Exit(Data);
  Result := '';
  for I := 1 to Length(Data) do
  begin
    C := Data[I];
    if (FOwner = Owner) then
    begin
      if (C = #13) then
      begin
        Seq := FSave(FText);
        FOwner := nil;
        FText := '';
        Echo := Echo + #13#10 + #27'[1;32mNote saved (seq ' + IntToStr(Seq) + ')' + #27'[0m'#13#10;
      end
      else if (C = #27) then
      begin
        FOwner := nil;
        FText := '';
        Echo := Echo + #13#10 + #27'[1;33mNote cancelled'#27'[0m'#13#10;
      end
      else if (C = #8) or (C = #127) then
      begin
        if (FText <> '') then
        begin
          Delete(FText, Length(FText), 1);
          Echo := Echo + #8' '#8;
        end;
      end
      else if (C >= ' ') then
      begin
        FText := FText + C;
        Echo := Echo + C;
      end;
      // any other control byte (LF, NUL, ...) is dropped: it is not part of the note
    end
    else if (FOwner = nil) and (Ord(C) = TraceNoteKey) and (TraceNoteKey > 0) then
    begin
      FOwner := Owner;
      FText := '';
      Echo := Echo + #13#10 + #27'[1;35mTrace note> '#27'[0m';
    end
    else
      Result := Result + C;
  end;
end;

// ------------------------------------------------------------------------------------- the global

procedure TraceClose;
begin
  TraceOn := FALSE;
  Trace.Free;
  Trace := nil;
end;

function IsAbsolute(const P: string): Boolean;
begin
  Result := (P <> '') and ((P[1] = '/') or (P[1] = '\\') or ((Length(P) > 1) and (P[2] = ':')));
end;

function TraceOpen(const FileName, BaseDir: string; Redact: Boolean; out Error: string): Boolean;
var
  Path: string;
begin
  Result := FALSE;
  Error := '';
  TraceClose;
  if (FileName = '') then
  begin
    Error := 'no trace file name';
    Exit;
  end;
  Path := FileName;
  if (BaseDir <> '') and not IsAbsolute(Path) then
    Path := IncludeTrailingPathDelimiter(BaseDir) + Path;
  try
    Trace := TTraceWriter.Create(Path, Redact);
    TraceOn := TRUE;
    Result := TRUE;
  except
    on E: Exception do
    begin
      Trace := nil;
      TraceOn := FALSE;
      Error := 'cannot open trace file ' + Path + ': ' + E.Message;
    end;
  end;
end;

function TraceEnvFile: string;
begin
  Result := GetEnvironmentVariable('TWXP_TRACE');
end;

function TraceParseNoteKey(const S: string; out Key: Integer): Boolean;
var
  Code: Integer;
begin
  Val(S, Key, Code);
  Result := (Code = 0) and (Key >= 0) and (Key <= 31);
end;

function TraceEnvNoteKey: Integer;
var
  V: string;
begin
  V := GetEnvironmentVariable('TWXP_TRACE_NOTE_KEY');
  if (V = '') or not TraceParseNoteKey(V, Result) then
    Result := -1;
end;

function TraceEnvRedact: Boolean;
var
  V: string;
begin
  V := GetEnvironmentVariable('TWXP_TRACE_REDACT');
  Result := (V <> '') and (V <> '0');
end;

function OSName: string;
begin
  Result := LowerCase({$I %FPCTARGETOS%}) + '-' + LowerCase({$I %FPCTARGETCPU%});
end;

procedure TraceStart(const ProgramName, Version, CommandLine, Dir: string);
begin
  if not TraceOn then
    Exit;
  Trace.Rec('start', ['format', TRACE_FORMAT, 'program', ProgramName, 'version', Version,
    'os', OSName, 'pid', Int64(GetProcessID), 'cmdline', CommandLine, 'dir', Dir,
    'trace_file', Trace.FileName, 'redact_mode', Trace.Redact, 'note_key', TraceNoteKey]);
end;

function TraceScrubArgs(Args: TStrings): string;
var
  I: Integer;
  A: string;
  Hide: Boolean;
begin
  Result := '';
  Hide := FALSE;
  for I := 0 to Args.Count - 1 do
  begin
    A := Args[I];
    if Hide then
    begin
      A := TRACE_REDACTED;
      Hide := FALSE;
    end
    else if (A = '--password') or (A = '--login-name') then
      Hide := TRUE
    else if (Copy(A, 1, 11) = '--password=') then
      A := '--password=' + TRACE_REDACTED
    else if (Copy(A, 1, 13) = '--login-name=') then
      A := '--login-name=' + TRACE_REDACTED;
    if (Result <> '') then
      Result := Result + ' ';
    Result := Result + A;
  end;
end;

procedure TraceDelphiIO(const Op: string; Name: Pointer; Pending, OwnErr: Word; Always: Boolean);
var
  After: Word;
  Shown: string;
begin
  if (Trace = nil) or (not Always and (Pending = 0) and (OwnErr = 0)) then
    Exit;
  if (OwnErr <> 0) then
    After := OwnErr
  else
    After := Pending;
  // the name in the file variable: TFileTextRecChar is a Char or a UnicodeChar, as the RTL was built
  if (Name = nil) then
    Shown := ''
  else if (SizeOf(TFileTextRecChar) = 1) then
    Shown := StrPas(PAnsiChar(Name))
  else
    Shown := UTF8Encode(UnicodeString(PUnicodeChar(Name)));
  Trace.Rec('io.op', ['op', Op, 'file', Shown, 'ok', OwnErr = 0, 'error', OwnErr,
    'pending_before', Pending, 'pending_after', After]);
end;

procedure TraceSetSecret(const Password: string);
begin
  if (Trace <> nil) then
    Trace.Secret := Password;
end;

function TraceMaskSecret(const Text: string; out Hit: Boolean): string;
begin
  Hit := FALSE;
  Result := Text;
  if (Trace <> nil) and Trace.Redact and (Trace.Secret <> '') and (Pos(Trace.Secret, Text) > 0) then
  begin
    Result := ReplaceBytes(Text, Trace.Secret, TRACE_REDACTED);
    Hit := TRUE;
  end;
end;

finalization
  TraceClose;

end.
