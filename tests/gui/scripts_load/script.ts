echo "*script.ts running*"
listActiveScripts $a
setVar $i 1
while ($i <= $a)
  echo "*[" & $a[$i] & "]"
  add $i 1
end
echo "*"
setVar $z 0
divide $i $z
