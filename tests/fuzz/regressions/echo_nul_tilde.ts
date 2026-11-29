# fuzz finding: echo converts ~ colour codes that come after a NUL byte
# (bucket trace:footer, self-check run selfcheck-plant-s1-n400, stable 3/3)
# original: "@1 <NUL>0|~1red~2"           (no ~ code after the first NUL is converted)
# port:     "@1 <NUL>0|\e[0m\e[1;36mred\e[0m\e[1;33m"
mergeText #0 "0" $c
setVar $s "~1red~2"
echo "@1 " $c "|" $s "*"
halt
