# fuzz finding: write/writeEx/rename accept file names that Windows rejects
# ("*" in a literal is a CR; buckets rterr/trace:write, rterr/trace:writeex, rterr/trace:read,
# file:rename+write; stable 3/3). Needs the directory wREPRO\ (with wREPRO\sub\) in the program dir.
# original: "@1", then "Unable to write to file 'wREPRO\a?b.txt', line 9"; the rename is refused
#           silently (sub stays)
# port:     "@1" "@2", file "a?b.txt" created, sub renamed to "<CR>.txt"; then the write fails only
#           because "<CR>.txt" is now a directory ("Unable to write to file ..., line 11")
rename "wREPRO\sub" "wREPRO\*.txt"
echo "@1*"
writeEx "wREPRO\a?b.txt" "x"
echo "@2*"
write "wREPRO\*.txt" "12 "
echo "@3*"
halt
