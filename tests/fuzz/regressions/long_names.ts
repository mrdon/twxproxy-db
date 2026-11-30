# hand finding (docs/status.md backlog "Paths over 255 bytes"): file names longer than 255 bytes
# were cut by the port; the original takes names of up to 260 characters and refuses longer ones.
# Needs the directory wREPRO\ in the program dir. The names below are 260 and 261 characters long
# (wREPRO stands for a directory name of 6 characters).
# original: 260 characters: written, found, read, listed, renamed, deleted, directory made and removed;
#           261: fileExists 0, read EOF, readToArray 0, getFileList 0, makeDir and delete do nothing;
#           rename to a 261-character name works, and nothing can read, rename or delete that file;
#           "Unable to write to file" at the last write
# port:     the 260-character file was made under a name cut at 255 bytes ("fe260=0"), and the
#           261-character one too (no error)
makeDir "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd"
makeDir "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd"
makeDir "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd"
makeDir "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd"
write "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt" "hello"
fileExists $e "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt"
read "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt" $l 1
readToArray "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt" $a
getFileList $g "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt"
echo "@1 fe260=" $e " rd=" $l " ra=" $a " gf=" $g "*"
getFileList $g "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\*****************************************************"
rename "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt" "wREPRO\t.txt"
fileExists $e "wREPRO\t.txt"
rename "wREPRO\t.txt" "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt"
fileExists $f "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt"
echo "@2 mask=" $g " ren=" $e " back=" $f "*"
delete "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt"
fileExists $e "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\fffffffffffffffffffffffffffffffffffffffffffffffff.txt"
makeDir "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\mmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmm"
dirExists $f "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\mmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmm"
removeDir "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\mmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmm"
dirExists $g "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\mmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmm"
echo "@3 del=" $e " md=" $f " rm=" $g "*"
write "wREPRO\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\x.txt" "hi"
fileExists $e "wREPRO\x.txt"
echo "@4 dots260=" $e "*"
write "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\one.txt" "1"
fileExists $e "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ffffffffffffffffffffffffffffffffffffffffffffffffff.txt"
read "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ffffffffffffffffffffffffffffffffffffffffffffffffff.txt" $l 1
readToArray "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ffffffffffffffffffffffffffffffffffffffffffffffffff.txt" $a
getFileList $g "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ffffffffffffffffffffffffffffffffffffffffffffffffff.txt"
echo "@5 fe261=" $e " rd=" $l " ra=" $a " gf=" $g "*"
getFileList $g "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\******************************************************"
makeDir "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\mmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmm"
dirExists $f "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\mmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmm"
echo "@6 mask=" $g " md=" $f "*"
write "wREPRO\xx.txt" "hi"
fileExists $e "wREPRO\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\xx.txt"
read "wREPRO\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\xx.txt" $l 1
delete "wREPRO\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\.\xx.txt"
fileExists $f "wREPRO\xx.txt"
echo "@7 dots261=" $e " rd=" $l " left=" $f "*"
write "wREPRO\s.txt" "short"
rename "wREPRO\s.txt" "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr.txt"
fileExists $e "wREPRO\s.txt"
fileExists $f "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr.txt"
rename "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr.txt" "wREPRO\u.txt"
fileExists $g "wREPRO\u.txt"
delete "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr.txt"
echo "@8 rs=" $e " rto=" $f " rfrom=" $g "*"
write "wREPRO\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ddddddddddddddddddddddddddddddddddddddddddddddddd\ffffffffffffffffffffffffffffffffffffffffffffffffff.txt" "hello"
echo "@9*"
halt
