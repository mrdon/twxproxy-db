# arith.ts: script-visible arithmetic and RTL probes (tests/traps/README.md)
setVar $f "arith-out.txt"
delete $f
setPrecision 0
setVar $a 10
divide $a 3
write $f "div10_3_p0=" & $a
setPrecision 0
setVar $a "-7"
divide $a 2
write $f "divm7_2_p0=" & $a
setPrecision 0
setVar $a 7
modulus $a 3
write $f "mod7_3=" & $a
setPrecision 0
setVar $a "-7"
modulus $a 3
write $f "modm7_3=" & $a
setPrecision 2
setVar $a 10
divide $a 3
write $f "div10_3_p2=" & $a
setPrecision 2
setVar $a 2
divide $a 3
write $f "div2_3_p2=" & $a
setPrecision 2
setVar $a "-2"
divide $a 3
write $f "divm2_3_p2=" & $a
setPrecision 5
setVar $a 1.1
multiply $a 3
write $f "mul1.1_3_p5=" & $a
setPrecision 18
setVar $a 0.1
add $a 0.2
write $f "add.1_.2_p18=" & $a
setPrecision 18
setVar $a 1
divide $a 3
write $f "div1_3_p18=" & $a
setPrecision 18
setVar $a "-1"
divide $a 3
write $f "divm1_3_p18=" & $a
setPrecision 10
setVar $a 2
divide $a 3
multiply $a 3
write $f "div2_3x3_p10=" & $a
setPrecision 3
setVar $a 5.005
subtract $a 0.001
write $f "sub_p3=" & $a
setPrecision 0
cutText "abcdef" $a 1 2.7
write $f "cut2.7_before=" & $a
setPrecision 0
cutText "abcdef" $a 1 2.5
write $f "cut2.5_before=" & $a
setPrecision 0
cutText "abcdef" $a 1.5 2
write $f "cutm_before=" & $a
setPrecision 0
setVar $a 2.5
round $a
write $f "round2.5=" & $a
setPrecision 0
setVar $a 3.5
round $a
write $f "round3.5=" & $a
setPrecision 0
setVar $a "-2.5"
round $a
write $f "roundm2.5=" & $a
setPrecision 0
setVar $a 2.4999
round $a
write $f "round2.4999=" & $a
setPrecision 2
setVar $a 2.675
round $a 2
write $f "round2.675_2=" & $a
setPrecision 2
setVar $a 1.005
round $a 2
write $f "round1.005_2=" & $a
setPrecision 0
cutText "abcdef" $a 1 2.7
write $f "cut2.7_after=" & $a
setPrecision 0
cutText "abcdef" $a 1 2.5
write $f "cut2.5_after=" & $a
setPrecision 2
setVar $a 2
divide $a 3
write $f "div2_3_p2_after=" & $a
setPrecision 18
setVar $a 1
divide $a 3
write $f "div1_3_p18_after=" & $a
setPrecision 18
setVar $a "-1"
divide $a 3
write $f "divm1_3_p18_after=" & $a
setPrecision 0
setVar $a 3.9
truncate $a
write $f "trunc3.9=" & $a
setPrecision 0
setVar $a "-3.9"
truncate $a
write $f "truncm3.9=" & $a
setPrecision 0
setVar $a 2147483647
add $a 1
write $f "big_add=" & $a
setPrecision 0
isNumber $a "inf"
write $f "isnum0[inf]=" & $a
setPrecision 0
isNumber $a "nan"
write $f "isnum1[nan]=" & $a
setPrecision 0
isNumber $a "INF"
write $f "isnum2[INF]=" & $a
setPrecision 0
isNumber $a "$10"
write $f "isnum3[$10]=" & $a
setPrecision 0
isNumber $a "1e5"
write $f "isnum4[1e5]=" & $a
setPrecision 0
isNumber $a " 12"
write $f "isnum5[ 12]=" & $a
setPrecision 0
isNumber $a "12 "
write $f "isnum6[12 ]=" & $a
setPrecision 0
isNumber $a "1,000"
write $f "isnum7[1,000]=" & $a
setPrecision 0
isNumber $a ".5"
write $f "isnum8[.5]=" & $a
setPrecision 0
isNumber $a "5."
write $f "isnum9[5.]=" & $a
setPrecision 0
isNumber $a "+3"
write $f "isnum10[+3]=" & $a
setPrecision 0
isNumber $a "-"
write $f "isnum11[-]=" & $a
setPrecision 0
isNumber $a ""
write $f "isnum12[]=" & $a
setPrecision 0
isNumber $a "0x1A"
write $f "isnum13[0x1A]=" & $a
setPrecision 0
isNumber $a "1d2"
write $f "isnum14[1d2]=" & $a
setPrecision 0
isNumber $a "Infinity"
write $f "isnum15[Infinity]=" & $a
setPrecision 0
isNumber $a "1E"
write $f "isnum16[1E]=" & $a
setPrecision 0
isNumber $a "--1"
write $f "isnum17[--1]=" & $a
setPrecision 0
isNumber $a "1e400"
write $f "isnum18[1e400]=" & $a
setPrecision 2
format 1234567.891 $a NUMBER
write $f "fmt_number=" & $a
setPrecision 2
format 1234567.891 $a CURRENCY
write $f "fmt_currency=" & $a
setPrecision 0
format 46354.8456828704 $a DATETIMETOSTR
write $f "fmt_dt=" & $a
setPrecision 15
format "11/28/2026 8:17:42 PM" $a STRTODATETIME
write $f "fmt_s2dt=" & $a
setPrecision 0
format 46354.25 $a DATETIMETOSTR
write $f "fmt_dt_am=" & $a
setArray $arr 11
setVar $arr[1] "b-a"
setVar $arr[2] "ba"
setVar $arr[3] "_x"
setVar $arr[4] "Ab"
setVar $arr[5] "aB"
setVar $arr[6] "a"
setVar $arr[7] "été"
setVar $arr[8] "Z"
setVar $arr[9] "1"
setVar $arr[10] "10"
setVar $arr[11] "2"
sort $arr $sorted
setVar $i 1
:sortloop
write $f "sort" & $i & "=" & $sorted[$i]
add $i 1
if ($i <= $sorted)
  goto :sortloop
end
setPrecision 0
setVar $a "abcéšÿ"
upperCase $a
write $f "upper=" & $a
setPrecision 0
setVar $a "ABCÉŠ"
lowerCase $a
write $f "lower=" & $a
setPrecision 0
setVar $a "xéy"
replaceText $a "É" "Z"
write $f "replace_ci=" & $a
setPrecision 0
getLength "éÿ³" $a
write $f "len=" & $a
getScriptVersion "scripts\arith.cts" $a
write $f "inoutres_control=" & $a
write $f "done=1"
# probes that may stop the script with a runtime error come last, one after the other
setPrecision 2
setVar $a 9007199254740993
add $a 0
write $f "big_p2=" & $a
setPrecision 0
setVar $a 4611686018427387904
multiply $a 1
write $f "big_2_62=" & $a
setPrecision 0
setVar $a 9223372036854775806
add $a 1
write $f "big_2_63m=" & $a
write $f "done2=1"
write $f "inoutres_start=1"
delete "no_such_file.txt"
getScriptVersion "scripts\arith.cts" $a
write $f "inoutres_scriptversion=" & $a
halt
