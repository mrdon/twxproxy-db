unit Inc;
interface
{$I Part.inc}
implementation
{$INCLUDE 'Part2.inc'}
{$I-}
procedure Q;
begin
  { {$I Commented.inc} }
  Reset(F);
end;
{$I+}
{$I ../../outside.inc}
{$I Missing.inc}
{$I %DATE%}
end.
