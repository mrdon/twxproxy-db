{ TCP.pas TTelnetSocket.ProcessTelnet: IAC handling exactly as the original, including its
  per-read parser state (an IAC sequence split over two reads leaks its tail) and its per-proxy
  option memory (FOptionSent). Replies are read from the other end of a socket pair (Unix only). }
unit TestTelnet;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry,
  TWXNet,
  TCP;

type
  TTestTelnet = class(TTestCase)
  private
    FTel: TTelnetSocket;
    FSock: TCustomWinSocket;
    FPeer: PtrInt;
    function Feed(const S: string): string;
    function Replies: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestPlainTextPasses;
    procedure TestDoubleIACIsDataByte;
    procedure TestAreYouThereReply;
    procedure TestOptionsAnsweredOncePerProxy;
    procedure TestDontResetsOptionMemory;
    procedure TestServerHandshakeReplies;
    procedure TestSubnegotiationRemoved;
    procedure TestSplitSequenceLeaksTail;
    procedure TestSplitAfterIACAlone;
  end;

implementation

uses
{$IFDEF UNIX}
  BaseUnix,
{$ENDIF}
  Sockets;

type
  // ProcessTelnet is protected (TCP.pas); a subclass in this unit can call it
  TTestTelnetSocket = class(TTelnetSocket);

function Hex(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    Result := Result + LowerCase(IntToHex(Ord(S[I]), 2));
end;

procedure TTestTelnet.SetUp;
var
  SV: array[0..1] of cint;
begin
  FTel := TTestTelnetSocket.Create(nil);
  AssertEquals('socketpair', 0, fpSocketPair(AF_UNIX, SOCK_STREAM, 0, @SV[0]));
  FSock := TCustomWinSocket.Create(SV[0]);
  FPeer := SV[1];
end;

procedure TTestTelnet.TearDown;
begin
  FSock.Free;
  CloseSocket(FPeer);
  FTel.Free;
end;

function TTestTelnet.Feed(const S: string): string;
begin
  Result := TTestTelnetSocket(FTel).ProcessTelnet(S, FSock);
end;

function TTestTelnet.Replies: string;
var
  Buf: array[0..1023] of Char;
  N: Integer;
  S: string;
begin
  Result := '';
  repeat
    N := fpRecv(FPeer, @Buf, SizeOf(Buf), MSG_DONTWAIT);
    if (N > 0) then
    begin
      SetString(S, PChar(@Buf[0]), N);
      Result := Result + S;
    end;
  until (N <= 0);
end;

procedure TTestTelnet.TestPlainTextPasses;
begin
  AssertEquals('hello'#13#10, Feed('hello'#13#10));
  AssertEquals('', Replies);
end;

procedure TTestTelnet.TestDoubleIACIsDataByte;
begin
  // IAC IAC: the second IAC returns the parser to None and is kept as a data byte
  AssertEquals('a'#255'b', Feed('a'#255#255'b'));
end;

procedure TTestTelnet.TestAreYouThereReply;
begin
  // any verb for option 246 makes the proxy offer WILL 3, 0, 1 (terminal refusing with WONT)
  AssertEquals('', Feed(#255#252#246));
  AssertEquals('fffb03fffb00fffb01', Hex(Replies));
end;

procedure TTestTelnet.TestOptionsAnsweredOncePerProxy;
begin
  Feed(#255#252#246);
  Replies;
  // a second terminal (same proxy object) gets nothing: FOptionSent is per proxy
  Feed(#255#252#246);
  AssertEquals('', Hex(Replies));
end;

procedure TTestTelnet.TestDontResetsOptionMemory;
begin
  Feed(#255#252#246);
  Replies;
  // DONT 3/0/1: WONT is suppressed (already sent) and the memory for 3/0/1 is cleared
  AssertEquals('', Feed(#255#254#3#255#254#0#255#254#1));
  AssertEquals('', Hex(Replies));
  Feed(#255#252#246);
  AssertEquals('offered again', 'fffb03fffb00fffb01', Hex(Replies));
end;

procedure TTestTelnet.TestServerHandshakeReplies;
begin
  // TWGS's opening as recorded: NUL, DO 246, WILL 0, DO 0, WILL 1, WILL 3, WONT 5, DONT 24
  AssertEquals(#0, Feed(#0#255#253#246));
  AssertEquals('fffb03fffb00fffb01', Hex(Replies));
  Feed(#255#251#0#255#253#0#255#251#1#255#251#3#255#252#5#255#254#24);
  // WILL 0/1/3 would be answered with DO, but those options are marked as sent (the WILLs
  // above) so nothing goes out and the marks are cleared; DO 0 then gets WILL 0 again;
  // WONT 5 is ignored; DONT 24 gets WONT 24 (the recorded p2s stream: ff fb 00 ff fc 18)
  AssertEquals('fffb00fffc18', Hex(Replies));
end;

procedure TTestTelnet.TestSubnegotiationRemoved;
begin
  AssertEquals('ab', Feed('a'#255#250#24#1'xyz'#255#240'b'));
end;

procedure TTestTelnet.TestSplitSequenceLeaksTail;
begin
  // parser state is local to one read: "IAC" | "WONT 5" leaks "WONT 5" as data
  AssertEquals('', Feed(#255));
  AssertEquals(#252#5, Feed(#252#5));
end;

procedure TTestTelnet.TestSplitAfterIACAlone;
begin
  // "IAC DO" | "246": the option byte arrives as data, no reply
  AssertEquals('', Feed(#255#253));
  AssertEquals(#246, Feed(#246));
  AssertEquals('', Hex(Replies));
end;

initialization
  RegisterTest(TTestTelnet);

end.
