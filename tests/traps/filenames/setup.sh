# runs inside the container, in the program dir: Unix names as Linux/Wine store them (UTF-8)
set -e
printf 'e-acute\r\n' > 'café.txt'; printf 'y\r\n' > 'ÿes.txt'; printf 'euro\r\n' > '€uro.txt'
printf 'hole\r\n' > "$(printf 'x\xc2\x81.txt')"; printf 'upper\r\n' > 'CAFÉ2.txt'
printf 'raw\r\n' > "$(printf 'raw\xe9.txt')"; printf 'zhe\r\n' > 'жuk.txt'; printf 'nfd\r\n' > "$(printf 'nfde\xcc\x81.txt')"
mkdir -p dirs
for d in 'dé' 'd€' 'dж' "$(printf 'd\xc2\x81')" "$(printf 'draw\xe9')" 'dÿ'; do mkdir -p "dirs/$d"; echo in > "dirs/$d/in.txt"; done
mkdir -p "dirs/dé/sub"
S=$(ls -d [Ss]cripts | head -1)
printf 'write "fn-out.txt" "I inc body"\r\n' > "$S/incé.ts"
for f in 'ж.ts' '€.ts' "$(printf 'r\xe9.ts')" 'é.ts' 'ÿ.ts'; do printf 'halt\r\n' > "$S/$f"; done
