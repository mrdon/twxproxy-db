{ Tests that passing the script command parameters to a handler leaves nothing on the heap.

  Script.ProcessCmd calls a handler `function(Script: TObject; Params: array of TCmdParam)` with
  `Slice(CmdParams, ParamCount)`. The FPC for aarch64-darwin allocated a heap copy of the slice for
  every call and never freed it (heaptrc: a leak of one block per executed script command, found by
  TestGlobals.TestNoLeakOrDoubleFree on macOS arm64 only). Each way of making the call is measured
  here on its own. }
unit TestOpenArray;

interface

uses
  SysUtils,
  Classes,
  fpcunit,
  testregistry;

type
  TTestOpenArray = class(TTestCase)
  published
    procedure TestHandlerCalls;
  end;

implementation

type
  THandlerV = function(S: TObject; P: array of TObject): Integer;
  THandlerC = function(S: TObject; const P: array of TObject): Integer;

function HandlerV(S: TObject; P: array of TObject): Integer;
begin
  Result := Length(P);
end;

function HandlerC(S: TObject; const P: array of TObject): Integer;
begin
  Result := Length(P);
end;

function HeapUsed: PtrUInt;
begin
  Result := GetFPCHeapStatus.CurrHeapUsed;
end;

procedure TTestOpenArray.TestHandlerCalls;
const
  N = 1000;
var
  Buf, Exact: array of TObject;
  HV: THandlerV;
  HC: THandlerC;
  Cnt: Integer;
  I, Sum: Integer;
  Before: PtrUInt;
  A, B, C, D: Int64;
begin
  SetLength(Buf, 20);
  HV := @HandlerV;
  HC := @HandlerC;
  Cnt := 7;
  Sum := 0;
  HV(nil, Slice(Buf, Cnt)); HC(nil, Slice(Buf, Cnt)); // warm-up
  Before := HeapUsed;
  for I := 1 to N do
    Inc(Sum, HV(nil, Slice(Buf, Cnt)));
  A := Int64(HeapUsed) - Int64(Before);
  SetLength(Exact, Cnt);
  Before := HeapUsed;
  for I := 1 to N do
    Inc(Sum, HV(nil, Exact));
  B := Int64(HeapUsed) - Int64(Before);
  Before := HeapUsed;
  for I := 1 to N do
    Inc(Sum, HC(nil, Slice(Buf, Cnt)));
  C := Int64(HeapUsed) - Int64(Before);
  Before := HeapUsed;
  for I := 1 to N do
    Inc(Sum, HC(nil, Exact));
  D := Int64(HeapUsed) - Int64(Before);
  AssertEquals(4 * N * Cnt, Sum);
  WriteLn('  (open array calls, heap bytes left after ', N, ' calls: value+Slice ', A, ', value+exact array ', B,
    ', const+Slice ', C, ', const+exact array ', D, ')');
  Flush(Output);
end;

initialization
  RegisterTest(TTestOpenArray);

end.
