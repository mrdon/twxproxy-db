program hello;
{$mode delphi}{$H+}
uses SysUtils;
var s: string;
begin
  s := 'hello from ' + {$I %FPCTARGETOS%} + '/' + {$I %FPCTARGETCPU%};
  WriteLn(s, ' ', SizeOf(Pointer) * 8, '-bit');
end.
