// Diagnostic for the darwin-aarch64 layout failure: where do fields of a Delphi-style record land
// under PACKRECORDS 8, and how does the target align ShortString and array fields?
program layout;
{$mode delphi}
type
  TA8 = record
    {$PACKRECORDS 8}
    Ver: Byte;
    S: string[40];
    W: Word;
    B: array[0..40] of Byte;
    C: Byte;
    L: LongInt;
  end;
  TA1 = packed record
    Ver: Byte;
    S: string[40];
    W: Word;
    B: array[0..40] of Byte;
    C: Byte;
    L: LongInt;
  end;
  TAC = record
    {$PACKRECORDS C}
    Ver: Byte;
    S: string[40];
    W: Word;
    B: array[0..40] of Byte;
    C: Byte;
    L: LongInt;
  end;
var
  A: TA8; P: TA1; D: TAC;
begin
  WriteLn('PACKRECORDS 8: S=', PtrUInt(@A.S) - PtrUInt(@A), ' W=', PtrUInt(@A.W) - PtrUInt(@A), ' B=', PtrUInt(@A.B) - PtrUInt(@A),
    ' C=', PtrUInt(@A.C) - PtrUInt(@A), ' L=', PtrUInt(@A.L) - PtrUInt(@A), ' size=', SizeOf(A));
  WriteLn('packed         : S=', PtrUInt(@P.S) - PtrUInt(@P), ' W=', PtrUInt(@P.W) - PtrUInt(@P), ' B=', PtrUInt(@P.B) - PtrUInt(@P),
    ' C=', PtrUInt(@P.C) - PtrUInt(@P), ' L=', PtrUInt(@P.L) - PtrUInt(@P), ' size=', SizeOf(P));
  WriteLn('PACKRECORDS C  : S=', PtrUInt(@D.S) - PtrUInt(@D), ' W=', PtrUInt(@D.W) - PtrUInt(@D), ' B=', PtrUInt(@D.B) - PtrUInt(@D),
    ' C=', PtrUInt(@D.C) - PtrUInt(@D), ' L=', PtrUInt(@D.L) - PtrUInt(@D), ' size=', SizeOf(D));
end.
