"""gen_probe.py OUTDIR: writes fname.ts and incuser.ts (cp1252 bytes) for run.sh (see README.md)."""
import os, sys
os.chdir(sys.argv[1])
names = [("e-acute", b"caf\xe9.txt"), ("y-diaeresis", b"\xffes.txt"), ("euro", b"\x80uro.txt"),
         ("hole81", b"x\x81.txt"), ("upper-E-acute (CAFE2 on disk)", b"caf\xe92.txt"),
         ("case CAF\xc9", b"CAF\xc9.txt"), ("raw-cp1252 on disk", b"raw\xe9.txt"),
         ("zhe as ?", b"?uk.txt"), ("zhe as ???", b"???.txt"), ("nfd", b"nfd\xe9.txt"),
         ("wild caf*", b"caf*.txt"), ("wild caf\xe9.*", b"caf\xe9.*"), ("wild ?uk.txt", b"?uk.txt")]
L = [b":w", b'fileExists $e "go.txt"', b"if ($e)", b"  goto :go", b"end", b"setDelayTrigger wd :w 200", b"pause",
     b":go", b'setVar $f "fn-out.txt"', b"delete $f"]
for i, (d, n) in enumerate(names):
    L += [b'fileExists $e "' + n + b'"', b'write $f "E' + str(i).encode() + b' ' + d.encode('latin-1') + b' exists=" & $e']
for i, (d, n) in enumerate(names[:7]):
    L += [b'setVar $l "-"', b'read "' + n + b'" $l 1', b'write $f "R' + str(i).encode() + b' read=[" & $l & "]"']
for n in (b"new\xe9.txt", b"new\xff.txt", b"new\x80.txt", b"new\x81.txt", b"NEW\xc9.txt", b"new\x9a\x8a.txt"):
    L += [b'write "' + n + b'" "w"']
L += [b'getDirList $d "dirs" "*"', b'write $f "D count=" & $d', b"setVar $i 1", b"while ($i <= $d)",
      b'  fileExists $e "dirs\\" & $d[$i] & "\\in.txt"', b'  write $f "D" & $i & " [" & $d[$i] & "] in.txt=" & $e',
      b"  add $i 1", b"end",
      b'getDirList $d "dirs" "d\xe9*"', b'write $f "M count=" & $d & " [" & $d[1] & "]"',
      b'getDirList $d "dirs" "D\xc9*"', b'write $f "MC count=" & $d & " [" & $d[1] & "]"',
      b'getDirList $d "dirs\\d\xe9" "*"', b'write $f "SUB count=" & $d & " [" & $d[1] & "]"',
      b'load "scripts\\incuser.ts"',
      b'echo "###DONE###*"', b"halt"]
open("fname.ts", "wb").write(b"\r\n".join(L) + b"\r\n")
open("incuser.ts", "wb").write(b'include "scripts\\inc\xe9"\r\nwrite "fn-out.txt" "I included"\r\nhalt\r\n')
