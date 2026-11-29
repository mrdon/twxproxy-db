# fuzz finding: write's "create the missing directory" step resolves "x\.." differently
# (bucket file:getdirlist+write, run s20261129-n3000, stable 3/3). Needs wREPRO\sub\ in the program dir.
# getDirList leaves the current directory in wREPRO\sub; write then checks/creates the file's
# directory "wREPRO\..\wREPRO" relative to it before going back to the program directory.
# original: creates the empty directory wREPRO\sub\wREPRO\ (Windows collapses "wREPRO\.." without
#           wREPRO existing)   port: creates nothing. Both write wREPRO\f1.txt.
getDirList $ar "wREPRO\sub" "s*"
write "wREPRO\..\wREPRO\f1.txt" "3.14159265358979"
dirExists $d "wREPRO\sub\wREPRO"
echo "@1 " $d "*"
halt
