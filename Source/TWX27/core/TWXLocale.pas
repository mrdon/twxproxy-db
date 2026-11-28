{
TWXLocale: pins the RTL's default format settings to what the original saw on a US-English
Windows (the oracle runs under Wine with en-US).

Delphi's SysUtils reads the Windows user locale at start-up; FPC uses fixed defaults on Unix
('d-m-y', 24-hour time) and the user locale on Windows. Everything locale-dependent in core
(DateToStr in .log/.cap file names, TimeToStr/DateTimeToStr in menus and script output,
FloatToStr/Format('%n'), StrToDateTime) must give the original's text on every platform, so the
port sets the values Delphi 2007's GetFormatSettings derives from en-US:

  ShortDateFormat 'M/d/yyyy'   LongDateFormat 'dddd, MMMM d, yyyy'   DateSeparator '/'
  ShortTimeFormat 'h:mm AMPM'  LongTimeFormat 'h:mm:ss AMPM'         TimeSeparator ':'
  TimeAMString 'AM'  TimePMString 'PM'  DecimalSeparator '.'  ThousandSeparator ','
  CurrencyString '$'  CurrencyFormat 0  NegCurrFormat 0  CurrencyDecimals 2  ListSeparator ','

e.g. DateTimeToStr = '11/28/2026 8:17:42 PM', as the oracle prints. Applied in the unit's
initialization; Core uses this unit, so every program that links core gets it.
}
unit TWXLocale;

interface

procedure PinUSFormatSettings;

implementation

uses
  SysUtils;

procedure PinUSFormatSettings;
const
  LongMonths: array[1..12] of string = ('January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December');
  ShortMonths: array[1..12] of string = ('Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug',
    'Sep', 'Oct', 'Nov', 'Dec');
  LongDays: array[1..7] of string = ('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday',
    'Friday', 'Saturday');
  ShortDays: array[1..7] of string = ('Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat');
var
  I: Integer;
begin
  with DefaultFormatSettings do
  begin
    CurrencyFormat := 0;
    NegCurrFormat := 0;
    ThousandSeparator := ',';
    DecimalSeparator := '.';
    CurrencyDecimals := 2;
    DateSeparator := '/';
    TimeSeparator := ':';
    ListSeparator := ',';
    CurrencyString := '$';
    ShortDateFormat := 'M/d/yyyy';
    LongDateFormat := 'dddd, MMMM d, yyyy';
    TimeAMString := 'AM';
    TimePMString := 'PM';
    ShortTimeFormat := 'h:mm AMPM';
    LongTimeFormat := 'h:mm:ss AMPM';
    TwoDigitYearCenturyWindow := 50;
    for I := 1 to 12 do
    begin
      LongMonthNames[I] := LongMonths[I];
      ShortMonthNames[I] := ShortMonths[I];
    end;
    for I := 1 to 7 do
    begin
      LongDayNames[I] := LongDays[I];
      ShortDayNames[I] := ShortDays[I];
    end;
  end;
end;

initialization
  PinUSFormatSettings;

end.
