{ Tests that passing the script command parameters to a handler leaves nothing on the heap.

  Script.ProcessCmd calls a handler `function(Script: TObject; const Params: array of TCmdParam)` with
  `Slice(CmdParams, ParamCount)`. The FPC for aarch64-darwin (3.2.4 RC2) allocates a heap copy of the
  array for every call of a function whose open array parameter is a VALUE parameter and never frees
  it (found by TestGlobals.TestNoLeakOrDoubleFree, macOS arm64 only: 192 bytes per executed script
  command). A `const` open array parameter makes no copy. Every handler (ScriptCmd) and the array
  builders of ScriptCmp take their open arrays as `const`; this test pins the calling convention on
  every compiler and prints what each way of calling costs. }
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

uses
  ScriptRef,
  ScriptCmp;

type
  THandlerV = function(S: TObject; P: array of TCmdParam): Integer;

function HandlerV(S: TObject; P: array of TCmdParam): Integer;
begin
  Result := Length(P);
end;

function CountParams(Script: TObject; const Params: array of TCmdParam): TCmdAction;
begin
  if (Length(Params) = 7) then
    Result := caNone
  else
    Result := caStop;
end;

function HeapUsed: PtrUInt;
begin
  Result := GetFPCHeapStatus.CurrHeapUsed;
end;

procedure TTestOpenArray.TestHandlerCalls;
const
  N = 1000;
var
  Buf: array of TCmdParam;
  Handler: TScriptCmdHandler;
  HV: THandlerV;
  Cnt: Integer;
  I, Sum: Integer;
  Before: PtrUInt;
  ValueCost, ConstCost, SetArrayCost, RefCost: Int64;
  V: TVarParam;
  R: TScriptRef;
begin
  SetLength(Buf, 20);
  Cnt := 7;
  Sum := 0;
  // what a value parameter costs, for the record (0 on every compiler but the aarch64-darwin one)
  HV := @HandlerV;
  HV(nil, Slice(Buf, Cnt)); // warm-up
  Before := HeapUsed;
  for I := 1 to N do
    Inc(Sum, HV(nil, Slice(Buf, Cnt)));
  ValueCost := Int64(HeapUsed) - Int64(Before);
  // the handler type itself: the call ProcessCmd makes for every script command
  Handler := @CountParams;
  AssertTrue(Handler(nil, Slice(Buf, Cnt)) = caNone); // also the warm-up
  Before := HeapUsed;
  for I := 1 to N do
    Handler(nil, Slice(Buf, Cnt));
  ConstCost := Int64(HeapUsed) - Int64(Before);
  // the array builders called by setArray with one dimension list per call
  V := TVarParam.Create;
  try
    V.SetArray([3, 2]); // warm-up
    Before := HeapUsed;
    for I := 1 to N do
      V.SetArray([3, 2]);
    SetArrayCost := Int64(HeapUsed) - Int64(Before);
  finally
    V.Free;
  end;
  // building the command table (AddCommand takes an open array of parameter kinds per command)
  TScriptRef.Create.Free; // warm-up
  Before := HeapUsed;
  R := TScriptRef.Create;
  R.Free;
  RefCost := Int64(HeapUsed) - Int64(Before);
  WriteLn('  (open array calls, heap bytes left after ', N, ' calls: value parameter ', ValueCost,
    ' (informational); handler type ', ConstCost, '; SetArray ', SetArrayCost, '; TScriptRef create+free ', RefCost, ')');
  Flush(Output);
  AssertEquals('handler calls leave nothing on the heap', 0, ConstCost);
  AssertEquals('SetArray calls leave nothing on the heap', 0, SetArrayCost);
  AssertEquals('a script command table leaves nothing on the heap', 0, RefCost);
end;

initialization
  RegisterTest(TTestOpenArray);

end.
