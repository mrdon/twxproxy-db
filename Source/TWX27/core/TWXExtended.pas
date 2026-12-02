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
TWXExtended: the original's script decimal arithmetic, in software, bit for bit.

The original is a 32-bit Delphi 2007 program. Script numbers are Extended values in x87 80-bit
registers, the control word is Delphi's Default8087CW ($1332: 64-bit precision, invalid
operation, zero divide and overflow unmasked) with the rounding control set to round-down by
ScriptCmd's SetRoundMode(rmDown) ($1732), and text <-> number goes through Delphi's own
TextToFloat/FloatToDecimal/FloatToText assembler. FPC's Extended is 80-bit only on x86, Double
elsewhere, and FPC converts text differently, so the port does all of this here instead:

  TX80                 the 10-byte x87 extended value (same bytes as Delphi's Extended), with
                       operators + - * / = <> < <= > >= and unary -, and implicit conversion
                       from Integer/Int64 (FILD, exact). Each operation rounds once to 64 bits
                       with the emulated control word, as an x87 instruction does.
  X87 control word     XGet8087CW/XSet8087CW/XSetRoundMode mirror Delphi's Get8087CW, Set8087CW
                       (which also sets the Default8087CW variable) and Math.SetRoundMode. An
                       unmasked exception raises EInvalidOp/EZeroDivide/EOverflow/EUnderflow
                       (Delphi's classes and texts) and, as Delphi's handler does, re-initialises
                       the emulated FPU (status cleared, control word := XDefault8087CW).
  XTrunc/XRound/XInt/  System.Trunc/Round/Int/Frac and Math.Floor/IntPower exactly as compiled in
  XFrac/XFloor/        the original (Round uses the current rounding mode: round-down in scripts).
  XIntPower
  XTextToFloat         SysUtils.TextToFloat(..., fvExtended) (Delphi 2007, $133F control word).
  XFloatToDecimal,     SysUtils.FloatToDecimal / FloatToText / FloatToStrF for fvExtended, with
  XFloatToText,        the original's power-of-ten table (bytes read from twxp.exe 2.7.00a) and
  XFloatToStrF         the current rounding mode, as the original runs them.
  XFromDouble/XToDouble  FLD m64 (exact) / FSTP m64 (rounded with the control word).

Nothing here uses the host's floating point: results are identical on x86_64, win64 and aarch64.
Evidence: tests/traps (probe scripts run in the original under Wine; see its README).
}
unit TWXExtended;

{$Q-}{$R-}

interface

uses
  SysUtils;

type
  TX80 = packed record
    Mant: QWord; // explicit integer bit (bit 63)
    SE: Word;    // sign (bit 15) + biased exponent
    class operator Add(const A, B: TX80): TX80;
    class operator Subtract(const A, B: TX80): TX80;
    class operator Multiply(const A, B: TX80): TX80;
    class operator Divide(const A, B: TX80): TX80;
    class operator Negative(const A: TX80): TX80;
    class operator Equal(const A, B: TX80): Boolean;
    class operator NotEqual(const A, B: TX80): Boolean;
    class operator LessThan(const A, B: TX80): Boolean;
    class operator LessThanOrEqual(const A, B: TX80): Boolean;
    class operator GreaterThan(const A, B: TX80): Boolean;
    class operator GreaterThanOrEqual(const A, B: TX80): Boolean;
    class operator Implicit(const I: Integer): TX80;
    class operator Implicit(const I: Int64): TX80;
  end;
  PX80 = ^TX80;

  // Delphi's TFloatRec for fvExtended (Exponent $7FFF = INF, $8000 = NAN)
  TXFloatRec = record
    Exponent: SmallInt;
    Negative: Boolean;
    Digits: array[0..20] of Char;
  end;

  // TFPURoundingMode order (rmNearest, rmDown, rmUp, rmTruncate) = x87 RC field
  TXRoundMode = (xrNearest, xrDown, xrUp, xrTruncate);

const
  XCWDelphiDefault = $1332; // Delphi 2007 Default8087CW (no FPUMaskValue in the registry)
  XCWNear = $133F;          // SysUtils CWNear: round to nearest, all exceptions masked

  // x87 status word exception flags
  XIE = $01; XDE = $02; XZE = $04; XOE = $08; XUE = $10; XPE = $20;

  XZero: TX80 = (Mant: 0; SE: 0);
  XOne: TX80 = (Mant: QWord($8000000000000000); SE: $3FFF);
  XHalf: TX80 = (Mant: QWord($8000000000000000); SE: $3FFE);
  XTen: TX80 = (Mant: QWord($A000000000000000); SE: $4002);

var
  XDefault8087CW: Word = XCWDelphiDefault;
  // the program's wall clock (core sets it to TWXPlat.Now); SysUtils.Now when unset
  XWallClock: function: TDateTime = nil;

function XGet8087CW: Word;
procedure XSet8087CW(CW: Word);
function XSetRoundMode(Mode: TXRoundMode): TXRoundMode;
function XGetRoundMode: TXRoundMode;
function XStatus: Word;
procedure XClearStatus;

function XAdd(const A, B: TX80): TX80;
function XSub(const A, B: TX80): TX80;
function XMul(const A, B: TX80): TX80;
function XDiv(const A, B: TX80): TX80;
function XAbs(const A: TX80): TX80;
function XNeg(const A: TX80): TX80;
// -1, 0, 1 (FCOM: a NaN operand is an invalid operation)
function XCompare(const A, B: TX80): Integer;
function XIsZero(const A: TX80): Boolean;
function XIsNegative(const A: TX80): Boolean;

function XFromInt64(I: Int64): TX80;
function XFromDouble(D: Double): TX80;
function XToDouble(const A: TX80): Double;

function XRndInt(const A: TX80): TX80;      // FRNDINT with the current rounding mode
function XInt(const A: TX80): TX80;         // System.Int
function XFrac(const A: TX80): TX80;        // System.Frac
function XTrunc(const A: TX80): Int64;      // System.Trunc
function XRound(const A: TX80): Int64;      // System.Round (current rounding mode)
function XFloor(const A: TX80): Integer;    // Math.Floor (Delphi 2007: Integer result)
function XIntPower(const Base: TX80; Exponent: Integer): TX80; // Math.IntPower

function XTextToFloat(Buffer: PChar; out Value: TX80): Boolean;
function XStrToFloat(const S: string): TX80; // raises EConvertError like SysUtils.StrToFloat
procedure XFloatToDecimal(out Rec: TXFloatRec; const Value: TX80; Precision, Decimals: Integer);
function XFloatToText(Buffer: PChar; const Value: TX80; Format: TFloatFormat;
  Precision, Digits: Integer): Integer;
function XFloatToStrF(const Value: TX80; Format: TFloatFormat; Precision, Digits: Integer): string;

// ---------------------------------------------------------------------------------------------
// TDateTime (a Double) the way the original computes it: Delphi 2007 SysUtils/DateUtils compiled
// for the x87, so every Double result is rounded with the emulated control word (round-down in
// scripts) and DateTimeToTimeStamp's FISTP truncates the milliseconds. Formatting itself (the
// format string tokens, US names) is SysUtils.FormatDateTime on a value re-encoded from the
// components the original decodes; parsing (StrToDateTime) uses FPC's scanner for the
// components and the original's arithmetic for the value.

type
  TXTimeStamp = record
    Time: Integer; // milliseconds since midnight
    Date: Integer; // days since 1/1/0001 plus one
  end;

function XDateTimeToTimeStamp(DateTime: Double): TXTimeStamp;
procedure XDecodeTime(DateTime: Double; out Hour, Min, Sec, MSec: Word);
function XDecodeDateFully(DateTime: Double; out Year, Month, Day, DOW: Word): Boolean;
procedure XDecodeDate(DateTime: Double; out Year, Month, Day: Word);
function XEncodeDate(Year, Month, Day: Word): Double;
function XEncodeTime(Hour, Min, Sec, MSec: Word): Double;
function XNowFrom(FpcNow: TDateTime): Double;       // Delphi's Now from the current wall clock
function XNow: Double;                             // SysUtils.Now of the original (TWXPlat.TWXNow clock)
function XDate: Double;                            // SysUtils.Date (EncodeDate of the local time)
function XTime: Double;                            // SysUtils.Time (EncodeTime of the local time)
function XDayOfWeek(DateTime: Double): Word;       // SysUtils.DayOfWeek (1 = Sunday)
function XCurrentYear: Word;                       // SysUtils.CurrentYear of the wall clock
function XStrToDateTime(const S: string): Double;  // raises EConvertError like StrToDateTime
function XFormatDateTime(const Format: string; DateTime: Double): string;
function XDateTimeToStr(DateTime: Double): string;
function XDateToStr(DateTime: Double): string;
function XTimeToStr(DateTime: Double): string;
function XDateTimeToUnix(AValue: Double): Int64;
function XUnixToDateTime(AValue: Int64): Double;
function XSecondsBetween(ANow, AThen: Double): Int64;
function XIncDay(AValue: Double; N: Integer): Double;
function XIncWeek(AValue: Double; N: Integer): Double;
function XIncHour(AValue: Double; N: Int64): Double;
function XIncMinute(AValue: Double; N: Int64): Double;
function XIncSecond(AValue: Double; N: Int64): Double;
function XIncMonth(AValue: Double; N: Integer): Double;
function XIncYear(AValue: Double; N: Integer): Double;
function XDayOfTheYear(AValue: Double): Word;
function XDayOfTheWeek(AValue: Double): Word;
function XDateOf(AValue: Double): Double;
function XHourOf(AValue: Double): Word;
function XMinuteOf(AValue: Double): Word;
function XSecondOf(AValue: Double): Word;
function XDayOf(AValue: Double): Word;
function XMonthOf(AValue: Double): Word;
function XYearOf(AValue: Double): Word;

// raw bytes, for tests and debugging
function XToHex(const A: TX80): string;
function XFromParts(Mant: QWord; SE: Word): TX80;

implementation

uses
  SysConst,
  DateUtils,
  TWXPlat;

const
  BIAS = 16383;
  EMAXB = $7FFF;
  TOPBIT = QWord($8000000000000000);

var
  FCW: Word = XCWDelphiDefault; // emulated control word
  SW: Word = 0;                 // emulated status word (exception flags)

// ---------------------------------------------------------------------------------------------
// control word / exceptions

function XGet8087CW: Word;
begin
  Result := FCW;
end;

procedure XSet8087CW(CW: Word);
begin
  // System.Set8087CW: Default8087CW := NewCW; FNCLEX; FLDCW Default8087CW
  XDefault8087CW := CW;
  SW := 0;
  FCW := CW;
end;

function XSetRoundMode(Mode: TXRoundMode): TXRoundMode;
var
  Old: Word;
begin
  // Math.SetRoundMode (Delphi 2007)
  Old := FCW;
  XSet8087CW((Old and $F3FF) or (Ord(Mode) shl 10));
  Result := TXRoundMode((Old shr 10) and 3);
end;

function XGetRoundMode: TXRoundMode;
begin
  Result := TXRoundMode((FCW shr 10) and 3);
end;

function XStatus: Word;
begin
  Result := SW;
end;

procedure XClearStatus;
begin
  SW := 0;
end;

function RC: Integer; inline;
begin
  Result := (FCW shr 10) and 3;
end;

// Set flags; raise the highest-priority unmasked one (x87 order: IE, DE, ZE, OE/UE, PE) the way
// Delphi surfaces it, after re-initialising the emulated FPU as Delphi's exception handler does.
procedure Signal(Flags: Word);
var
  Unmasked: Word;
begin
  SW := SW or Flags;
  Unmasked := Flags and not FCW and $3F;
  if (Unmasked = 0) then
    Exit;
  SW := 0;
  FCW := XDefault8087CW;
  if (Unmasked and XIE) <> 0 then
    raise EInvalidOp.Create(SInvalidOp)
  else if (Unmasked and XDE) <> 0 then
    raise EInvalidOp.Create(SInvalidOp)
  else if (Unmasked and XZE) <> 0 then
    raise EZeroDivide.Create(SZeroDivide)
  else if (Unmasked and XOE) <> 0 then
    raise EOverflow.Create(SOverflow)
  else if (Unmasked and XUE) <> 0 then
    raise EUnderflow.Create(SUnderflow)
  else
    raise EInvalidOp.Create(SInvalidOp); // PE unmasked: never set by the original
end;

// ---------------------------------------------------------------------------------------------
// 64/128-bit helpers

function Nlz(X: QWord): Integer;
begin
  if (X = 0) then
  begin
    Result := 64;
    Exit;
  end;
  Result := 0;
  if (X and QWord($FFFFFFFF00000000)) = 0 then begin Inc(Result, 32); X := X shl 32; end;
  if (X and QWord($FFFF000000000000)) = 0 then begin Inc(Result, 16); X := X shl 16; end;
  if (X and QWord($FF00000000000000)) = 0 then begin Inc(Result, 8); X := X shl 8; end;
  if (X and QWord($F000000000000000)) = 0 then begin Inc(Result, 4); X := X shl 4; end;
  if (X and QWord($C000000000000000)) = 0 then begin Inc(Result, 2); X := X shl 2; end;
  if (X and QWord($8000000000000000)) = 0 then Inc(Result);
end;

procedure Mul64(A, B: QWord; out H, L: QWord);
var
  A0, A1, B0, B1, P00, P01, P10, P11, Mid: QWord;
begin
  A0 := A and $FFFFFFFF; A1 := A shr 32;
  B0 := B and $FFFFFFFF; B1 := B shr 32;
  P00 := A0 * B0; P01 := A0 * B1; P10 := A1 * B0; P11 := A1 * B1;
  Mid := (P00 shr 32) + (P01 and $FFFFFFFF) + (P10 and $FFFFFFFF);
  L := (Mid shl 32) or (P00 and $FFFFFFFF);
  H := P11 + (P01 shr 32) + (P10 shr 32) + (Mid shr 32);
end;

// (H:L) >>= N, bits shifted out go to Sticky
procedure Shr128(var H, L: QWord; N: Integer; var Sticky: Boolean);
begin
  if (N <= 0) then
    Exit;
  if (N >= 128) then
  begin
    Sticky := Sticky or (H <> 0) or (L <> 0);
    H := 0; L := 0;
  end
  else if (N >= 64) then
  begin
    Sticky := Sticky or (L <> 0);
    if (N > 64) then
      Sticky := Sticky or ((H shl (128 - N)) <> 0);
    if (N = 64) then L := H else L := H shr (N - 64);
    H := 0;
  end
  else
  begin
    Sticky := Sticky or ((L shl (64 - N)) <> 0);
    L := (L shr N) or (H shl (64 - N));
    H := H shr N;
  end;
end;

procedure Shl128(var H, L: QWord; N: Integer);
begin
  if (N <= 0) then
    Exit;
  if (N >= 64) then
  begin
    H := L shl (N - 64);
    L := 0;
  end
  else
  begin
    H := (H shl N) or (L shr (64 - N));
    L := L shl N;
  end;
end;

// ---------------------------------------------------------------------------------------------
// unpack / round / pack

type
  TKind = (kZero, kFinite, kInf, kNaN);

  TUnpacked = record
    Kind: TKind;
    Neg: Boolean;
    Exp: Integer; // unbiased exponent of the leading (normalised) bit
    M: QWord;     // normalised mantissa (bit 63 set) for kFinite
  end;

procedure Unpack(const A: TX80; out U: TUnpacked);
var
  E, S: Integer;
begin
  U.Neg := (A.SE and $8000) <> 0;
  E := A.SE and EMAXB;
  U.M := A.Mant;
  U.Exp := 0;
  if (E = EMAXB) then
  begin
    if (A.Mant and not TOPBIT) = 0 then
      U.Kind := kInf
    else
      U.Kind := kNaN;
  end
  else if (A.Mant = 0) then
    U.Kind := kZero
  else if (E = 0) or ((A.Mant and TOPBIT) = 0) then
  begin
    // denormal (or pseudo-denormal / unnormal: normalised the same way)
    U.Kind := kFinite;
    if (E = 0) then E := 1;
    S := Nlz(A.Mant);
    U.M := A.Mant shl S;
    U.Exp := E - BIAS - S;
  end
  else
  begin
    U.Kind := kFinite;
    U.Exp := E - BIAS;
  end;
end;

function Pack(Neg: Boolean; BiasedE: Integer; M: QWord): TX80; inline;
begin
  Result.Mant := M;
  Result.SE := BiasedE;
  if Neg then
    Result.SE := Result.SE or $8000;
end;

function MakeInf(Neg: Boolean): TX80;
begin
  Result := Pack(Neg, EMAXB, TOPBIT);
end;

function MakeIndefinite: TX80;
begin
  Result := Pack(TRUE, EMAXB, QWord($C000000000000000));
end;

function MakeZero(Neg: Boolean): TX80;
begin
  Result := Pack(Neg, 0, 0);
end;

// Round the value (H:L + sticky) * 2^(Exp - 127) (H bit 63 set) to Bits significant bits with the
// given rounding mode, exponent range BiasedE in [1, MaxBiased) (0 = denormal). Returns the
// mantissa right-aligned (Bits wide) and the biased exponent; Overflow is set when BiasedE would
// reach MaxBiased (the caller decides the result). Flags gets PE/UE.
procedure RoundCore(Neg: Boolean; Exp: Integer; H, L: QWord; Sticky: Boolean; Bits, Bias,
  MaxBiased, Mode: Integer; out M: QWord; out BiasedE: Integer; out Overflow: Boolean;
  var Flags: Word);
var
  Shift: Integer;
  Tiny, Inexact, Inc_, Half, Rest: Boolean;
  RoundBits, HalfBit, RestMask: QWord;
begin
  Overflow := FALSE;
  BiasedE := Exp + Bias;
  Tiny := (BiasedE <= 0);
  if Tiny then
  begin
    Shr128(H, L, 1 - BiasedE, Sticky);
    BiasedE := 0;
  end;
  Shift := 64 - Bits;
  M := H shr Shift;
  if (Shift = 0) then
  begin
    Half := (L and TOPBIT) <> 0;
    Rest := ((L and not TOPBIT) <> 0) or Sticky;
  end
  else
  begin
    RoundBits := H and ((QWord(1) shl Shift) - 1);
    HalfBit := QWord(1) shl (Shift - 1);
    RestMask := HalfBit - 1;
    Half := (RoundBits and HalfBit) <> 0;
    Rest := ((RoundBits and RestMask) <> 0) or (L <> 0) or Sticky;
  end;
  Inexact := Half or Rest;
  case Mode of
    0: Inc_ := Half and (Rest or ((M and 1) <> 0));
    1: Inc_ := Neg and Inexact;
    2: Inc_ := (not Neg) and Inexact;
  else
    Inc_ := FALSE;
  end;
  if Inc_ then
  begin
    Inc(M);
    if (Bits = 64) then
    begin
      if (M = 0) then
      begin
        M := TOPBIT;
        Inc(BiasedE);
      end;
    end
    else if (M = (QWord(1) shl Bits)) then
    begin
      M := QWord(1) shl (Bits - 1);
      Inc(BiasedE);
    end;
  end;
  if (BiasedE = 0) and ((M and (QWord(1) shl (Bits - 1))) <> 0) then
    BiasedE := 1;
  if Inexact then
  begin
    Flags := Flags or XPE;
    if Tiny then
      Flags := Flags or XUE;
  end;
  if (BiasedE >= MaxBiased) then
  begin
    Overflow := TRUE;
    Flags := Flags or XOE or XPE;
  end;
end;

// masked overflow result for the rounding mode (largest finite or infinity)
function OverflowResult(Neg: Boolean; Mode: Integer): Boolean; // TRUE = infinity
begin
  case Mode of
    0: Result := TRUE;
    1: Result := Neg;
    2: Result := not Neg;
  else
    Result := FALSE;
  end;
end;

function RoundPack(Neg: Boolean; Exp: Integer; H, L: QWord; Sticky: Boolean): TX80;
var
  M: QWord;
  BiasedE: Integer;
  Ovf: Boolean;
  Flags: Word;
begin
  Flags := 0;
  RoundCore(Neg, Exp, H, L, Sticky, 64, BIAS, EMAXB, RC, M, BiasedE, Ovf, Flags);
  if Ovf then
  begin
    if OverflowResult(Neg, RC) then
      Result := MakeInf(Neg)
    else
      Result := Pack(Neg, EMAXB - 1, QWord($FFFFFFFFFFFFFFFF));
  end
  else
    Result := Pack(Neg, BiasedE, M);
  if (Flags <> 0) then
    Signal(Flags);
end;

// exact integer magnitude -> TX80 (no rounding needed below 2^64)
function FromMag(Neg: Boolean; N: QWord): TX80;
var
  S: Integer;
begin
  if (N = 0) then
  begin
    Result := MakeZero(Neg);
    Exit;
  end;
  S := Nlz(N);
  Result := Pack(Neg, BIAS + 63 - S, N shl S);
end;

// ---------------------------------------------------------------------------------------------
// arithmetic

function NaNResult: TX80;
begin
  Signal(XIE);
  Result := MakeIndefinite;
end;

function AddSigned(const A, B: TX80; NegB: Boolean): TX80;
var
  UA, UB, T: TUnpacked;
  AH, AL, BH, BL: QWord;
  Sticky, Carry: Boolean;
  D, Exp, S: Integer;
  Swap: Boolean;
begin
  Unpack(A, UA);
  Unpack(B, UB);
  if NegB then
    UB.Neg := not UB.Neg;
  if (UA.Kind = kNaN) or (UB.Kind = kNaN) then
  begin
    Result := NaNResult;
    Exit;
  end;
  if (UA.Kind = kInf) or (UB.Kind = kInf) then
  begin
    if (UA.Kind = kInf) and (UB.Kind = kInf) and (UA.Neg <> UB.Neg) then
      Result := NaNResult
    else if (UA.Kind = kInf) then
      Result := MakeInf(UA.Neg)
    else
      Result := MakeInf(UB.Neg);
    Exit;
  end;
  if (UA.Kind = kZero) and (UB.Kind = kZero) then
  begin
    if (UA.Neg = UB.Neg) then
      Result := MakeZero(UA.Neg)
    else
      Result := MakeZero(RC = 1);
    Exit;
  end;
  if (UB.Kind = kZero) then
  begin
    Result := A;
    if (A.SE and EMAXB) = 0 then
      Signal(XDE);
    Exit;
  end;
  if (UA.Kind = kZero) then
  begin
    Result := B;
    if NegB then
      Result.SE := Result.SE xor $8000;
    if (B.SE and EMAXB) = 0 then
      Signal(XDE);
    Exit;
  end;
  // |A| >= |B|
  Swap := (UB.Exp > UA.Exp) or ((UB.Exp = UA.Exp) and (UB.M > UA.M));
  if Swap then
  begin
    T := UA; UA := UB; UB := T;
  end;
  AH := UA.M; AL := 0;
  BH := UB.M; BL := 0;
  Sticky := FALSE;
  D := UA.Exp - UB.Exp;
  Shr128(BH, BL, D, Sticky);
  Exp := UA.Exp;
  if (UA.Neg = UB.Neg) then
  begin
    // AL = 0, so the low word cannot carry
    AL := BL;
    AH := AH + BH;
    Carry := (AH < BH);
    if Carry then
    begin
      // 129-bit sum: shift right one, the carry becomes bit 127
      Sticky := Sticky or ((AL and 1) <> 0);
      AL := (AL shr 1) or (AH shl 63);
      AH := (AH shr 1) or TOPBIT;
      Inc(Exp);
    end;
  end
  else
  begin
    // AH:AL - BH:BL - (Sticky ? 1 : 0); the sticky stays set
    if (AL < BL) then
    begin
      AL := AL - BL;
      AH := AH - BH - 1;
    end
    else
    begin
      AL := AL - BL;
      AH := AH - BH;
    end;
    if Sticky then
    begin
      if (AL = 0) then
        Dec(AH);
      Dec(AL);
    end;
    if (AH = 0) and (AL = 0) and not Sticky then
    begin
      Result := MakeZero(RC = 1);
      Exit;
    end;
    if (AH = 0) then
      S := 64 + Nlz(AL)
    else
      S := Nlz(AH);
    Shl128(AH, AL, S);
    Dec(Exp, S);
  end;
  Result := RoundPack(UA.Neg, Exp, AH, AL, Sticky);
end;

function XAdd(const A, B: TX80): TX80;
begin
  Result := AddSigned(A, B, FALSE);
end;

function XSub(const A, B: TX80): TX80;
begin
  Result := AddSigned(A, B, TRUE);
end;

function XMul(const A, B: TX80): TX80;
var
  UA, UB: TUnpacked;
  H, L: QWord;
  Neg: Boolean;
  Exp: Integer;
begin
  Unpack(A, UA);
  Unpack(B, UB);
  Neg := UA.Neg <> UB.Neg;
  if (UA.Kind = kNaN) or (UB.Kind = kNaN) then
  begin
    Result := NaNResult;
    Exit;
  end;
  if (UA.Kind = kInf) or (UB.Kind = kInf) then
  begin
    if (UA.Kind = kZero) or (UB.Kind = kZero) then
      Result := NaNResult
    else
      Result := MakeInf(Neg);
    Exit;
  end;
  if (UA.Kind = kZero) or (UB.Kind = kZero) then
  begin
    Result := MakeZero(Neg);
    Exit;
  end;
  Mul64(UA.M, UB.M, H, L);
  Exp := UA.Exp + UB.Exp;
  if (H and TOPBIT) <> 0 then
    Inc(Exp)
  else
    Shl128(H, L, 1);
  Result := RoundPack(Neg, Exp, H, L, FALSE);
end;

function XDiv(const A, B: TX80): TX80;
var
  UA, UB: TUnpacked;
  Neg, RemTop, Bit: Boolean;
  Exp, I: Integer;
  Rem, H, L: QWord;
begin
  Unpack(A, UA);
  Unpack(B, UB);
  Neg := UA.Neg <> UB.Neg;
  if (UA.Kind = kNaN) or (UB.Kind = kNaN) then
  begin
    Result := NaNResult;
    Exit;
  end;
  if (UA.Kind = kInf) then
  begin
    if (UB.Kind = kInf) then
      Result := NaNResult
    else
      Result := MakeInf(Neg);
    Exit;
  end;
  if (UB.Kind = kInf) then
  begin
    Result := MakeZero(Neg);
    Exit;
  end;
  if (UB.Kind = kZero) then
  begin
    if (UA.Kind = kZero) then
      Result := NaNResult
    else
    begin
      Signal(XZE);
      Result := MakeInf(Neg);
    end;
    Exit;
  end;
  if (UA.Kind = kZero) then
  begin
    Result := MakeZero(Neg);
    Exit;
  end;
  // long division of the normalised mantissas: 66 quotient bits + sticky remainder
  Exp := UA.Exp - UB.Exp;
  Rem := UA.M;
  RemTop := FALSE;
  if (Rem < UB.M) then
  begin
    Dec(Exp);
    RemTop := (Rem and TOPBIT) <> 0;
    Rem := Rem shl 1;
  end;
  // 64 quotient bits (the first is always 1) in H, two more in L's top bits
  H := 0;
  L := 0;
  for I := 0 to 65 do
  begin
    Bit := RemTop or (Rem >= UB.M);
    if Bit then
      Rem := Rem - UB.M; // wraps correctly when RemTop is set
    if (I < 64) then
      H := (H shl 1) or QWord(Ord(Bit))
    else if Bit then
      L := L or (QWord(1) shl (127 - I));
    RemTop := (Rem and TOPBIT) <> 0;
    Rem := Rem shl 1;
  end;
  Result := RoundPack(Neg, Exp, H, L, RemTop or (Rem <> 0));
end;

function XAbs(const A: TX80): TX80;
begin
  Result := A;
  Result.SE := Result.SE and $7FFF;
end;

function XNeg(const A: TX80): TX80;
begin
  Result := A;
  Result.SE := Result.SE xor $8000;
end;

function XIsZero(const A: TX80): Boolean;
begin
  Result := (A.Mant = 0) and ((A.SE and EMAXB) <> EMAXB);
end;

function XIsNegative(const A: TX80): Boolean;
begin
  Result := (A.SE and $8000) <> 0;
end;

function XCompare(const A, B: TX80): Integer;
var
  UA, UB: TUnpacked;
  Mag: Integer;
begin
  Unpack(A, UA);
  Unpack(B, UB);
  if (UA.Kind = kNaN) or (UB.Kind = kNaN) then
  begin
    Signal(XIE);
    Result := 0; // unordered (only when IE is masked)
    Exit;
  end;
  if (UA.Kind = kZero) and (UB.Kind = kZero) then
  begin
    Result := 0;
    Exit;
  end;
  if (UA.Kind = kZero) then
  begin
    if UB.Neg then Result := 1 else Result := -1;
    Exit;
  end;
  if (UB.Kind = kZero) then
  begin
    if UA.Neg then Result := -1 else Result := 1;
    Exit;
  end;
  if (UA.Neg <> UB.Neg) then
  begin
    if UA.Neg then Result := -1 else Result := 1;
    Exit;
  end;
  // same sign: compare magnitudes (infinity is the largest)
  if (UA.Kind = kInf) and (UB.Kind = kInf) then
    Mag := 0
  else if (UA.Kind = kInf) then
    Mag := 1
  else if (UB.Kind = kInf) then
    Mag := -1
  else if (UA.Exp <> UB.Exp) then
  begin
    if (UA.Exp > UB.Exp) then Mag := 1 else Mag := -1;
  end
  else if (UA.M <> UB.M) then
  begin
    if (UA.M > UB.M) then Mag := 1 else Mag := -1;
  end
  else
    Mag := 0;
  if UA.Neg then
    Result := -Mag
  else
    Result := Mag;
end;

// ---------------------------------------------------------------------------------------------
// operators

class operator TX80.Add(const A, B: TX80): TX80;
begin
  Result := XAdd(A, B);
end;

class operator TX80.Subtract(const A, B: TX80): TX80;
begin
  Result := XSub(A, B);
end;

class operator TX80.Multiply(const A, B: TX80): TX80;
begin
  Result := XMul(A, B);
end;

class operator TX80.Divide(const A, B: TX80): TX80;
begin
  Result := XDiv(A, B);
end;

class operator TX80.Negative(const A: TX80): TX80;
begin
  Result := XNeg(A);
end;

class operator TX80.Equal(const A, B: TX80): Boolean;
begin
  Result := XCompare(A, B) = 0;
end;

class operator TX80.NotEqual(const A, B: TX80): Boolean;
begin
  Result := XCompare(A, B) <> 0;
end;

class operator TX80.LessThan(const A, B: TX80): Boolean;
begin
  Result := XCompare(A, B) < 0;
end;

class operator TX80.LessThanOrEqual(const A, B: TX80): Boolean;
begin
  Result := XCompare(A, B) <= 0;
end;

class operator TX80.GreaterThan(const A, B: TX80): Boolean;
begin
  Result := XCompare(A, B) > 0;
end;

class operator TX80.GreaterThanOrEqual(const A, B: TX80): Boolean;
begin
  Result := XCompare(A, B) >= 0;
end;

class operator TX80.Implicit(const I: Integer): TX80;
begin
  Result := XFromInt64(I);
end;

class operator TX80.Implicit(const I: Int64): TX80;
begin
  Result := XFromInt64(I);
end;

// ---------------------------------------------------------------------------------------------
// conversions

function XFromInt64(I: Int64): TX80;
begin
  // FILD: exact; integer zero loads +0
  if (I < 0) then
    Result := FromMag(TRUE, QWord(-(I + 1)) + 1)
  else
    Result := FromMag(FALSE, QWord(I));
end;

function XFromParts(Mant: QWord; SE: Word): TX80;
begin
  Result.Mant := Mant;
  Result.SE := SE;
end;

function XToHex(const A: TX80): string;
begin
  Result := IntToHex(A.SE, 4) + ':' + IntToHex(Int64(A.Mant), 16);
end;

function XFromDouble(D: Double): TX80;
var
  Bits, F: QWord;
  E: Integer;
  Neg: Boolean;
  S: Integer;
begin
  // FLD m64: exact
  Move(D, Bits, 8);
  Neg := (Bits shr 63) <> 0;
  E := (Bits shr 52) and $7FF;
  F := Bits and QWord($000FFFFFFFFFFFFF);
  if (E = $7FF) then
  begin
    if (F = 0) then
      Result := MakeInf(Neg)
    else
      Result := Pack(Neg, EMAXB, TOPBIT or (F shl 11) or QWord($4000000000000000));
  end
  else if (E = 0) then
  begin
    if (F = 0) then
      Result := MakeZero(Neg)
    else
    begin
      S := Nlz(F);
      // value = F * 2^-1074; leading bit at 63 - S
      Result := Pack(Neg, BIAS + (63 - S) - 1074, F shl S);
    end;
  end
  else
    Result := Pack(Neg, E - 1023 + BIAS, (F or QWord($0010000000000000)) shl 11);
end;

function XToDouble(const A: TX80): Double;
var
  U: TUnpacked;
  M, Bits: QWord;
  BiasedE: Integer;
  Ovf: Boolean;
  Flags: Word;
begin
  // FSTP m64 with the current rounding mode
  Unpack(A, U);
  case U.Kind of
    kZero:
      Bits := QWord(Ord(U.Neg)) shl 63;
    kInf:
      Bits := (QWord(Ord(U.Neg)) shl 63) or QWord($7FF0000000000000);
    kNaN:
      begin
        Signal(XIE);
        Bits := QWord($FFF8000000000000);
      end;
  else
    begin
      Flags := 0;
      RoundCore(U.Neg, U.Exp, U.M, 0, FALSE, 53, 1023, $7FF, RC, M, BiasedE, Ovf, Flags);
      if Ovf then
      begin
        if OverflowResult(U.Neg, RC) then
          Bits := QWord($7FF0000000000000)
        else
          Bits := QWord($7FEFFFFFFFFFFFFF);
      end
      else if (BiasedE = 0) then
        Bits := M
      else
        Bits := (QWord(BiasedE) shl 52) or (M and QWord($000FFFFFFFFFFFFF));
      Bits := Bits or (QWord(Ord(U.Neg)) shl 63);
      if (Flags <> 0) then
        Signal(Flags);
    end;
  end;
  Move(Bits, Result, 8);
end;

// Round A to an integer magnitude with the given mode. Returns FALSE when |A| >= 2^64 (or not
// finite); Neg is A's sign.
function RoundToMag(const A: TX80; Mode: Integer; out Neg: Boolean; out N: QWord;
  out Inexact: Boolean): Boolean;
var
  U: TUnpacked;
  FracBits: Integer;
  IntPart, FracPart, HalfBit: QWord;
  Half, Rest, Inc_: Boolean;
begin
  Unpack(A, U);
  Neg := U.Neg;
  N := 0;
  Inexact := FALSE;
  Result := TRUE;
  case U.Kind of
    kZero: Exit;
    kInf, kNaN:
      begin
        Result := FALSE;
        Exit;
      end;
  end;
  if (U.Exp >= 64) then
  begin
    Result := FALSE;
    Exit;
  end;
  if (U.Exp >= 63) then
  begin
    N := U.M;
    Exit;
  end;
  if (U.Exp < 0) then
  begin
    IntPart := 0;
    // fraction = M * 2^(Exp - 63) < 1
    Half := (U.Exp = -1);
    Rest := (U.Exp < -1) or ((U.M and not TOPBIT) <> 0);
  end
  else
  begin
    FracBits := 63 - U.Exp;
    IntPart := U.M shr FracBits;
    FracPart := U.M and ((QWord(1) shl FracBits) - 1);
    HalfBit := QWord(1) shl (FracBits - 1);
    Half := (FracPart and HalfBit) <> 0;
    Rest := (FracPart and (HalfBit - 1)) <> 0;
  end;
  Inexact := Half or Rest;
  case Mode of
    0: Inc_ := Half and (Rest or ((IntPart and 1) <> 0));
    1: Inc_ := Neg and Inexact;
    2: Inc_ := (not Neg) and Inexact;
  else
    Inc_ := FALSE;
  end;
  N := IntPart;
  if Inc_ then
  begin
    Inc(N);
    if (N = 0) then
      Result := FALSE; // 2^64
  end;
end;

function RndIntMode(const A: TX80; Mode: Integer): TX80;
var
  Neg, Inexact: Boolean;
  N: QWord;
  U: TUnpacked;
begin
  Unpack(A, U);
  if (U.Kind <> kFinite) or (U.Exp >= 63) then
  begin
    if (U.Kind = kNaN) then
      Result := NaNResult
    else
      Result := A;
    Exit;
  end;
  if not RoundToMag(A, Mode, Neg, N, Inexact) then
    Result := Pack(Neg, BIAS + 64, TOPBIT) // 2^64 (only from rounding up 2^64 - x)
  else
    Result := FromMag(Neg, N);
  if Inexact then
    Signal(XPE);
end;

// FISTP m64 with the given mode
function FistMode(const A: TX80; Mode: Integer): Int64;
var
  Neg, Inexact: Boolean;
  N: QWord;
begin
  if not RoundToMag(A, Mode, Neg, N, Inexact) or
     ((not Neg) and (N > QWord($7FFFFFFFFFFFFFFF))) or (Neg and (N > TOPBIT)) then
  begin
    Signal(XIE);
    Result := Low(Int64); // integer indefinite (IE masked only)
    Exit;
  end;
  if Neg then
    Result := -Int64(N - 1) - 1
  else
    Result := Int64(N);
  if Inexact then
    Signal(XPE);
end;

function XRndInt(const A: TX80): TX80;
begin
  Result := RndIntMode(A, RC);
end;

function XInt(const A: TX80): TX80;
begin
  // System._INT: FRNDINT with RC := chop (and PC := 64)
  Result := RndIntMode(A, 3);
end;

function XFrac(const A: TX80): TX80;
begin
  // System._FRAC: x - Int(x), the subtraction with the current rounding mode
  Result := XSub(A, XInt(A));
end;

function XTrunc(const A: TX80): Int64;
begin
  // System._TRUNC: FISTP with RC := chop
  Result := FistMode(A, 3);
end;

function XRound(const A: TX80): Int64;
begin
  // System._ROUND: FISTP with the current rounding mode
  Result := FistMode(A, RC);
end;

function XFloor(const A: TX80): Integer;
begin
  // Math.Floor (Delphi 2007): Result := Integer(Trunc(X)); if Frac(X) < 0 then Dec(Result)
  Result := Integer(XTrunc(A));
  if XCompare(XFrac(A), XZero) < 0 then
    Dec(Result);
end;

function XIntPower(const Base: TX80; Exponent: Integer): TX80;
var
  N: Cardinal;
  X: TX80;
  Bit: Boolean;
begin
  // Math.IntPower (Delphi 2007 assembler): square-and-multiply, 1/Result for Exponent < 0
  Result := XOne;
  if (Exponent < 0) then
    N := Cardinal(-Int64(Exponent))
  else
    N := Cardinal(Exponent);
  if (N = 0) then
    Exit;
  X := Base;
  repeat
    Bit := (N and 1) <> 0;
    N := N shr 1;
    if not Bit then
    begin
      X := XMul(X, X);
      Continue;
    end;
    Result := XMul(Result, X);
    if (N = 0) then
      Break;
    X := XMul(X, X);
  until FALSE;
  if (Exponent < 0) then
    Result := XDiv(XOne, Result);
end;

// ---------------------------------------------------------------------------------------------
// FPower10: System's power-of-ten scaling, with the table compiled into the original

const
  // 1E1..1E31, 1E32..1E480 (step 32), 1E512..1E4608 (step 512): bytes from twxp.exe 2.7.00a
  Pow10Tab: array[0..54] of TX80 = (
    (Mant: QWord($A000000000000000); SE: $4002),
    (Mant: QWord($C800000000000000); SE: $4005),
    (Mant: QWord($FA00000000000000); SE: $4008),
    (Mant: QWord($9C40000000000000); SE: $400C),
    (Mant: QWord($C350000000000000); SE: $400F),
    (Mant: QWord($F424000000000000); SE: $4012),
    (Mant: QWord($9896800000000000); SE: $4016),
    (Mant: QWord($BEBC200000000000); SE: $4019),
    (Mant: QWord($EE6B280000000000); SE: $401C),
    (Mant: QWord($9502F90000000000); SE: $4020),
    (Mant: QWord($BA43B74000000000); SE: $4023),
    (Mant: QWord($E8D4A51000000000); SE: $4026),
    (Mant: QWord($9184E72A00000000); SE: $402A),
    (Mant: QWord($B5E620F480000000); SE: $402D),
    (Mant: QWord($E35FA931A0000000); SE: $4030),
    (Mant: QWord($8E1BC9BF04000000); SE: $4034),
    (Mant: QWord($B1A2BC2EC5000000); SE: $4037),
    (Mant: QWord($DE0B6B3A76400000); SE: $403A),
    (Mant: QWord($8AC7230489E80000); SE: $403E),
    (Mant: QWord($AD78EBC5AC620000); SE: $4041),
    (Mant: QWord($D8D726B7177A8000); SE: $4044),
    (Mant: QWord($878678326EAC9000); SE: $4048),
    (Mant: QWord($A968163F0A57B400); SE: $404B),
    (Mant: QWord($D3C21BCECCEDA100); SE: $404E),
    (Mant: QWord($84595161401484A0); SE: $4052),
    (Mant: QWord($A56FA5B99019A5C8); SE: $4055),
    (Mant: QWord($CECB8F27F4200F3A); SE: $4058),
    (Mant: QWord($813F3978F8940984); SE: $405C),
    (Mant: QWord($A18F07D736B90BE5); SE: $405F),
    (Mant: QWord($C9F2C9CD04674EDF); SE: $4062),
    (Mant: QWord($FC6F7C4045812296); SE: $4065),
    (Mant: QWord($9DC5ADA82B70B59E); SE: $4069),
    (Mant: QWord($C2781F49FFCFA6D5); SE: $40D3),
    (Mant: QWord($EFB3AB16C59B14A3); SE: $413D),
    (Mant: QWord($93BA47C980E98CE0); SE: $41A8),
    (Mant: QWord($B616A12B7FE617AA); SE: $4212),
    (Mant: QWord($E070F78D3927556B); SE: $427C),
    (Mant: QWord($8A5296FFE33CC930); SE: $42E7),
    (Mant: QWord($AA7EEBFB9DF9DE8E); SE: $4351),
    (Mant: QWord($D226FC195C6A2F8C); SE: $43BB),
    (Mant: QWord($81842F29F2CCE376); SE: $4426),
    (Mant: QWord($9FA42700DB900AD2); SE: $4490),
    (Mant: QWord($C4C5E310AEF8AA17); SE: $44FA),
    (Mant: QWord($F28A9C07E9B09C59); SE: $4564),
    (Mant: QWord($957A4AE1EBF7F3D4); SE: $45CF),
    (Mant: QWord($B83ED8DC0795A262); SE: $4639),
    (Mant: QWord($E319A0AEA60E91C7); SE: $46A3),
    (Mant: QWord($C976758681750C17); SE: $4D48),
    (Mant: QWord($B2B8353B3993A7E4); SE: $53ED),
    (Mant: QWord($9E8B3B5DC53D5DE5); SE: $5A92),
    (Mant: QWord($8CA554C020A1F0A6); SE: $6137),
    (Mant: QWord($F9895D25D88B5A8B); SE: $67DB),
    (Mant: QWord($DD5DC8A2BF27F3F8); SE: $6E80),
    (Mant: QWord($C46052028A20979B); SE: $7525),
    (Mant: QWord($AE3511626ED559F0); SE: $7BCA));

// tab0[k] = 10^k (k = 1..31), tab1[k] = 10^(32k) (k = 1..15), tab2[k] = 10^(512k) (k = 1..9)
function FPower10(const X: TX80; E: Integer): TX80;
var
  N, K: Integer;
  Mul: Boolean;
begin
  Result := X;
  if (E = 0) then
    Exit;
  Mul := (E > 0);
  N := Abs(E);
  if (N >= 5120) then
  begin
    if Mul then
      Result := MakeInf(FALSE) // FLD infinity, no exception
    else
      Result := XZero;         // FLDZ
    Exit;
  end;
  K := N and 31;
  if (K <> 0) then
    if Mul then Result := XMul(Result, Pow10Tab[K - 1]) else Result := XDiv(Result, Pow10Tab[K - 1])
  else
    if Mul then Result := XMul(Result, XOne) else Result := XDiv(Result, XOne);
  N := N shr 5;
  if (N = 0) then
    Exit;
  K := N and 15;
  if (K <> 0) then
    if Mul then Result := XMul(Result, Pow10Tab[30 + K]) else Result := XDiv(Result, Pow10Tab[30 + K]);
  N := N shr 4;
  if (N = 0) then
    Exit;
  if Mul then Result := XMul(Result, Pow10Tab[45 + N]) else Result := XDiv(Result, Pow10Tab[45 + N]);
end;

// ---------------------------------------------------------------------------------------------
// text <-> number

function XTextToFloat(Buffer: PChar; out Value: TX80): Boolean;
var
  SaveCW: Word;
  P, Start: PChar;
  Sign: Char;
  ExpSign: Char;
  Exp10, Count, ExpVal: Integer;
  V: TX80;
  Digit: Integer;

  procedure SkipBlanks;
  begin
    while (P^ = ' ') do
      Inc(P);
  end;

  // ST := ST * 10 + digit for each digit; returns the digit count
  function GetDigitStr: Integer;
  begin
    Result := 0;
    while (P^ >= '0') and (P^ <= '9') do
    begin
      Digit := Ord(P^) - Ord('0');
      V := XMul(V, XTen);
      V := XAdd(V, XFromInt64(Digit));
      Inc(Result);
      Inc(P);
    end;
  end;

begin
  // SysUtils.TextToFloat(Buffer, Value, fvExtended) of Delphi 2007 (twxp.exe 2.7.00a, $440B548)
  Result := FALSE;
  Value := XZero;
  if (Buffer = nil) then
    Exit;
  SaveCW := FCW;
  SW := 0;            // FCLEX
  FCW := XCWNear;      // FLDCW CWNear
  try
    V := XZero;       // FLDZ
    P := Buffer;
    SkipBlanks;
    Sign := P^;
    if (Sign = '+') or (Sign = '-') then
      Inc(P);
    Start := P;
    GetDigitStr;
    Exp10 := 0;
    if (P^ = DefaultFormatSettings.DecimalSeparator) then
    begin
      Inc(P);
      Count := GetDigitStr;
      Exp10 := -Count;
    end;
    if (Start = P) then
      Exit;
    if (P^ = 'E') or (P^ = 'e') then
    begin
      Inc(P);
      // GetExponent: [+|-] digits, stops once the value reaches 500
      ExpVal := 0;
      ExpSign := P^;
      if (ExpSign = '+') or (ExpSign = '-') then
        Inc(P);
      while (P^ >= '0') and (P^ <= '9') do
      begin
        Inc(P);
        ExpVal := ExpVal * 10 + (Ord(P[-1]) - Ord('0'));
        if (ExpVal >= 500) then
          Break;
      end;
      if (ExpSign = '-') then
        ExpVal := -ExpVal;
      Exp10 := Exp10 + ExpVal;
    end;
    SkipBlanks;
    if (P^ <> #0) then
      Exit;
    V := FPower10(V, Exp10);
    if (Sign = '-') then
      V := XNeg(V);
    Value := V;
    Result := (SW and (XIE or XOE)) = 0;
  finally
    SW := 0;          // FCLEX
    FCW := SaveCW;     // FLDCW saved
  end;
end;

function XStrToFloat(const S: string): TX80;
begin
  if not XTextToFloat(PChar(S), Result) then
    raise EConvertError.CreateResFmt(@SInvalidFloat, [S]);
end;

procedure XFloatToDecimal(out Rec: TXFloatRec; const Value: TX80; Precision, Decimals: Integer);
var
  E, Exponent, I, Di: Integer;
  V: TX80;
  Neg, Inexact: Boolean;
  N: QWord;
  BCD: string;
const
  Con1E18: TX80 = (Mant: QWord($DE0B6B3A76400000); SE: $403A);
begin
  // SysUtils.FloatToDecimal(..., fvExtended, ...) of Delphi 2007 (twxp.exe 2.7.00a, $440B349)
  FillChar(Rec, SizeOf(Rec), 0);
  E := Value.SE and EMAXB;
  if (E = 0) then
  begin
    // zero and denormals: digits empty, exponent 0, not negative
    Rec.Exponent := 0;
    Rec.Negative := FALSE;
    Rec.Digits[0] := #0;
    Exit;
  end;
  if (E = EMAXB) then
  begin
    if ((Value.Mant and TOPBIT) <> 0) and (Value.Mant <> TOPBIT) then
    begin
      Rec.Exponent := SmallInt($8000); // NAN
      Rec.Negative := FALSE;
    end
    else
    begin
      Rec.Exponent := $7FFF;           // INF (and pseudo-infinities)
      Rec.Negative := (Value.SE and $8000) <> 0;
    end;
    Rec.Digits[0] := #0;
    Exit;
  end;
  Exponent := SarLongint((E - BIAS) * 19728, 16) + 1;
  V := XAbs(Value);
  V := FPower10(V, 18 - Exponent);
  V := XRndInt(V);
  if XCompare(Con1E18, V) <= 0 then
  begin
    V := XDiv(V, XTen); // FIDIV 10
    Inc(Exponent);
  end;
  // FBSTP: round to an integer with the current mode, 18 BCD digits
  if not RoundToMag(V, RC, Neg, N, Inexact) or (N >= QWord(1000000000000000000)) then
  begin
    Signal(XIE);
    N := 0; // indefinite BCD (not reachable: V < 1E18 here)
  end;
  BCD := IntToStr(N);
  while (Length(BCD) < 18) do
    BCD := '0' + BCD;
  for I := 0 to 17 do
    Rec.Digits[I] := BCD[I + 1];
  Rec.Digits[18] := #0;
  Di := Exponent + Decimals;
  if (Di < 0) then
  begin
    Rec.Exponent := 0;
    Rec.Negative := FALSE;
    Rec.Digits[0] := #0;
    Exit;
  end;
  if (Cardinal(Di) >= Cardinal(Precision)) then
    Di := Precision;
  if (Cardinal(Di) < 18) and (Rec.Digits[Di] >= '5') then
  begin
    // round up from digit Di
    repeat
      Rec.Digits[Di] := #0;
      Dec(Di);
      if (Di < 0) then
      begin
        Rec.Digits[0] := '1';
        Rec.Digits[1] := #0;
        Inc(Exponent);
        Break;
      end;
      Rec.Digits[Di] := Chr(Ord(Rec.Digits[Di]) + 1);
    until (Rec.Digits[Di] <= '9');
  end
  else
  begin
    if (Cardinal(Di) >= 18) then
      Di := 18;
    // cut at Di, then drop trailing zeros
    repeat
      Rec.Digits[Di] := #0;
      Dec(Di);
      if (Di < 0) then
      begin
        Rec.Exponent := Exponent;
        Rec.Negative := FALSE;
        Exit;
      end;
    until (Rec.Digits[Di] <> '0');
  end;
  Rec.Exponent := Exponent;
  Rec.Negative := (Value.SE and $8000) <> 0;
end;

function XFloatToText(Buffer: PChar; const Value: TX80; Format: TFloatFormat;
  Precision, Digits: Integer): Integer;
var
  Rec: TXFloatRec;
  Dst: PChar;
  Src: Integer; // index into Rec.Digits
  DecSep, ThouSep: Char;
  Decimals, Ex, I, Group: Integer;
  Fmt: TFloatFormat;

  procedure Put(C: Char);
  begin
    Dst^ := C;
    Inc(Dst);
  end;

  procedure PutSign;
  begin
    if Rec.Negative then
      Put('-');
  end;

  // next digit, or '0' once the digits run out
  function GetDigit: Char;
  begin
    Result := Rec.Digits[Src];
    if (Result = #0) then
      Result := '0'
    else
      Inc(Src);
  end;

  procedure PutExponent(Letter: Char; PlusSign: Boolean; MinDigits: Integer);
  var
    E, K: Integer;
    S: string;
  begin
    Put(Letter);
    if (Rec.Digits[0] = #0) then
      E := 0
    else
      E := Rec.Exponent - 1;
    if (E < 0) then
    begin
      Put('-');
      E := -E;
    end
    else if PlusSign then
      Put('+');
    S := IntToStr(E);
    while (Length(S) < MinDigits) do
      S := '0' + S;
    for K := 1 to Length(S) do
      Put(S[K]);
  end;

  procedure FormatGeneral;
  var
    C, K: Integer;
    ExpForm: Boolean;
  begin
    PutSign;
    Ex := Rec.Exponent;
    ExpForm := (Ex > Precision) or (Ex < -3);
    if ExpForm then
      C := 1
    else
      C := Ex;
    if (not ExpForm) and (C <= 0) then
    begin
      Put('0');
      if (Rec.Digits[Src] = #0) then
        Exit;
      Put(DecSep);
      for K := 1 to -C do
        Put('0');
    end
    else
    begin
      // C integer digits (zero padded when the digits run out)
      while (C > 0) do
      begin
        if (Rec.Digits[Src] = #0) then
        begin
          while (C > 0) do
          begin
            Put('0');
            Dec(C);
          end;
          Break;
        end;
        Put(Rec.Digits[Src]);
        Inc(Src);
        Dec(C);
      end;
      if (Rec.Digits[Src] <> #0) then
      begin
        Put(DecSep);
      end;
    end;
    while (Rec.Digits[Src] <> #0) do
    begin
      Put(Rec.Digits[Src]);
      Inc(Src);
    end;
    if ExpForm then
    begin
      if (Cardinal(Digits) > 4) then
        PutExponent('E', FALSE, 0)
      else
        PutExponent('E', FALSE, Digits);
    end;
  end;

  procedure FormatExponent;
  var
    K: Integer;
  begin
    PutSign;
    Put(GetDigit);
    Put(DecSep);
    for K := 1 to Precision - 1 do
      Put(GetDigit);
    if (Cardinal(Digits) > 4) then
      PutExponent('E', TRUE, 0)
    else
      PutExponent('E', TRUE, Digits);
  end;

  procedure FormatFixedNumber;
  begin
    PutSign;
    if (Cardinal(Digits) >= 18) then
      Decimals := 18
    else
      Decimals := Digits;
    Ex := Rec.Exponent;
    if (Ex <= 0) then
      Put('0')
    else
    begin
      Group := 0;
      if (Fmt <> ffFixed) then
        Group := ((Ex - 1) mod 3) + 1;
      repeat
        Put(GetDigit);
        Dec(Ex);
        if (Ex = 0) then
          Break;
        if (Group <> 0) then
        begin
          Dec(Group);
          if (Group = 0) then
          begin
            if (ThouSep <> #0) then
              Put(ThouSep);
            Group := 3;
          end;
        end;
      until FALSE;
    end;
    if (Decimals <> 0) then
    begin
      if (DecSep <> #0) then
        Put(DecSep);
      // leading zeros of a number below 1 (Ex = -(zeros)), at most Decimals
      while (Ex <> 0) do
      begin
        Put('0');
        Dec(Decimals);
        if (Decimals = 0) then
          Break;
        Inc(Ex);
      end;
      while (Decimals > 0) do
      begin
        Put(GetDigit);
        Dec(Decimals);
      end;
    end;
  end;

begin
  // SysUtils.FloatToText(..., fvExtended, ...) of Delphi 2007 (twxp.exe 2.7.00a, $440B048)
  DecSep := DefaultFormatSettings.DecimalSeparator;
  ThouSep := DefaultFormatSettings.ThousandSeparator;
  if (Precision < 2) then
    Precision := 2
  else if (Precision > 18) then
    Precision := 18;
  if (Format >= ffFixed) then
    XFloatToDecimal(Rec, Value, Precision, Digits)
  else
    XFloatToDecimal(Rec, Value, Precision, 9999);
  Dst := Buffer;
  Src := 0;
  if (Rec.Exponent = $7FFF) or (Rec.Exponent = SmallInt($8000)) then
  begin
    if (Rec.Exponent = $7FFF) then
    begin
      PutSign;
      Put('I'); Put('N'); Put('F');
    end
    else
    begin
      PutSign;
      Put('N'); Put('A'); Put('N');
    end;
  end
  else
  begin
    Fmt := Format;
    if (Fmt <> ffExponent) and ((Fmt > ffCurrency) or (Rec.Exponent > Precision)) then
      Fmt := ffGeneral;
    case Fmt of
      ffGeneral: FormatGeneral;
      ffExponent: FormatExponent;
      ffFixed, ffNumber: FormatFixedNumber;
    else
      // ffCurrency: not used by the script engine
      raise EInvalidOp.Create('XFloatToText: ffCurrency is not implemented');
    end;
  end;
  Result := Dst - Buffer;
end;

function XFloatToStrF(const Value: TX80; Format: TFloatFormat; Precision, Digits: Integer): string;
var
  Buffer: array[0..127] of Char;
begin
  SetString(Result, Buffer, XFloatToText(Buffer, Value, Format, Precision, Digits));
end;

// ---------------------------------------------------------------------------------------------
// dates

const
  XMSecsPerDay: TX80 = (Mant: QWord($A4CB800000000000); SE: $4019); // 86400000 (single in Delphi)
  XSecsPerDay: TX80 = (Mant: QWord($A8C0000000000000); SE: $400F);   // 86400
  XUnixDateDelta: TX80 = (Mant: QWord($C7C2000000000000); SE: $400D); // 25569
  XHoursPerDay: TX80 = (Mant: QWord($C000000000000000); SE: $4003);  // 24
  XMinsPerDay: TX80 = (Mant: QWord($B400000000000000); SE: $4009);   // 1440
  XDateDelta = 693594;

function XDateTimeToTimeStamp(DateTime: Double): TXTimeStamp;
var
  MS: Int64;
  Mag: QWord;
  Q: QWord;
begin
  // SysUtils.DateTimeToTimeStamp: FLD; FMUL MSecsPerDay; FISTP (current rounding: truncates in
  // scripts); unsigned DIV by 86400000 of the magnitude (a quotient above 32 bits faults)
  MS := XRound(XMul(XFromDouble(DateTime), XMSecsPerDay));
  if (MS < 0) then
    Mag := QWord(-(MS + 1)) + 1
  else
    Mag := QWord(MS);
  Q := Mag div 86400000;
  if (Q > $FFFFFFFF) then
    raise EIntOverflow.Create('Integer overflow'); // #DE from DIV
  Result.Time := Integer(Mag mod 86400000);
  if (MS < 0) then
    Result.Date := Integer(-Int64(Q)) + XDateDelta
  else
    Result.Date := Integer(Q) + XDateDelta;
end;

procedure XDecodeTime(DateTime: Double; out Hour, Min, Sec, MSec: Word);
var
  T, MinCount, MSecCount: Integer;
begin
  T := XDateTimeToTimeStamp(DateTime).Time;
  MinCount := T div 60000;
  MSecCount := T mod 60000;
  Hour := MinCount div 60;
  Min := MinCount mod 60;
  Sec := MSecCount div 1000;
  MSec := MSecCount mod 1000;
end;

function XDecodeDateFully(DateTime: Double; out Year, Month, Day, DOW: Word): Boolean;
const
  D1 = 365;
  D4 = D1 * 4 + 1;
  D100 = D4 * 25 - 1;
  D400 = D100 * 4 + 1;
var
  Y, M, D, I: Word;
  T: Integer;
begin
  T := XDateTimeToTimeStamp(DateTime).Date;
  if (T <= 0) then
  begin
    Year := 0; Month := 0; Day := 0; DOW := 0;
    Result := FALSE;
    Exit;
  end;
  DOW := T mod 7 + 1;
  Dec(T);
  Y := 1;
  while (T >= D400) do
  begin
    Dec(T, D400);
    Inc(Y, 400);
  end;
  I := T div D100;
  D := T mod D100;
  if (I = 4) then
  begin
    Dec(I);
    Inc(D, D100);
  end;
  Inc(Y, I * 100);
  I := D div D4;
  D := D mod D4;
  Inc(Y, I * 4);
  I := D div D1;
  D := D mod D1;
  if (I = 4) then
  begin
    Dec(I);
    Inc(D, D1);
  end;
  Inc(Y, I);
  Result := IsLeapYear(Y);
  M := 1;
  while TRUE do
  begin
    I := MonthDays[Result][M];
    if (D < I) then
      Break;
    Dec(D, I);
    Inc(M);
  end;
  Year := Y;
  Month := M;
  Day := D + 1;
end;

procedure XDecodeDate(DateTime: Double; out Year, Month, Day: Word);
var
  Dummy: Word;
begin
  XDecodeDateFully(DateTime, Year, Month, Day, Dummy);
end;

function XEncodeDate(Year, Month, Day: Word): Double;
begin
  // an integral day number: exact in any rounding mode
  Result := SysUtils.EncodeDate(Year, Month, Day);
end;

function XEncodeTime(Hour, Min, Sec, MSec: Word): Double;
begin
  // SysUtils.TryEncodeTime: FILD (integer ms); FDIV MSecsPerDay; FSTP m64
  if (Hour >= 24) or (Min >= 60) or (Sec >= 60) or (MSec >= 1000) then
    raise EConvertError.Create('Invalid argument to time encode');
  Result := XToDouble(XDiv(XFromInt64(Hour * 3600000 + Min * 60000 + Sec * 1000 + MSec), XMSecsPerDay));
end;

// value of separately encoded date and time, as TryStrToDateTime and ComposeDateTime build it
function ComposeDT(Date, Time: Double): Double;
begin
  if (XCompare(XFromDouble(Date), XZero) >= 0) then
    Result := XToDouble(XAdd(XFromDouble(Date), XFromDouble(Time)))
  else
    Result := XToDouble(XSub(XFromDouble(Date), XFromDouble(Time)));
end;

function XNowFrom(FpcNow: TDateTime): Double;
var
  Y, Mo, D, H, Mi, S, MS: Word;
begin
  // SysUtils.Now: EncodeDate(wYear, wMonth, wDay) + EncodeTime(wHour, ...): FADD; FSTP m64
  DecodeDateTime(FpcNow, Y, Mo, D, H, Mi, S, MS);
  Result := XToDouble(XAdd(XFromDouble(XEncodeDate(Y, Mo, D)), XFromDouble(XEncodeTime(H, Mi, S, MS))));
end;

function XNow: Double;
begin
  Result := XNowFrom(TWXNow);
end;

function XDate: Double;
var
  Y, M, D: Word;
begin
  // SysUtils.Date: GetLocalTime; EncodeDate(wYear, wMonth, wDay)
  DecodeDate(TWXNow, Y, M, D);
  Result := XEncodeDate(Y, M, D);
end;

function XTime: Double;
var
  H, Mi, S, MS: Word;
begin
  // SysUtils.Time: GetLocalTime; EncodeTime(wHour, wMinute, wSecond, wMilliseconds) (not Frac(Now))
  DecodeTime(TWXNow, H, Mi, S, MS);
  Result := XEncodeTime(H, Mi, S, MS);
end;

function XDayOfWeek(DateTime: Double): Word;
begin
  // SysUtils.DayOfWeek: DateTimeToTimeStamp(DateTime).Date mod 7 + 1
  Result := Word(XDateTimeToTimeStamp(DateTime).Date mod 7 + 1);
end;

// SysUtils.TryStrToDateTime of Delphi 2007 (ScanDate/ScanTime), for the US settings TWXLocale
// pins (ShortDateFormat 'M/d/yyyy' so month/day/year order, '/' and ':' separators, AM/PM). Its
// quirks are the original's: a time may be followed by anything once a date was read, numbers stop
// at four digits (12/31/10000 is 12/31/1000 then hour 0), years of one or two digits use
// TwoDigitYearCenturyWindow, AM/PM match case-insensitively before or after the time.
function DelphiTryStrToDateTime(const S: string; out Value: Double): Boolean;
var
  Pos: Integer;

  procedure ScanBlanks;
  begin
    while (Pos <= Length(S)) and (S[Pos] = ' ') do
      Inc(Pos);
  end;

  function ScanNumber(out Number: Word; out CharCount: Integer): Boolean;
  var
    I: Integer;
    N: Word;
  begin
    Result := FALSE;
    CharCount := 0;
    Number := 0;
    ScanBlanks;
    I := Pos;
    N := 0;
    while (I <= Length(S)) and (S[I] in ['0'..'9']) and (N < 1000) do
    begin
      N := N * 10 + (Ord(S[I]) - Ord('0'));
      Inc(I);
    end;
    if (I > Pos) then
    begin
      CharCount := I - Pos;
      Pos := I;
      Number := N;
      Result := TRUE;
    end;
  end;

  function ScanString(const Symbol: string): Boolean;
  begin
    Result := FALSE;
    if (Symbol <> '') then
    begin
      ScanBlanks;
      if (UpperCase(Symbol) = UpperCase(Copy(S, Pos, Length(Symbol)))) then // AnsiCompareText
      begin
        Inc(Pos, Length(Symbol));
        Result := TRUE;
      end;
    end;
  end;

  function ScanChar(Ch: Char): Boolean;
  begin
    Result := FALSE;
    ScanBlanks;
    if (Pos <= Length(S)) and (S[Pos] = Ch) then
    begin
      Inc(Pos);
      Result := TRUE;
    end;
  end;

  function ScanDate(out Date: Double): Boolean;
  var
    N1, N2, N3, Y, M, D: Word;
    L1, L2, L3: Integer;
    CenturyBase: Integer;
    DT: TDateTime;
  begin
    Result := FALSE;
    Date := 0;
    if not (ScanNumber(N1, L1) and ScanChar(DefaultFormatSettings.DateSeparator) and ScanNumber(N2, L2)) then
      Exit;
    if ScanChar(DefaultFormatSettings.DateSeparator) then
    begin
      if not ScanNumber(N3, L3) then
        Exit;
      Y := N3; M := N1; D := N2; // doMDY
      if (L3 <= 2) then
      begin
        CenturyBase := XCurrentYear - DefaultFormatSettings.TwoDigitYearCenturyWindow;
        Inc(Y, CenturyBase div 100 * 100);
        if (DefaultFormatSettings.TwoDigitYearCenturyWindow > 0) and (Y < CenturyBase) then
          Inc(Y, 100);
      end;
    end
    else
    begin
      Y := XCurrentYear;
      M := N1; D := N2;
    end;
    ScanChar(DefaultFormatSettings.DateSeparator);
    ScanBlanks;
    Result := TryEncodeDate(Y, M, D, DT);
    if Result then
      Date := DT;
  end;

  function ScanTime(out Time: Double): Boolean;
  var
    BaseHour, Junk: Integer;
    Hour, Min, Sec, MSec: Word;
  begin
    Result := FALSE;
    Time := 0;
    BaseHour := -1;
    if ScanString(DefaultFormatSettings.TimeAMString) or ScanString('AM') then
      BaseHour := 0
    else if ScanString(DefaultFormatSettings.TimePMString) or ScanString('PM') then
      BaseHour := 12;
    if (BaseHour >= 0) then
      ScanBlanks;
    if not ScanNumber(Hour, Junk) then
      Exit;
    Min := 0; Sec := 0; MSec := 0;
    if ScanChar(DefaultFormatSettings.TimeSeparator) then
    begin
      if not ScanNumber(Min, Junk) then
        Exit;
      if ScanChar(DefaultFormatSettings.TimeSeparator) then
      begin
        if not ScanNumber(Sec, Junk) then
          Exit;
        if ScanChar(DefaultFormatSettings.DecimalSeparator) then
          if not ScanNumber(MSec, Junk) then
            Exit;
      end;
    end;
    if (BaseHour < 0) then
      if ScanString(DefaultFormatSettings.TimeAMString) or ScanString('AM') then
        BaseHour := 0
      else if ScanString(DefaultFormatSettings.TimePMString) or ScanString('PM') then
        BaseHour := 12;
    if (BaseHour >= 0) then
    begin
      if (Hour = 0) or (Hour > 12) then
        Exit;
      if (Hour = 12) then
        Hour := 0;
      Inc(Hour, BaseHour);
    end;
    ScanBlanks;
    if (Hour >= 24) or (Min >= 60) or (Sec >= 60) or (MSec >= 1000) then
      Exit;
    Time := XEncodeTime(Hour, Min, Sec, MSec);
    Result := TRUE;
  end;

var
  Date, Time: Double;
begin
  Pos := 1;
  Time := 0;
  if not ScanDate(Date) or not ((Pos > Length(S)) or ScanTime(Time)) then
  begin
    // TryStrToTime: the time alone, and nothing after it
    Pos := 1;
    Result := ScanTime(Value) and (Pos > Length(S));
  end
  else
  begin
    Result := TRUE;
    Value := ComposeDT(Date, Time);
  end;
end;

function XStrToDateTime(const S: string): Double;
begin
  if not DelphiTryStrToDateTime(S, Result) then
    raise EConvertError.CreateFmt('''%s'' is not a valid date and time', [S]); // SInvalidDateTime
end;

function XCurrentYear: Word;
begin
  // SysUtils.CurrentYear, from the program's wall clock
  if Assigned(XWallClock) then
    Result := YearOf(XWallClock())
  else
    Result := YearOf(SysUtils.Now);
end;

// SysUtils.DateTimeToString of Delphi 2007 (the token engine behind FormatDateTime,
// DateTimeToStr, DateToStr, TimeToStr), on the original's DecodeDate/DecodeTime (milliseconds
// truncated; 0/0/0 for a day before 1/1/0001; any year). Names and formats come from
// DefaultFormatSettings (pinned to US English by TWXLocale). The original reads outside the name
// tables for a month or weekday it cannot decode (garbage text); the port raises EConvertError
// there instead. The era tokens ask Windows (GetDateFormat): e is the two- or four-digit year, g
// is what Wine answers for en-US (real Windows may say A.D.).
function XFormatDateTime(const Format: string; DateTime: Double): string;
var
  Buffer: string;
  AppendLevel: Integer;

  procedure AppendString(const S: string);
  begin
    if (Length(Buffer) + Length(S) > 256) then
      Buffer := Buffer + Copy(S, 1, 256 - Length(Buffer))
    else
      Buffer := Buffer + S;
  end;

  procedure AppendNumber(Number, Digits: Integer);
  var
    S: string;
  begin
    S := IntToStr(Number);
    while (Length(S) < Digits) do
      S := '0' + S;
    AppendString(S);
  end;

  function DayName(Long: Boolean): string;
  var
    I: Integer;
  begin
    // SysUtils.DayOfWeek: DateTimeToTimeStamp(DateTime).Date mod 7 + 1
    I := XDateTimeToTimeStamp(DateTime).Date mod 7 + 1;
    if (I < 1) or (I > 7) then
      raise EConvertError.Create('XFormatDateTime: weekday outside the name table');
    if Long then
      Result := DefaultFormatSettings.LongDayNames[I]
    else
      Result := DefaultFormatSettings.ShortDayNames[I];
  end;

  procedure AppendFormat(const Fmt: string);
  var
    Starter, Token, LastToken: Char;
    DateDecoded, TimeDecoded, Use12HourClock, BetweenQuotes: Boolean;
    P, Q, Count: Integer;
    Year, Month, Day, Hour, Min, Sec, MSec, H, DOW: Word;
    S: string;

    procedure GetCount;
    begin
      Count := 1;
      while (P <= Length(Fmt)) and (Fmt[P] = Starter) do
      begin
        Inc(P);
        Inc(Count);
      end;
    end;

    procedure GetDate;
    begin
      if not DateDecoded then
      begin
        XDecodeDateFully(DateTime, Year, Month, Day, DOW);
        DateDecoded := TRUE;
      end;
    end;

    procedure GetTime;
    begin
      if not TimeDecoded then
      begin
        XDecodeTime(DateTime, Hour, Min, Sec, MSec);
        TimeDecoded := TRUE;
      end;
    end;

    function Match(const S: string): Boolean; // StrLIComp(P - 1, S, Length(S)) = 0
    begin
      Result := UpperCase(Copy(Fmt, P - 1, Length(S))) = S;
    end;

  begin
    if (Fmt = '') or (AppendLevel >= 2) then
      Exit;
    Inc(AppendLevel);
    LastToken := ' ';
    DateDecoded := FALSE;
    TimeDecoded := FALSE;
    Use12HourClock := FALSE;
    P := 1;
    while (P <= Length(Fmt)) and (Fmt[P] <> #0) do
    begin
      Starter := Fmt[P];
      Inc(P);
      Token := Starter;
      if (Token in ['a'..'z']) then
        Dec(Token, 32);
      if (Token in ['A'..'Z']) then
      begin
        if (Token = 'M') and (LastToken = 'H') then
          Token := 'N';
        LastToken := Token;
      end;
      case Token of
        'Y':
          begin
            GetCount;
            GetDate;
            if (Count <= 2) then
              AppendNumber(Year mod 100, 2)
            else
              AppendNumber(Year, 4);
          end;
        'G':
          begin
            // ConvertEraString: GetDateFormat(..., 'gg'); Wine's en-US answer (the oracle)
            GetCount;
            GetDate;
            if (Year <> 0) then
              AppendString('ADAD');
          end;
        'E':
          begin
            // ConvertYearString: GetDateFormat 'yy' (count <= 2) or 'yyyy', a leading 0 dropped
            // for a single 'e'
            GetCount;
            GetDate;
            if (Year <> 0) then
            begin
              if (Count <= 2) then
                S := Copy(IntToStr(Year mod 100 + 100), 2, 2)
              else
                S := IntToStr(Year);
              if (Count = 1) and (S[1] = '0') then
                S := Copy(S, 2, MaxInt);
              AppendString(S);
            end;
          end;
        'M':
          begin
            GetCount;
            GetDate;
            case Count of
              1, 2: AppendNumber(Month, Count);
            else
              if (Month < 1) or (Month > 12) then
                raise EConvertError.Create('XFormatDateTime: month outside the name table');
              if (Count = 3) then
                AppendString(DefaultFormatSettings.ShortMonthNames[Month])
              else
                AppendString(DefaultFormatSettings.LongMonthNames[Month]);
            end;
          end;
        'D':
          begin
            GetCount;
            case Count of
              1, 2:
                begin
                  GetDate;
                  AppendNumber(Day, Count);
                end;
              3: AppendString(DayName(FALSE));
              4: AppendString(DayName(TRUE));
              5: AppendFormat(DefaultFormatSettings.ShortDateFormat);
            else
              AppendFormat(DefaultFormatSettings.LongDateFormat);
            end;
          end;
        'H':
          begin
            GetCount;
            GetTime;
            BetweenQuotes := FALSE;
            Q := P;
            while (Q <= Length(Fmt)) and (Fmt[Q] <> #0) do
            begin
              case Fmt[Q] of
                'A', 'a':
                  if not BetweenQuotes then
                  begin
                    if (UpperCase(Copy(Fmt, Q, 5)) = 'AM/PM') or (UpperCase(Copy(Fmt, Q, 3)) = 'A/P') or
                       (UpperCase(Copy(Fmt, Q, 4)) = 'AMPM') then
                      Use12HourClock := TRUE;
                    Break;
                  end;
                'H', 'h':
                  Break;
                '''', '"':
                  BetweenQuotes := not BetweenQuotes;
              end;
              Inc(Q);
            end;
            H := Hour;
            if Use12HourClock then
              if (H = 0) then
                H := 12
              else if (H > 12) then
                Dec(H, 12);
            if (Count > 2) then
              Count := 2;
            AppendNumber(H, Count);
          end;
        'N':
          begin
            GetCount;
            GetTime;
            if (Count > 2) then
              Count := 2;
            AppendNumber(Min, Count);
          end;
        'S':
          begin
            GetCount;
            GetTime;
            if (Count > 2) then
              Count := 2;
            AppendNumber(Sec, Count);
          end;
        'T':
          begin
            GetCount;
            if (Count = 1) then
              AppendFormat(DefaultFormatSettings.ShortTimeFormat)
            else
              AppendFormat(DefaultFormatSettings.LongTimeFormat);
          end;
        'Z':
          begin
            GetCount;
            GetTime;
            if (Count > 3) then
              Count := 3;
            AppendNumber(MSec, Count);
          end;
        'A':
          begin
            GetTime;
            if Match('AM/PM') then
            begin
              if (Hour >= 12) then
                AppendString(Copy(Fmt, P - 1 + 3, 2))
              else
                AppendString(Copy(Fmt, P - 1, 2));
              Inc(P, 4);
              Use12HourClock := TRUE;
            end
            else if Match('A/P') then
            begin
              if (Hour >= 12) then
                AppendString(Copy(Fmt, P - 1 + 2, 1))
              else
                AppendString(Copy(Fmt, P - 1, 1));
              Inc(P, 2);
              Use12HourClock := TRUE;
            end
            else if Match('AMPM') then
            begin
              if (Hour < 12) then
                AppendString(DefaultFormatSettings.TimeAMString)
              else
                AppendString(DefaultFormatSettings.TimePMString);
              Inc(P, 3);
              Use12HourClock := TRUE;
            end
            else if Match('AAAA') then
            begin
              GetDate;
              AppendString(DayName(TRUE));
              Inc(P, 3);
            end
            else if Match('AAA') then
            begin
              GetDate;
              AppendString(DayName(FALSE));
              Inc(P, 2);
            end
            else
              AppendString(Starter);
          end;
        'C':
          begin
            GetCount;
            AppendFormat(DefaultFormatSettings.ShortDateFormat);
            GetTime;
            if (Hour <> 0) or (Min <> 0) or (Sec <> 0) then
            begin
              AppendString(' ');
              AppendFormat(DefaultFormatSettings.LongTimeFormat);
            end;
          end;
        '/':
          if (DefaultFormatSettings.DateSeparator <> #0) then
            AppendString(DefaultFormatSettings.DateSeparator);
        ':':
          if (DefaultFormatSettings.TimeSeparator <> #0) then
            AppendString(DefaultFormatSettings.TimeSeparator);
        '''', '"':
          begin
            Q := P;
            while (P <= Length(Fmt)) and (Fmt[P] <> #0) and (Fmt[P] <> Starter) do
              Inc(P);
            AppendString(Copy(Fmt, Q, P - Q));
            if (P <= Length(Fmt)) and (Fmt[P] <> #0) then
              Inc(P);
          end;
      else
        AppendString(Starter);
      end;
    end;
    Dec(AppendLevel);
  end;

begin
  Buffer := '';
  AppendLevel := 0;
  if (Format <> '') then
    AppendFormat(Format)
  else
    AppendFormat('C');
  Result := Buffer;
end;

function XDateTimeToStr(DateTime: Double): string;
begin
  Result := XFormatDateTime('', DateTime);
end;

function XDateToStr(DateTime: Double): string;
begin
  Result := XFormatDateTime(DefaultFormatSettings.ShortDateFormat, DateTime);
end;

function XTimeToStr(DateTime: Double): string;
begin
  Result := XFormatDateTime(DefaultFormatSettings.LongTimeFormat, DateTime);
end;

function XDateTimeToUnix(AValue: Double): Int64;
begin
  // DateUtils.DateTimeToUnix: Round((AValue - UnixDateDelta) * SecsPerDay), x87 all through
  Result := XRound(XMul(XSub(XFromDouble(AValue), XUnixDateDelta), XSecsPerDay));
end;

function XUnixToDateTime(AValue: Int64): Double;
begin
  // DateUtils.UnixToDateTime: AValue / SecsPerDay + UnixDateDelta
  Result := XToDouble(XAdd(XDiv(XFromInt64(AValue), XSecsPerDay), XUnixDateDelta));
end;

function XSecondsBetween(ANow, AThen: Double): Int64;
var
  Span: Double;
begin
  // Trunc(SecondSpan): SecsPerDay * SpanOfNowAndThen, each a Double result
  if (XCompare(XFromDouble(AThen), XFromDouble(ANow)) < 0) then
    Span := XToDouble(XSub(XFromDouble(ANow), XFromDouble(AThen)))
  else
    Span := XToDouble(XSub(XFromDouble(AThen), XFromDouble(ANow)));
  Result := XTrunc(XFromDouble(XToDouble(XMul(XFromDouble(Span), XSecsPerDay))));
end;

function XIncDay(AValue: Double; N: Integer): Double;
begin
  Result := XToDouble(XAdd(XFromInt64(N), XFromDouble(AValue)));
end;

function XIncWeek(AValue: Double; N: Integer): Double;
begin
  Result := XToDouble(XAdd(XFromInt64(Integer(N * 7)), XFromDouble(AValue)));
end;

function IncBy(AValue: Double; N: Int64; const PerDay: TX80): Double;
begin
  // ((AValue * PerDay) + N) / PerDay
  Result := XToDouble(XDiv(XAdd(XMul(XFromDouble(AValue), PerDay), XFromInt64(N)), PerDay));
end;

function XIncHour(AValue: Double; N: Int64): Double;
begin
  Result := IncBy(AValue, N, XHoursPerDay);
end;

function XIncMinute(AValue: Double; N: Int64): Double;
begin
  Result := IncBy(AValue, N, XMinsPerDay);
end;

function XIncSecond(AValue: Double; N: Int64): Double;
begin
  Result := IncBy(AValue, N, XSecsPerDay);
end;

function XIncMonth(AValue: Double; N: Integer): Double;
var
  Y, M, D: Word;
  Sign: Integer;
  T: Double;
begin
  // SysUtils.IncMonth: DecodeDate, IncAMonth, EncodeDate, ReplaceTime
  XDecodeDate(AValue, Y, M, D);
  if (N >= 0) then Sign := 1 else Sign := -1;
  Y := Word(Y + N div 12);
  N := N mod 12;
  M := Word(M + N);
  if (Word(M - 1) > 11) then
  begin
    Y := Word(Y + Sign);
    M := Word(M + (-12 * Sign));
  end;
  if (D > MonthDays[IsLeapYear(Y)][M and 15]) then
    D := MonthDays[IsLeapYear(Y)][M and 15];
  Result := XEncodeDate(Y, M, D);
  // ReplaceTime(Result, AValue)
  T := XTrunc(XFromDouble(Result));
  if (XCompare(XFromDouble(T), XZero) >= 0) then
    Result := XToDouble(XAdd(XAbs(XFrac(XFromDouble(AValue))), XFromDouble(T)))
  else
    Result := XToDouble(XSub(XFromDouble(T), XAbs(XFrac(XFromDouble(AValue)))));
end;

function XIncYear(AValue: Double; N: Integer): Double;
begin
  Result := XIncMonth(AValue, Integer(N * 12));
end;

function XDayOfTheYear(AValue: Double): Word;
var
  Y, M, D: Word;
begin
  // Trunc(AValue - StartOfTheYear(AValue)) + 1
  XDecodeDate(AValue, Y, M, D);
  Result := Word(XTrunc(XSub(XFromDouble(AValue), XFromDouble(XEncodeDate(Y, 1, 1)))) + 1);
end;

function XDayOfTheWeek(AValue: Double): Word;
begin
  // (DateTimeToTimeStamp(AValue).Date - 1) mod 7 + 1
  Result := Word((XDateTimeToTimeStamp(AValue).Date - 1) mod 7 + 1);
end;

function XDateOf(AValue: Double): Double;
begin
  Result := XTrunc(XFromDouble(AValue));
end;

function XHourOf(AValue: Double): Word;
var
  H, Mi, S, MS: Word;
begin
  XDecodeTime(AValue, H, Mi, S, MS);
  Result := H;
end;

function XMinuteOf(AValue: Double): Word;
var
  H, Mi, S, MS: Word;
begin
  XDecodeTime(AValue, H, Mi, S, MS);
  Result := Mi;
end;

function XSecondOf(AValue: Double): Word;
var
  H, Mi, S, MS: Word;
begin
  XDecodeTime(AValue, H, Mi, S, MS);
  Result := S;
end;

function XDayOf(AValue: Double): Word;
var
  Y, Mo, D: Word;
begin
  XDecodeDate(AValue, Y, Mo, D);
  Result := D;
end;

function XMonthOf(AValue: Double): Word;
var
  Y, Mo, D: Word;
begin
  XDecodeDate(AValue, Y, Mo, D);
  Result := Mo;
end;

function XYearOf(AValue: Double): Word;
var
  Y, Mo, D: Word;
begin
  XDecodeDate(AValue, Y, Mo, D);
  Result := Y;
end;

end.
