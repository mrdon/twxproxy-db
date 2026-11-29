{ TWXExtended (the software x87 that runs script decimals).

  TestAgainstHostX87 compares every arithmetic primitive with the real x87 FPU, bit for bit, on
  random operands (all exponent ranges incl. denormals and overflow, all four rounding modes,
  exceptions masked). It needs an x87, so it runs on x86_64 only; on other CPUs it says so and
  passes. The script-level behaviour (parsing, formatting, the VM's use of the primitives) is
  checked against the ORIGINAL program by TestScriptTraps.TestProbesAgainstOracle. }
unit TestTWXExtended;

{$IFDEF CPUX86_64}{$asmmode intel}{$ENDIF} // the host-x87 cross-check is x86_64 only

interface

uses
  SysUtils,
  fpcunit,
  testregistry,
  TWXExtended;

type
  TTestTWXExtended = class(TTestCase)
  published
    procedure TestAgainstHostX87;
    procedure TestUnmaskedExceptions;
    procedure TestTextRoundTrip;
    procedure TestOriginalClock;
  end;

implementation

var
  Seed: QWord = 88172645463325252;

function Rnd64: QWord;
begin
  Seed := Seed xor (Seed shl 13);
  Seed := Seed xor (Seed shr 7);
  Seed := Seed xor (Seed shl 17);
  Result := Seed;
end;

function RandX: TX80;
var
  E: Integer;
begin
  case Rnd64 mod 8 of
    0: E := Integer(Rnd64 mod 32767);           // anything finite
    1: E := Integer(Rnd64 mod 70);              // denormal / tiny
    2: E := 32767 - 1 - Integer(Rnd64 mod 70);  // huge
  else
    E := 16383 - 80 + Integer(Rnd64 mod 160);   // ordinary
  end;
  Result.Mant := Rnd64;
  case Rnd64 mod 6 of
    0: Result.Mant := Result.Mant and QWord($FFFFFF0000000000);
    1: Result.Mant := Result.Mant or QWord($FFFFFFFFFF);
    2: Result.Mant := Result.Mant and QWord($FFFFFFFFFFFFF800);
  end;
  if (E = 0) then
    Result.Mant := Result.Mant and not QWord($8000000000000000)
  else
    Result.Mant := Result.Mant or QWord($8000000000000000);
  if (Rnd64 mod 50) = 0 then
    Result.Mant := 0;
  if (Result.Mant = 0) then
    E := 0;
  Result.SE := E or (Word(Rnd64 and 1) shl 15);
end;

function Same(const A, B: TX80): Boolean;
begin
  Result := (A.Mant = B.Mant) and (A.SE = B.SE);
end;

{$IFDEF CPUX86_64}
// one x87 instruction on A (and B) with control word CW, all exceptions masked
procedure HwOp(Op: Integer; const A, B: TX80; var R: TX80; CW: Word);
var
  CWV, Saved: Word;
  PA, PB, PR: Pointer;
begin
  CWV := CW; PA := @A; PB := @B; PR := @R;
  asm
    fnstcw Saved
    fldcw CWV
    mov rax, PA
    mov rdx, PB
    mov rcx, PR
    fld tbyte ptr [rdx]
    fld tbyte ptr [rax]
    mov r8d, Op
    cmp r8d, 0
    jne @n1
    faddp st(1), st
    jmp @st
  @n1:
    cmp r8d, 1
    jne @n2
    fsubrp st(1), st
    jmp @st
  @n2:
    cmp r8d, 2
    jne @n3
    fmulp st(1), st
    jmp @st
  @n3:
    cmp r8d, 3
    jne @n4
    fdivrp st(1), st
    jmp @st
  @n4:
    fstp st(1)
    frndint
  @st:
    fstp tbyte ptr [rcx]
    fnclex
    fldcw Saved
  end;
end;

function HwToDouble(const A: TX80; CW: Word): QWord;
var
  CWV, Saved: Word;
  PA: Pointer;
  D: QWord;
begin
  CWV := CW; PA := @A;
  asm
    fnstcw Saved
    fldcw CWV
    mov rax, PA
    fld tbyte ptr [rax]
    fstp qword ptr D
    fnclex
    fldcw Saved
  end;
  Result := D;
end;

function HwFist(const A: TX80; CW: Word): Int64;
var
  CWV, Saved: Word;
  PA: Pointer;
  R: Int64;
begin
  CWV := CW; PA := @A;
  asm
    fnstcw Saved
    fldcw CWV
    mov rax, PA
    fld tbyte ptr [rax]
    fistp qword ptr R
    fnclex
    fldcw Saved
  end;
  Result := R;
end;
{$ENDIF}

procedure TTestTWXExtended.TestAgainstHostX87;
{$IFDEF CPUX86_64}
const
  Cases = 200000;
  Names: array[0..4] of string = ('add', 'sub', 'mul', 'div', 'rndint');
var
  I, Op, Mode, Bad: Integer;
  A, B, S, H: TX80;
  CW, SaveCW: Word;
  D: Double;
  Q1, Q2: QWord;
  I1, I2: Int64;
  Report: string;
begin
  Bad := 0;
  Report := '';
  SaveCW := XGet8087CW;
  try
    for I := 1 to Cases do
    begin
      A := RandX;
      B := RandX;
      if (Rnd64 mod 4) = 0 then
      begin
        // near-cancellation
        B := A;
        B.Mant := B.Mant xor (Rnd64 and $FFF);
        if (Rnd64 mod 2) = 0 then
          B.SE := B.SE xor $8000;
      end;
      Mode := Integer(Rnd64 mod 4);
      CW := XCWNear or (Mode shl 10);
      XSet8087CW(CW);
      for Op := 0 to 4 do
      begin
        case Op of
          0: S := XAdd(A, B);
          1: S := XSub(A, B);
          2: S := XMul(A, B);
          3: S := XDiv(A, B);
        else
          S := XRndInt(A);
        end;
        HwOp(Op, A, B, H, CW);
        if not Same(S, H) then
        begin
          Inc(Bad);
          if (Bad <= 10) then
            Report := Report + LineEnding + Format('  %s rc=%d A=%s B=%s soft=%s x87=%s',
              [Names[Op], Mode, XToHex(A), XToHex(B), XToHex(S), XToHex(H)]);
        end;
      end;
      D := XToDouble(A);
      Move(D, Q1, 8);
      Q2 := HwToDouble(A, CW);
      if (Q1 <> Q2) then
      begin
        Inc(Bad);
        if (Bad <= 10) then
          Report := Report + LineEnding + Format('  fst m64 rc=%d A=%s soft=%x x87=%x', [Mode, XToHex(A), Q1, Q2]);
      end;
      I1 := XRound(A); // masked: integer indefinite on overflow, as FISTP
      I2 := HwFist(A, CW);
      if (I1 <> I2) then
      begin
        Inc(Bad);
        if (Bad <= 10) then
          Report := Report + LineEnding + Format('  fistp m64 rc=%d A=%s soft=%d x87=%d', [Mode, XToHex(A), I1, I2]);
      end;
    end;
  finally
    XSet8087CW(SaveCW);
  end;
  if (Bad > 0) then
    Fail(IntToStr(Bad) + ' mismatches with the host x87:' + Report);
  WriteLn('  (TWXExtended: ', Cases, ' random cases x 7 operations identical to the host x87)');
end;
{$ELSE}
begin
  WriteLn('  SKIPPED: TWXExtended host-x87 comparison: this CPU has no x87 (x86_64 only)');
end;
{$ENDIF}

procedure TTestTWXExtended.TestUnmaskedExceptions;
var
  SaveCW: Word;
  Big, Two63: TX80;
  Raised: string;
begin
  SaveCW := XGet8087CW;
  try
    // the script engine's control word: Default8087CW with round-down
    XSet8087CW($1732);
    Big := XFromParts(QWord($8000000000000000), $7FFE);
    Raised := '';
    try
      XMul(Big, Big);
    except
      on E: Exception do Raised := E.ClassName + ': ' + E.Message;
    end;
    AssertEquals('multiply overflow', 'EOverflow: Floating point overflow', Raised);
    AssertEquals('control word re-initialised to Default8087CW', $1732, XGet8087CW);
    Two63 := XFromParts(QWord($8000000000000000), $3FFF + 63);
    Raised := '';
    try
      XTrunc(Two63);
    except
      on E: Exception do Raised := E.ClassName + ': ' + E.Message;
    end;
    AssertEquals('Trunc(2^63)', 'EInvalidOp: Invalid floating point operation', Raised);
    AssertEquals('Trunc(2^63 - 1)', High(Int64), XTrunc(XSub(Two63, XOne)));
    Raised := '';
    try
      XDiv(XOne, XZero);
    except
      on E: Exception do Raised := E.ClassName + ': ' + E.Message;
    end;
    AssertEquals('1 / 0', 'EZeroDivide: Floating point division by zero', Raised);
    // round-down: Round is floor, x - x is -0
    AssertEquals('Round(2.5) rounds down', 2, XRound(XDiv(5, 2)));
    AssertEquals('Round(-2.5) rounds down', -3, XRound(XDiv(-5, 2)));
    AssertEquals('3 - 3 = -0 when rounding down', '8000:0000000000000000', XToHex(XSub(3, 3)));
  finally
    XSet8087CW(SaveCW);
  end;
end;

procedure TTestTWXExtended.TestTextRoundTrip;
var
  SaveCW: Word;
  A, B: TX80;
begin
  SaveCW := XGet8087CW;
  try
    XSet8087CW($1732);
    // values the original printed (tests/traps/arith.ts)
    AssertTrue(XTextToFloat('0.1', A));
    AssertTrue(XTextToFloat('0.2', B));
    AssertEquals('0.1 + 0.2 at 18 decimals', '0.299999999999999999', XFloatToStrF(XAdd(A, B), ffFixed, 18, 18));
    AssertTrue(XTextToFloat('1', A));
    AssertEquals('1 / 3 at 18 decimals', '0.333333333333333333', XFloatToStrF(XDiv(A, 3), ffFixed, 18, 18));
    AssertTrue(XTextToFloat('1234567.891', A));
    AssertEquals('ffNumber', '1,234,567.89', XFloatToStrF(A, ffNumber, 19, 2));
    AssertTrue('1E is 1', XTextToFloat('1E', A));
    AssertFalse('inf', XTextToFloat('inf', A));
    AssertFalse('1e5000', XTextToFloat('1e5000', A));
  finally
    XSet8087CW(SaveCW);
  end;
end;

function DoubleBits(D: Double): QWord;
begin
  Move(D, Result, 8);
end;

procedure TTestTWXExtended.TestOriginalClock;
var
  SaveCW: Word;
  Day, T: TDateTime;
begin
  // The original's Now = EncodeDate + EncodeTime on the x87 with the control word ScriptCmd sets
  // at start-up (round down, $1732), stored as a Double: what TWXProcess.pas stamps into the .xdb
  // and what TCP/Menu/Log print. Expected bits: exact rational arithmetic rounded down to 64 then
  // 53 bits (computed independently in Python); 15:09:26 is the value the pinned oracle stored
  // (46095.63155092592, tests/replay/README.md) and the time it printed as 3:09:25 PM.
  SaveCW := XGet8087CW;
  try
    XSet8087CW($1732);
    Day := EncodeDate(2026, 3, 14);
    AssertEquals('noon is exact', IntToHex(DoubleBits(46095.5), 16), IntToHex(DoubleBits(XNowFrom(Day + EncodeTime(12, 0, 0, 0))), 16));
    T := XNowFrom(Day + EncodeTime(15, 9, 26, 0));
    AssertEquals('15:09:26', '40E681F435AA4993', IntToHex(DoubleBits(T), 16));
    // a time where round-to-nearest double arithmetic (FPC's Now on win64/aarch64) gives ...C8
    AssertEquals('05:00:34.063', '40E681E6ADE576C7', IntToHex(DoubleBits(XNowFrom(Day + EncodeTime(5, 0, 34, 63))), 16));
    AssertEquals('23:59:59.999', '40E681FFFFFFF9C9', IntToHex(DoubleBits(XNowFrom(Day + EncodeTime(23, 59, 59, 999))), 16));
    AssertEquals('00:00:01', '40E681E0001845C8', IntToHex(DoubleBits(XNowFrom(Day + EncodeTime(0, 0, 1, 0))), 16));
    // DateTimeToTimeStamp truncates: one second less than the clock said
    AssertEquals('DateTimeToStr', '3/14/2026 3:09:25 PM', XDateTimeToStr(T));
    AssertEquals('TimeToStr', '3:09:25 PM', XTimeToStr(T));
    AssertEquals('TimeToStr of EncodeTime (SysUtils.Time)', '3:09:25 PM', XTimeToStr(XEncodeTime(15, 9, 26, 0)));
    AssertEquals('DateToStr', '3/14/2026', XDateToStr(T));
    AssertEquals('noon text', '3/14/2026 12:00:00 PM', XDateTimeToStr(46095.5));
    AssertEquals('DayOfWeek (1 = Sunday): 2026-03-14 is a Saturday', 7, XDayOfWeek(T));
    AssertEquals('DayOfWeek of 1899-12-30 (a Saturday)', 7, XDayOfWeek(0));
  finally
    XSet8087CW(SaveCW);
  end;
end;

initialization
  RegisterTest(TTestTWXExtended);

end.
