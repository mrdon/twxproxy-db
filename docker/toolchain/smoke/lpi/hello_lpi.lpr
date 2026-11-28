program hello_lpi;
{$mode delphi}{$H+}
uses SysUtils;
begin
  WriteLn('lpi hello ', {$I %FPCTARGETOS%}, '/', {$I %FPCTARGETCPU%});
end.
