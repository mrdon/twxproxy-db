{
TWXPlat: small platform helpers for the FPC port (no LCL, no Windows units).

NotPorted(Name) is the only sanctioned way to leave original functionality out: it logs loudly
to stderr every time it is reached. Every call site has a line in docs/not-ported.md.
}
unit TWXPlat;

interface

procedure NotPorted(const Name: string);

implementation

uses
  SysUtils;

procedure NotPorted(const Name: string);
begin
  try
    WriteLn(StdErr, '*** NOT PORTED: ' + Name + ' (see docs/not-ported.md)');
    Flush(StdErr);
    IOResult; // built with $I-: never leave an I/O error pending for the caller
  except
    // never let logging itself break the caller
  end;
end;

end.
