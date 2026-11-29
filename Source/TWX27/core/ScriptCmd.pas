
{
Copyright (C) 2005  Remco Mulder

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; if not, write to the Free Software
Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA

For source notes please refer to Notes.txt
For license terms please refer to GPL.txt.

These files should be stored in the root of the compression you 
received this source in.
}
// This unit contains the implementation for all script commands

{
EP's To Do:
Make boolean tests on the same line occur from left to right, and exit at the first fail
Add Array Insert / Delete or Remove... maybe Copy, Null

Elapsed <var> <TDateTime> <TDateTime>
Absolute <inputVar> <outputVar>
}

unit
  ScriptCmd;

{$I twx.inc}

interface

uses
  ScriptRef;

procedure BuildSysConstList(ScriptRef : TScriptRef);
procedure BuildCommandList(ScriptRef : TScriptRef);

implementation

uses
  TWXTrace,
  Global,
  Core,
  Classes,
  SysUtils,
  Menu,
  Database,
  Utility,
  Script,
  Ansi,
  TCP,
  INIFiles,
  ScriptCmp,
  TWXGUIIntf,
  TWXPlat,
  StrUtils,
  DateUtils,
  Math,
  TWXFiles,
  TWXExtended, // port: script decimals are the original's x87 Extended, in software
  TWXCollate; // port: Windows collation and Delphi string RTL (AnsiSameStr, StringReplace)

{$I TWXDelphiIO.inc} // port: Delphi's file routines run while an I/O error is pending

const
  SCSectorParameterError = 'Sector parameter name cannot be longer than 10 characters';
  SCSectorParameterValueError = 'Sector parameter value cannot be longer than 40 characters';

//var - Changed to Const in the TruncFloat and UpdateParam procedures
  // EP - These vars are used to speed up TextToFloat & FloatToText conversions
  //LastPrecision : Extended = 0;
  //LastMultiplier : Extended = 1;
  //CharBuffer : array[0..64] of Char;
  //PCharBuffer : PChar = @CharBuffer;
var
  // EP - These are for improving the speed of repetitive Read commands
  LastReadFilename : String;
  //LastReadModTime : Integer;
  LastReadModTime : Int64;
  LastReadStrings : TStringList;

  // EP - To speed up Float -> String and String -> Float conversions - Set with cmdSetPrecision
  SetPrecision : Integer = 0;
  LastPrecision : Integer = 0;
  LastMultiplier : TX80 = (Mant: QWord($8000000000000000); SE: $3FFF); // 1 (was Extended)
  MaxFloatVariance : TX80 = (Mant: 0; SE: 0); // EP: Effectively half of the next decimal beyond Precision, aka Epsilon

  // MB - Vars to hold data passed to library commands.
  LibParams : array of TCmdParam;
  LibSubspace, LibSilent, LibMultiLine : Boolean;
  LibMessage : String;

function RaiseToPower(const Value : TX80; const Power : Integer) : TX80;
var
  I : Integer;
begin
  if Power = 0 then
    Result := 1
  else
  begin
    Result := Value; // Power = 1
    for I := 2 to Power do
      Result := Result * Value;

  end;
end;

procedure UpdatePrecision(const Precision : Integer);
begin
  if Precision <> LastPrecision then
  begin
    LastPrecision := Precision;
    LastMultiplier := RaiseToPower(10, Precision);
    MaxFloatVariance := XHalf / LastMultiplier;
  end;
end;
(*
function RoundFloat(const F : Extended; Precision : Integer = 0) : Extended; // Using a default parameter
begin
  if Precision = 0 then
    Result := Trunc(F) // Want to replace with a dedicated Trunc() function
  else
  begin
    UpdatePrecision(Precision);
    Result := Round(F * LastMultiplier) / LastMultiplier;
  end;
end;
*)
function NearEqual(const F1, F2 : TX80; Precision : Integer) : Boolean; // Using a default parameter
begin
  // This is to compare floating point numbers for equality
  // An absolute difference of <= (0.5 / 10^Precision) will be considered equal
  UpdatePrecision(Precision);
  Result := XAbs(F1 - F2) <= MaxFloatVariance;
end;

procedure UpdateParam(Param : TCmdParam; const Value : TX80; const Precision : Integer);
begin
  if Precision = 0 then
    Param.DecValue := XInt(Value)
  else
    Param.DecValue := Value;

  Param.SigDigits := Precision; // EP - This will be needed for the FloatToText conversion
end;

// port: DateUtils.Yesterday/Tomorrow as the original computes them (TWXExtended.XNow is its Now,
// from the wall clock that core reads)
function XYesterday : TDateTime;
begin
  Result := XIncDay(XDateOf(XNow), -1);
end;

function XTomorrow : TDateTime;
begin
  Result := XIncDay(XDateOf(XNow), 1);
end;

procedure ConvertToNumber(const S : string; var N : Integer);
begin
  try
    N := Integer(XRound(XStrToFloat(S))); // Delphi keeps the low 32 bits of Round's Int64
  except
    raise EScriptError.Create('''' + S + ''' is not a number');
  end;
end;

procedure ConvertToBoolean(const Param : TCmdParam; var B : Boolean);
begin
  if (Param.IsNumeric) then
  begin
    if (Param.DecValue = 0) then
      B := FALSE
    else if (Param.DecValue = 1) then
      B := TRUE
    else
      raise EScriptError.Create('Value must be either 0 or 1 (cannot be "' + Param.Value + '")');
  end
  else
  begin
    if (Param.Value = '0') then
      B := FALSE
    else if (Param.Value = '1') then
      B := TRUE
    else
      raise EScriptError.Create('Value must be either 0 or 1 (cannot be "' + Param.Value + '")');
  end;
end;

function ConvertBoolToString(const B : Boolean) : string;
begin
  if (B) then
    Result := '1'
  else
    Result := '0';
end;

procedure CheckSector(Index : Integer);
begin

  if (Index <= 0) or (Index > TWXDatabase.DBHeader.Sectors) then
    raise EScriptError.Create('Sector index out of bounds');
end;

{ procedure Split(const Line : string; var Strings : TStringList; const Delimiters : string = ''); // default string parameter should be blank
var
  Separators,
  WhiteSpace : set of Char; // set of Char
  I : Integer;
begin
  if (Delimiters <> '') then // Delimiters were specified
  begin
    Separators := [];
    for I := 1 to Length(Delimiters) do
      Separators := Separators + [Delimiters[I]];
  end
  else
    Separators := [#9, #32]; // Tab and Space, if omitted

  WhiteSpace := [];
  ExtractStrings(Separators, WhiteSpace, @Line[1], TStrings(Strings));
end; }

// *****************************************************************************
//                         SCRIPT COMMAND IMPLEMENTATION
// *****************************************************************************

function CmdAdd(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  F1,
  F2 : TX80;
begin
  // CMD: add var <value>
  // add a value to a variable

  F1 := Params[0].DecValue;
  F2 := Params[1].DecValue;
  UpdateParam(Params[0], F1 + F2, TScript(Script).DecimalPrecision);

  Result := caNone;
end;

function CmdAddMenu(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  LabelName : string;
begin
  // CMD: addMenu <parent> <name> <description> <hotkey> <reference> <prompt> <closeMenu>

  if (Length(Params[3].Value) <> 1) then
    raise EScriptError.Create('Bad menu hotkey');

  LabelName := Params[4].Value;

  if (LabelName <> '') then
    TScript(Script).Cmp.ExtendLabelName(LabelName, TScript(Script).ExecScript);

  TScript(Script).AddMenu(TWXMenu.AddCustomMenu(UpperCase(Params[0].Value),
    UpperCase(Params[1].Value), Params[2].Value, LabelName, Params[5].Value,
    UpCase(Params[3].Value[1]), (Params[6].Value = '1'), TScript(Script)));

  Result := caNone;
end;

function CmdAnd(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  B1,
  B2 : Boolean;
begin
  // CMD: and var <value>

  ConvertToBoolean(Params[0], B1);
  ConvertToBoolean(Params[1], B2);

  Params[0].Value := ConvertBoolTostring(B1 and B2);
  Result := caNone;
end;

function CmdBranch(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: branch <value> <label>
  // goto <label> if <value> <> 1

  //if (Params[0].Value <> '1') then
  //  TScript(Script).GotoLabel(Params[1].Value);
  //if NearEqual(Params[0].DecValue, 1, 1) then // Calling NearEqual calls UpdatePrecision and breaks things
  if (Params[0].DecValue = 1) or (XRound(Params[0].DecValue) = 1) then // Should short-circuit

  else
    TScript(Script).GotoLabel(Params[1].Value);

  Result := caNone;
end;

function CmdClearAllAvoids(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: clearAllAvoids
  TWXDatabase.UnsetAllVoids;
  Result := caNone;
end;

function CmdClearAvoid(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: clearAvoid <Sector>
  try
    TWXDatabase.UnsetVoid(StrToInt(Params[0].Value));
  except
    raise EScriptError.Create('''' + Params[0].Value + ''' is not a Sector number');
  end;
  Result := caNone;
end;

function CmdClientMessage(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: ClientMessage <value>

  TWXServer.ClientMessage(Params[0].Value);
  Result := caNone;
end;

function CmdCloseMenu(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: closeMenu

  TWXMenu.CloseMenu(FALSE);

  Result := caNone;
end;

function CmdConnect(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: connect

  if not (TWXClient.Connected) then
    TWXClient.Connect;

  Result := caNone;
end;

function CmdCutLengths(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Lengths,
  Strings : TStringList;
  I,
  IntLength,
  Position : Integer;
  S : string;
begin
  // CMD: cutLengths <value> array <lengths1,length2,...>

  Lengths := TStringList.Create;
  Strings := TStringList.Create;
  try
    Split(Params[2].Value, Lengths, ',');
    Position := 1;
    I := 0;
    while (I < Lengths.Count) and (Position < Length(Params[0].Value)) do
    begin
      IntLength := StrToInt(Lengths[I]);
      S := Copy(Params[0].Value, Position, IntLength);
      Strings.Add(S);
      Inc(Position, IntLength);
      Inc(I);
    end;
    Params[1].Value := IntToStr(Strings.Count);
    TVarParam(Params[1]).SetArrayFromStrings(Strings);
  finally
    Lengths.Free;
    Strings.Free;
  end;

  Result := caNone;
end;

function CmdCutText(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  V1,
  V2 : Integer;
begin
  // CMD: cutText <value> var <start> <length>

  if (Length(Params) = 3) then
  begin
    ConvertToNumber(Params[1].Value, V1);
    ConvertToNumber(Params[2].Value, V2);

    if (V1 > Length(TWXExtractor.CurrentLine)) then
      //raise EScriptError.Create('CutText: Start position beyond End Of Line');
      Params[0].Value := ''
    else
      Params[0].Value := Copy(TWXExtractor.CurrentLine, V1, V2);
  end
  else
  begin
    ConvertToNumber(Params[2].Value, V1);
    ConvertToNumber(Params[3].Value, V2);

    if (V1 > Length(Params[0].Value)) then
      //raise EScriptError.Create('CutText: Start position beyond End Of Line');
      Params[1].Value := ''
    else
      Params[1].Value := Copy(Params[0].Value, V1, V2);
  end;
  Result := caNone;
end;

function CmdDelete(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
{$HINTS OFF} // display 'Value assigned to 'I' never used'
var
  F : File;
begin
  // CMD: delete <filename>

  // EP - Safety: Make sure the target is not in a parent directory
  if (Copy(Params[0].Value, 0, 3) <> '..\') then
  begin
    AssignFile(F, ResolvePath(Params[0].Value));

    {$I-}
    Erase(F);
    {$I+}

  end;

  Result := caNone;
{$HINTS ON}
end;

function CmdDisconnect(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: disconnect {disable}
  // {disable} - Will disable reconnects if true
  if (TWXClient.Connected) then
  begin

    // mb - Hard disconnect if param[1] = True - other wise
    // soft disconnect with reconnect allowed.
    if (Length(Params) > 0) then
      TWXClient.Disconnect
    else
      TWXClient.CloseClient;
  end;
  Result := caNone;
end;

function CmdDivide(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  F1,
  F2 : TX80;
begin
  // CMD: divide var <value>
  // divide variable by a value

  F2 := Params[1].DecValue;
  if (F2 = 0) then
    raise EScriptError.Create('Division by zero');
  F1 := Params[0].DecValue;
  UpdateParam(Params[0], F1 / F2, TScript(Script).DecimalPrecision);

  Result := caNone;
end;
function CmdEcho(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  EchoText : string;
  I        : Integer;
begin
  // CMD: echo <values...>


  // string together the parameters and echo to all terms
  for I := 0 to Length(Params) - 1 do
    EchoText := EchoText + Params[I].Value;

  // #13 on its own will warp the terminal display - add a linefeed with it
  TWXServer.Broadcast(StringReplace(EchoText, #13, #13 + #10, [rfReplaceAll]),TRUE,TRUE,FALSE,FALSE);

  Result := caNone;
end;

function CmdEchoEx(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  EchoText : string;
  I        : Integer;
begin
  // CMD: echo <values...>

  //Params[0].Value := '';

  // string together the parameters and echo to all terms
  for I := 0 to Length(Params) - 1 do
    EchoText := EchoText + Params[I].Value;

  // #13 on its own will warp the terminal display - add a linefeed with it
  TWXServer.Broadcast(StringReplace(EchoText, #13, #13 + #10, [rfReplaceAll]),TRUE,TRUE,FALSE,TRUE);

  Result := caNone;
end;



function CmdGetDateTime(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Hour : Integer;
  dt : tDateTime;
begin
  // CMD: GetDateTime {CurrentDateTime}

  if(Length(Params) > 1) then
    dt := XStrToDateTime(Params[1].Value)
  else
    dt := XNow;

  // MB - Return a UNIX style date (Seconds since January 1, 1970)
   Params[0].Value := InttoStr(XDateTimeToUnix(dt));
  // Params[0].Value := Round((Now - UnixStartDate) * 86400);

  Hour := XHourOf(dt);
  if (Hour = 0 ) then
    Hour := 12;
  if (Hour > 12) then
    Hour := Hour - 12;

  // MB -- add date parts
  with (Script as TScript) do
  begin

    SetVariable(TVarParam(Params[0]).Name + '.HOUR24', IntToStr(XHourOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.HOUR', IntToStr(Hour), '');
    SetVariable(TVarParam(Params[0]).Name + '.AMPM', XFormatDateTime('ampm', dt), '');
    SetVariable(TVarParam(Params[0]).Name + '.MINUTE', IntToStr(XMinuteOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.SECOND', IntToStr(XSecondOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.DAY', IntToStr(XDayOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.MONTH', IntToStr(XMonthOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.YEAR', IntToStr(XYearOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.DAYOFYEAR', IntToStr(XDayOfTheYear(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.DAYOFWEEK', IntToStr(XDayOfTheWeek(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.YESTERDAY', InttoStr(XDateTimeToUnix(XIncDay(dt, -1))), '');
    SetVariable(TVarParam(Params[0]).Name + '.TOMORROW', InttoStr(XDateTimeToUnix(XIncDay(dt, 1))), '');
    SetVariable(TVarParam(Params[0]).Name + '.NAMEOFWEEKDAY', XFormatDateTime('dddd', dt), '');
    SetVariable(TVarParam(Params[0]).Name + '.NAMEOFMONTH', XFormatDateTime('mmmm', dt), '')
  end;


  Result := caNone;
end;

function CmdGetDateOnly(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: GetDateOnly {CurrentDate at Midnight}

  // MB - Return a UNIX style date (Seconds since January 1, 1970)
   Params[0].Value := InttoStr(XDateTimeToUnix(XDateOf(XNow)));
  // Params[0].Value := Round((Now - UnixStartDate) * 86400);

  // MB -- add date parts
  with (Script as TScript) do
  begin
    SetVariable(TVarParam(Params[0]).Name + '.DAY', IntToStr(XDayOf(XNow)), '');
    SetVariable(TVarParam(Params[0]).Name + '.MONTH', IntToStr(XMonthOf(XNow)), '');
    SetVariable(TVarParam(Params[0]).Name + '.YEAR', IntToStr(XYearOf(XNow)), '');
    SetVariable(TVarParam(Params[0]).Name + '.DAYOFYEAR', IntToStr(XDayOfTheYear(XNow)), '');
    SetVariable(TVarParam(Params[0]).Name + '.DAYOFWEEK', IntToStr(XDayOfTheWeek(XNow)), '');
    SetVariable(TVarParam(Params[0]).Name + '.YESTERDAY', InttoStr(XDateTimeToUnix(XYesterday)), '');
    SetVariable(TVarParam(Params[0]).Name + '.TOMORROW', InttoStr(XDateTimeToUnix(XTomorrow)), '');
    SetVariable(TVarParam(Params[0]).Name + '.NAMEOFWEEKDAY', XFormatDateTime('dddd', XNow), '');
    SetVariable(TVarParam(Params[0]).Name + '.NAMEOFMONTH', XFormatDateTime('mmmm', XNow), '')
  end;

  Result := caNone;
end;

function CmdDateTimeAdd(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Hour : Integer;
  dt : tDateTime;
  Value : string;
Begin
  // CMD: DateTimeAdd $var $value Part
  dt := XUnixToDateTime(StrToInt64(Params[0].Value));
  Value := uppercase(Params[2].Value);

      if (Value = 'DAY') or (Value = 'DAYS') then
        dt := XIncDay(dt, Integer(StrToInt64(Params[1].Value))); // Delphi: Integer parameter
      if (Value = 'HOUR') or (Value = 'HOURS') then
        dt := XIncHour(dt, StrToInt64(Params[1].Value));
      if (Value = 'MIN') or (Value = 'MINS') then
        dt := XIncMinute(dt, StrToInt64(Params[1].Value));
      if (Value = 'SEC') or (Value = 'SECS') then
        dt := XIncSecond(dt, StrToInt64(Params[1].Value));
      if (Value = 'WEEK') or (Value = 'WEEKS') then
        dt := XIncWeek(dt, Integer(StrToInt64(Params[1].Value))); // Delphi: Integer parameter
      if (Value = 'MONTH') or (Value = 'MONTHS') then
        dt := XIncMonth(dt, Integer(StrToInt64(Params[1].Value))); // Delphi: Integer parameter
      if (Value = 'YEAR') or (Value = 'YEARS') then
        dt := XIncYear(dt, Integer(StrToInt64(Params[1].Value))); // Delphi: Integer parameter

      Params[0].Value := InttoStr(XDateTimeToUnix(dt));


  Hour := XHourOf(dt);
  if (Hour = 0 ) then
    Hour := 12;
  if (Hour > 12) then
    Hour := Hour - 12;

  // MB -- add date parts
  with (Script as TScript) do
  begin
    SetVariable(TVarParam(Params[0]).Name + '.HOUR24', IntToStr(XHourOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.HOUR', IntToStr(Hour), '');
    SetVariable(TVarParam(Params[0]).Name + '.AMPM', XFormatDateTime('ampm', dt), '');
    SetVariable(TVarParam(Params[0]).Name + '.MINUTE', IntToStr(XMinuteOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.SECOND', IntToStr(XSecondOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.DAY', IntToStr(XDayOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.MONTH', IntToStr(XMonthOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.YEAR', IntToStr(XYearOf(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.DAYOFYEAR', IntToStr(XDayOfTheYear(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.DAYOFWEEK', IntToStr(XDayOfTheWeek(dt)), '');
    SetVariable(TVarParam(Params[0]).Name + '.YESTERDAY', InttoStr(XDateTimeToUnix(XIncDay(dt, -1))), '');
    SetVariable(TVarParam(Params[0]).Name + '.TOMORROW', InttoStr(XDateTimeToUnix(XIncDay(dt, 1))), '');
    SetVariable(TVarParam(Params[0]).Name + '.NAMEOFWEEKDAY', XFormatDateTime('dddd', dt), '');
    SetVariable(TVarParam(Params[0]).Name + '.NAMEOFMONTH', XFormatDateTime('mmmm', dt), '')
  end;

      //Params[0].Value := InttoStr(DateTimeToUnix(Now));
      Result := caNone;
End;



function CmdDateTimeDiff(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  s, e  : TDateTime;
  days, hours, mins, secs: Integer;
  diff : Int64;
  Value : string;
  p1, p2 : Int64;
begin
  // CMD: dateTimeDiff {Difference} {StartDateTime} {EndDateTime} [DatePart]

  p1 := StrToInt64def(Params[1].Value, 0);
  p2 := StrToInt64def(Params[2].Value, 0);

  // MB - Convert string or numeric parmaters to TDateTime.
  if (p1 > 0) then
    s := XUnixToDateTime(p1)
  else
    s := XStrToDateTime(Params[1].Value);

  if P2 > 0 then
    e := XUnixToDateTime(p2)
  else
    e := XStrToDateTime(Params[2].Value);

  diff := XSecondsBetween(e, s);

  days := diff div SecsPerDay;
  diff := diff mod SecsPerDay;

  // MB - for some reason SecsPerHour is not working,
  // so just using an int instead.
  hours := diff div 3600;
  diff := diff mod 3600;

  mins := diff div SecsPerMin;
  diff := diff mod SecsPerMin;

  secs := diff;

  if(Length(Params) > 3) then
    begin
      Value := Params[3].Value;
      Value := uppercase(Value);

      // MB - Return the requested date part.
      if (Value = 'DAYS') then
        Params[0].Value := IntToStr(Days)
      else if (Value = 'HOURS') then
        Params[0].Value := IntToStr(Hours)
      else if (Value = 'MINS') then
        Params[0].Value := IntToStr(Mins)
      else if (Value = 'SECS') then
        Params[0].Value := IntToStr(Secs)
      else
        Params[0].Value := XFormatDateTime(Params[3].Value, XToDouble(XFromDouble(e) - XFromDouble(s)));
    end
  else
    // MB - Return the Difference between Start and End.
    Params[0].Value := Format('%.2d:%.2d:%.2d:%.2d', [Days, Hours, Mins, Secs]);

  // MB -- add datetime parts
  with (Script as TScript) do
  begin
    SetVariable(TVarParam(Params[0]).Name + '.DAYS', IntToStr(Days), '');
    SetVariable(TVarParam(Params[0]).Name + '.HOURS', IntToStr(Hours), '');
    SetVariable(TVarParam(Params[0]).Name + '.MINUTES', IntToStr(Mins), '');
    SetVariable(TVarParam(Params[0]).Name + '.SECONDS', IntToStr(Secs), '')
  end;

  Result := caNone;
end;

function CmdDateTimeToStr(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  t  : TDateTime;
begin
  // CMD: dateTimeToDtr {Result} {DateTime} <Forrmat>

  // MB - Convert string parmaters to TDateTime.
  t := XUnixToDateTime(StrToInt64(Params[1].Value));

  if(Length(Params) > 2) then
      Params[0].Value := XFormatDateTime(Params[2].Value, t)
  else
      Params[0].Value := XDateTimeToStr(t);

  Result := caNone;
end;


function CmdTextVar (Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  F : Extended;
  VarName, Value : String;
begin
  // CMD: setVar var <value>

  VarName := '';
  try
    VarName := TVarParam(Params[0]).Name;
  Except
    VarName := '$$' + Params[0].Value;
  end;

  // MB - Now you can string together parameters like echo without concatting.
  for I := 1 to Length(Params) - 1 do
    Value := Value + Params[I].Value;

  //if (copy(VarName ,0 ,1) = '$' ) then
  //begin
    // Upadate varName from string value.
    if (copy(VarName ,2 ,1) = '$' ) then
      VarName := uppercase(copy(VarName ,2))
    else
      VarName := '$' + uppercase(Params[0].Value);

    with (Script as TScript) do
      SetVariable(VarName, Value, '');

  //end

  Result := caNone;
end;

function CmdFileExists(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: fileExists var <filename>

  if (TWXFiles.FileExists(Params[1].Value)) then
    Params[0].Value := '1'
  else
    Params[0].Value := '0';

  Result := caNone;
end;

function CmdFormat(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  OutVar : TDateTime;
  //Float1 : Extended;
begin
  // CMD: format InputVar OutputVar CONSTANT
  
  if (Params[2].Value = 'CURRENCY') then // ($4,567.22)
  begin
    try
      // MB - This is outputting something like 7.6E06
      //Params[1].Value := FloatToStrF(Params[0].DecValue, ffCurrency, TScript(Script).DecimalPrecision, 2);

      // MB - IDK if this is the best way to handle this
      Params[1].Value := '$' + XFloatToStrF(Params[0].DecValue, ffNumber, 19, 2);
    except on E: Exception do
      // Broadcast the exception
      raise EScriptError.Create('Invalid Currency value');
    end;
  end;
  if (Params[2].Value = 'NUMBER') then // (4,567.(PRECISION))
  begin
    try
      Params[1].Value := XFloatToStrF(Params[0].DecValue, ffNumber, 19, TScript(Script).DecimalPrecision); // Unsure if the 19 sig digits is ideal
      { Alternately
      Float1 := Params[0].DecValue;
      Params[1].Value := Format('%n', [Float1]); // This command needs Precision decimals
      }
    except on E: Exception do
      raise EScriptError.Create('Invalid Number value');
    end;
  end;
  if (Params[2].Value = 'DATETIMETOSTR') then
  begin
    try
      Params[1].Value := XDateTimeToStr(XToDouble(Params[0].DecValue)); // Extended -> TDateTime: FSTP m64
    except on E: Exception do
      // Broadcast the exception
      raise EScriptError.Create('Invalid DateTime value');
    end;
  end;
  if (Params[2].Value = 'STRTODATETIME') then
  begin
    try
      OutVar := XStrToDateTime(Params[0].Value);
      UpdateParam(Params[1], XFromDouble(OutVar), 15);
    except on E: Exception do
      raise EScriptError.Create('Invalid String value for DateTime conversion');
    end;
  end;

  Result := caNone;
end;

function CmdGetAllCourses(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I,
  StartSect : Integer;
  Course : TList;
  CourseArrays : array of TList;
begin
  // CMD: getAllCourses <2-DimensionArrayName> <StartingSector>
  ConvertToNumber(Params[1].Value, StartSect);
  CheckSector(StartSect);
  SetLength(CourseArrays, TWXDatabase.DBHeader.Sectors);
  // This line is necessary to populate the Database's ReverseArray
  Course := TWXDatabase.PlotWarpCourse(StartSect, 0);
  try
    TWXDatabase.CoursesToTLists(CourseArrays);
    for I := 0 to TWXDatabase.DBHeader.Sectors - 1 do
      ReverseTList(CourseArrays[I]);
    // end
    TVarParam(Params[0]).SetMultiArraysFromLists(CourseArrays);
  finally
    Course.Free;
    for I := 0 to Length(CourseArrays) - 1 do
      CourseArrays[I].Free;
    // end
  end;
  Result := caNone;
end;

function CmdGetCharCode(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: getCharCode <char> resultVar

  if (Length(Params[0].Value) <> 1) then
    raise EScriptError.Create('Bad character');

  Params[1].Value := IntToStr(Byte(Char(Params[0].Value[1])));

  Result := caNone;
end;

function CmdGetConsoleInput(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: getConsoleInput var [singleKey?]

  if TraceOn then
    TraceScriptRec(TScript(Script), 'script.input_open', ['kind', 'getConsoleInput', 'var', TVarParam(Params[0]).Name,
      'single_key', Length(Params) = 2]);

  TScript(Script).Locked := TRUE;
  TWXMenu.BeginScriptInput(TScript(Script), TVarParam(Params[0]), (Length(Params) = 2));
  Result := caPause;
end;

function CmdGetCourse(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Course   : TList;
  FromSect,
  ToSect   : Integer;
begin
  // CMD: getCourse varspec <fromSector> <toSector>

  ConvertToNumber(Params[1].Value, FromSect);
  ConvertToNumber(Params[2].Value, ToSect);

  CheckSector(FromSect);
  CheckSector(ToSect);

  Course := TWXDatabase.PlotWarpCourse(FromSect, ToSect);


  try
    Params[0].Value := IntToStr(Course.Count - 1);

    if (Course.Count > 0) then begin
      // Need to reverse the lists order
      ReverseTList(Course);
      TVarParam(Params[0]).SetArrayFromList(Course);
    end;

  finally
    Course.Free
  end;

  Result := caNone;
end;

function CmdGetDate(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: getDate var

  if (Length(Params) = 2) then
    Params[0].Value := XFormatDateTime(Params[1].Value, XNow)
  else
    Params[0].Value := XDateToStr(XNow);

  Result := caNone;
end;

function CmdGetDirList(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  SearchRec : TSearchRec;
  Mask : String;
  List : TStringList;
begin
  // CMD: getDirList varArray <path> <FileMask>

  // MB - Added path option
  if (Length(Params) = 1) then
    SetCurrentDir(ResolvePath('.'))
  else
    // EP - Need to make sure Dir doesn't contain "..", so only subdirs can be enumerated
    SetCurrentDir(ResolvePath(Params[1].Value));

  if (Length(Params) = 2) then
    Mask := '*'
  else
  //'mom'#$D'.'#$D
    Mask := StringReplace(Params[2].Value, #$D, '*',
                          [rfReplaceAll, rfIgnoreCase]);


  List := TStringList.Create;
  try
    if TWXFiles.FindFirst(Mask, faDirectory, SearchRec) = 0 then begin // and not faDirectory
      repeat
        if (SearchRec.Attr and faDirectory) = faDirectory then
          if (SearchRec.Name <> '.') and (SearchRec.Name <> '..') then
            List.Add(SearchRec.Name);
      until TWXFiles.FindNext(SearchRec) <> 0;
      TWXFiles.FindClose(SearchRec);
    end;
    TVarParam(Params[0]).SetArrayFromStrings(List);
    Params[0].Value := IntToStr(List.Count);
  finally
    List.Free;
  end;
  Result := caNone;
end;

function CmdGetDistance(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Course   : TList;
  FromSect,
  ToSect   : Integer;
begin
  // CMD: getDistance var <fromSector> <toSector>

  ConvertToNumber(Params[1].Value, FromSect);
  ConvertToNumber(Params[2].Value, ToSect);

  CheckSector(FromSect);
  CheckSector(ToSect);

  Course := TWXDatabase.PlotWarpCourse(FromSect, ToSect);

  try
    Params[0].Value := IntToStr(Course.Count - 1);
  finally
    Course.Free;
  end;

  Result := caNone;
end;

function CmdGetFileList(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  SearchRec : TSearchRec;
  Mask : String;
  List : TStringList;
begin
  // CMD: getFileList varArray <FileMask>

  if (Length(Params) = 1) then
    Mask := '*'
  else begin
    Mask := Params[1].Value;
    Replace(Mask, #13, #42);
  end;
  List := TStringList.Create;
  try
    if TWXFiles.FindFirst(Mask, faAnyFile and not faDirectory, SearchRec) = 0 then begin // and not faDirectory
      repeat
        List.Add(SearchRec.Name);
      until TWXFiles.FindNext(SearchRec) <> 0;
      TWXFiles.FindClose(SearchRec);
    end;
    TVarParam(Params[0]).SetArrayFromStrings(List);
    Params[0].Value := IntToStr(List.Count);
  finally
    List.Free;
  end;
  Result := caNone;
end;

function CmdGetInput(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: getInput var <prompt>

  if TraceOn then
    TraceScriptRec(TScript(Script), 'script.input_open', ['kind', 'getInput', 'var', TVarParam(Params[0]).Name,
      'prompt', Params[1].Value]);
  TWXServer.Broadcast(endl + ANSI_15 + Params[1].Value + endl);
  TScript(Script).Locked := TRUE;
  TWXMenu.BeginScriptInput(TScript(Script), TVarParam(Params[0]), FALSE);
  Result := caPause;
end;

function CmdGetLength(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: getLength <text> var

  Params[1].Value := IntToStr(Length(Params[0].Value));
  Result := caNone;
end;

function CmdGetMenuValue(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: getMenuValue <menuName> var

  try
    Params[1].Value := TWXMenu.GetMenuByName(UpperCase(Params[0].Value)).Value;
  except
    on E : Exception do
      raise EScriptError.Create(E.Message);
  end;

  Result := caNone;
end;

function CmdGetNearestWarps(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  StartSect : Integer;
  StrList : TStringList;
  CourseList : TList;
begin
  // CMD: getNearestWarps <ArrayName> <StartingSector>
  ConvertToNumber(Params[1].Value, StartSect);
  CheckSector(StartSect);
  CourseList := TWXDatabase.PlotWarpCourse(StartSect, 0);
  try
    StrList := TWXDatabase.QueArrayToStringList;
    try
      Params[0].Value := IntToStr(StrList.Count);
      if (StrList.Count > 0) then begin
        TVarParam(Params[0]).SetArrayFromStrings(StrList);
      end;
    finally
      StrList.Free;
    end;
  finally
    CourseList.Free;
  end;
  Result := caNone;
end;

function CmdGetOutText(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: getOutText var

  Params[0].Value := TScript(Script).OutText;
  Result := caNone;
end;

function CmdGetRnd(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  RndMin,
  RndMax : Integer;
begin
  // CMD: getRnd var <lowestValue> <highestValue>

  ConvertToNumber(Params[1].Value, RndMin);
  ConvertToNumber(Params[2].Value, RndMax);
  Params[0].Value := IntToStr(Trunc(Random(RndMax + 1 - RndMin) + RndMin));
  Result := caNone;
end;

function CmdGetScriptVersion(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
type
  ShortHdr = packed record // TScriptFileHeader's first 14 bytes, {$A8} padding written out
    ProgramName : string[10];
    Pad11       : Byte;
    Version     : Word;
  end;
  // ---- persisted layout asserts (docs/file-formats.md): compile fails on any drift ----
type
  PLayoutShortHdr = ^ShortHdr;
const
  LayoutOfs_ShortHdr_ProgramName = PtrUInt(@PLayoutShortHdr(nil)^.ProgramName);
  LayoutOfs_ShortHdr_Version = PtrUInt(@PLayoutShortHdr(nil)^.Version);
{$IF SizeOf(ShortHdr) <> 14}{$ERROR layout: SizeOf(ShortHdr) <> 14}{$ENDIF}
{$IF LayoutOfs_ShortHdr_ProgramName <> 0}{$ERROR layout: ShortHdr.ProgramName offset <> 0}{$ENDIF}
{$IF LayoutOfs_ShortHdr_Version <> 12}{$ERROR layout: ShortHdr.Version offset <> 12}{$ENDIF}
var
  F : File;
  Hdr : ShortHdr;
begin
  // CMD: getScriptVersion <fileName> var
  if not (TWXFiles.FileExists(Params[0].Value)) then
  begin
    raise EScriptError.Create('File ''' + Params[0].Value + ''' not found');
    Exit;
  end
  else
  begin
    AssignFile(F, ResolvePath(Params[0].Value));
    Reset(F, 1);

    BlockRead(F, Hdr, SizeOf(Hdr));
    if (Hdr.ProgramName <> 'TWX SCRIPT') then begin
      CloseFile(F);
      raise EScriptError.Create('File is not a compiled TWX script');
      Exit;
    end;

    Params[1].Value := IntToStr(Hdr.Version);
    CloseFile(F);
  end;

  Result := caNone;
end;

function CmdGetSector(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I,
  Index   : Integer;
  S       : TSector;
  Items   : TList;
  VarName : string;
begin
  // CMD: getSector <index> var

  ConvertToNumber(Params[0].Value, Index);

  // MB - Ignore invalid call with index of zero
  if (index = 0) then begin
    Result := caNone;
    exit
  end;

  CheckSector(Index);

  S := TWXDatabase.LoadSector(Index);
  VarName := TVarParam(Params[1]).Name;
  Result := caNone;

  with (Script as TScript) do
  begin
    if (S.Explored = etNo) then
      SetVariable(VarName + '.EXPLORED', 'NO', '')
    else if (S.Explored = etCalc) then
      SetVariable(VarName + '.EXPLORED', 'CALC', '')
    else if (S.Explored = etDensity) then
      SetVariable(VarName + '.EXPLORED', 'DENSITY', '')
    else if (S.Explored = etHolo) then
      SetVariable(VarName + '.EXPLORED', 'YES', '');

    SetVariable(VarName + '.INDEX', IntToStr(Index), '');
    SetVariable(VarName + '.BEACON', S.Beacon, '');
    SetVariable(VarName + '.CONSTELLATION', S.Constellation, '');
    SetVariable(VarName + '.ARMIDMINES.QUANTITY', IntToStr(S.Mines_Armid.Quantity), '');
    SetVariable(VarName + '.LIMPETMINES.QUANTITY', IntToStr(S.Mines_Limpet.Quantity), '');
    SetVariable(VarName + '.ARMIDMINES.OWNER', S.Mines_Armid.Owner, '');
    SetVariable(VarName + '.LIMPETMINES.OWNER', S.Mines_Limpet.Owner, '');
    SetVariable(VarName + '.FIGS.QUANTITY', IntToStr(S.Figs.Quantity), '');
    SetVariable(VarName + '.FIGS.OWNER', S.Figs.Owner, '');
    SetVariable(VarName + '.WARPS', IntToStr(S.Warps), '');
    SetVariable(VarName + '.DENSITY', IntToStr(S.Density), '');
    SetVariable(VarName + '.NAVHAZ', IntToStr(S.NavHaz), '');

    for I := 1 to 6 do
      SetVariable(VarName + '.WARP', IntToStr(S.Warp[I]), IntToStr(I));

    SetVariable(VarName + '.UPDATED', XDateToStr(S.Update) + ' ' + XTimeToStr(S.Update), '');
    SetVariable(VarName + '.PORT.NAME', S.SPort.Name, '');

    if (S.Figs.FigType = ftToll) then
      SetVariable(VarName + '.FIGS.TYPE', 'TOLL', '')
    else if (S.Figs.FigType = ftDefensive) then
      SetVariable(VarName + '.FIGS.TYPE', 'DEFENSIVE', '')
    else
      SetVariable(VarName + '.FIGS.TYPE', 'OFFENSIVE', '');

    // MB - Added mispelled paramter for backwards compatability
    if (S.Anomaly) then begin
      SetVariable(VarName + '.ANOMALY', 'YES', '');
      SetVariable(VarName + '.ANOMOLY', 'YES', '')
    end
    else begin
      SetVariable(VarName + '.ANOMALY', 'NO', '');
      SetVariable(VarName + '.ANOMOLY', 'NO', '');
    end;

    if (S.SPort.Name = '') then
    begin
      SetVariable(VarName + '.PORT.CLASS', '0', '');
      SetVariable(VarName + '.PORT.EXISTS', '0', '');
    end
    else
    begin
      SetVariable(VarName + '.PORT.CLASS', IntToStr(S.SPort.ClassIndex), '');
      SetVariable(VarName + '.PORT.EXISTS', '1', '');
      SetVariable(VarName + '.PORT.BUILDTIME', IntToStr(S.SPort.BuildTime), '');
      SetVariable(VarName + '.PORT.PERC_ORE', IntToStr(S.SPort.ProductPercent[ptFuelOre]), '');
      SetVariable(VarName + '.PORT.PERC_ORG', IntToStr(S.SPort.ProductPercent[ptOrganics]), '');
      SetVariable(VarName + '.PORT.PERC_EQUIP', IntToStr(S.SPort.ProductPercent[ptEquipment]), '');
      SetVariable(VarName + '.PORT.ORE', IntToStr(S.SPort.ProductAmount[ptFuelOre]), '');
      SetVariable(VarName + '.PORT.ORG', IntToStr(S.SPort.ProductAmount[ptOrganics]), '');
      SetVariable(VarName + '.PORT.EQUIP', IntToStr(S.SPort.ProductAmount[ptEquipment]), '');
      SetVariable(VarName + '.PORT.UPDATED', XDateToStr(S.SPort.Update) + ' ' + XTimeToStr(S.SPort.Update), '');

      if (S.SPort.BuyProduct[ptFuelOre]) then
        SetVariable(VarName + '.PORT.BUY_ORE', 'YES', '')
      else
        SetVariable(VarName + '.PORT.BUY_ORE', 'NO', '');

      if (S.SPort.BuyProduct[ptOrganics]) then
        SetVariable(VarName + '.PORT.BUY_ORG', 'YES', '')
      else
        SetVariable(VarName + '.PORT.BUY_ORG', 'NO', '');

      if (S.SPort.BuyProduct[ptEquipment]) then
        SetVariable(VarName + '.PORT.BUY_EQUIP', 'YES', '')
      else
        SetVariable(VarName + '.PORT.BUY_EQUIP', 'NO', '');
    end;

    // set planet variables
    Items := TWXDatabase.GetSectorItems(itPlanet, S);
    SetVariable(VarName + '.PLANETS', IntToStr(Items.Count), '');
    I := 0;

    while (Items.Count > 0) do
    begin
      Inc(I);
      SetVariable(VarName + '.PLANET', TPlanet(Items[0]^).Name, IntToStr(I));
      FreeMem(Items[0]);
      Items.Delete(0);
    end;

    Items.Free;

    // set trader variables
    Items := TWXDatabase.GetSectorItems(itTrader, S);
    SetVariable(VarName + '.TRADERS', IntToStr(Items.Count), '');
    I := 0;

    while (Items.Count > 0) do
    begin
      Inc(I);
      SetVariable(VarName + '.TRADER.NAME', TTrader(Items[0]^).Name, IntToStr(I));
      SetVariable(VarName + '.TRADER.SHIP', TTrader(Items[0]^).ShipType, IntToStr(I));
      SetVariable(VarName + '.TRADER.SHIPNAME', TTrader(Items[0]^).ShipName, IntToStr(I));
      SetVariable(VarName + '.TRADER.FIGS', IntToStr(TTrader(Items[0]^).Figs), IntToStr(I));
      FreeMem(Items.Items[0]);
      Items.Delete(0);
    end;

    Items.Free;

    // set ship variables
    Items := TWXDatabase.GetSectorItems(itShip, S);
    SetVariable(VarName + '.SHIPS', IntToStr(Items.Count), '');
    I := 0;

    while (Items.Count > 0) do
    begin
      Inc(I);
      SetVariable(VarName + '.SHIP.NAME', TShip(Items[0]^).Name, IntToStr(I));
      SetVariable(VarName + '.SHIP.SHIP', TShip(Items[0]^).ShipType, IntToStr(I));
      SetVariable(VarName + '.SHIP.OWNER', TShip(Items[0]^).Owner, IntToStr(I));
      SetVariable(VarName + '.SHIP.FIGS', IntToStr(TTrader(Items[0]^).Figs), IntToStr(I));
      FreeMem(Items.Items[0]);
      Items.Delete(0);
    end;

    Items.Free;

    // set backdoors
    if (S.Explored <> etNo) then
    begin
      Items := TWXDatabase.GetBackDoors(S, Index);
      I := 0;

      while (Items.Count > 0) do
      begin
        Inc(I);
        SetVariable(VarName + '.BACKDOOR', IntToStr(Word(Items[0]^)), IntToStr(I));
        FreeMem(Items[0]);
        Items.Delete(0);
      end;

      Items.Free;
    end;
  end;
end;


function CmdSetSystemVar(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
//  I,
  Index    : Integer;
  S        : TSector;
//  Items    : TList;
  VarName,
  Value    : string;
  DecValue : Integer;
  //Warp     : TStringList;
  Head     : TDataHeader;
begin
  // CMD: setSector <index> var vaule
  //      e.e. setSector 2 backdoor 5500

  //Warp := TStringList.Create();


  VarName := Uppercase(stringreplace(Params[0].Value, '!', '',
             [rfReplaceAll, rfIgnoreCase]));

  if (pos('SECTOR.', VarName) <> 1) and (pos('PORT.', VarName) <> 1) then
  begin
    Value := Params[1].Value;
    DecValue := StrToIntDef(Params[1].Value,0);

    Head := TWXDatabase.DBHeader;

    if VarName = 'ALPHACENTAURI' then
      Head.AlphaCentauri := DecValue
    else if VarName = 'RYLOS' then
      Head.Rylos := DecValue
    else if VarName = 'STARDOCK' then
      Head.StarDock := DecValue
    else if VarName = 'ADDRESS' then
      Head.Address := Value
    else if VarName = 'SERVERPORT' then
      Head.ServerPort := DecValue
    else if VarName = 'LISTENPORT' then
      Head.ListenPort := DecValue
    else if VarName = 'USERLOGIN' then
      if DecValue = 1 then
        Head.UseRLogin := True
      else
        Head.UseRLogin := False
    else if VarName = 'USELOGIN' then
      if DecValue = 1 then
        Head.UseLogin := True
      else
        Head.UseLogin := False
    else if VarName = 'LOGINSCRIPT' then
        Head.LoginScript := Value
    else if VarName = 'LOGINNAME' then
      Head.LOGINNAME := Value
    else if VarName = 'PASSWORD' then
      Head.PASSWORD := Value
    else if VarName = 'GAME' then
      Head.Game := Value[1];



    TWXDatabase.DBHeader := Head;
    TWXDatabase.WriteHeader;

  end
  else
  begin
    VarName := stringreplace(VarName, 'Sector.', '',
                [rfReplaceAll, rfIgnoreCase]);
    VarName := stringreplace(VarName, 'Port.', '',
                [rfReplaceAll, rfIgnoreCase]);
    Value := Params[2].Value;
    DecValue := StrToIntDef(Params[2].Value,0);

    ConvertToNumber(Params[1].Value, Index);

    // Ignore invalid call with index of zero
    if (index = 0) then begin
      Result := caNone;
      exit
    end;

    CheckSector(Index);

    S := TWXDatabase.LoadSector(Index);

    if VarName = 'EXPLORED' then
    begin
      if UpperCase(Value) = 'NO' then
        S.Explored := etNo
      else if UpperCase(Value) = 'CALC' then
        S.Explored := etCalc
      else if UpperCase(Value) = 'DENSITY' then
        S.Explored := etDensity
      else if UpperCase(Value) = 'YES' then
        S.Explored := etHolo
    end
    else if VarName = 'WARPS' then
    begin
      S.Warp[DecValue] := StrToIntDef(Params[3].Value,0);
    end
    else if VarName = 'BEACON' then
      S.Beacon := Value
    else if VarName = 'CONSTELLATION' then
      S.Constellation := Value
    else if VarName = 'MINES.QUANTITY' then
      S.Mines_Armid.Quantity := DecValue
    else if VarName = 'LIMPETS.QUANTITY' then
      S.Mines_Limpet.Quantity := DecValue
    else if VarName = 'MINES.OWNER' then
      S.Mines_Armid.Owner := Value
    else if VarName = 'LIMPETS.OWNER' then
      S.Mines_Limpet.Owner := Value
    else if VarName = 'FIGS.QUANTITY' then
      S.Figs.Quantity := DecValue
    else if VarName = 'FIGS.OWNER' then
      S.Figs.Owner := Value
    else if VarName = 'FIGS.TYPE' then
    begin
      if UpperCase(Value) = 'TOLL' then
        S.Figs.FigType := ftToll
      else if UpperCase(Value) = 'DEFENSIVE' then
        S.Figs.FigType := ftDefensive
      else if UpperCase(Value) = 'OFFENSIVE' then
        S.Figs.FigType := ftOffensive
    end
    else if VarName = 'DENSITY' then
      S.Density := DecValue
    else if VarName = 'NAVHAZ' then
      S.NavHaz := DecValue
    else if VarName = 'ANOMALY' then
      if (UpperCase(Value) = 'YES') or (UpperCase(Value) = 'TRUE') or (DecValue = 1) then
        S.Anomaly := True
      else
        S.Anomaly := False
    else if VarName = 'NAME' then //PORT.Name
    begin
      S.SPort.Name := Value;
      if (S.SPort.Name = '') then
      begin
        S.SPort.ClassIndex := 0;
        //S.SPort.Exists := 0;
      end
    end
    else if VarName = 'CLASS' then
    begin
      S.SPort.ClassIndex := DecValue;
      S.SPort.BuyProduct[ptFuelOre] := False;
      S.SPort.BuyProduct[ptOrganics] := False;
      S.SPort.BuyProduct[ptEquipment] := False;
      if DecValue = 1 then // BBS
      begin
        S.SPort.BuyProduct[ptFuelOre] := True;
        S.SPort.BuyProduct[ptOrganics] := True;
      end
      else if DecValue = 2 then // BSB
      begin
        S.SPort.BuyProduct[ptFuelOre] := True;
        S.SPort.BuyProduct[ptEquipment] := True;
      end
      else if DecValue = 3 then // SBB
      begin
        S.SPort.BuyProduct[ptOrganics] := True;
        S.SPort.BuyProduct[ptEquipment] := True;
      end
      else if DecValue = 4 then // SSB
        S.SPort.BuyProduct[ptEquipment] := True

      else if DecValue = 5 then // SBS
        S.SPort.BuyProduct[ptOrganics] := True

      else if DecValue = 6 then // BSS
        S.SPort.BuyProduct[ptFuelOre] := True

      else if (DecValue = 8) or (DecValue = 9) then // BBB
      begin
        S.SPort.BuyProduct[ptFuelOre] := True;
        S.SPort.BuyProduct[ptOrganics] := True;
        S.SPort.BuyProduct[ptEquipment] := True;
      end
    end
    else if VarName = 'BUILDTIME' then
      S.SPort.BuildTime := DecValue
    else if VarName = 'PERC_ORE' then
      S.SPort.ProductPercent[ptFuelOre] := DecValue
    else if VarName = 'PERC_ORG' then
      S.SPort.ProductPercent[ptOrganics] := DecValue
    else if VarName = 'PERC_EQU' then
      S.SPort.ProductPercent[ptEquipment] := DecValue
    else if VarName = 'ORE' then
      S.SPort.ProductAmount[ptFuelOre] := DecValue
    else if VarName = 'ORG' then
      S.SPort.ProductAmount[ptOrganics] := DecValue
    else if VarName = 'EQU' then
      S.SPort.ProductAmount[ptEquipment] := DecValue
    else if VarName = 'BUY_ORE' then
      if (UpperCase(Value) = 'YES') or (UpperCase(Value) = 'TRUE') or (DecValue = 1) then
        S.SPort.BuyProduct[ptFuelOre] := True
      else
        S.SPort.BuyProduct[ptFuelOre] := False
    else if VarName = 'BUY_ORG' then
      if (UpperCase(Value) = 'YES') or (UpperCase(Value) = 'TRUE') or (DecValue = 1) then
        S.SPort.BuyProduct[ptOrganics] := True
      else
        S.SPort.BuyProduct[ptOrganics] := False
    else if VarName = 'BUY_EQU' then
      if (UpperCase(Value) = 'YES') or (UpperCase(Value) = 'TRUE') or (DecValue = 1) then
        S.SPort.BuyProduct[ptEquipment] := True
      else
        S.SPort.BuyProduct[ptEquipment] := False
    else if VarName = 'UPDATED' then
      if (pos('PORT.', UpperCase(Params[0].Value)) > 0) then
        S.SPort.Update := XStrToDateTime(Value)
      else
        S.Update := XStrToDateTime(Value);

      //TWXDatabase.SaveSector(S, FCurrentSectorIndex, FShipList, FTraderList, FPlanetList);
      TWXDatabase.SaveSector(S, index, nil, nil, nil);
  end;
  Result := caNone;
end;



function CmdGetSectorParameter(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Index: Integer;
begin
  // CMD: getSectorParameter <sectorIndex> <parameterName> var

  ConvertToNumber(Params[0].Value, Index);

  // MB - Ignore invalid call with index of zero
  if (index = 0) then begin
    Result := caNone;
    exit
  end;

  CheckSector(Index);

  if (Length(Params[1].Value) > 10) then
  begin
     TWXServer.Broadcast('SCSectorParameterError:' + IntToStr(Length(Params[1].Value)) + ':' + Params[1].Value);
     raise EScriptError.Create(SCSectorParameterError);
  end;

  try
    Params[2].Value := TWXDatabase.GetSectorVar(Index, Params[1].Value);
  except
    if ((index = 2) and (Params[1].Value = 'FIG_COUNT')) then begin
      Result := caNone;
      exit
    end
    else begin
      TWXServer.Broadcast('SCSectorParameterDatabaseError:' + Params[1].Value + ':' + Params[2].Value);
      raise EScriptError.Create(SCSectorParameterError);
    end;
  end;

  if (Length(Params[2].Value) > 40) then
  begin
    TWXServer.Broadcast('SCSectorParameterValueError:' + IntToStr(Length(Params[2].Value)) + ':' + Params[2].Value);
    raise EScriptError.Create(SCSectorParameterValueError);
  end;

  Result := caNone;
end;

function CmdGetText(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  S,
  Line,
  StartStr,
  EndStr   : string;
  StartPos,
  EndPos   : Integer;
begin
  // CMD: getText <line> var <startValue> <endValue>
  if (Length(Params) = 3) then
  begin
    Line := TWXExtractor.CurrentLine;
    StartStr := Params[1].Value;
    EndStr := Params[2].Value;

    if (StartStr = '') then
      StartPos := 1
    else
      StartPos := Pos(StartStr, Line);

    if (StartPos = 0) then
    begin
      Params[0].Value := '';
      Result := caNone;
      Exit;
    end;

    Inc(StartPos, Length(StartStr));
    Line := Copy(Line, StartPos, Length(Line) - StartPos + 1);

    if (EndStr = '') then
      EndPos := Length(Line) + 1
    else
      EndPos := Pos(EndStr, Line);

    if (EndPos > 0) then
    begin
      S := Copy(Line, 1, EndPos - 1);
      Params[0].Value := S;
    end
    else
      Params[0].Value := '';

  end
  else
  begin
    Line := Params[0].Value;
    StartStr := Params[2].Value;
    EndStr := Params[3].Value;

    if (StartStr = '') then
      StartPos := 1
    else
      StartPos := Pos(StartStr, Line);

    if (StartPos = 0) then
    begin
      Params[1].Value := '';
      Result := caNone;
      Exit;
    end;

    Inc(StartPos, Length(StartStr));
    Line := Copy(Line, StartPos, Length(Line) - StartPos + 1);

    if (EndStr = '') then
      EndPos := Length(Line) + 1
    else
      EndPos := Pos(EndStr, Line);

    if (EndPos > 0) then
    begin
      S := Copy(Line, 1, EndPos - 1);
      Params[1].Value := S;
    end
    else
      Params[1].Value := '';

  end;
  Result := caNone;
end;

function CmdGetTime(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: getTime var [<format>]

  if (Length(Params) = 2) then
    Params[0].Value := XFormatDateTime(Params[1].Value, XNow)
  else
    Params[0].Value := XTimeToStr(XNow);

  Result := caNone;
end;

function CmdGetTimer(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  Params[0].Value := IntToStr(Utility.rdtsc);
  {
  Params[0].Value := IntToStr(Utility.rdtsc);
  Params[0].IsNumeric := FALSE; // EP - I could've done a float->str conversion, but we'll wait till we use it
  }
  Result := caNone;
end;

function CmdGetWord(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
begin
  // CMD: getWord <line> var <index> <default>

  if (Length(Params) = 2) then
  begin
    ConvertToNumber(Params[1].Value, I);
    Params[0].Value := GetParameter(TWXExtractor.CurrentLine, I);

    if (Params[0].Value = '') then
      Params[0].Value := '0';
  end
  else
  begin
    ConvertToNumber(Params[2].Value, I);
    Params[1].Value := GetParameter(Params[0].Value, I);

    if (Params[1].Value = '') then
    begin
      if (Length(Params) > 3) then
        Params[1].Value := Params[3].Value
      else
        Params[1].Value := '0';
    end;
  end;

  Result := caNone;
end;

function CmdGetWordCount(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I, WordCount : Integer;
  Line : String;
  Last : Char;
begin
  // CMD: getWordCount <text> storageVar
  // EP: Ideally add CmdTextToArray command to speed up line parsing.

  WordCount := 0;
  Last := ' ';

  if (Length(Params) = 1) then
  begin
    Line := TWXExtractor.CurrentLine;
    for I := 1 to length(Line) do
    begin
      if (Line[I] <> ' ') and (Line[I] <> #9) then // If it isn't white space
        if (Last = ' ') or (Last = #9) then        // but previously was
          Inc(WordCount);                          // then it's a new word

      Last := Line[I];
    end;
    Params[0].Value := IntToStr(WordCount);
  end
  else
  begin
    Line := Params[0].Value;
    for I := 1 to length(Line) do
    begin
      if (Line[I] <> ' ') and (Line[I] <> #9) then // If it isn't white space
        if (Last = ' ') or (Last = #9) then        // but previously was
          Inc(WordCount);                          // then it's a new word

      Last := Line[I];
    end;
    Params[1].Value := IntToStr(WordCount);
  end;

  Result := caNone;
end;

function CmdGetWordPos(Script :TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: getWordPos <text> storageVar <subString>

  if (Length(Params) = 2) then
    Params[0].Value := IntToStr(Pos(Params[1].Value, TWXExtractor.CurrentLine))
  else
    Params[1].Value := IntToStr(Pos(Params[2].Value, Params[0].Value));
  Result := caNone;
end;

function CmdGetWords(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I, Word, Skip : Integer;
  Strings : TStringList;
begin
  Word := 0;
  Strings := TStringList.Create;
  try
    // MB - using param1 instead of currentline
    //Split(TWXExtractor.CurrentLine, Strings, ' ');
    Split (Params[0].Value, Strings, ' ');

    for I := 1 to length(Params) - 1 do
    begin
      if (uppercase(copy(Params[I].Value,1,5)) = 'SKIP:') then
        Word := Word + StrToIntDef(copy(Params[I].Value, 6), 0)
      else
      begin
        Params[I].Value := Strings[Word];
        Inc(Word);
      end;
    end;

  finally
    Strings.Free;
  end;

  Result := caNone;
end;

function CmdGoto(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: goto <label>

  TScript(Script).GotoLabel(Params[0].Value);
  Result := caNone;
end;

function CmdGosub(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: gosub <label>

  TScript(Script).Gosub(Params[0].Value);
  Result := caNone;
end;

function CmdHalt(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: halt

  Result := caStop;
end;

function CmdIsEqual(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Bool: Boolean;
  F1, F2 : TX80; // port: operands read left to right, as Delphi does
begin
  // CMD: isEqual var <value1> <value2>
  // var = 1 if <value1> = <value2> else var = 0

  // MB - Only do a numeric comparision if both arguments are numeric
  if SetPrecision <> 0 then
  begin
    try
      // The difference must be within MaxFloatVariance to be considered equal
      F1 := Params[1].DecValue;
      F2 := Params[2].DecValue;
      Bool := XAbs(F1 - F2) <= MaxFloatVariance;
      Params[0].SetBool(Bool);
    except on E: EScriptError do
      // Float comparison failed,
      Params[0].SetBool(AnsiSameStr(Params[1].Value, Params[2].Value));
    end;
  end
  else
    Params[0].SetBool(AnsiSameStr(Params[1].Value, Params[2].Value));


  Result := caNone;
end;

function CmdIsGreater(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Bool : Boolean;
  F1, F2 : TX80; // port: operands read left to right, as Delphi does
begin
  // CMD: isGreater var <value1> <value2>
  // var = 1 if <value1> > <value2> else var = 0

  F1 := Params[1].DecValue;
  F2 := Params[2].DecValue;
  Bool := ((F1 - MaxFloatVariance) > F2);
  Params[0].SetBool(Bool);

  Result := caNone;
end;

function CmdIsGreaterEqual(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Bool : Boolean;
  F1, F2 : TX80; // port: operands read left to right, as Delphi does
begin
  // CMD: isGreaterEqual var <value1> <value2>
  // var = 1 if <value1> >= <value2> else var = 0

  F1 := Params[1].DecValue;
  F2 := Params[2].DecValue;
  Bool := ((F1 - MaxFloatVariance) >= F2)
    or (XAbs(F1 - F2) <= MaxFloatVariance);
  Params[0].SetBool(Bool);

  Result := caNone;
end;

function CmdIsLesser(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Bool : Boolean;
  F1, F2 : TX80; // port: operands read left to right, as Delphi does
begin
  // CMD: isLesser var <value1> <value2>
  // var = 1 if <value1> < <value2> else var = 0

  F1 := Params[1].DecValue;
  F2 := Params[2].DecValue;
  Bool := ((F1 + MaxFloatVariance) < F2);
  Params[0].SetBool(Bool);

  Result := caNone;
end;

function CmdIsLesserEqual(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Bool : Boolean;
  F1, F2 : TX80; // port: operands read left to right, as Delphi does
begin
  // CMD: isLesserEqual var <value1> <value2>
  // var = 1 if <value1> <= <value2> else var = 0

  // .01 <= .0099, and MaxVariance = .005 (Precision = 2), these should evaluate equal
  //Bool := (Params[1].DecValue - Params[2].DecValue) <= MaxFloatVariance;
  F1 := Params[1].DecValue;
  F2 := Params[2].DecValue;
  Bool := ((F1 + MaxFloatVariance) <= F2)
    or (XAbs(F1 - F2) <= MaxFloatVariance);
  Params[0].SetBool(Bool);

  Result := caNone;
end;

function CmdIsNotEqual(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Bool : Boolean;
  F1, F2 : TX80; // port: operands read left to right, as Delphi does
begin
  // CMD: isNotEqual var <value1> <value2>
  // var = 1 if <value1> <> <value2> else var = 0

  try
    F1 := Params[1].DecValue;
    F2 := Params[2].DecValue;
    Bool := XAbs(F1 - F2) > MaxFloatVariance;
    Params[0].SetBool(Bool);
  except on E: EScriptError do
    // Float comparison failed, try string comparison
    Params[0].SetBool(AnsiSameStr(Params[1].Value, Params[2].Value) = false);
  end;

  Result := caNone;
end;

function CmdIsNumber(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
{$HINTS OFF} // Disable 'Value assigned to F is never used'
var
  F : TX80;
begin
  try
    F := Params[1].DecValue;
    Params[0].DecValue := 1;
  except on E: Exception do
    Params[0].DecValue := 0;
  end;

  Result := caNone;
end;
{$HINTS ON}

function CmdKillAllTriggers(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: killAllTriggers

  TScript(Script).KillAllTriggers;
  Result := caNone;
end;

function CmdKillTrigger(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
VAR
  I : Integer;
begin
  // CMD: killTrigger <name>
  for I := 0 to Length(Params) - 1 do
    TScript(Script).KillTrigger(Params[I].Value);

  Result := caNone;
end;

function CmdKillWindow(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Window : TScriptWindow;
begin
  // CMD: killWindow <windowName>

  Window := TScript(Script).FindWindow(Params[0].Value);
  TScript(Script).RemoveWindow(Window);
  Window.Free;

  Result := caNone;
end;

function CmdListActiveScripts(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  Scripts : TStringList;
begin
  // CMD: listActiveScripts <ArrayName>
  Scripts := TStringList.Create;
  try
    for I := 0 to TWXInterpreter.Count - 1 do begin
      Scripts.Add(TWXInterpreter.Scripts[I].ScriptName);
      TVarParam(Params[0]).SetArrayFromStrings(Scripts);
      Params[0].Value := IntToStr(Scripts.Count);
    end;
  finally
    Scripts.Free;
  end;
  Result := caNone;
end;

function CmdListAvoids(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Avoids : TList;
begin
  // CMD: listAvoids <ArrayName>
  Avoids := TWXDatabase.VoidList;
  try
    TVarParam(Params[0]).SetArrayFromList(Avoids);
    Params[0].Value := IntToStr(Avoids.Count);
  finally
    Avoids.Free;
  end;
  Result := caNone;
end;                                                

function CmdListSectorParameters(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  ParamList : TStringList;
begin
  // CMD: listSectorParameters <SectorIndex> <ArrayName>
  ConvertToNumber(Params[0].Value, I);
  ParamList := TWXDatabase.ListSectorVars(I);
  try
    TVarParam(Params[1]).SetArrayFromStrings(ParamList);
    Params[1].Value := IntToStr(ParamList.Count);
  finally
    ParamList.Free;
  end;
  Result := caNone;
end;

function CmdLoad(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
begin
  // CMD: load <scriptName>
  TWXGUI.CmdLine := '';

  for I := 0 to Length(Params) - 1 do
    TWXGUI.CmdLine := TWXGUI.CmdLine + Params[I].Value + ' ';

  TWXGUI.CmdLine := Trim(TWXGUI.CmdLine);


  TWXInterpreter.Load(FetchScript(Params[0].Value, FALSE), TRUE);

  // MB - if the script ending is switchbot, then kill parent.
  if Pos('switchbot', LowerCase(Params[0].Value)) > 0 then
    Result := caStop
  else
    Result := caNone;
end;


{ port: array globals (owner decision 2026-11-29, a deliberate deviation from the original).
  The original's saveGlobal kept REFERENCES to the saving variable's element objects and loadGlobal
  handed the global's list itself to the loading variable, so the elements and the list were freed
  by several owners (the script stops with an empty "Unknown script run-time error", then the
  program degrades: tests/traps/oracle-terminal/h_globarr.term). Here every owner has its own copy:
  - saveGlobal stores a deep copy of the variable's elements (name, value, static size, and their
    elements, at any depth; dynamic and sparse elements as they exist); saving again replaces the
    stored copy. Changing the variable afterwards does not change the global.
  - loadGlobal sets the value and the static size as before (the scalar path is unchanged); when
    the global has elements, the variable's existing elements are freed and replaced by a new deep
    copy (the original's list replacement, without the sharing). A global without elements (a
    scalar) leaves the variable's elements as they are, as in the original. Every script that
    loads a global gets its own independent copy.
  - clearGlobals and program exit free each stored copy once (TGlobalVarItem.Destroy); a script's
    variables free their own copies when the script ends.
  Expectations: tests/traps/port-defined/ (tests/traps/README.md). }
procedure FreeVarElements(List : TList);
var
  I : Integer;
begin
  for I := List.Count - 1 downto 0 do
    TObject(List[I]).Free;
  List.Clear;
end;

procedure CopyVarElements(Source, Dest : TList);
var
  I : Integer;
  Src, Copy : TVarParam;
begin
  for I := 0 to Source.Count - 1 do
  begin
    Src := TVarParam(Source[I]);
    Copy := TVarParam.Create;
    Copy.Name := Src.Name;
    Copy.Value := Src.Value;
    Copy.ArraySize := Src.ArraySize;
    CopyVarElements(Src.ArrayData, Copy.ArrayData);
    Dest.Add(Copy);
  end;
end;

function CmdLoadGlobal(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
begin
  // Search for an existing item and return value
  for I := 0 to TWXGlobalVars.Count - 1 do
  begin
    if TGlobalVarItem(TWXGlobalVars[I]).Name = TVarParam(Params[0]).Name then
    begin
      Params[0].Value := TGlobalVarItem(TWXGlobalVars[I]).Value;
      TVarParam(Params[0]).ArraySize := TGlobalVarItem(TWXGlobalVars[I]).ArraySize;
      if TGlobalVarItem(TWXGlobalVars[I]).ArrayData.count > 0 then
      begin
        // port: a copy of the elements, not the global's own list (see above)
        FreeVarElements(TVarParam(Params[0]).ArrayData);
        CopyVarElements(TGlobalVarItem(TWXGlobalVars[I]).ArrayData, TVarParam(Params[0]).ArrayData);
      end;
    end;
  end;

  Result := caNone;
end;

function CmdListGlobals(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  VarNames, Values : TStringList;
begin
  // MB - Create List of Globals
  VarNames:= TStringList.Create;
  Values:= TStringList.Create;

  try
    for I := 0 to TWXGlobalVars.Count - 1 do
    begin
      VarNames.add(TGlobalVarItem(TWXGlobalVars[I]).Name);
      Values.add(TGlobalVarItem(TWXGlobalVars[I]).Value);
    end;

    Params[0].Value := IntToStr(VarNames.Count);
    TVarParam(Params[0]).SetArrayFromStrings(VarNames);
    Params[1].Value := IntToStr(Values.Count);
    TVarParam(Params[1]).SetArrayFromStrings(Values);
  finally
    VarNames.free;
    Values.Free; // port: the original leaked it
  end;

  Result := caNone;
end;

function CmdLoadVar
(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  INI : TINIFile;
  Globals  : String;
begin
  // CMD: loadVar var

  // MB - Remove insclude file names from stored names -------- Breaks Mombot
//  VarNames:= TStringList.Create;
//  try
//    VarName := StringReplace(TVarParam(Params[0]).Name, '$', '', [rfReplaceAll, rfIgnoreCase]);
//    Split(VarName, VarNames, '~');
//    VarName := VarNames[VarNames.count - 1];
//  finally
//    VarNames.free;
//  end;

  // MB - Storing the following bot params as Globals instead of INI
  Globals := '$COMMAND|$MODE|$USER_COMMAND_LINE|$SILENT_RUNNING|$BOTISDEAF|$SELF_COMMAND'
           + '$BOT~COMMAND|$BOT~MODE|$BOT~USER_COMMAND_LINE'
           + '$BOT~VSILENT_RUNNING|$BOT~BOTISDEAF|$SWITCHBOARD~SELF_COMMAND';
  if (pos(TVarParam(Params[0]).Name, Globals) > 0) or
     (pos('PARM', TVarParam(Params[0]).Name) > 0) then
  begin
//    CmdLoadGlobal(Script, Params);
//    Result := caNone;
//    exit
  end;

  INI := TINIFile.Create(ResolvePath(TScript(Script).ProgramDir + '\' + StripFileExtension(TWXDatabase.DatabaseName) + '.cfg'));
  try
    Params[0].Value := INI.ReadString('Variables', TVarParam(Params[0]).Name, '0');
  finally
    INI.Free;
  end;

  Result := caNone;
end;

function CmdLogging(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: logging <value>

  TWXLog.LogData := (UpperCase(Params[0].Value) = 'ON') or (Params[0].Value = '1');

  Result := caNone;
end;

function CmdLowerCase(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: lowerCase var

  Params[0].Value := LowerCase(Params[0].Value);
  Result := caNone;
end;

function CmdMakeDir(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: MakeDir <directory name>

  if (Copy(Params[0].Value, 0, 3) <> '..\') then
  begin
    CreateDir(ResolvePath(Params[0].Value));
  end;

  Result := caNone;
end;

function CmdMergeText(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: mergeText <value1> <value2> var
  // Concatenate two values and store the result

  if Length(Params) = 3 then
    Params[2].Value := Params[0].Value + Params[1].Value
  else
    Params[0].Value := Params[0].Value + Params[1].Value;

  Result := caNone;
end;

function CmdMultiply(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  F1,
  F2 : TX80;
begin
  // CMD: multiply var <value>
  // multiply a variable by a value

  F1 := Params[0].DecValue;
  F2 := Params[1].DecValue;
  UpdateParam(Params[0], F1 * F2, TScript(Script).DecimalPrecision);
  {
  F1 := ConvertToFloat(Params[0]);
  F2 := ConvertToFloat(Params[1]);
  UpdateParam(Params[0], F1 * F2, TScript(Script).DecimalPrecision);
  }
  Result := caNone;
end;

function CmdOpenMenu(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: openMenu <name> [<pause>]
  // Eg: openMenu TWX_SHOWSPECIALPORT FALSE
  try
    TWXMenu.OpenMenu(UpperCase(Params[0].Value), 0);
  except
    on E : Exception do
      raise EScriptError.Create(E.Message);
  end;

  if (Length(Params) > 1) and (Params[1].Value = '0') then
    Result := caNone
  else
    Result := caPause;
end;

function CmdOr(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  B1,
  B2 : Boolean;
begin
  // CMD: or var <value>

  ConvertToBoolean(Params[0], B1);
  ConvertToBoolean(Params[1], B2);

  Params[0].Value := ConvertBoolToString(B1 or B2);
  Result := caNone;
end;

// padLeft, padRight, center and repeat build their text one piece at a time, as the original does. In the
// original (32-bit Delphi, oracle probes out/probes big and big2, 2026-11-29) a text grown that way to more
// than BIG_TEXT_LIMIT bytes runs out of memory: the script stops with "Unknown script run-time error".
// The port fails the same way at the same length (instead of building a text of up to 2 GB for minutes)
// and builds shorter texts in one allocation, with the same bytes.
const
  BIG_TEXT_LIMIT = 503316480;

procedure CheckTextGrowth(Len: Int64);
begin
  if (Len > BIG_TEXT_LIMIT) then
    raise EOutOfMemory.Create('Out of memory'); // not an EScriptError: "Unknown script run-time error"
end;

// N copies of P (N < 0: none), as N appends of P would leave it
function RepeatText(const P: string; N: Int64): string;
var
  I, L: Int64;
begin
  Result := '';
  L := Length(P);
  if (N <= 0) or (L = 0) then
    Exit;
  CheckTextGrowth(N * L);
  SetLength(Result, N * L);
  if (L = 1) then
    FillChar(Result[1], N, P[1])
  else
    for I := 0 to N - 1 do
      Move(P[1], Result[I * L + 1], L);
end;

function CmdPadLeft(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  N   : Int64;
  Pad : string;
begin
  // CMD: padLeft var <value> <pad>
  // add spaces to the left of a variable

  // for I := Length(Value) to Integer(Trunc(Count - 1)) do Pad := Pad + <pad> (Delphi: low 32 bits)
  N := Int64(Integer(XTrunc(Params[1].DecValue - 1))) - Length(Params[0].Value) + 1;
  if (Length(Params) = 3) then
    Pad := RepeatText(Params[2].Value, N)
  else
    Pad := RepeatText(' ', N);

  Params[0].Value := Pad + Params[0].Value;

  Result := caNone;
end;

function CmdPadRight(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  N   : Int64;
  Pad : string;
begin
  // CMD: padRight var <pad>
  // add spaces to the right of a variable

  // for I := Length(Value) to Integer(Trunc(Count - 1)) do Pad := Pad + <pad> (Delphi: low 32 bits)
  N := Int64(Integer(XTrunc(Params[1].DecValue - 1))) - Length(Params[0].Value) + 1;
  if (Length(Params) = 3) then
    Pad := RepeatText(Params[2].Value, N)
  else
    Pad := RepeatText(' ', N);

  Params[0].Value := Params[0].Value + Pad;

  Result := caNone;
end;

function CmdCenter(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  j, k : Integer;
  Pad, S : string;
begin
  // CMD: Center var <value> <pad>
  // add spaces to the right of a variable

  j :=  Floor((Length(Params[0].Value) + 2) / 2); // port: native is exact here (n / 2)
  k :=  XFloor(Params[1].DecValue / 2);

  // for I := 0 to k - j do Pad := Pad + <pad>
  if (Length(Params) = 3) then
    Pad := RepeatText(Params[2].Value, Int64(k) - j + 1)
  else
    Pad := RepeatText(' ', Int64(k) - j + 1);

  S := Pad + Params[0].Value + Pad;

  if(XFromInt64(Length(S)) < Params[1].DecValue) then
    if(Length(Params) = 3) then
      S := S + Params[2].Value
    else
      S := S + ' ';

  Params[0].Value := S;

  Result := caNone;
end;


function CmdRepeat(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I, C : Integer;
  H : Int64;
  L, R, S : string;
begin
  // CMD: padRight var <value> <pad>
  // add spaces to the right of a variable

  L := '';
  R := '';

  if Length(Params[2].Value) = 1 then
    // for I := 0 to Integer(Trunc(Count - 1)) do S := S + <text> (Delphi: low 32 bits)
    S := RepeatText(Params[2].Value, Int64(Integer(XTrunc(Params[1].DecValue - 1))) + 1)
  else if Length(Params[2].Value) > 1 then
    Begin
      // the loop below, built at once: L takes the text's characters in turn, R is L reversed
      H := Int64(Integer(XTrunc(Params[1].DecValue / 2 - 1))) + 1; // Delphi: low 32 bits
      if (H < 0) then
        H := 0;
      CheckTextGrowth(H);
      SetLength(L, H);
      SetLength(R, H);
      for I := 1 to H do
      begin
        L[I] := Params[2].Value[(I - 1) mod Length(Params[2].Value) + 1];
        R[H - I + 1] := L[I];
      end;
      C := H mod Length(Params[2].Value) + 1;

      if Length(L + R) < XTrunc(Params[1].DecValue) then
        L:= L + Params[2].Value[C];

      S := L + R;
    End
  else
    Begin // an empty text: the original's loop, which reads past it
      C := 1;
      for I := 0 to Integer(XTrunc(Params[1].DecValue / 2 - 1)) do // Delphi: low 32 bits
      Begin
        L := L + Params[2].Value[C];
        R := Params[2].Value[C] + R;

        C := C + 1;
        If (C > Length(Params[2].Value)) then
          c:= 1;
      End;

      if Length(L + R) < XTrunc(Params[1].DecValue) then
        L:= L + Params[2].Value[C];

      S := L + R;
    End;



  Params[0].Value := S;

  Result := caNone;
end;


function CmdPause(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: pause

  Result := caPause;
end;

function CmdProcessIn(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: processIn processType <text>

  if (Params[0].Value = '1') then
  begin
    // process globally for all scripts
    TScript(Script).Controller.TextEvent(Params[1].Value, TRUE);
    TScript(Script).Controller.TextLineEvent(Params[1].Value, TRUE);
  end
  else
  begin
    // process locally only
    TScript(Script).TextEvent(Params[1].Value, TRUE);
    TScript(Script).TextLineEvent(Params[1].Value, TRUE);
  end;

  Result := caNone;
end;

function CmdProcessOut(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: processOut <text>

  if not (TWXInterpreter.TextOutEvent(Params[0].Value, TScript(Script))) then
    TWXClient.Send(Params[0].Value);

  Result := caNone;
end;
{$HINTS OFF}
function CmdRead(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
{ Declared in Unit Var list:
  LastFileRead : String;
  LastFileModified : TFileTime;
  LastFileStrings : TStringArray;
}
  Line,
  FileDate  : Integer;
  LastReadFileData : Int64; // was WIN32_FILE_ATTRIBUTE_DATA; only ftLastWriteTime was used
begin
  // CMD: read <file> storageVar <line>
  if (FileWriteTime(ResolvePath(Params[0].Value), LastReadFileData)) then
  begin
    // If the file name or timestamp has changed, update the constants
    if (Params[0].Value <> LastReadFilename) or (LastReadFileData <> LastReadModTime) then
    begin
      LastReadFilename := Params[0].Value;
      LastReadModTime := LastReadFileData;
      if not Assigned(LastReadStrings) then
        LastReadStrings := TStringList.Create;  // Destroyed in the Unit's Finalize section
      LoadTextFile(LastReadStrings, Params[0].Value);
    end;

    ConvertToNumber(Params[2].Value, Line);
    if (Line > LastReadStrings.Count) then
      Params[1].Value := 'EOF'
    else
      Params[1].Value := LastReadStrings[Line - 1];

  end
  else
    // MB - this should not be a hard crash
    //raise EScriptError.Create('File ''' + Params[0].Value + ''' not found');
    // Retund EOF if file does not exist.
    Params[1].Value := 'EOF';

  Result := caNone;
end;
{$HINTS ON}

function CmdReadToArray(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
// CMD: readToArray <file> <storageArray>
var
  fileData: TStringList;
begin
  fileData := TStringList.Create;

  if not (TWXFiles.FileExists(Params[0].Value)) then
  begin
  // MB - I am not sure why this is coded as a HARD crash and exit
  //  raise EScriptError.Create('File ''' + Params[0].Value + ''' not found');
  //  Exit;
  //
  // Return Empty array if file does not exist.
    try
      Params[1].Value := IntToStr(fileData.Count);
      TVarParam(Params[1]).SetArrayFromStrings(fileData);
    finally
      fileData.Free;
    end;
  end
  else
  begin
    try
      LoadTextFile(fileData, Params[0].Value);
      TVarParam(Params[1]).SetArrayFromStrings(fileData);
      Params[1].Value := IntToStr(fileData.Count);
    finally
      fileData.Free;
    end;
  end;
  Result := caNone;
end;

function CmdRemoveDir(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: RemoveDir <directory name>

  // EP - Safety: Make sure the target is not in a parent directory
  if (Copy(Params[0].Value, 0, 3) <> '..\') then
  begin
    RemoveDir(ResolvePath(Params[0].Value));
  end;

  Result := caNone;
end;

function CmdRename(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: rename <oldfile> <newfile>

  if not (TWXFiles.RenameFile(Params[0].Value, Params[1].Value)) then // MoveFile semantics
    EScriptError.Create('Cannot rename file ''' + Params[0].Value + '''');

  Result := caNone;
end;

function CmdReplaceText(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: replaceText var <oldText> <newText>

  Params[0].Value := StringReplace(Params[0].Value, Params[1].Value, Params[2].Value, [rfReplaceAll]);

  Result := caNone;
end;

function CmdReqRecording(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: reqRecording

  if (TWXDatabase.Recording) then
    Result := caNone
  else
  begin
    TWXServer.ClientMessage('This script requires recording to be enabled');
    Result := caStop;
  end;
end;

function CmdReturn(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: return

  TScript(Script).Return;
  Result := caNone;
end;

function CmdRound(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  F,
  Fraction,
  Point5,
  Factor : TX80;
  Precision : Integer;
  //CW : Word;
begin
  // CMD: round var <precision>

  //CW := Default8087CW;
  XSet8087CW(XDefault8087CW); // was Set8087CW(Default8087CW)

  if (Length(Params) < 2) then begin
    Precision := 0;
    Factor := 1;
  end
  else begin
    Precision := Integer(XTrunc(Params[1].DecValue)); // Delphi: low 32 bits
    Factor := RaiseToPower(10, Precision);
  end;

  F := Params[0].DecValue * Factor;
  //F := Round(F) / Factor;
  Fraction := XFrac(F);
  Point5 := XFromParts(QWord($FFFFFFFFFFFFFE8F), $3FFD); // 0.5 - 1E-17 as Delphi 2007 folded it (twxp.exe)
  // 1E-19
  if (Fraction >= Point5) then
    F := (XInt(F) + 1) / Factor
  else
    F := XInt(F) / Factor;

  UpdateParam(Params[0], F, Precision);

  Result := caNone;
end;

function CmdSaveGlobal(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Found : Boolean;
  I, J, Index, DataIndex : Integer;
//  Indexes : TStringArray;
  Item    : TGlobalVarItem;
  VarName : String;
  Strings : TStringList;
begin
  Found := False;
  Strings := TStringList.Create;

  try
    for I := 0 to Length(Params) - 1 do
    begin
      VarName := TVarParam(Params[I]).Name;
      if Pos('~', VarName) > 0 then
      begin
        Split(VarName, Strings, '~');
        if Strings.Count > 1 then
          VarName := Strings[1];
      end;

      // Search for an existing item and update if found
      for Index := 0 to TWXGlobalVars.Count - 1 do
        if TGlobalVarItem(TWXGlobalVars[Index]).Name = VarName then
        begin
          Found := True;
          break;
        end;


        if Found then
        begin
          // update existing item.
          TGlobalVarItem(TWXGlobalVars[Index]).Value := Params[I].Value;
          TGlobalVarItem(TWXGlobalVars[Index]).ArraySize := TVarParam(Params[I]).ArraySize;
          // port: the stored elements are a deep copy (see CmdLoadGlobal); free the old copy
          FreeVarElements(TGlobalVarItem(TWXGlobalVars[Index]).ArrayData);
          CopyVarElements(TVarParam(Params[I]).ArrayData, TGlobalVarItem(TWXGlobalVars[Index]).ArrayData);

        end
        else
        begin
          // Create a new item.
          Item := TGlobalVarItem.Create(VarName, Params[I].Value);
          Item.ArraySize := TVarParam(Params[I]).ArraySize;
          Item.ArrayData.Clear;
          // port: a deep copy of the elements (see CmdLoadGlobal)
          CopyVarElements(TVarParam(Params[I]).ArrayData, Item.ArrayData);


            //        Item.ArrayData := TVarParam(Params[I]).ArrayData;

          TWXGlobalVars.Add(Item);
        end
      end
  finally
    Strings.Free;
  end;

  Result := caNone;
end;

function CmdClearGlobals(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  i : Integer;
begin
  for I := 0 to TWXGlobalVars.Count - 1 do
    TGlobalVarItem(TWXGlobalVars[I]).Destroy;

  TWXGlobalVars.Clear;

  Result := caNone;
end;

function CmdSaveVar(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  INI : TINIFile;
  Globals : String;
begin
  // CMD: saveVar var

  // MB - Storing the following bot params as Globals instead of INI
  Globals := '$COMMAND|$MODE|$USER_COMMAND_LINE|$SILENT_RUNNING|$BOTISDEAF|$SELF_COMMAND'
           + '$BOT~COMMAND|$BOT~MODE|$BOT~USER_COMMAND_LINE'
           + '$BOT~VSILENT_RUNNING|$BOT~BOTISDEAF|$SWITCHBOARD~SELF_COMMAND';
 // if (pos(TVarParam(Params[0]).Name, Globals) > 0) or
//     (pos('PARM', TVarParam(Params[0]).Name) > 0) then
//  begin
//    CmdSaveGlobal(Script, Params);
//    Result := caNone;
//    exit
//  end;

  // MB - This is a patch for a Mombot 3.1044 / 3.1045 incorrectly storing
  //      $MULTIPLE_PHOTONS as a string instead of bool.
  if (TVarParam(Params[0]).Name = '$MULTIPLE_PHOTONS') then
    if (Params[0].Value = 'True') then
      Params[0].Value := '1'
    else
      Params[0].Value := '0';

  INI := TINIFile.Create(ResolvePath(TScript(Script).ProgramDir + '\' + StripFileExtension(TWXDatabase.DatabaseName) + '.cfg'));

  try
    INI.WriteString('Variables', TVarParam(Params[0]).Name, Params[0].Value);
  finally
    INI.Free;
  end;

  Result := caNone;
end;

function CmdSend(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  SendText : string;
  I        : Integer;
begin
  // CMD: send <values...>

  // string together the parameters and echo to all terms
  for I := 0 to Length(Params) - 1 do
    SendText := SendText + Params[I].Value;

  if TraceOn then
    TraceScriptData(TScript(Script), 'script.send', [], SendText, TRUE);
  TWXClient.Send(SendText);
  Result := caNone;
end;

function CmdSetArray(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I,
  ValInt     : Integer;
  Dimensions : array of Integer;
begin
  // CMD: setArray var <dimensions...>

  SetLength(Dimensions, Length(Params) - 1);

  for I := 1 to Length(Params) - 1 do
  begin
    ConvertToNumber(Params[I].Value, ValInt);
    Dimensions[I - 1] := ValInt;
  end;

  TVarParam(Params[0]).SetArray(Dimensions);
  Result := caNone;
end;

function CmdSetAvoid(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: setAvoid <Sector>
  try
    TWXDatabase.SetVoid(StrToInt(Params[0].Value));
  except
    raise EScriptError.Create('''' + Params[0].Value + ''' is not a Sector number');
  end;
  Result := caNone;
end;

function CmdSetDelayTrigger(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Value : Integer;
begin
  // CMD: setDelayTrigger <name> <label> <tics>

  ConvertToNumber(Params[2].Value, Value);
  TScript(Script).SetDelayTrigger(Params[0].Value, Params[1].Value, Value);
  Result := caNone;
end;

function CmdSetEventTrigger(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Param : string;
begin
  // CMD: setEventTrigger <name> <label> <event> [<parameter>]

  if (Length(Params) < 4) then
    Param := ''
  else
    Param := ExtractFileName(Params[3].Value);
    Param := StringReplace(Param, ExtractFileExt(Param), '', [rfReplaceAll]);

  TScript(Script).SetEventTrigger(Params[0].Value, Params[1].Value, Params[2].Value, Param);
  Result := caNone;
end;

function CmdSetMenuHelp(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: setMenuHelp <menuName> <helpText>

  try
    TWXMenu.GetMenuByName(UpperCase(Params[0].Value)).Help := StringReplace(Params[1].Value, #13, endl, [rfReplaceAll]);
  except
    on E : Exception do
      raise EScriptError.Create(E.Message);
  end;

  Result := caNone;
end;

function CmdSetMenuKey(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  S : string;
begin
  // CMD: setMenuKey <value>

  S := Params[0].Value;
  TWXExtractor.MenuKey := S[1];
  TWXMenu.GetMenuByName('TWX_MENUKEY').Value := TWXExtractor.MenuKey;

  Result := caNone;
end;

function CmdSetMenuValue(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: setMenuValue <menuName> <value>

  try
    TWXMenu.GetMenuByName(UpperCase(Params[0].Value)).Value := Params[1].Value;
  except
    on E : Exception do
      raise EScriptError.Create(E.Message);
  end;

  Result := caNone;
end;

function CmdSetMenuOptions(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  MenuItem : TTWXMenuItem;
begin
  // CMD: setMenuOptions <menuName> <Q> <?> <+>

  try
    MenuItem := TWXMenu.GetMenuByName(UpperCase(Params[0].Value));
  except
    on E : Exception do
      raise EScriptError.Create(E.Message);
  end;

  MenuItem.SetOptions((Params[1].Value = '1'), (Params[2].Value = '1'), (Params[3].Value = '1'));

  Result := caNone;
end;

function CmdSetPrecision(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  V1 : Integer;
begin
  // CMD: setPrecision <value>

  ConvertToNumber(Params[0].Value, V1);
  TScript(Script).DecimalPrecision := V1;
  // EP
  LastPrecision := SetPrecision;
  SetPrecision := V1;
  LastMultiplier := XIntPower(10, SetPrecision);
  if SetPrecision = 0 then
    MaxFloatVariance := 0
  else
    MaxFloatVariance := XHalf/LastMultiplier; // EP: Effectively half of the next decimal beyond Precision

  Result := caNone;
end;

function CmdSetProgVar(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: setProgVar <varName> <value>

  Result := caNone;
end;

function CmdSetSectorParameter(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Index: Integer;
begin
  // CMD: setSectorParameter <sectorIndex> <parameterName> <value>

  ConvertToNumber(Params[0].Value, Index);
  CheckSector(Index);

  if (Length(Params[1].Value) > 10) then
    raise EScriptError.Create(SCSectorParameterError);

  if (Length(Params[2].Value) > 40) then
    raise EScriptError.Create(SCSectorParameterValueError);

  TWXDatabase.SetSectorVar(Index, Params[1].Value, Params[2].Value);
  Result := caNone;
end;

function CmdSetTextLineTrigger(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Value : string;
begin
  // CMD: setTextLineTrigger <name> <label> [<value>]

  if (Length(Params) < 3) then
    Value := ''
  else
    Value := Params[2].Value;

  TScript(Script).SetTextLineTrigger(Params[0].Value, Params[1].Value, Value);
  Result := caNone;
end;

function CmdSetTextOutTrigger(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Value : string;
begin
  // CMD: setTextOutTrigger <name> <label> [<value>]

  if (Length(Params) < 3) then
    Value := ''
  else
    Value := Params[2].Value;

  TScript(Script).SetTextOutTrigger(Params[0].Value, Params[1].Value, Value);
  Result := caNone;
end;

function CmdSetTextTrigger(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Value : string;
begin
  // CMD: setTextTrigger <name> <label> [<value>]

  if (Length(Params) < 3) then
    Value := ''
  else
    Value := Params[2].Value;

  TScript(Script).SetTextTrigger(Params[0].Value, Params[1].Value, Value);
  Result := caNone;
end;

{$HINTS OFF}
function CmdSetVar(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  F : Extended;
  Value : String;
begin
  // CMD: setVar var <value>

  if Length(Params) > 2 then
  begin
  
    // MB - Now you can string together parameters like echo without concatting.
    for I := 1 to Length(Params) - 1 do
      Value := Value + Params[I].Value;

      Params[0].Value := Value;
  end
  else
    if (Params[1].IsNumeric = TRUE) and (Length(Params) = 2) then
      //Params[0].DecValue := Params[1].DecValue
      //UpdateParam(Params[0], Params[1].DecValue, TScript(Script).DecimalPrecision) // this way Precision is captured
      UpdateParam(Params[0], Params[1].DecValue, Params[1].SigDigits)
    else
      Params[0].Value := Params[1].Value;

  Result := caNone;
end;

function CmdConcat(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  F : Extended;
  ParamText : String;
begin
  // CMD: CONCAT var <value...>

  // MB - Concat paramters and combine with param[0]
  for I := 1 to Length(Params) - 1 do
    ParamText := ParamText + Params[I].Value;

  Params[0].Value := Params[0].Value + ParamText;

  Result := caNone;
end;

{$HINTS ON}

function CmdSetWindowContents(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Window : TScriptWindow;
  I : Integer;
  Contents : string;
begin
  // CMD: setWindowContents <windowName> <value>

  // string together the parameters and echo to all terms
  for I := 1 to Length(Params) - 1 do
    Contents := Contents + Params[I].Value;

  Window := TScriptWindow(TScript(Script).FindWindow(Params[0].Value));

  if (Window <> nil) then
    Window.TextContent := Contents;

  Result := caNone;
end;

function CmdSound(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: sound <filename>

  // was PlaySound(PChar(Params[0].Value), 0, SND_NODEFAULT)
  TWXGUIBackend.PlaySound(Params[0].Value);
  Result := caNone;
end;

function CmdSplitText(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Delims : string;
  Strings : TStringList;
begin
  // CMD: splitText <text> varArray {delims}

  if (Length(Params) > 2) then // Delimiters were specified
    Delims := Params[2].Value
  else
    Delims := ''; // blank delims defaults to Space and Tab

  Strings := TStringList.Create;
  try
    Split(Params[0].Value, Strings, Delims);
    Params[1].Value := IntToStr(Strings.Count);
    TVarParam(Params[1]).SetArrayFromStrings(Strings);
  finally
    Strings.Free;
  end;

  Result := caNone;
end;

function CmdStop(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I    : Integer;
  Name : string;
begin
  // CMD: stop <scriptName>
  Name := UpperCase(ShortFilename(StripFileExtension(Params[0].Value)));
  Result := caNone;

  for I := 0 to TWXInterpreter.Count - 1 do
    if (UpperCase(ShortFilename(StripFileExtension(TWXInterpreter.Scripts[I].Cmp.ScriptFile))) = Name) then
    begin
      if (TWXInterpreter.Scripts[I] = Script) then
        Result := caStop
      else
      begin
        if TraceOn then
          TWXInterpreter.Scripts[I].StopWhy := 'stopped by the stop command of ' + TScript(Script).Cmp.ScriptFile;
        TWXInterpreter.Stop(I);
      end;

      Break;
    end;
end;

function CmdStripText(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I , J       : Integer;
  RemText,
  Value   : string;
begin
  // CMD: stripText var <value>

  Value := Params[0].Value;

  for J := 1 to Length(Params) - 1 do
  begin

    RemText := Params[J].Value;

    I := 1;
    while (I <= Length(Value)) do
    begin
      if (Copy(Value, I, Length(RemText)) = RemText) then
      begin
        Delete(Value, I, Length(RemText));
        I := 0;
      end;

     Inc(I);
    end;
  end;

  Params[0].Value := Value;
  Result := caNone;
end;

function CmdSubtract(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  F1,
  F2 : TX80;
begin
  // CMD: subtract var <value>
  // subtract a value from a variable

  F1 := Params[0].DecValue;
  F2 := Params[1].DecValue;
  UpdateParam(Params[0], F1 - F2, TScript(Script).DecimalPrecision);

  Result := caNone;
end;

function CmdSys_Check(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  X : array of TCmdParam;
begin
  // CMD: sys_check

  SetLength(X, 0); // to correct strange compiler problem!?

  Result := caNone;
end;

function CmdSys_Fail(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: sys_fail

  TWXServer.ClientMessage('Unable to access subroutine - ' + ANSI_12 + 'Authentication failure.');

  Result := caStop;
end;

function CmdSys_NoAuth(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: sys_noAuth
   Result := caNone;
end;

function CmdSys_Kill(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: sys_kill

  Halt; // will throw exceptions on exit - gives the user an impression of a serious bug out

  Result := caStop;
end;

function CmdSys_Nop(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: sys_nop

  Result := caNone;
end;

function CmdSys_ShowMsg(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: sys_showMsg

  Result := caNone;
end;

function CmdSystemScript(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: systemScript

  TScript(Script).System := TRUE;

  Result := caNone;
end;

function CmdTrim(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD trim var

  Params[0].Value := Trim(Params[0].Value);

  Result := caNone;
end;

function CmdTruncate(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: truncate var

  UpdateParam(Params[0], Params[0].DecValue, 0);

  Result := caNone;
end;

function CmdUpperCase(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: upperCase var

  Params[0].Value := UpperCase(Params[0].Value);

  Result := caNone;
end;

function CmdWaitFor(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: waitFor <value>

  TScript(Script).WaitText := Params[0].Value;
  TScript(Script).WaitForActive := TRUE;

  Result := caPause;
end;

function CmdWindow(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Window : TScriptWindow;
  SizeX,
  SizeY  : Integer;
  ontop, scale: Boolean;
begin
  // CMD: window <windowName> <sizeX> <sizeY> <title> [<ontop|noscale>]

  ConvertToNumber(Params[1].Value, SizeX);
  ConvertToNumber(Params[2].Value, SizeY);
  
  // mb - Search for existing window and show
  Window := TScriptWindow(TScript(Script).FindWindow(Params[0].Value));
  if (Window <> nil) then
  begin
    Window.Caption := Params[3].Value;
    Window.width := SizeX;
    Window.height := SizeY;
    Window.Show;  
    Result := caNone;
    exit  
  end;

  ontop := False;
  scale := True;

  if (Length(Params) = 5) then
    if (Params[4].Value = 'NOSCALE') then
      scale := False
    else
      ontop := True;


  Window := TScriptWindow.Create(
    Params[0].Value,
    Params[3].Value,
    SizeX,
    SizeY,
    ontop,
    scale
    );

  TScript(Script).AddWindow(Window);
  Window.Show;

  Result := caNone;
end;

function CmdDefaultStyle(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Command, FontStyle, Alignment, Margin : string;
  IniFile : TIniFile;
  I : Integer;
begin
  IniFile := TIniFile.Create(ResolvePath(GetCurrentDir + '\twxp.cfg'));
  Command := uppercase(Params[0].Value);

  try
    if (Command = 'COLOR') then
    begin
      if (Params[1].Value <> '') and (Params[1].Value <> '0') then
        IniFile.WriteString('Window Style', 'Foreground', Params[1].Value);
      if (Params[2].Value <> '') and (Params[2].Value <> '0') then
        IniFile.WriteString('Window Style', 'Background', Params[2].Value);

    end
    else if (Command = 'FONT') Then
    begin
      if (Params[1].Value <> '') and (Params[1].Value <> '0') then
        IniFile.WriteString('Window Style', 'FontName', Params[1].Value);
      if (Params[2].Value <> '') and (Params[2].Value <> '0') then
        IniFile.WriteString('Window Style', 'FontSize', Params[2].Value);

      for I := 3 to Length(Params) - 1 do
        FontStyle := FontStyle + Params[I].Value + ' ';
      if (FontStyle <> '') and (FontStyle <> '0') then
        IniFile.WriteString('Window Style', 'FontStyle', FontStyle)
      else
        IniFile.DeleteKey('Window Style', 'FontStyle');

    end
    else if (Command = 'PEN') Then
    begin
      if (Params[1].Value <> '') and (Params[1].Value <> '0') then
        IniFile.WriteString('Window Style', 'PenWidth', Params[1].Value);
      if (Params[2].Value <> '') and (Params[2].Value <> '0') then
        IniFile.WriteString('Window Style', 'PenColor', Params[2].Value);

    end
    else if (Command = 'BRUSH') Then
    begin
      if (Params[1].Value <> '') and (Params[1].Value <> '0') then
        IniFile.WriteString('Window Style', 'BrushStyle', Params[1].Value);
      if (Params[2].Value <> '') and (Params[2].Value <> '0') then
        IniFile.WriteString('Window Style', 'BrushColor', Params[2].Value);
    end
    else if (Command = 'SCALE') Then
    begin
      if (Params[1].Value <> '') and (Params[1].Value <> '0') then
        IniFile.WriteString('Window Style', 'Scale', Params[1].Value);

    end
    else if (Command = 'POSITION') or (Command = 'POS') Then
    begin
      Alignment := Params[1].Value + ' ' + Params[2].Value;
      for I := 3 to Length(Params) - 1 do
        Margin := Margin + Params[I].Value + ' ';
      IniFile.WriteString('Window Style', 'Alignment', Alignment);
      IniFile.WriteString('Window Style', 'Margin', Margin);

    end
    else
    begin
      if (Params[1].Value <> '') and (Params[1].Value <> '0') then
        IniFile.WriteString('Window Style', Params[0].Value, Params[1].Value)
      else
        IniFile.DeleteKey('Window Style', Params[0].Value);
    end

  finally
    IniFile.Free;
  end;

  Result := caNone;
end;

function CmdWindowStyle(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Window : TScriptWindow;
  ForeGround, Background, FontName, FontStyle: string;
  FontSize, I: Integer;
  Alingment, Margin : string;
begin
  Result := caNone;
  
   Window := TScriptWindow(TScript(Script).FindWindow(Params[0].Value));
  if (Window = nil) then
    exit;  

  if (uppercase(Params[1].Value) = 'COLOR') then
  begin
    ForeGround := Params[2].Value;

    if Length(Params) > 3 then
      Background := Params[3].Value;

    Window.Style(ForeGround, Background);
  end
  else if (uppercase(Params[1].Value) = 'FONT') then
  begin
    FontStyle := '';
    FontName := Params[2].Value;
    if Length(Params) > 3 then
      FontSize := XFloor(Params[3].DecValue)
    else
      FontSize := 0;

    if Length(Params) > 4 then
      for I := 4 to Length(Params) - 1 do
        FontStyle := FontStyle + Params[I].Value + ' ';

    Window.FONT(FontName, FontStyle, FontSize);
  end
  else if (uppercase(Params[1].Value) = 'POS') then
  begin
    Alingment := Params[2].Value + ' ' + Params[3].Value;

    for I := 4 to Length(Params) - 1 do
      Margin := Margin + Params[I].Value + ' ';

    Window.Position(Alingment, Margin);
  end;
end;

function CmdAppendWindow(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Window : TScriptWindow;
  Text : string;
  I : Integer;
begin
  Result := caNone;

  Window := TScriptWindow(TScript(Script).FindWindow(Params[0].Value));
  if (Window = nil) then
    exit;  

  for I := 1 to Length(Params) - 1 do
  Text := Text + Params[I].Value;

  Window.Append(Text);
end;

function CmdDrawOnWindow(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Window : TScriptWindow;
begin
  Result := caNone;
end;

function CmdClearWindow(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Window : TScriptWindow;
begin
  Window := TScriptWindow(TScript(Script).FindWindow(Params[0].Value));
  if (Window = nil) then
    exit;  

  Window.Clear;
    
  Result := caNone;
end;

function CmdWrite(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  F : TextFile;
  Text : string;
begin
  // CMD: write <file> <value>

  // string together the parameters and echo to all terms
  for I := 1 to Length(Params) - 1 do
    Text := Text + Params[I].Value;

  
  if not DirectoryExists(ResolvePath(ExtractFileDir(Params[0].Value))) then
    CreateDir(ResolvePath(ExtractFileDir(Params[0].Value)));

  SetCurrentDir(ResolvePath(TScript(Script).ProgramDir));
  AssignFile(F, ResolvePath(Params[0].Value));

{$I-}
  Append(F);

  if (IOResult <> 0) then
    ReWrite(F);

  if (IOResult <> 0) then
    raise EScriptError.Create('Unable to write to file ''' + Params[0].Value + '''');
{$I+}

  UseCRLF(F); // port: CRLF on every OS, as the original writes
  WriteLn(F, Text);
  CloseFile(F);

  Result := caNone;
end;







function CmdWriteEx(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  F : TextFile;
  Text : string;
begin
  // CMD: write <file> <value>

  // string together the parameters and echo to all terms
  for I := 1 to Length(Params) - 1 do
    Text := Text + Params[I].Value;

    // MB - Extend the text
    Text := TWXServer.ApplyQuickText(Text);
    Text := TWXServer.ApplyCP437Text(Text);



  if not DirectoryExists(ResolvePath(ExtractFileDir(Params[0].Value))) then
    CreateDir(ResolvePath(ExtractFileDir(Params[0].Value)));

  SetCurrentDir(ResolvePath(TScript(Script).ProgramDir));
  AssignFile(F, ResolvePath(Params[0].Value));

{$I-}
  Append(F);

  if (IOResult <> 0) then
    ReWrite(F);

  if (IOResult <> 0) then
    raise EScriptError.Create('Unable to write to file ''' + Params[0].Value + '''');
{$I+}

  UseCRLF(F); // port: CRLF on every OS, as the original writes
  WriteLn(F, Text);
  CloseFile(F);

  Result := caNone;
end;








function CmdXor(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  B1,
  B2 : Boolean;
begin
  // CMD: xor var <value>

  ConvertToBoolean(Params[0], B1);
  ConvertToBoolean(Params[1], B2);

  Params[0].Value := ConvertBoolTostring(B1 xor B2);
  Result := caNone;
end;

// *****************************************************************************
//                      COMMANDS ADDED FOR 2.06
// *****************************************************************************

function CmdGetDeafClients(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I          : integer;
begin
  Params[0].DecValue := 0;

  for I := 0 to TWXServer.ClientCount - 1 do
  begin
    if TWXServer.ClientTypes[I] = ctDeaf then
       Params[0].DecValue := 1
  end;

  Result := caNone;
end;


function CmdSetDeafClients(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
begin
  if (Length(Params) > 0) and (Params[0].Value = '0') then
  begin
    if (TWXServer.ClientCount > 0) then
    begin
      for I := 0 to TWXServer.ClientCount - 1 do
      begin
        if TWXServer.ClientTypes[I] = ctDeaf then
          TWXServer.ClientTypes[I] := ctStandard
      end
    end
  end
  else
  begin
    if (TWXServer.ClientCount > 0) then
    begin
      for I := 0 to TWXServer.ClientCount - 1 do
      begin
        if TWXServer.ClientTypes[I] = ctStandard then
          TWXServer.ClientTypes[I] := ctDeaf
      end
    end;
  end;

  Result := caNone;
end;

function CmdSwitchBot(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
   IniFile     : TIniFile;
   BotScript,
   NextBot,
   Section     : String;
   BotList,
   ScriptList,
   SectionList : TStringList;
   I : Integer;
begin
  IniFile := TIniFile.Create(ResolvePath(TWXGUI.ProgramDir + '\twxp.cfg'));
  NextBot := '';

  if (Length(Params) > 0) and (Params[0].Value <> '') and (Params[0].Value <> '0') then
  begin
  try
    SectionList := TStringList.Create;
    ScriptList := TStringList.Create;
   try
      IniFile.ReadSections(SectionList);
      for Section in SectionList do
      begin
        if (Pos('bot:', LowerCase(Section)) = 1) and
           (Pos(LowerCase(Params[0].Value), LowerCase(Section)) > 0)then
        begin
          BotScript  := IniFile.ReadString(Section, 'Script', '');

          ExtractStrings([','], [], PChar(BotScript), ScriptList);
          if TWXFiles.FileExists(TWXGUI.ProgramDir + '\scripts\' + ScriptList[0]) then
            NextBot := BotScript;
        end;
      end;
    finally
      SectionList.Free;
      ScriptList.Free;
    end;
  finally
    IniFile.Free;
  end;
  end
  else
  begin
  try
    SectionList := TStringList.Create;
    ScriptList := TStringList.Create;
    BotList := TStringList.Create;
    try
      IniFile.ReadSections(SectionList);
      for Section in SectionList do
      begin
        if (Pos('bot:', LowerCase(Section)) = 1) then
        begin
          BotScript  := IniFile.ReadString(Section, 'Script', '');

          ScriptList.Clear();
          ExtractStrings([','], [], PChar(BotScript), ScriptList);
          if TWXFiles.FileExists(TWXGUI.ProgramDir + '\scripts\' + ScriptList[0]) then
          begin
            BotList.add(BotScript);
          end;
        end;
      end;

      for I := 0 to BotList.Count - 1 do
      begin
        if Pos(LowerCase(BotList[I]), LowerCase(TWXInterpreter.ActiveBotScript)) > 0 then
        begin
          if I < BotList.Count -1 then
            NextBot := BotList[I + 1]
          else
            NextBot := BotList[0];
        end;
      end;
    finally
      SectionList.Free;
      ScriptList.Free;
      BotList.Free;
    end;
  finally
    IniFile.Free;
  end;

  end;

  // Load the selected bot
  if (NextBot <> '') then
    if (Length(Params) > 1) and (Params[1].Value <> '0') then
      TWXInterpreter.SwitchBot(NextBot, Params[1].Value, FALSE)
    else
      TWXInterpreter.SwitchBot(NextBot, '', FALSE);



  Result := caNone;
end;

function CmdGetBotList(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
   IniFile, INI : TIniFile;
   FileName,
   Alias,
   Name,
   ScriptFile,
   NameVar,
   BotName,
   Section      : String;
   BotList,
   SectionList,
   FileData     : TStringList;
begin
  IniFile := TIniFile.Create(ResolvePath(TWXGUI.ProgramDir + '\twxp.cfg'));
  INI := TINIFile.Create(ResolvePath(TWXGUI.ProgramDir + '\' + StripFileExtension(TWXDatabase.DatabaseName) + '.cfg'));

  fileData := TStringList.Create;

  try
    SectionList := TStringList.Create;
    BotList := TStringList.Create;
    IniFile.ReadSections(SectionList);
    for Section in SectionList do
    begin
      if (Pos('bot:', LowerCase(Section)) = 1) then
      begin
        Alias  := StringReplace(Section, 'bot:', '', [rfReplaceAll, rfIgnoreCase]);
        Name  := IniFile.ReadString(Section, 'Name', '');
        ScriptFile  := IniFile.ReadString(Section, 'Script', '');
        NameVar  := IniFile.ReadString(Section, 'NameVar', '');

         BotName := '~f{~c~f}';
        if Length(NameVar) > 0 then
          if Pos('file:', LowerCase(NameVar)) = 0 then
            BotName := '~f{~c' + INI.ReadString('Variables', NameVar, '0') + '~f}'
          else
          begin
            FileName := StringReplace(NameVar, 'FILE:', '', [rfReplaceAll, rfIgnoreCase]);
            FileName := StringReplace(FileName, '{GAME}', StringReplace(StripFileExtension(TWXDatabase.DatabaseName),'data\', '', [rfReplaceAll, rfIgnoreCase]), [rfReplaceAll, rfIgnoreCase]);
            if (TWXFiles.FileExists(TWXGUI.ProgramDir + '\' + FileName)) then
            begin
              try
                fileData.Clear();
                LoadTextFile(fileData, TWXGUI.ProgramDir + '\' + FileName);
                BotName := '~f{~c' + fileData[0] + '~f}';
              finally
              end;
            end;
          end;

          if BotName = '~f{~c0~f}' then
            BotName := '~f{~c~f}';


        if TWXFiles.FileExists(TWXGUI.ProgramDir + '\scripts\' + ScriptFile) then
        begin
          if Pos(LowerCase(ScriptFile), LowerCase(TWXInterpreter.ActiveBotScript)) > 0 then
            //BotList.add(Format('~D>~C%-8s ~G%s', [Alias, BotName]))
            BotList.add(Format('%-14s ~G%-6s ~F%s ~B<ACTIVE>', [BotName, Alias, Name]))
          else
            //BotList.add(Format('~C %-8s ~G%s', [Alias, BotName]));
            BotList.add(Format('%-14s ~G%-6s ~F%s', [BotName, Alias, Name]))
          end;
        end;
      end;
  finally
    fileData.Free;
  end;

  TVarParam(Params[0]).SetArrayFromStrings(BotList);
  Params[0].Value := IntToStr(BotList.Count);

  SectionList.Free;
  BotList.Free;
  IniFile.Free;
  INI.Free;

  Result := caNone;
end;

function CmdStripANSI(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  S: String;
begin
  // CMD: CmdStripANSI textVar ansiVar
  // removes ANSI from a variable.
  S := Params[1].Value;
  TWXExtractor.StripANSI(S);

  Params[0].Value := S;

  Result := caNone;
end;

function CmdSetAutoTrigger(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Response : string;
  I : Integer;
begin
  // CMD: setAutoTrigger <name> <lifecycle> <ytigger> <response>[...<response>]

  // mb - Concat response from remaining Params
  for I := 3 to Length(Params) - 1 do
    Response := Response + Params[I].Value;

  TScript(Script).SetAutoTrigger(Params[0].Value, Params[2].Value, Response, strtointdef(Params[1].Value, 0));
  Result := caNone;
end;

function CmdSetAutoLineTrigger(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: setTextLineTrigger <name> <label> [<value>]

  // mb - set default lifecycle to 1 if not present
  //if (Length(Params) < 4) then
  //  Value := 1
  //else
  //  Value := Floor(Params[3].DecValue);

  //TScript(Script).SetAutoTrigger(Params[0].Value, Params[1].Value, Params[2].Value, Value);
  Result := caNone;
end;

function CmdReqVersion(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  CurrentVer,
  RequiredVer : Integer;
begin
  CurrentVer := StrToIntDef(StringReplace(ProgramVersion, '.', '', [rfReplaceAll]),0);
  RequiredVer := StrToIntDef(StringReplace(Params[0].Value, '.', '', [rfReplaceAll]),0);

  if CurrentVer >= RequiredVer then
    Result := caNone
  else
  begin
    TWXServer.ClientMessage('This script requires TWX Proxy version ' + Params[0].Value + ' or later to run.');
    Result := caStop;
  end;
end;

function CmdSort(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I     : Integer;
  S     : String;
  Data  : TStringList;
  Indexes : TStringArray;
begin
  //CMD: SortArray <Array> <Sorted>
  //     Sorts a single dimention array.

  Data :=  TStringList.Create;
  I := 1;

  repeat
  begin
      SetLength(Indexes, 1);
      Indexes[0] := IntToStr(I);

      S :=  TVarParam(Params[0]).GetIndexVar(Indexes).Value;
      if S <> '0' then
        Data.Add(S);
      I := I + 1;
      if (TVarParam(Params[0]).ArraySize > 0) and (I > TVarParam(Params[0]).ArraySize) then
        break;
  end;
  until S = '0';
  SortStringsDelphi(Data); // was Data.Sort (FPC: random pivot)

  Params[1].Value := IntToStr(Data.Count);
  TVarParam(Params[1]).SetArrayFromStrings(Data);
  Result := caNone;
end;

function CmdFind(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I,
  Start : Integer;
  S     : String;
  Indexes : TStringArray;
begin
  //CMD: Find <Array> <Value> <Index> [Start]
  //     Finds the specified value in an array of strings.

  IF Length(params) > 3 then
    Start := strtointdef(params[3].Value,1)
  else
    Start := 1;

  I := 1;
  Params[2].DecValue := 0;

  repeat
  begin
      SetLength(Indexes, 1);
      Indexes[0] := IntToStr(I);

      S :=  TVarParam(Params[0]).GetIndexVar(Indexes).Value;
      if (S <> '0') and (Pos(uppercase(Params[1].Value), uppercase(S)) > 0) then
        if Start > 1 then
          Start := Start -1
        else
          if Params[2].DecValue = 0 then
            Params[2].DecValue := i;
      I := I + 1;
      if (TVarParam(Params[0]).ArraySize > 0) and (I > TVarParam(Params[0]).ArraySize) then
        break;
  end;
  until S = '0';

  if S = '0' then
    Params[0].DecValue := I - 2
  else
    Params[0].DecValue := I - 1;

  Result := caNone;
end;

function CmdFindAll(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I,
  Index   : Integer;
  S       : String;
  Data    : TStringList;
  Indexes : TStringArray;
begin
  //CMD: Find <SourceArray> <FoundArray>
  //     Finds a value in a sorted array.

  Data :=  TStringList.Create;
  I := 1;

  repeat
  begin
      SetLength(Indexes, 1);
      Indexes[0] := IntToStr(I);

      S :=  TVarParam(Params[0]).GetIndexVar(Indexes).Value;
      if (S <> '0') and (Pos(uppercase(Params[2].Value), uppercase(S)) > 0) then
        Data.Add(S);
      I := I + 1;
      if (TVarParam(Params[0]).ArraySize > 0) and (I > TVarParam(Params[0]).ArraySize) then
        break;
  end;
  until S = '0';

  Params[1].Value := IntToStr(Data.Count);
  TVarParam(Params[1]).SetArrayFromStrings(Data);
  Result := caNone;
end;


function CmdModulus(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  F1,
  F2 : integer;
begin
  // CMD: moduals var <value>
  // Get the remainder from variable divided by a value

  F2 := XFloor(Params[1].DecValue);
  if (F2 = 0) then
    raise EScriptError.Create('Division by zero');
  F1 := XFloor(Params[0].DecValue);
  // port: IDIV faults on Low(Integer) mod -1 in the original (an "unknown" run-time error); not
  // every target traps it
  if (F1 = Low(Integer)) and (F2 = -1) then
    raise EIntOverflow.Create('Integer overflow');
  UpdateParam(Params[0], F1 mod F2, TScript(Script).DecimalPrecision);

  Result := caNone;
end;



function CmdAddQuickText(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: CmdAddQuickText {search} {replace}
  // Sets user defined QuickTexts for use with echo, and getText.
  // {search} - Text to search for.
  // {replace} - Text to replace found text.

  TWXServer.AddQuickText(Params[0].Value, Params[1].Value);

  Result := caNone;
end;

function CmdClearQuickText(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  if Length(Params) > 0 then
    TWXServer.ClearQuickText(Params[0].Value)
  else
    TWXServer.ClearQuickText();

  Result := caNone;
end;

function CmdDirExists(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: dirExists var <filename>

  if (DirectoryExists(ResolvePath(Params[1].Value))) then
    Params[0].Value := '1'
  else
    Params[0].Value := '0';

  Result := caNone;
end;

function CmdLabelExists(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: fileExists var <filename>

  if (TScript(Script).LabelExists(Params[1].Value)) then
    Params[0].Value := '1'
  else
    Params[0].Value := '0';
  Result := caNone;
end;

function CmdOpenInstance(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I   : Integer;
  P   : String;
begin
  for I := 0 to Length(Params) - 1 do
    P := P + Params[I].Value + ' ';

  // CMD: OpenInstance <filename> <script>
  // was ShellExecute(0, 'open', TWXGUI.ProgramDir + '\twxp.exe', P, nil, SW_SHOWNORMAL)
  NotPorted('OPENINSTANCE (starting another proxy instance): ' + P);

  Result := caNone;
end;

function CmdCloseInstance(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
const
  WM_CLOSE = $0010;
  WM_QUIT = $0012;
var
  ProcessID    : Cardinal;
  Instance     : String;
  InstanceList : TStringList;
  IniFile      : TIniFile;
begin
  if Params[0].Value = 'SELF' then
    TWXMenu.OpenMenu('TWX_EXIT', 0);

  if Params[0].Value = 'ALL' then
  begin
    InstanceList := TStringList.Create;
    IniFile := TIniFile.Create(ResolvePath(TWXGUI.ProgramDir + '\twxp.cfg'));
    try
      IniFile.ReadSection('Instances',InstanceList);
      for Instance in InstanceList do
      begin
        ProcessID := IniFile.ReadInteger('Instances', Instance, 0);

        Inifile.DeleteKey('Instances', Instance);

        // Make sue instance is not the current instance
        if GetProcessID() <> ProcessID then
        begin
          // was OpenProcess(PROCESS_TERMINATE, ...) + TerminateProcess
          TerminateProcessID(ProcessID);

            // MB - I would prefer to send WM_CLOSE or WM_QUIT
            //      but TWXP ignores these messages
            // Handle := FindWindow(nil, 'Untitled - Notepad');
            // if Handle > 0 then
            //  SendMessage(Handle, WM_CLOSE, 0, 0);
            //
            //  Handle := FindWindow(nil, pchar(Instance));
            //  if Handle > 0 then
            //    SendMessage(Handle, WM_CLOSE, 0, 0);

        end;
      end;
    finally
      InstanceList.Free;
      IniFile.Free;
    end;

    // Terminate the current process last.
    //Handle := OpenProcess(PROCESS_TERMINATE, FALSE, GetCurrentProcessId());
    //if Handle > 0 then
    //  SendMessage(Handle, WM_QUIT, 0, 0);
    //    TerminateProcess(Handle, 0)
  end
  else
  begin
    IniFile := TIniFile.Create(ResolvePath(TWXGUI.ProgramDir + '\twxp.cfg'));
    try
      Instance := StripFileExtension(ShortFilename(Params[0].Value));
      ProcessID := IniFile.ReadInteger('Instances', Instance, 0);

      Inifile.DeleteKey('Instances', Instance);

      // was OpenProcess(PROCESS_TERMINATE, ...) + TerminateProcess
      TerminateProcessID(ProcessID);
    finally
      IniFile.Free;
    end;
  end;

  // CMD: CloseInstance <filename> <script>
  Result := caNone;
end;

function GetDatabaseParams(Head : TDataHeader; const Params : array of TCmdParam; Start : Integer) : TDataHeader;
var
  I : Integer;
  SplitParams : TStringList;
begin
  SplitParams := TStringList.Create;

  try
  for I := Start to Length(Params) - 1 do
  begin
    SplitParams.clear;
    Split(Params[I].Value, SplitParams, '=');

    if SplitParams[0] = 'ServerAddress' then
      Head.Address := SplitParams[1]
    else if SplitParams[0] = 'ServerPort' then
      Head.ServerPort := StrToIntDef(SplitParams[1], 2002)
    else if SplitParams[0] = 'ListenPort' then
      Head.ListenPort := StrToIntDef(SplitParams[1], 2300)
    else if SplitParams[0] = 'ServerProtocal' then
      if Uppercase(SplitParams[1]) = 'RLOGIN' then
        Head.UseRLogin := True
      else
        Head.UseRLogin := False
    else if SplitParams[0] = 'UseLoginScript' then
      if SplitParams[1] = 'True' then
        Head.UseLogin := True
      else
        Head.UseLogin := False
    else if SplitParams[0] = 'LoginScript' then
      Head.LoginScript := SplitParams[1]
    else if SplitParams[0] = 'LoginName' then
      Head.LoginName := SplitParams[1]
    else if SplitParams[0] = 'Password' then
      Head.Password := SplitParams[1]
    else if SplitParams[0] = 'GameLetter' then
      Head.Game := SplitParams[1][1]
    else if SplitParams[0] = 'IconFile' then
    begin
      if (Pos(':', SplitParams[1]) > 0) then
        Head.IconFile := TWXGUI.Programdir + '\' + SplitParams[1]
      else
        Head.IconFile := SplitParams[1];
    end;
  end;
  finally
    SplitParams.Free;
  end;

  Result := Head;
end;

procedure ClearScriptData(Name: string);
var
  searchFile : TSearchRec;
begin
    TWXServer.ClientMessage('Clearing script data files.');
    try
      if TWXFiles.FindFirst(TWXGUI.ProgramDir + '\*_' + Name + '*.*', faAnyFile, searchFile) = 0 then
      repeat
        DeleteFile(ResolvePath(searchFile.Name));
      until TWXFiles.FindNext(searchFile) <> 0;
      TWXFiles.FindClose(searchFile);

      if TWXFiles.FindFirst(TWXGUI.ProgramDir + '\data\' + Name + '\*.*', faAnyFile, searchFile) = 0 then
      repeat
        DeleteFile(ResolvePath(TWXGUI.ProgramDir + '\data\' + Name + '\' + searchFile.Name));
      until TWXFiles.FindNext(searchFile) <> 0;
      TWXFiles.FindClose(searchFile);

      if TWXFiles.FindFirst(TWXGUI.ProgramDir + '\scripts\Mombot\Games\' + Name + '\*.*', faAnyFile, searchFile) = 0 then
      repeat
        DeleteFile(ResolvePath(TWXGUI.ProgramDir + '\scripts\Mombot\Games\' + Name + '\' + searchFile.Name));
      until TWXFiles.FindNext(searchFile) <> 0;
      TWXFiles.FindClose(searchFile);
      RemoveDir(ResolvePath(TWXGUI.ProgramDir + '\scripts\Mombot\Games\' + Name));
    finally
      TWXFiles.FindClose(searchFile);
    end;
end;

function CmdCopyDatabase(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Source, Dest : String;
begin
  // CMD: CopyDatabase <source> <dest>

  Source := StripFileExtension(ShortFilename(Params[0].Value));
  Dest   := StripFileExtension(ShortFilename(Params[1].Value));

  TWXFiles.CopyFile(TWXGUI.ProgramDir + '\data\' + Source + '.xdb',
           TWXGUI.ProgramDir + '\data\' + Dest + '.xdb', FALSE);

  Result := caNone;
end;

function CmdCreateDatabase(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I        : Integer;
  Database : String;
  Head     : PDataHeader;
begin
  // CMD: CreateDatabase <Name> <Sectors> [Address] [ServerPort] [LisenPort]

  I := 2;
  while I < Length(params) do
  begin
    if pos('=', Params[I].Value) > 0 then break;
    I := I + 1;
  end;

  if (Params[0].Value = '') or (Params[1].Value = '') then
    exit;

  Database := StripFileExtension(ShortFilename(Params[0].Value));

  Head := GetBlankHeader;
//DBHeader.ProgramName <> 'TWX DATABASE'
  Head^.Sectors := StrToIntDef(Params[1].Value, 0);

  if I > 2 then
    Head^.Address := Params[2].Value;

  if I > 3 then
    Head^.ServerPort := StrToIntDef(Params[3].Value, 2002)
  else
    Head^.ServerPort := 2002;

  if I > 4 then
    Head^.ListenPort := StrToIntDef(Params[4].Value, 2300)
  else
    Head^.ListenPort := 2300;

  IF I < Length(params) then
    Head^ := GetDatabaseParams(Head^, Params, I);

  if TWXFiles.FileExists('data\' + Database + '.xdb') = FALSE then
  begin
    try
      TWXDatabase.CreateDatabase('data\' + Database + '.xdb', Head^);
    except
    end;
  end;

  FreeMem(Head);

  Result := caNone;
end;

function CmdDeleteDatabase(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  DB, Database : String;
begin
  // CMD: DeleteDatabase <filename> <script>

  Database := StripFileExtension(ShortFilename(Params[0].Value));
  DB := StripFileExtension(ShortFilename(TWXDatabase.DatabaseName));

  if UpperCase(DB) = UpperCase(Database) then
    TWXDatabase.CloseDatabase;

  if not TWXFiles.FileExists('data\' + Database + '.xdb') then
  begin
    TWXServer.ClientMessage('Error: ' + ANSI_7 + 'Database ' + Database + ' does not exist.');
    Exit;
  End;


  // MB - check to see if the database is open in another instance
  // (was CreateFile(..., share mode 0, OPEN_EXISTING, ...) + CloseHandle)
  if not FileOpenExclusive(ResolvePath('data\' + Database + '.xdb')) then
  begin
    TWXServer.ClientMessage('Error: ' + ANSI_7 + Database + ' is open in another instance.');
    Exit;
  End;

  // delete selected database and refresh headers held in memory
  TWXServer.ClientMessage('Deleting database: ' + ANSI_7 + Database);
  SetCurrentDir(ResolvePath(TWXGUI.ProgramDir));
  if TraceOn then
    Trace.Rec('db.delete', ['file', 'data\' + Database + '.xdb', 'resolved', ResolvePath('data\' + Database + '.xdb'),
      'script', TScript(Script).Cmp.ScriptFile]);
  DeleteFile(ResolvePath('data\' + Database + '.xdb'));

  try
    DeleteFile(ResolvePath('data\' + Database + '.cfg'));
  except
    // don't throw an error if couldn't delete .cfg file
  end;


  if Length(Params) > 1 then
  begin
    // mb - delete script data
    ClearScriptData(Database);
    RemoveDir(ResolvePath(TWXGUI.ProgramDir + '\data\' + Database));
  end;
  Result := caNone;
end;

function CmdEditDatabase(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  DB, Database : String;
  F            : File;
  Head         : TDataHeader;
begin
  // CMD: EditDatabase <field> <value>

  Database := StripFileExtension(ShortFilename(Params[0].Value));
  DB := StripFileExtension(ShortFilename(TWXDatabase.DatabaseName));

  if UpperCase(DB) = UpperCase(Database) then
    TWXDatabase.CloseDatabase;

  try
    AssignFile(F, ResolvePath('data\' + Database + '.xdb'));
    Reset(F, 1);
    BlockRead(F, Head, SizeOf(TDataHeader));
  finally
    CloseFile(F);
  end;

  Head := GetDatabaseParams(Head, Params, 1);

  try
    AssignFile(F, ResolvePath('data\' + Database + '.xdb'));
    Reset(F, 1);
    BlockWrite(F, Head, SizeOf(TDataHeader));
  finally
    CloseFile(F);
  end;
end;



function CmdListDatabases(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  SearchRec : TSearchRec;
  Mask : String;
  List : TStringList;
begin
  // CMD: ListDatabases varArray

  Mask := 'data\*.xdb';
  List := TStringList.Create;
  try
    if TWXFiles.FindFirst(Mask, faAnyFile and not faDirectory, SearchRec) = 0 then
    repeat
      List.Add(SearchRec.Name);
    until TWXFiles.FindNext(SearchRec) <> 0;
    TWXFiles.FindClose(SearchRec);

    TVarParam(Params[0]).SetArrayFromStrings(List);
    Params[0].Value := IntToStr(List.Count);
  finally
    List.Free;
  end;
  Result := caNone;
end;

function CmdOpenDatabase(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  Database : String;
begin
  // CMD: LoadDatabase <filename> <script>
  Database := StripFileExtension(ShortFilename(Params[0].Value));

  TWXDatabase.CloseDataBase;
  TWXDatabase.OpenDatabase('data\' + Database + '.xdb', 0);
  Result := caNone;
end;

function CmdCloseDatabase(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  // CMD: CloseDatabase

  TWXDatabase.CloseDatabase;
  Result := caNone;
end;

function CmdResetDatabase(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  DB, Database : String;
  F            : File;
  Head         : TDataHeader;
begin
  // CMD: ResetDatabase <Database> [ScriptData]

  Database := StripFileExtension(ShortFilename(Params[0].Value));
  DB := StripFileExtension(ShortFilename(TWXDatabase.DatabaseName));

  if UpperCase(DB) = UpperCase(Database) then
    TWXDatabase.CloseDatabase;

  if not TWXFiles.FileExists('data\' + Database + '.xdb') then
  begin
    TWXServer.ClientMessage('Error: ' + ANSI_7 + 'Database ' + Database + ' does not exist.');
    Exit;
  End;

  // MB - check to see if the database is open in another instance
  // (was CreateFile(..., share mode 0, OPEN_EXISTING, ...) + CloseHandle)
  if not FileOpenExclusive(ResolvePath('data\' + Database + '.xdb')) then
  begin
    TWXServer.ClientMessage('Error: ' + ANSI_7 + Database + ' is open in another instance.');
    Exit;
  End;

  try
    AssignFile(F, ResolvePath('data\' + Database + '.xdb'));
    Reset(F, 1);
    BlockRead(F, Head, SizeOf(TDataHeader));
  finally
    CloseFile(F);
  end;

  Head.StarDock := 65535;

  // delete selected database and refresh headers held in memory
  TWXServer.ClientMessage('Resetting database: ' + ANSI_7 + Database);
  SetCurrentDir(ResolvePath(TWXGUI.ProgramDir));
  DeleteFile(ResolvePath('data\' + Database + '.xdb'));

  try
    DeleteFile(ResolvePath('data\' + Database + '.cfg'));
  except
    // don't throw an error if couldn't delete .cfg file
  end;

  if Length(Params) > 1 then
  begin
    // mb - delete script data
    ClearScriptData(Database);
    RemoveDir(ResolvePath(TWXGUI.ProgramDir + '\data\' + Database));
  end;

  try
    TWXDatabase.CreateDatabase('data\' + Database + '.xdb', Head);
  except
    TWXServer.ClientMessage('Error: ' + ANSI_7 + 'Unable to create database ' + Database + '.');
    Exit;
  end;

  if UpperCase(DB) = UpperCase(Database) then
    TWXDatabase.OpenDatabase('data\' + Database + '.xdb', 0);

  Result := caNone;
end;

function CmdStartTimer(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I     : Integer;
begin
  // CMD: ResetDatabase <filename> <script>

  // Search for an existing item and remove if found
  for I := 0 to TWXTimers.Count - 1 do
  begin
    if TTimerItem(TWXTimers[I]).Name = TVarParam(Params[0]).Name then
    begin
      TTimerItem(TWXTimers[I]).Destroy;
      TWXTimers.Delete(I);
      break;
    end;
  end;

  TWXTimers.Add(TTimerItem.Create(TVarParam(Params[0]).Name));

  Result := caNone;
end;

function CmdStopTimer(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  EndTime, Frequency : Int64;
begin
  // CMD: ResetDatabase <filename> <script>

  Params[0].DecValue := 0;

  for I := 0 to TWXTimers.Count - 1 do
  begin
    if TTimerItem(TWXTimers[I]).Name = TVarParam(Params[0]).Name then
    begin
      //Params[0].Value := FormatDateTime('hh:nn:ss', Time - TTimerItem(TWXTimers[I]).Time);
      QueryPerformanceFrequency(Frequency);
      QueryPerformanceCounter(EndTime);
      Params[0].DecValue :=  ((XFromInt64(EndTime - TTimerItem(TWXTimers[I]).StartTime) / XFromInt64(Frequency)) * 1000);
      TTimerItem(TWXTimers[I]).Destroy;
      TWXTimers.Delete(I);
      break;
    end;
  end;

  Result := caNone;
end;

function CmdStopAll(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  StopSystem : Boolean;
begin
  // CMD: listActiveScripts <ArrayName>
  if Length(Params) > 0 then
    StopSystem := True
  else
    StopSystem := False;

  I := 0;

  while (I < TWXInterpreter.Count) do
  begin
    if (StopSystem) or not (TWXInterpreter.Scripts[I].System) then
      if TWXInterpreter.Scripts[I] <> Script then
      begin
        if TraceOn then
          TWXInterpreter.Scripts[I].StopWhy := 'stopped by the stopAll command of ' + TScript(Script).Cmp.ScriptFile;
        TWXInterpreter.Stop(I)
      end
      else
        Inc(I)
    else
      Inc(I);
  end;


  Result := caNone;
end;

function CmdSaveHelp(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  S, Line,
  PARM1,
  FileName : String;
  I        : Integer;
  FS       : TFileStream;
  SaveHelpPtr : Cardinal;
begin
  // CMD: saveHelp <text> <cmd> <mode> <keywords> <date>
  // Date shou be in the format YYYYMMDD with no other formatting.

  // Load bot paramater PARM1 from globals.
  for I := 0 to TWXGlobalVars.Count - 1 do
    if TGlobalVarItem(TWXGlobalVars[I]).Name = '$PARM1' then
    begin
      PARM1 := TGlobalVarItem(TWXGlobalVars[I]).Value;
      break;
    end;


  if (Length(TWXInterpreter.ActiveBotDir) > 0) then
  begin
    FileName := TScript(Script).ProgramDir + '\scripts\' +
                TWXInterpreter.ActiveBotDir + '\help\' + Params[1].Value + '.txt';

    if (not TWXFiles.FileExists(FileName)) or (PARM1 = '?') then
    begin
      S := Params[1].Value + ' - ' + Params[0].Value;
      TWXExtractor.StripANSI(S);

      try
        FS := TFileStream.Create(ResolvePath(Filename), fmCreate or fmOpenReadWrite);
        try
          // The original is FS.Write(S, SizeOf(S)): it writes the string VARIABLE, i.e. the
          // 4-byte heap address of the text on 32-bit Delphi, not the text (upstream bug, see
          // docs/file-formats.md §8.1; owner decision pending). The port keeps the observable
          // result of the 32-bit original: a 4-byte file holding the low 32 bits of the address.
          SaveHelpPtr := Cardinal(PtrUInt(Pointer(S)));
          FS.Write(SaveHelpPtr, SizeOf(SaveHelpPtr));
        finally
          FS.Free;
        end;
      except
        on E: Exception do begin
          // was MessageBox(0, PChar(E.message), 'Error', MB_ICONERROR or MB_OK)
          MessageDlg(E.message, mtError, [mbOK], 0);
        end;
      end;
    end;
  end;

  if (PARM1 = '?')or (lowercase(PARM1) = 'help') then
  begin
    line := '~5~+' + #13 + #13;
    S := '~1' + Params[1].Value + '~5 - ~2' + Params[0].Value;
    S := StringReplace(S,'-','~5-~2',[rfReplaceAll]);
    S := StringReplace(S,'=','~5=~2',[rfReplaceAll]);
    S := StringReplace(S,':','~5:~1',[rfReplaceAll]);
    S := StringReplace(S,'[','~3[~5',[rfReplaceAll]);
    S := StringReplace(S,']','~3]~2',[rfReplaceAll]);
    S := StringReplace(S,'{','~3{~5',[rfReplaceAll]);
    S := StringReplace(S,'}','~3}~2',[rfReplaceAll]);
    S := StringReplace(S,'(','~3(~1',[rfReplaceAll]);
    S := StringReplace(S,')','~3)~2',[rfReplaceAll]);
    S := StringReplace(S,'Usage','~2Usage~2',[rfReplaceAll]);
    // {} []
    TWXServer.Broadcast(StringReplace(line +
      S + #13 + #13 + line + #13, #13, #13 + #10, [rfReplaceAll]) +
      TWXExtractor.CurrentANSILine,TRUE,TRUE);
    Result := caStop;
  end
  else
    Result := caNone;

end;


function CmdLibCmd(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  I : Integer;
  S : String;
  SelfCommand,
  BotIsDeaf,
  SilentRunning : Boolean;
begin
  // mb - Disabline... this does not work!
  Result := caNone;
  exit;

  // CMD: LibCmd <label> <params>

  //LibSubSpace := False;
  //LibSilent := False;

  // string together the parameters and ssve as LibMessage.
  for I := 1 to Length(Params) - 1 do
  begin
    if uppercase(Params[I].Value) = 'SS' then
      LibSubSpace := True
    else if uppercase(Params[I].Value) = 'SILENT' then
      LibSilent := True
    else
      S := S + Params[I].Value;
  end;
  LibMultiLine := pos(#13, S) > 0;
  LibMessage := S;

  // Load globals used by library commands
  for I := 0 to TWXGlobalVars.Count - 1 do
  begin
    if TGlobalVarItem(TWXGlobalVars[I]).Name = 'SELF_COMMAND' then
      SelfCommand := TGlobalVarItem(TWXGlobalVars[I]).Value <> '0';
    if TGlobalVarItem(TWXGlobalVars[I]).Name = 'BOTISDEAF' then
      BotIsDeaf := TGlobalVarItem(TWXGlobalVars[I]).Value <> '0';
    if TGlobalVarItem(TWXGlobalVars[I]).Name = 'SILENT_RUNNING' then
      SilentRunning := TGlobalVarItem(TWXGlobalVars[I]).Value <> '0';
  end;

  // Overide param and set LibSubSpace if SelfCommand or SilentRunning.
  if SelfCommand = False then
    LibSubSpace := True;

  // Overide param and set LibSilent if botIsDeaf or SilentRunning.
  if BotIsDeaf or SilentRunning then
    LibSilent := True;

  begin
    // Save all Params to global.
    SetLength(LibParams,Length(Params));
    for I:=0 to Length(Params) - 1 do
      LibParams[I] := Params[I];
    end;

  //Execute the library command.
  TScript(Script).Gosub(':LIB~' + Params[0].Value);
  Result := caNone;
end;

//zzz
function CmdSync(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  if (TWXClient.Connected) then
  begin
    TWXClient.Send(#145);

    TScript(Script).WaitText := #145 + #8;
    TScript(Script).WaitForActive := TRUE;

    Result := caPause;
    exit
  end;

  Result := caNone;
end;

function CmdUpdateQS(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
begin
  if (TWXClient.Connected) then
  begin
    TWXClient.Send('/' + #145);

    TScript(Script).WaitText := #145 + #8;
    TScript(Script).WaitForActive := TRUE;
    // todo timeoiut
    //TScript(Script).SetSleepTrigger(1000);

    Result := caPause;
    exit
  end;

  Result := caNone;
end;

function CmdSleep(Script : TObject; const Params : array of TCmdParam) : TCmdAction;
var
  P: TStringList;
  M: Integer;
begin
  P := TStringList.Create;

  try
    Split('0' + Params[0].Value, P, '.');
    if P.count > 1 then
      M := (StrToInt(P[0]) * 1000) + StrToInt(copy(P[1] + '00', 1, 3))
    else
      M := StrToInt(P[0]) * 1000
  finally
    P.Free;
  end;

  TScript(Script).SetSleepTrigger(M);

  Result := caPause;
end;


// *****************************************************************************
//                      SCRIPT SYSTEM CONST IMPLEMENTATION
// *****************************************************************************

function SCAlphaCentauri(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXDatabase.DBHeader.AlphaCentauri);
end;

function SCAnsi_0(Indexes : TStringArray) : string;
begin
  Result := ANSI_0;
end;

function SCAnsi_1(Indexes : TStringArray) : string;
begin
  Result := ANSI_1;
end;

function SCAnsi_2(Indexes : TStringArray) : string;
begin
  Result := ANSI_2;
end;

function SCAnsi_3(Indexes : TStringArray) : string;
begin
  Result := ANSI_3;
end;

function SCAnsi_4(Indexes : TStringArray) : string;
begin
  Result := ANSI_4;
end;

function SCAnsi_5(Indexes : TStringArray) : string;
begin
  Result := ANSI_5;
end;

function SCAnsi_6(Indexes : TStringArray) : string;
begin
  Result := ANSI_6;
end;

function SCAnsi_7(Indexes : TStringArray) : string;
begin
  Result := ANSI_7;
end;

function SCAnsi_8(Indexes : TStringArray) : string;
begin
  Result := ANSI_8;
end;

function SCAnsi_9(Indexes : TStringArray) : string;
begin
  Result := ANSI_9;
end;

function SCAnsi_10(Indexes : TStringArray) : string;
begin
  Result := ANSI_10;
end;

function SCAnsi_11(Indexes : TStringArray) : string;
begin
  Result := ANSI_11;
end;

function SCAnsi_12(Indexes : TStringArray) : string;
begin
  Result := ANSI_12;
end;

function SCAnsi_13(Indexes : TStringArray) : string;
begin
  Result := ANSI_13;
end;

function SCAnsi_14(Indexes : TStringArray) : string;
begin
  Result := ANSI_14;
end;

function SCAnsi_15(Indexes : TStringArray) : string;
begin
  Result := ANSI_15;
end;

function SCConnected(Indexes : TStringArray) : string;
begin
  if (TWXClient.Connected) then
    Result := '1'
  else
    Result := '0';
end;

function SCCurrentANSILine(Indexes : TStringArray) : string;
begin
  Result := TWXExtractor.CurrentANSILine;
end;

function SCCurrentLine(Indexes : TStringArray) : string;
begin
  Result := TWXExtractor.CurrentLine;
end;

function SCCurrentSector(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentSector);
end;

function SCDate(Indexes : TStringArray) : string;
begin
  Result := XDateToStr(XNow);
end;

function SCFalse(Indexes : TStringArray) : string;
begin
  Result := '0';
end;

function SCGame(Indexes : TStringArray) : string;
begin
  Result := TWXDatabase.DBHeader.Game;
end;

function SCGameName(Indexes : TStringArray) : string;
begin
  Result := StripFileExtension(ShortFileName(TWXDatabase.DatabaseName));
end;

function SCLicenseName(Indexes : TStringArray) : string;
begin
  Result := 'User'
end;

function SCLoginName(Indexes : TStringArray) : string;
begin
  Result := TWXDatabase.DBHeader.LoginName;
end;

function SCPassword(Indexes : TStringArray) : string;
begin
  Result := TWXDatabase.DBHeader.Password;
end;

function SCPort_Class(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.CLASS[sector]');

  Try
    ConvertToNumber(Indexes[0], SectIndex);
    CheckSector(SectIndex);

    if (TWXDatabase.Sectors[SectIndex].SPort.Name = '') then
      Result := '-1'
    else
        Result := IntToStr(TWXDatabase.Sectors[SectIndex].SPort.ClassIndex);
  Except
      // MB - Ignore this error and report no port found
      Result := '-1';
      EScriptError.Create('Invalid Sector Index (' + Indexes[0] + ')');
  End;

end;

function SCPort_BuildTime(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.BUILDTIME[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].SPort.BuildTime);
end;

function SCPort_BuyFuel(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.BUYFUEL[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  if (TWXDatabase.Sectors[SectIndex].SPort.BuyProduct[ptFuelOre]) then
    Result := '1'
  else
    Result := '0';
end;

function SCPort_BuyOrg(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.BUYORG[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  if (TWXDatabase.Sectors[SectIndex].SPort.BuyProduct[ptOrganics]) then
    Result := '1'
  else
    Result := '0';
end;

function SCPort_BuyEquip(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.BUYEQUIP[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  if (TWXDatabase.Sectors[SectIndex].SPort.BuyProduct[ptEquipment]) then
    Result := '1'
  else
    Result := '0';
end;

function SCPort_Equip(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.EQUIPMENT[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].SPort.ProductAmount[ptEquipment]);
end;

function SCPort_Exists(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.EXISTS[sector]');

  Try
    ConvertToNumber(Indexes[0], SectIndex);
    CheckSector(SectIndex);

    if (TWXDatabase.Sectors[SectIndex].SPort.Name = '') then begin
      Result := '0';
    end else begin
      Result := '1';
    end;
  Except
      Result := '0';
      EScriptError.Create('Invalid Sector Index (' + Indexes[0] + ')');
  End;


end;

function SCPort_Fuel(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.FUEL[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].SPort.ProductAmount[ptFuelOre]);
end;

function SCPort_Name(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.NAME[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := TWXDatabase.Sectors[SectIndex].SPort.Name;
end;

function SCPort_Org(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.ORGANICS[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].SPort.ProductAmount[ptOrganics]);
end;

function SCPort_PercentFuel(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.PERCENTORE[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].SPort.ProductPercent[ptFuelOre]);
end;

function SCPort_PercentOrg(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.PERCENTORG[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].SPort.ProductPercent[ptOrganics]);
end;

function SCPort_PercentEquip(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for PORT.PERCENTEQUIP[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].SPort.ProductPercent[ptEquipment]);
end;

function SCPort_Updated(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.UPDATED[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := XDateTimeToStr(TWXDatabase.Sectors[SectIndex].SPort.UpDate);
end;

function SCRawPacket(Indexes : TStringArray) : string;
begin
  Result := TWXExtractor.RawANSILine;
end;

function SCRylos(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXDatabase.DBHeader.Rylos);
end;

function SCSector_Anomaly(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.Anomaly[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(Byte(TWXDatabase.Sectors[SectIndex].Anomaly));
end;

function SCSector_BackdoorCount(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
  WarpsIn   : TList;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.BACKDOORCOUNT[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  WarpsIn := TWXDatabase.GetBackdoors(TWXDatabase.LoadSector(SectIndex), SectIndex);
  Result := IntToStr(WarpsIn.Count);

  while (WarpsIn.Count > 0) do
  begin
    FreeMem(WarpsIn[0]);
    WarpsIn.Delete(0);
  end;

  WarpsIn.Free;
end;

function SCSector_Backdoors(Indexes : TStringArray) : string;
var
  SectIndex,
  WarpIndex : Integer;
  WarpsIn   : TList;
begin
  if (Length(Indexes) < 2) then
    raise EScriptError.Create('Invalid parameters for SECTOR.BACKDOORS[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  ConvertToNumber(Indexes[1], WarpIndex);
  CheckSector(SectIndex);

  WarpsIn := TWXDatabase.GetBackdoors(TWXDatabase.LoadSector(SectIndex), SectIndex);

  if (WarpIndex < 1) or (WarpIndex > WarpsIn.Count) then
    Result := '0'
  else
    Result := IntToStr(TWarpIn(WarpsIn[WarpIndex - 1]^).Origin);

  while (WarpsIn.Count > 0) do
  begin
    FreeMem(WarpsIn[0]);
    WarpsIn.Delete(0);
  end;

  WarpsIn.Free;
end;

function SCSector_Beacon(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.BEACON[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := TWXDatabase.Sectors[SectIndex].Beacon;
end;

function SCSector_Constellation(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.CONSTELLATION[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := TWXDatabase.Sectors[SectIndex].Constellation;
end;

function SCSector_Density(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.DENSITY[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].Density);
end;

function SCSector_Explored(Indexes : TStringArray) : string;
var
  Explored  : TSectorExploredType;
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.EXPLORED[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Explored := TWXDatabase.Sectors[SectIndex].Explored;

  case (Explored) of
    etNo      : Result := 'NO';
    etCalc    : Result := 'CALC';
    etDensity : Result := 'DENSITY';
    etHolo    : Result := 'YES';
  end;
end;

function SCSector_Figs_Owner(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.FIGS.OWNER[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := TWXDatabase.Sectors[SectIndex].Figs.Owner;
end;

function SCSector_Figs_Quantity(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.FIGS.QUANTITY[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].Figs.Quantity);
end;

function SCSector_Figs_Type(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.FIGS.TYPE[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  if (TWXDatabase.Sectors[SectIndex].Figs.Quantity > 0) then begin
    if (TWXDatabase.Sectors[SectIndex].Figs.FigType = ftToll) then
      Result := 'Toll'
    else if (TWXDatabase.Sectors[SectIndex].Figs.FigType = ftOffensive) then
      Result := 'Offensive'
    else if (TWXDatabase.Sectors[SectIndex].Figs.FigType = ftDefensive) then
      Result := 'Defensive'
    else
      Result := 'None';
  end;
end;

function SCSector_Limpets_Owner(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.LIMPETS.OWNER[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := TWXDatabase.Sectors[SectIndex].Mines_Limpet.Owner;
end;

function SCSector_Limpets_Quantity(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.LIMPETS.QUANTITY[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].Mines_Limpet.Quantity);
end;

function SCSector_Mines_Owner(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.MINES.OWNER[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := TWXDatabase.Sectors[SectIndex].Mines_Armid.Owner;
end;

function SCSector_Mines_Quantity(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.MINES.QUANTITY[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].Mines_Armid.Quantity);
end;

function SCSector_NavHaz(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.NAVHAZ[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].NavHaz);
end;

function SCSector_PlanetCount(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
  ItemList  : TList;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.PLANETCOUNT[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  ItemList := TWXDatabase.GetSectorItems(itPlanet, TWXDatabase.LoadSector(SectIndex));
  Result := IntToStr(ItemList.Count);
  FreeList(ItemList, SizeOf(TPlanet));
end;

function SCSector_Planets(Indexes : TStringArray) : string;
var
  PlanetIndex,
  SectIndex   : Integer;
  ItemList    : TList;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.PLANETS[sector][planetIndex]');

  ConvertToNumber(Indexes[0], SectIndex);
  ConvertToNumber(Indexes[1], PlanetIndex);
  CheckSector(SectIndex);

  ItemList := TWXDatabase.GetSectorItems(itPlanet, TWXDatabase.LoadSector(SectIndex));

  if ((PlanetIndex > ItemList.Count) or (PlanetIndex < 1)) then
    Result := '0'
  else
    Result := TPlanet(ItemList[PlanetIndex - 1]^).Name;

  FreeList(ItemList, SizeOf(TPlanet));
end;

function SCSector_Ships(Indexes : TStringArray) : string;
var
  ShipIndex,
  SectIndex   : Integer;
  ItemList    : TList;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.SHIPS[sector][shipIndex]');

  ConvertToNumber(Indexes[0], SectIndex);
  ConvertToNumber(Indexes[1], ShipIndex);
  CheckSector(SectIndex);

  ItemList := TWXDatabase.GetSectorItems(itShip, TWXDatabase.LoadSector(SectIndex));

  if ((ShipIndex > ItemList.Count) or (ShipIndex < 1)) then
    Result := '0'
  else
    Result := TShip(ItemList[ShipIndex - 1]^).Name;

  FreeList(ItemList, SizeOf(TShip));
end;

function SCSector_ShipCount(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
  ItemList  : TList;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.SHIPCOUNT[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  ItemList := TWXDatabase.GetSectorItems(itShip, TWXDatabase.LoadSector(SectIndex));
  Result := IntToStr(ItemList.Count);
  FreeList(ItemList, SizeOf(TShip));
end;

function SCSector_Traders(Indexes : TStringArray) : string;
var
  TraderIndex,
  SectIndex   : Integer;
  ItemList    : TList;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.TRADERS[sector][traderIndex]');

  ConvertToNumber(Indexes[0], SectIndex);
  ConvertToNumber(Indexes[1], TraderIndex);
  CheckSector(SectIndex);

  ItemList := TWXDatabase.GetSectorItems(itTrader, TWXDatabase.LoadSector(SectIndex));

  if ((TraderIndex > ItemList.Count) or (TraderIndex < 1)) then
    Result := '0'
  else
    Result := TTrader(ItemList[TraderIndex - 1]^).Name;

  FreeList(ItemList, SizeOf(TTrader));
end;

function SCSector_TraderCount(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
  ItemList  : TList;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.TRADERCOUNT[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  ItemList := TWXDatabase.GetSectorItems(itTrader, TWXDatabase.LoadSector(SectIndex));
  Result := IntToStr(ItemList.Count);
  FreeList(ItemList, SizeOf(TTrader));
end;

function SCSector_Updated(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.UPDATED[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := XDateTimeToStr(TWXDatabase.Sectors[SectIndex].Update);
end;

function SCSector_WarpCount(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.WARPCOUNT[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  Result := IntToStr(TWXDatabase.Sectors[SectIndex].Warps);
end;

function SCSector_Warps(Indexes : TStringArray) : string;
var
  SectIndex,
  WarpIndex : Integer;
begin
  if (Length(Indexes) < 2) then
    raise EScriptError.Create('Invalid parameters for SECTOR.WARPS[sector][warpIndex]');

  ConvertToNumber(Indexes[0], SectIndex);
  ConvertToNumber(Indexes[1], WarpIndex);
  CheckSector(SectIndex);

  if (WarpIndex < 1) or (WarpIndex > 6) then
    Result := '0'
  else
    Result := IntToStr(TWXDatabase.Sectors[SectIndex].Warp[WarpIndex]);
end;

function SCSector_WarpInCount(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
  WarpsIn   : TList;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.WARPINCOUNT[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  WarpsIn := TWXDatabase.GetWarpsIn(SectIndex);
  Result := IntToStr(WarpsIn.Count);
  WarpsIn.Free;
end;

function SCSector_WarpsIn(Indexes : TStringArray) : string;
var
  SectIndex,
  WarpIndex : Integer;
  WarpsIn   : TList;
begin
  if (Length(Indexes) < 2) then
    raise EScriptError.Create('Invalid parameters for SECTOR.WARPSIN[sector][warpIndex]');

  ConvertToNumber(Indexes[0], SectIndex);
  ConvertToNumber(Indexes[1], WarpIndex);
  CheckSector(SectIndex);

  WarpsIn := TWXDatabase.GetWarpsIn(SectIndex);

  if (WarpIndex < 1) or (WarpIndex > WarpsIn.Count) then
    Result := '0'
  else
    Result := IntToStr(TWarpIn(WarpsIn[WarpIndex - 1]^).Origin);

  WarpsIn.Free;
end;

function SCSectors(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXDatabase.DBHeader.Sectors);
end;

function SCStardock(Indexes : TStringArray) : string;

begin
 // Sector := StrToInt(TWXDatabase.DBHeader.StarDock);
  if TWXDatabase.DBHeader.StarDock = 65535 then
    Result := '0'
  else
    Result := IntToStr(TWXDatabase.DBHeader.StarDock);
end;

function SCTime(Indexes : TStringArray) : string;
begin
  Result := XTimeToStr(XNow);
end;

function SCTrue(Indexes : TStringArray) : string;
begin
  Result := '1';
end;

function SCcurrentTurns(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentTurns);
end;

function SCCurrentCredits(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentCredits)
end;

function SCCurrentFighters(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentFighters)
end;

function SCCurrentShields(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentShields)
end;

function SCCurrentTotalHolds(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentTotalHolds)
end;

function SCCurrentOreHolds(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentOreHolds)
end;

function SCCurrentOrgHolds(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentOrgHolds)
end;

function SCCurrentEquHolds(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentEquHolds)
end;

function SCCurrentColHolds(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentColHolds)
end;

function SCCurrentEmptyHolds(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentTotalHolds -
                     TWXExtractor.CurrentOreHolds -
                     TWXExtractor.CurrentOrgHolds -
                     TWXExtractor.CurrentEquHolds -
                     TWXExtractor.CurrentColHolds)
end;

function SCCurrentPhotons(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentPhotons)
end;

function SCCurrentArmids(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentArmids)
end;

function SCCurrentLimpets(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentLimpets)
end;

function SCCurrentGenTorps(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentGenTorps)
end;

function SCCurrentTwarpType(Indexes : TStringArray) : string;
begin
  if TWXExtractor.CurrentTwarpType = 0 then
    Result := 'No'
else
    Result := IntToStr(TWXExtractor.CurrentTwarpType)
end;

function SCCurrentCloaks(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentCloaks)
end;

function SCCurrentBeacons(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentBeacons)
end;

function SCCurrentAtomics(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentAtomics)
end;

function SCCurrentCorbomite(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentCorbomite)
end;

function SCCurrentEprobes(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentEprobes)
end;

function SCCurrentMineDisr(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentMineDisr)
end;

function SCCurrentPsychicProbe(Indexes : TStringArray) : string;
begin
  if TWXExtractor.CurrentPsychicProbe then
      Result := 'Yes'
  else
      Result := 'No'
end;

function SCCurrentPlanetScanner(Indexes : TStringArray) : string;
begin
  if TWXExtractor.CurrentPlanetScanner then
      Result := 'Yes'
  else
      Result := 'No'
end;

function SCCurrentScanType(Indexes : TStringArray) : string;
begin
  if TWXExtractor.CurrentScanType = 0 then
      Result := 'None'
  else if TWXExtractor.CurrentScanType = 1 then
      Result := 'Dens'
  else if TWXExtractor.CurrentScanType = 2 then
      Result := 'Holo'
end;

function SCCurrentAlignment(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentAlignment)
end;

function SCCurrentExperience(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentExperience)
end;

function SCCurrentCorp(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentCorp)
end;

function SCCurrentShipNumber(Indexes : TStringArray) : string;
begin
  Result := IntToStr(TWXExtractor.CurrentShipNumber)
end;

function SCCurrentShipClass(Indexes : TStringArray) : string;
begin
  Result := TWXExtractor.CurrentShipClass
end;

function SCCurrentUpdated(Indexes : TStringArray) : string;
begin
  Result := XDateTimeToStr(TWXExtractor.CurrentUpdated)
end;

function SCCurrentAnsiQuickStats(Indexes : TStringArray) : string;
begin

 Result := Format(
   '~0~5SECT  ~2= ~1%-11s~3|~5HLD ~2= ~1%-4s~3|~5FIGS ~2= ~1%-6s~3|~5ARMID ~2= ~1%-4s~3|~5TWARP ~2= ~1%s'+#13+
   '~5TURNS ~2= ~1%-11s~3|~5ORE ~2= ~1%-4s~3|~5SHLD ~2= ~1%-6s~3|~5LMPIT ~2= ~1%-4s~3|~5PLSCN ~2= ~1%s'+#13+
   '~5CREDS ~2= ~1%-11s~3|~5ORG ~2= ~1%-4s~3|~5PHOT ~2= ~1%-6s~3|~5GTORP ~2= ~1%-4s~3|~5LRS   ~2= ~1%s'+#13+
   '~5ALN   ~2= ~1%-11s~3|~5EQU ~2= ~1%-4s~3|~5CRBO ~2= ~1%-6s~3|~5ATMDT ~2= ~1%-4s~3|~5PSPRB ~2= ~1%s'+#13+
   '~5EXP   ~2= ~1%-11s~3|~5COL ~2= ~1%-4s~3|~5MDIS ~1= ~1%-6s~3|~5BEACN ~2= ~1%-4s~3|~5EPRB  ~2= ~1%s'+#13+
   '~5SHIP  ~2= ~1%-4s ~3%-8s'+#13,
  [SCCurrentSector(Indexes),
  SCCurrentTotalHolds(Indexes),
  SCCurrentFighters(Indexes),
  SCCurrentArmids(Indexes),
  SCCurrentTwarpType(Indexes),

  SCCurrentTurns(Indexes),
  SCCurrentOreHolds(Indexes),
  SCCurrentShields(Indexes),
  SCCurrentLimpets(Indexes),
  SCCurrentPlanetScanner(Indexes),

  SCCurrentCredits(Indexes),
  SCCurrentOrgHolds(Indexes),
  SCCurrentPhotons(Indexes),
  SCCurrentGenTorps(Indexes),
  SCCurrentScanType(Indexes),

  SCCurrentAlignment(Indexes),
  SCCurrentEquHolds(Indexes),
  SCCurrentCorbomite(Indexes),
  SCCurrentAtomics(Indexes),
  SCCurrentPsychicProbe(Indexes),

  SCCurrentExperience(Indexes),
  SCCurrentColHolds(Indexes),
  SCCurrentMineDisr(Indexes),
  SCCurrentBeacons(Indexes),
  SCCurrentEprobes(Indexes),

  SCCurrentShipNumber(Indexes),
  SCCurrentShipClass(Indexes)]);
end;

function SCCurrentQuickStats(Indexes : TStringArray) : string;
var
  qs : string;
begin
  qs := SCCurrentAnsiQuickStats(Indexes);
  qs := TWXServer.ApplyQuickText(qs);
  TWXExtractor.StripANSI(qs);
  Result := qs;
end;

function SCCurrentQS(Indexes : TStringArray) : string;
begin

//TURNS:CRED:FIGS:SHLD:CARBO:PHOT:ALN:EXP:CORP:SHIP:Class:HLDS:ORE:ORG:EQU:COL
Result := Format('%s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s',
 [SCCurrentTurns(Indexes),
  SCCurrentCredits(Indexes),
  SCCurrentFighters(Indexes),
  SCCurrentShields(Indexes),
  SCCurrentCorbomite(Indexes),
  SCCurrentPhotons(Indexes),
  SCCurrentAlignment(Indexes),
  SCCurrentExperience(Indexes),
  SCCurrentCorp(Indexes),
  SCCurrentShipNumber(Indexes),
  SCCurrentShipClass(Indexes),
  SCCurrentTotalHolds(Indexes),
  SCCurrentOreHolds(Indexes),
  SCCurrentOrgHolds(Indexes),
  SCCurrentEquHolds(Indexes),
  SCCurrentColHolds(Indexes)]);
end;

function SCCurrentQSTAT(Indexes : TStringArray) : string;
begin
//Armd:Lmpt:GTorp:AtmDt:TWarp:Clks:Beacns:EPrb:MDis:PsPrb:PlScn:LRS
Result := Format('%s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s',
 [SCCurrentTurns(Indexes),
  SCCurrentCredits(Indexes),
  SCCurrentFighters(Indexes),
  SCCurrentShields(Indexes),
  SCCurrentCorbomite(Indexes),
  SCCurrentPhotons(Indexes),
  SCCurrentAlignment(Indexes),
  SCCurrentExperience(Indexes),
  SCCurrentCorp(Indexes),
  SCCurrentShipNumber(Indexes),
  SCCurrentShipClass(Indexes),
  SCCurrentTotalHolds(Indexes),
  SCCurrentOreHolds(Indexes),
  SCCurrentOrgHolds(Indexes),
  SCCurrentEquHolds(Indexes),
  SCCurrentColHolds(Indexes),
  SCCurrentArmids(Indexes),
  SCCurrentLimpets(Indexes),
  SCCurrentGenTorps(Indexes),
  SCCurrentAtomics(Indexes),
  SCCurrentTwarpType(Indexes),
  SCCurrentCloaks(Indexes),
  SCCurrentBeacons(Indexes),
  SCCurrentEprobes(Indexes),
  SCCurrentMineDisr(Indexes),
  SCCurrentPsychicProbe(Indexes),
  SCCurrentPlanetScanner(Indexes),
  SCCurrentScanType(Indexes)]);
end;

function SCTWXCmdLine(Indexes : TStringArray) : string;
begin
  Result := TWXGUI.CmdLine;

end;

function SCTWXParam(Indexes : TStringArray) : string;
var
  ParamIndex : Integer;
  Params   : TStringList;
begin

  ConvertToNumber(Indexes[0], ParamIndex);
  Params := TStringList.Create;

  try
    Split(TWXGUI.CmdLine, Params, ' ');

    //if (ParamIndex < 1) then
    //  Result := IntToStr(Params.Count)
    //else
      if (Params.Count > ParamIndex) then
        Result := Params[ParamIndex]
      else
        Result := '';

  finally
    Params.Free;
  end;

end;

function SCTWXParamCount(Indexes : TStringArray) : string;
var
  ParamIndex : Integer;
  Params   : TStringList;
begin
  Params := TStringList.Create;

  try
    Split(TWXGUI.CmdLine, Params, ' ');
    Result := IntToStr(Params.Count - 1);
  finally
    Params.Free;
  end;
end;

function SCGameData(Indexes : TStringArray) : string;
begin
  Result := StripFileExtension(TWXDatabase.DatabaseName) + '\';
end;

function SCBotList(Indexes : TStringArray) : string;
var
   IniFile, INI : TIniFile;
   FileName,
   Alias,
   Name,
   ScriptFile,
   NameVar,
   BotName,
   BotList,
   Section      : String;
   SectionList  : TStringList;
   FileData : TStringList;
begin
  IniFile := TIniFile.Create(ResolvePath(TWXGUI.ProgramDir + '\twxp.cfg'));
  INI := TINIFile.Create(ResolvePath(TWXGUI.ProgramDir + '\' + StripFileExtension(TWXDatabase.DatabaseName) + '.cfg'));

  try
    SectionList := TStringList.Create;
    IniFile.ReadSections(SectionList);
    for Section in SectionList do
    begin
      if (Pos('bot:', LowerCase(Section)) = 1) then
      begin
        Alias  := StringReplace(Section, 'bot:', '', [rfReplaceAll, rfIgnoreCase]);
        Name  := IniFile.ReadString(Section, 'Name', '');
        ScriptFile  := IniFile.ReadString(Section, 'Script', '');
        NameVar  := IniFile.ReadString(Section, 'NameVar', '');

        BotName := '~3{~4~3}';
        if Length(NameVar) > 0 then
          if Pos('file:', LowerCase(NameVar)) = 0 then
            BotName := '~3{~4' + INI.ReadString('Variables', NameVar, '') + '~3}'
          else
          begin
            FileName := StringReplace(NameVar, 'FILE:', '', [rfReplaceAll, rfIgnoreCase]);
            FileName := StringReplace(FileName, '{GAME}', StringReplace(StripFileExtension(TWXDatabase.DatabaseName),'data\', '', [rfReplaceAll, rfIgnoreCase]), [rfReplaceAll, rfIgnoreCase]);
            if (TWXFiles.FileExists(TWXGUI.ProgramDir + '\' + FileName)) then
            begin
              try
                fileData := TStringList.Create;
                LoadTextFile(fileData, TWXGUI.ProgramDir + '\' + FileName);
                BotName := '~3{~4' + fileData[0] + '~3}';
              finally
                fileData.Free;
              end;
            end;
          end;

//        if BotName = '~c{~f0~c}' then
//          BotName := '~c{}';

        if TWXFiles.FileExists(TWXGUI.ProgramDir + '\scripts\' + ScriptFile) then
        begin
          BotList := BotList + Format('  %-14s ~1%-6s ~2%s', [BotName, Alias, Name]);
          if Pos(LowerCase(ScriptFile), LowerCase(TWXInterpreter.ActiveBotScript)) > 0 then
             BotList := BotList +  ' ~B<ACTIVE>';

          BotList := BotList +  chr(13);
        end;
      end;
    end;
  finally
  end;

  Result := BotList;
end;

function SCActiveBots(Indexes : TStringArray) : string;
var
   IniFile : TIniFile;
   BotCount : Integer;
   ScriptFile,
   Section      : String;
   SectionList  : TStringList;
begin
  IniFile := TIniFile.Create(ResolvePath(TWXGUI.ProgramDir + '\twxp.cfg'));
  BotCount := 0;

  try
    SectionList := TStringList.Create;
    IniFile.ReadSections(SectionList);
    for Section in SectionList do
    begin
      if (Pos('bot:', LowerCase(Section)) = 1) then
      begin
        ScriptFile  := IniFile.ReadString(Section, 'Script', '');

        if TWXFiles.FileExists(TWXGUI.ProgramDir + '\scripts\' + ScriptFile) then
          inc(BotCount);
      end;
    end;
  finally
  end;

  Result := inttostr(BotCount);
end;


function SCActiveBot(Indexes : TStringArray) : string;
begin
  Result := TWXInterpreter.ActiveBot;
end;

function SCActiveBotDir(Indexes : TStringArray) : string;
begin
  Result := TWXInterpreter.ActiveBotDir;
end;

function SCActiveBotScript(Indexes : TStringArray) : string;
begin
  Result := TWXInterpreter.ActiveBotScript;
end;

function SCActiveBotName(Indexes : TStringArray) : string;
begin
  Result := TWXInterpreter.ActiveBotName;
end;

function SCTWXVersion(Indexes : TStringArray) : string;
begin
  Result := ProgramVersion + Chr(ReleaseNumber + 96);
end;

function SCTWGSTYPE(Indexes : TStringArray) : string;
begin
  Result := inttostr(TWXExtractor.TWGSType);
end;

function SCTWGSVer(Indexes : TStringArray) : string;
begin
  Result := TWXExtractor.TWGSVer;
end;

function SCTW2002Ver(Indexes : TStringArray) : string;
begin
  Result := TWXExtractor.TW2002Ver;
end;

function SCSector_DeadEnd(Indexes : TStringArray) : string;
var
  SectIndex : Integer;
  WarpsIn   : TList;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for SECTOR.WARPCOUNT[sector]');

  ConvertToNumber(Indexes[0], SectIndex);
  CheckSector(SectIndex);

  WarpsIn := TWXDatabase.GetBackdoors(TWXDatabase.LoadSector(SectIndex), SectIndex);

  if (TWXDatabase.Sectors[SectIndex].Warps = 1) and (WarpsIn.Count = 0) then
    Result := '1'
  else
    Result := '0';

  WarpsIn.Free;
end;

function SCLIBPARM(Indexes : TStringArray) : string;
var
  ParmIndex : Integer;
begin
  if (Length(Indexes) < 1) then
    raise EScriptError.Create('Invalid parameters for LIBPARM[index]');

  ConvertToNumber(Indexes[0], ParmIndex);

  if ParmIndex < Length(LibParams) then
    Result :=  LibParams[ParmIndex].Value
  else
    Result := '';
end;

function SCLIBPARMS(Indexes : TStringArray) : string;
var
  S : String;
  I : Integer;
begin
  for I := 0 to Length(LibParams) - 1 do
  begin
    S := S + LibParams[I].Value;
    if i <  Length(LibParams) - 1 then
      S := S + ' ';
  end;

  Result := S;
end;

function SCLIBPARMCOUNT(Indexes : TStringArray) : string;
begin
    Result := inttostr(Length(LibParams) - 1);
end;

function SCLIBSUBSPACE(Indexes : TStringArray) : string;
begin
  if LibSubspace then
    Result := '1'
  else
    Result := '0';
end;

function SCLIBSILENT(Indexes : TStringArray) : string;
begin
  if LibSilent then
    Result := '1'
  else
    Result := '0';
end;

function SCLIBMULTILINE(Indexes : TStringArray) : string;
begin
  if LibMultiLine then
    Result := '1'
  else
    Result := '0';
end;

function SCLIBMSG(Indexes : TStringArray) : string;
var
  I, J     : Integer;
  S,
  line     : String;
  strings,
  words    : TStringList;
begin

  if LibMultiLine = False then
  begin
    Result := LibMessage;
    exit
  end;

  S := '';

  strings := TStringList.Create;
  words := TStringList.Create;

  try
    Split(LibMessage, strings, #13);
      I := 0;
      while (I < strings.Count) do
      begin
        if Length(strings[I]) < 68 then
          S := S + strings[I] + ' ' + #13
        else
        begin
          line := '';
          words.clear();
          Split(strings[I], words, ' ');
          J := 0;
          while (J < words.Count) do
          begin
            if Length(line) + Length(words[J]) < 68 then
            begin
              line := line + words[J] + ' ';
            end
            else
            begin
               S := S + LeftStr(line, Length(line) -1) + #13;
               line := '';
            end;
            Inc(J);
          end;
          S := S + LeftStr(line, Length(line) -1) + #13;
        end;
        Inc(I);
      end;
    finally
      strings.Free;
      words.Free;
    end;
    Result := S;
end;

// *****************************************************************************
//                             LIST BUILDER METHODS
// *****************************************************************************

{$I ScriptTable.inc}

initialization
  SetRoundMode(rmDown); // EP - We want all floats rounded down (truncated).
  XSetRoundMode(xrDown); // port: the same for the emulated x87 that runs script decimals
  XWallClock := @Now; // port: CurrentYear in StrToDateTime from the wall clock core reads

finalization
  LastReadStrings.Free;
end.

