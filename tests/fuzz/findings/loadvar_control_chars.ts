# fuzz finding: loadVar loses leading/trailing control bytes of a saved value
# (bucket trace:loadvar, run s20261129-n3000, stable 3/3)
# original: "@1 [\x1b[0m\x1b[34m]" and "@2 [\x01ctrl\x02]"   port: "@1 [[0m\x1b[34m]" and "@2 [ctrl]"
setVar $kvREPRO_1 ANSI_1
saveVar $kvREPRO_1
setVar $kvREPRO_1 "changed"
loadVar $kvREPRO_1
echo "@1 [" $kvREPRO_1 "]*"
setVar $kvREPRO_2 #1 & "ctrl" & #2
saveVar $kvREPRO_2
setVar $kvREPRO_2 "changed"
loadVar $kvREPRO_2
echo "@2 [" $kvREPRO_2 "]*"
halt
